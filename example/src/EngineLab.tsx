import { useCallback, useMemo, useState } from 'react';
import {
  ActivityIndicator,
  Image,
  Platform,
  Pressable,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import {
  Escpos,
  EscposError,
  Tsc,
  type Align,
  type RasterImage,
} from '@vioku/react-native-escpos';
import {
  bytesToHexDump,
  rasterToBmpDataUri,
  SAMPLE_TEST_PNG_BASE64,
} from './enginePreview';

interface SmokeCheckResult {
  id: string;
  label: string;
  passed: boolean;
  detail: string;
  durationMs: number;
}

interface InspectionOutput {
  title: string;
  byteLength: number;
  durationMs: number;
  hexDump: string;
  rasterPreview?: {
    uri: string;
    widthDots: number;
    heightDots: number;
    widthBytes: number;
  };
}

const DEFAULT_PLAYGROUND_TEXT =
  'TOKO MAJU — Engine QA\nコーヒー 350円 · 拿铁 25元\n아메리카노 · कॉफी · กาแฟ\nقهوة عربية ١٥ ريال\n🟡 😀 ☕ 🎉';

function formatError(err: unknown): string {
  return err instanceof EscposError
    ? `[${err.code}] ${err.message}`
    : String(err);
}

function nowMs(): number {
  return Date.now();
}

function makePreview(raster: RasterImage) {
  return {
    uri: rasterToBmpDataUri(raster),
    widthDots: raster.widthDots,
    heightDots: raster.heightDots,
    widthBytes: raster.widthBytes,
  };
}

export function EngineLab() {
  const [running, setRunning] = useState(false);
  const [checks, setChecks] = useState<SmokeCheckResult[]>([]);
  const [inspection, setInspection] = useState<InspectionOutput | null>(null);

  // Interactive CoreText / StaticLayout raster text playground state
  const [playgroundText, setPlaygroundText] = useState(DEFAULT_PLAYGROUND_TEXT);
  const [align, setAlign] = useState<Align>('left');
  const [bold, setBold] = useState(false);
  const [underline, setUnderline] = useState(false);
  const [invert, setInvert] = useState(false);
  const [fontSize, setFontSize] = useState<number>(24);

  const engineVersion = useMemo(() => {
    try {
      return { ok: true, value: Escpos.version() };
    } catch (err) {
      return { ok: false, value: formatError(err) };
    }
  }, []);

  const inspectScenario = useCallback(
    async (
      title: string,
      runner: () => Promise<{ bytes: Uint8Array; raster?: RasterImage }>
    ) => {
      setRunning(true);
      try {
        const start = nowMs();
        const { bytes, raster } = await runner();
        const durationMs = nowMs() - start;
        setInspection({
          title,
          byteLength: bytes.byteLength,
          durationMs,
          hexDump: bytesToHexDump(bytes, 320),
          rasterPreview: raster ? makePreview(raster) : undefined,
        });
      } catch (err) {
        setInspection({
          title: `${title} — FAILED`,
          byteLength: 0,
          durationMs: 0,
          hexDump: formatError(err),
        });
      } finally {
        setRunning(false);
      }
    },
    []
  );

  const runDemoReceipt = useCallback(() => {
    inspectScenario('Demo POS Receipt (Sync Builder)', async () => {
      const bytes = Escpos.receipt({ paper: 58 })
        .group({ align: 'center' }, (r) => {
          r.text('TOKO MAJU', { bold: true, size: [2, 2] });
          r.text('Jl. Sudirman No. 10');
        })
        .hr('=')
        .row('Kopi Susu x2', 'Rp 36.000')
        .row('Croissant x1', 'Rp 22.000')
        .hr('-')
        .row('Diskon', '-Rp 5.000')
        .row('TOTAL', 'Rp 53.000', { bold: true })
        .qr('https://github.com/vioku/react-native-escpos', {
          align: 'center',
          mode: 'raster',
        })
        .cut({ mode: 'partial', feedLines: 3 })
        .buildSync();
      return { bytes };
    }).catch(() => {});
  }, [inspectScenario]);

  const runTableScenario = useCallback(() => {
    inspectScenario('Rust Multi-Column Table', async () => {
      const bytes = Escpos.table({
        paper: 58,
        columns: [
          { header: 'Item', width: 16, align: 'left' },
          { header: 'Qty', width: 4, align: 'center' },
          { header: 'Price', width: 10, align: 'right' },
        ],
        rows: [
          ['Kopi Susu', '2', '36.000'],
          ['Croissant', '1', '22.000'],
          ['Matcha Latte', '1', '28.000'],
        ],
      });
      return { bytes };
    }).catch(() => {});
  }, [inspectScenario]);

  const runQrBarcodeScenario = useCallback(() => {
    inspectScenario('QR (Native + Raster) & Code128 Barcode', async () => {
      const bytes = Escpos.concat([
        Escpos.init(),
        Escpos.qr('https://viocoder.eu.org', { mode: 'native', size: 6 }),
        Escpos.qr('https://viocoder.eu.org', { mode: 'raster', size: 4 }),
        Escpos.barcode('123456789012', { format: 'code128', height: 64 }),
        Escpos.cut(),
      ]);
      return { bytes };
    }).catch(() => {});
  }, [inspectScenario]);

  const runImageScenario = useCallback(() => {
    inspectScenario('PNG Decode + Atkinson Dither', async () => {
      const raster = await Escpos.prepareImage(SAMPLE_TEST_PNG_BASE64, {
        width: 192,
        dither: 'atkinson',
        background: 'white',
      });
      const bytes = Escpos.encodeRaster(raster, { align: 'center', cut: true });
      return { bytes, raster };
    }).catch(() => {});
  }, [inspectScenario]);

  const runTscScenario = useCallback(() => {
    inspectScenario('TSC / TSPL Label Encoder', async () => {
      const bytes = await Tsc.label({
        paper: { widthMm: 60, heightMm: 40, gapMm: 2 },
        density: 8,
        speed: 4,
        copies: 1,
        elements: [
          { type: 'box', x: 10, y: 10, x2: 460, y2: 300, thickness: 3 },
          {
            type: 'text',
            text: 'SKU-2026-IOS',
            x: 24,
            y: 28,
            xScale: 2,
            yScale: 2,
          },
          {
            type: 'barcode',
            data: '123456789012',
            x: 24,
            y: 100,
            format: '128',
            height: 60,
            readable: true,
          },
          {
            type: 'qr',
            data: 'https://github.com/vioku/react-native-escpos',
            x: 330,
            y: 120,
            cellWidth: 4,
          },
        ],
      });
      return { bytes };
    }).catch(() => {});
  }, [inspectScenario]);

  const runPlaygroundRender = useCallback(() => {
    inspectScenario('Raster Text Playground (Prepare + Encode)', async () => {
      const raster = await Escpos.prepareText(playgroundText, {
        paper: 58,
        align,
        bold,
        underline,
        invert,
        fontSize,
        lineSpacing: 1.15,
      });
      const bytes = Escpos.encodeRaster(raster, { align: 'left' });
      return { bytes, raster };
    }).catch(() => {});
  }, [
    inspectScenario,
    playgroundText,
    align,
    bold,
    underline,
    invert,
    fontSize,
  ]);

  const runFullSmokeSuite = useCallback(async () => {
    setRunning(true);
    const results: SmokeCheckResult[] = [];
    let lastPreview: RasterImage | undefined;
    let lastBytes: Uint8Array | undefined;

    const record = async (
      id: string,
      label: string,
      fn: () => Promise<string>
    ) => {
      const start = nowMs();
      try {
        const detail = await fn();
        results.push({
          id,
          label,
          passed: true,
          detail,
          durationMs: nowMs() - start,
        });
      } catch (err) {
        results.push({
          id,
          label,
          passed: false,
          detail: formatError(err),
          durationMs: nowMs() - start,
        });
      }
    };

    await record('ffi-core', 'Rust FFI Core (version/init/hw)', async () => {
      const ver = Escpos.version();
      const hw = Escpos.concat([
        Escpos.init(),
        Escpos.feed(2),
        Escpos.drawer({ pin: 0 }),
        Escpos.beep(1, 2),
        Escpos.cut(),
      ]);
      if (!ver || hw.byteLength < 10) {
        throw new Error(`Unexpected version="${ver}" or hw=${hw.byteLength}B`);
      }
      return `v${ver} · ${hw.byteLength} B`;
    });

    await record('receipt', 'Sync ReceiptBuilder + QR Raster', async () => {
      const bytes = Escpos.receipt({ paper: 58 })
        .text('TOKO MAJU', { align: 'center', bold: true, size: [2, 2] })
        .hr('=')
        .row('Kopi Susu', 'Rp 18.000')
        .qr('https://github.com/vioku/react-native-escpos', { mode: 'raster' })
        .cut()
        .buildSync();
      if (bytes.byteLength < 100) {
        throw new Error(`Receipt unexpectedly short (${bytes.byteLength} B)`);
      }
      return `${bytes.byteLength} B`;
    });

    await record('table', 'Rust Multi-Column Table Layout', async () => {
      const bytes = Escpos.table({
        paper: 58,
        columns: [
          { header: 'Item', width: 16 },
          { header: 'Total', width: 12, align: 'right' },
        ],
        rows: [
          ['Latte', '25.000'],
          ['Croissant', '22.000'],
        ],
      });
      if (bytes.byteLength === 0) {
        throw new Error('Empty table output');
      }
      return `${bytes.byteLength} B`;
    });

    await record('barcode', 'QR Native + Code128 Barcode', async () => {
      const bytes = Escpos.concat([
        Escpos.qr('ESCPOS-IOS-QA', { mode: 'native', size: 6 }),
        Escpos.barcode('123456789012', { format: 'code128', height: 64 }),
      ]);
      if (bytes.byteLength < 20) {
        throw new Error(`Too short (${bytes.byteLength} B)`);
      }
      return `${bytes.byteLength} B`;
    });

    await record('image', 'PNG Decode + Dither + EncodeRaster', async () => {
      const raster = await Escpos.prepareImage(SAMPLE_TEST_PNG_BASE64, {
        width: 192,
        dither: 'floyd-steinberg',
      });
      const bytes = Escpos.encodeRaster(raster, { align: 'center' });
      if (raster.widthDots !== 192 || bytes.byteLength < 100) {
        throw new Error(
          `Unexpected raster ${raster.widthDots}x${raster.heightDots}`
        );
      }
      return `${raster.widthDots}×${raster.heightDots}px · ${bytes.byteLength} B`;
    });

    await record('tsc', 'TSC Label Encoder (TSPL)', async () => {
      const bytes = await Tsc.label({
        paper: { widthMm: 60, heightMm: 40, gapMm: 2 },
        elements: [
          { type: 'text', text: 'IOS-TSC-OK', x: 20, y: 20 },
          { type: 'qr', data: 'TSC-OK', x: 20, y: 80, cellWidth: 4 },
        ],
      });
      const ascii = String.fromCharCode(...bytes.subarray(0, 64));
      if (!ascii.includes('SIZE 60 mm,40 mm')) {
        throw new Error(`Missing TSPL SIZE header: ${ascii}`);
      }
      return `${bytes.byteLength} B`;
    });

    await record(
      'raster-text',
      'CoreText / StaticLayout (CJK + RTL + Emoji)',
      async () => {
        const raster = await Escpos.prepareText(DEFAULT_PLAYGROUND_TEXT, {
          paper: 58,
          fontSize: 24,
          align: 'left',
        });
        const bytes = Escpos.encodeRaster(raster, { align: 'left' });
        let nonZeroBytes = 0;
        for (let i = 0; i < raster.data.length; i += 1) {
          if (raster.data[i] !== 0) {
            nonZeroBytes += 1;
          }
        }
        if (nonZeroBytes === 0) {
          throw new Error('Rendered raster bitmap is completely blank');
        }
        lastPreview = raster;
        lastBytes = bytes;
        return `${raster.widthDots}×${raster.heightDots}px · ${nonZeroBytes} ink bytes`;
      }
    );

    await record(
      'validation',
      'Unified JS Validation (fractions & bounds)',
      async () => {
        const expectInvalid = async (fn: () => unknown) => {
          try {
            await fn();
          } catch (err) {
            if (err instanceof EscposError && err.code === 'INVALID_ARGUMENT') {
              return;
            }
            throw err;
          }
          throw new Error('Expected EscposError(INVALID_ARGUMENT)');
        };
        await expectInvalid(() => Escpos.feed(2.7));
        await expectInvalid(() => Escpos.prepareText('hi', { fontSize: 9999 }));
        await expectInvalid(() =>
          Tsc.label({ paper: { widthMm: 50.5, heightMm: 30 }, elements: [] })
        );
        return '3/3 invalid inputs rejected cleanly';
      }
    );

    setChecks(results);
    if (lastBytes && lastPreview) {
      setInspection({
        title: 'Smoke Suite — Multilingual + Emoji Raster',
        byteLength: lastBytes.byteLength,
        durationMs: results.reduce((sum, item) => sum + item.durationMs, 0),
        hexDump: bytesToHexDump(lastBytes, 256),
        rasterPreview: makePreview(lastPreview),
      });
    }
    setRunning(false);
  }, []);

  const passedCount = checks.filter((c) => c.passed).length;

  return (
    <View style={styles.root}>
      <View style={styles.card}>
        <Text style={styles.cardTitle}>Engine QA Lab (No Transport)</Text>
        <Text style={styles.subtitle}>
          Platform: {Platform.OS.toUpperCase()} · Native FFI:{' '}
          {engineVersion.ok ? `v${engineVersion.value}` : engineVersion.value}
        </Text>
        <Pressable
          style={[styles.primaryBtn, running && styles.disabledBtn]}
          onPress={() => {
            runFullSmokeSuite().catch(() => {});
          }}
          disabled={running}
        >
          <Text style={styles.btnText}>
            {running ? 'Running Engine Checks...' : 'Run All 8 Engine Checks'}
          </Text>
        </Pressable>

        {running ? <ActivityIndicator color="#0066CC" /> : null}

        {checks.length > 0 ? (
          <View style={styles.checkList}>
            <Text style={styles.summaryText}>
              Result: {passedCount}/{checks.length} passed
            </Text>
            {checks.map((item) => (
              <View key={item.id} style={styles.checkRow}>
                <Text
                  style={[
                    styles.checkBadge,
                    item.passed ? styles.passBadge : styles.failBadge,
                  ]}
                >
                  {item.passed ? 'PASS' : 'FAIL'}
                </Text>
                <View style={styles.checkBody}>
                  <Text style={styles.checkLabel}>{item.label}</Text>
                  <Text style={styles.checkDetail}>
                    {item.detail} ({item.durationMs} ms)
                  </Text>
                </View>
              </View>
            ))}
          </View>
        ) : null}
      </View>

      <View style={styles.card}>
        <Text style={styles.cardTitle}>Inspect Individual Encoders</Text>
        <View style={styles.grid}>
          <Pressable style={styles.chipBtn} onPress={runDemoReceipt}>
            <Text style={styles.chipBtnText}>Demo Receipt</Text>
          </Pressable>
          <Pressable style={styles.chipBtn} onPress={runTableScenario}>
            <Text style={styles.chipBtnText}>Table</Text>
          </Pressable>
          <Pressable style={styles.chipBtn} onPress={runQrBarcodeScenario}>
            <Text style={styles.chipBtnText}>QR + Barcode</Text>
          </Pressable>
          <Pressable style={styles.chipBtn} onPress={runImageScenario}>
            <Text style={styles.chipBtnText}>PNG Image</Text>
          </Pressable>
          <Pressable style={styles.chipBtn} onPress={runTscScenario}>
            <Text style={styles.chipBtnText}>TSC Label</Text>
          </Pressable>
        </View>
      </View>

      <View style={styles.card}>
        <Text style={styles.cardTitle}>Raster Text Playground</Text>
        <TextInput
          style={styles.textArea}
          value={playgroundText}
          onChangeText={setPlaygroundText}
          multiline
          placeholder="Type multilingual / RTL / emoji text..."
          placeholderTextColor="#9CA3AF"
        />
        <View style={styles.toggleRow}>
          {(['left', 'center', 'right'] as const).map((a) => (
            <Pressable
              key={a}
              style={[styles.pill, align === a && styles.pillActive]}
              onPress={() => setAlign(a)}
            >
              <Text
                style={[styles.pillText, align === a && styles.pillTextActive]}
              >
                {a.toUpperCase()}
              </Text>
            </Pressable>
          ))}
        </View>
        <View style={styles.toggleRow}>
          <Pressable
            style={[styles.pill, bold && styles.pillActive]}
            onPress={() => setBold((v) => !v)}
          >
            <Text style={[styles.pillText, bold && styles.pillTextActive]}>
              Bold
            </Text>
          </Pressable>
          <Pressable
            style={[styles.pill, underline && styles.pillActive]}
            onPress={() => setUnderline((v) => !v)}
          >
            <Text style={[styles.pillText, underline && styles.pillTextActive]}>
              Underline
            </Text>
          </Pressable>
          <Pressable
            style={[styles.pill, invert && styles.pillActive]}
            onPress={() => setInvert((v) => !v)}
          >
            <Text style={[styles.pillText, invert && styles.pillTextActive]}>
              Invert
            </Text>
          </Pressable>
          {[20, 24, 32].map((sz) => (
            <Pressable
              key={sz}
              style={[styles.pill, fontSize === sz && styles.pillActive]}
              onPress={() => setFontSize(sz)}
            >
              <Text
                style={[
                  styles.pillText,
                  fontSize === sz && styles.pillTextActive,
                ]}
              >
                {sz}px
              </Text>
            </Pressable>
          ))}
        </View>
        <Pressable
          style={[styles.accentBtn, running && styles.disabledBtn]}
          onPress={runPlaygroundRender}
          disabled={running}
        >
          <Text style={styles.btnText}>Render &amp; Preview Bitmap</Text>
        </Pressable>
      </View>

      {inspection ? (
        <View style={styles.card}>
          <Text style={styles.cardTitle}>{inspection.title}</Text>
          <Text style={styles.subtitle}>
            {inspection.byteLength} bytes · {inspection.durationMs} ms
          </Text>

          {inspection.rasterPreview ? (
            <View style={styles.previewBox}>
              <Text style={styles.previewMeta}>
                1-bit Thermal Preview ({inspection.rasterPreview.widthDots}×
                {inspection.rasterPreview.heightDots} dots,{' '}
                {inspection.rasterPreview.widthBytes} B/row)
              </Text>
              <Image
                source={{ uri: inspection.rasterPreview.uri }}
                style={[
                  styles.previewImage,
                  {
                    aspectRatio:
                      inspection.rasterPreview.widthDots /
                      Math.max(1, inspection.rasterPreview.heightDots),
                  },
                ]}
                resizeMode="contain"
              />
            </View>
          ) : null}

          <View style={styles.hexBox}>
            <Text style={styles.hexText} selectable>
              {inspection.hexDump}
            </Text>
          </View>
        </View>
      ) : null}
    </View>
  );
}

const styles = StyleSheet.create({
  root: {
    gap: 12,
  },
  card: {
    backgroundColor: '#FFFFFF',
    borderRadius: 12,
    padding: 14,
    borderWidth: 1,
    borderColor: '#E5E7EB',
    gap: 10,
  },
  cardTitle: {
    fontSize: 15,
    fontWeight: '700',
    color: '#111827',
  },
  subtitle: {
    fontSize: 12,
    color: '#4B5563',
  },
  primaryBtn: {
    backgroundColor: '#0066CC',
    paddingVertical: 11,
    paddingHorizontal: 14,
    borderRadius: 8,
    alignItems: 'center',
  },
  accentBtn: {
    backgroundColor: '#6D28D9',
    paddingVertical: 11,
    paddingHorizontal: 14,
    borderRadius: 8,
    alignItems: 'center',
  },
  disabledBtn: {
    opacity: 0.6,
  },
  btnText: {
    color: '#FFFFFF',
    fontWeight: '600',
    fontSize: 14,
  },
  checkList: {
    gap: 6,
    marginTop: 4,
  },
  summaryText: {
    fontSize: 13,
    fontWeight: '700',
    color: '#111827',
  },
  checkRow: {
    flexDirection: 'row',
    alignItems: 'flex-start',
    gap: 8,
    paddingVertical: 4,
    borderTopWidth: StyleSheet.hairlineWidth,
    borderTopColor: '#E5E7EB',
  },
  checkBadge: {
    fontSize: 11,
    fontWeight: '700',
    paddingHorizontal: 6,
    paddingVertical: 2,
    borderRadius: 4,
    overflow: 'hidden',
  },
  passBadge: {
    backgroundColor: '#DCFCE7',
    color: '#166534',
  },
  failBadge: {
    backgroundColor: '#FEE2E2',
    color: '#991B1B',
  },
  checkBody: {
    flex: 1,
  },
  checkLabel: {
    fontSize: 13,
    fontWeight: '600',
    color: '#111827',
  },
  checkDetail: {
    fontSize: 11,
    color: '#4B5563',
  },
  grid: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 8,
  },
  chipBtn: {
    backgroundColor: '#1F2937',
    paddingVertical: 8,
    paddingHorizontal: 12,
    borderRadius: 8,
  },
  chipBtnText: {
    color: '#FFFFFF',
    fontSize: 12,
    fontWeight: '600',
  },
  textArea: {
    borderWidth: 1,
    borderColor: '#D1D5DB',
    borderRadius: 8,
    padding: 10,
    minHeight: 88,
    fontSize: 13,
    color: '#111827',
    textAlignVertical: 'top',
  },
  toggleRow: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 6,
  },
  pill: {
    paddingHorizontal: 10,
    paddingVertical: 6,
    borderRadius: 6,
    backgroundColor: '#E8EDF3',
  },
  pillActive: {
    backgroundColor: '#0066CC',
  },
  pillText: {
    fontSize: 12,
    fontWeight: '600',
    color: '#334155',
  },
  pillTextActive: {
    color: '#FFFFFF',
  },
  previewBox: {
    borderWidth: 1,
    borderColor: '#CBD5E1',
    borderRadius: 8,
    padding: 8,
    backgroundColor: '#F8FAFC',
    gap: 6,
  },
  previewMeta: {
    fontSize: 11,
    fontWeight: '600',
    color: '#334155',
  },
  previewImage: {
    width: '100%',
    maxHeight: 340,
    backgroundColor: '#FFFFFF',
    borderWidth: StyleSheet.hairlineWidth,
    borderColor: '#94A3B8',
  },
  hexBox: {
    backgroundColor: '#0F172A',
    borderRadius: 8,
    padding: 10,
  },
  hexText: {
    fontFamily: Platform.OS === 'ios' ? 'Menlo' : 'monospace',
    fontSize: 10,
    lineHeight: 14,
    color: '#E2E8F0',
  },
});
