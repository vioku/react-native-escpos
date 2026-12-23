import { useCallback, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  Pressable,
  ScrollView,
  StatusBar,
  StyleSheet,
  Text,
  View,
} from 'react-native';
import {
  Escpos,
  EscposError,
  type PrinterDevice,
} from '@vioku/react-native-escpos';
import {
  useBluetoothScan,
  useBluetoothState,
  usePrinter,
} from '@vioku/react-native-escpos/react';

const DEMO_ORDER = {
  storeName: 'TOKO MAJU',
  address: 'Jl. Sudirman No. 10',
  items: [
    { name: 'Kopi Susu', qty: 2, price: 18000 },
    { name: 'Croissant', qty: 1, price: 22000 },
  ],
  discount: 5000,
  total: 53000,
  paymentUrl: 'https://github.com/vioku/react-native-escpos',
};

function formatRp(value: number): string {
  return `Rp ${value.toLocaleString('id-ID')}`;
}

function formatError(err: unknown): string {
  return err instanceof EscposError
    ? `[${err.code}] ${err.message}`
    : String(err);
}

export default function App() {
  const bt = useBluetoothState();
  const scan = useBluetoothScan();
  const printer = usePrinter();
  const [statusMessage, setStatusMessage] = useState<string>('');

  const handleInitBluetooth = useCallback(async () => {
    try {
      const granted = await bt.requestPermissions();
      if (!granted) {
        Alert.alert('Permission', 'Bluetooth permission is required.');
        return;
      }
      if (!bt.enabled) {
        const enabled = await bt.requestEnable();
        if (!enabled) {
          return;
        }
      }
      await scan.refreshPaired();
      await scan.startScan();
    } catch (err) {
      Alert.alert('Bluetooth Error', formatError(err));
    }
  }, [bt, scan]);

  const handleConnect = useCallback(
    async (device: PrinterDevice) => {
      try {
        await scan.stopScan();
        await printer.connect(device.address, { timeoutMs: 8000 });
        setStatusMessage(`Connected to ${device.name || device.address}`);
      } catch (err) {
        Alert.alert('Connect Failed', formatError(err));
      }
    },
    [printer, scan]
  );

  const handlePrintDemo = useCallback(async () => {
    try {
      const receipt = Escpos.receipt({ paper: 58 })
        .group({ align: 'center' }, (r) => {
          r.text(DEMO_ORDER.storeName, { bold: true, size: [2, 2] });
          r.text(DEMO_ORDER.address);
        })
        .hr('=')
        .group((r) => {
          r.text('INFORMASI PEMBELIAN', { bold: true });
          r.each(DEMO_ORDER.items, (r2, item) => {
            r2.row(
              `${item.name} x${item.qty}`,
              formatRp(item.qty * item.price)
            );
          });
        })
        .hr('-')
        .if(DEMO_ORDER.discount > 0, (r) => {
          r.row('Diskon', `-${formatRp(DEMO_ORDER.discount)}`);
        })
        .row('TOTAL', formatRp(DEMO_ORDER.total), { bold: true })
        .if(DEMO_ORDER.paymentUrl, (r, url) => {
          r.qr(url, { align: 'center', mode: 'raster' });
        })
        .cut({ mode: 'partial', feedLines: 3 });

      const written = await printer.print(receipt, {
        chunkSize: 512,
        delayMs: 10,
      });
      setStatusMessage(`Printed demo receipt (${written} bytes)`);
    } catch (err) {
      Alert.alert('Print Failed', formatError(err));
    }
  }, [printer]);

  const handlePrintMultilingual = useCallback(async () => {
    try {
      const receipt = Escpos.receipt({ paper: 58 })
        .group({ align: 'center' }, (r) => {
          r.text('MULTILINGUAL TEST', { bold: true, size: [1, 2] });
          r.text('Native Latin + Universal Raster');
        })
        .hr('=')
        .group((r) => {
          r.text('[ID / EN - Native CP437]', { bold: true });
          r.text('Terima kasih! Rp 50.000', { encoding: 'cp437' });
        })
        .hr('-')
        .group((r) => {
          r.text('[EU - Native CP1252]', { bold: true });
          r.text('Café Crème €5,50 £4.20', { encoding: 'cp1252' });
        })
        .hr('-')
        .group((r) => {
          r.text('[JP - Raster]', { bold: true });
          r.text('コーヒー 350円 ありがとう', { mode: 'raster', fontSize: 24 });
        })
        .hr('-')
        .group((r) => {
          r.text('[CN - Raster]', { bold: true });
          r.text('拿铁咖啡 25元 谢谢惠顾', { mode: 'raster', fontSize: 24 });
        })
        .hr('-')
        .group((r) => {
          r.text('[KR - Raster]', { bold: true });
          r.text('아메리카노 4,500원 감사합니다', {
            mode: 'raster',
            fontSize: 24,
          });
        })
        .hr('-')
        .group((r) => {
          r.text('[IN / Hindi - Raster]', { bold: true });
          r.text('कॉफी ₹150 धन्यवाद', { mode: 'raster', fontSize: 24 });
        })
        .hr('-')
        .group((r) => {
          r.text('[TH - Raster]', { bold: true });
          r.text('กาแฟเย็น 60 บาท ขอบคุณ', { mode: 'raster', fontSize: 24 });
        })
        .hr('-')
        .group((r) => {
          r.text('[AR - Raster RTL]', { bold: true });
          r.text('قهوة عربية ١٥ ريال شكراً', {
            mode: 'raster',
            align: 'right',
            fontSize: 24,
          });
        })
        .hr('=')
        .cut({ mode: 'partial', feedLines: 3 });

      const written = await printer.print(receipt, {
        chunkSize: 512,
        delayMs: 15,
      });
      setStatusMessage(`Printed multilingual test (${written} bytes)`);
    } catch (err) {
      Alert.alert('Print Failed', formatError(err));
    }
  }, [printer]);

  return (
    <View style={styles.screen}>
      <StatusBar barStyle="dark-content" />
      <ScrollView contentContainerStyle={styles.container}>
        <View style={styles.headerCard}>
          <Text style={styles.title}>@vioku/react-native-escpos</Text>
          <View style={styles.badgeRow}>
            <View
              style={[
                styles.badge,
                bt.enabled ? styles.badgeOk : styles.badgeWarn,
              ]}
            >
              <Text
                style={[
                  styles.badgeText,
                  bt.enabled ? styles.badgeTextOk : styles.badgeTextWarn,
                ]}
              >
                Bluetooth:{' '}
                {bt.supported ? (bt.enabled ? 'ON' : 'OFF') : 'Unsupported'}
              </Text>
            </View>
            <View
              style={[
                styles.badge,
                printer.connected ? styles.badgeOk : styles.badgeNeutral,
              ]}
            >
              <Text
                style={[
                  styles.badgeText,
                  printer.connected
                    ? styles.badgeTextOk
                    : styles.badgeTextNeutral,
                ]}
              >
                {printer.connected
                  ? `Connected: ${printer.device?.name || printer.device?.address}`
                  : 'Disconnected'}
              </Text>
            </View>
          </View>
          {statusMessage ? (
            <Text style={styles.status}>{statusMessage}</Text>
          ) : null}
        </View>

        <View style={styles.actions}>
          <Pressable style={styles.button} onPress={handleInitBluetooth}>
            <Text style={styles.buttonText}>
              {scan.scanning ? 'Scanning...' : 'Scan Printers'}
            </Text>
          </Pressable>

          {printer.connected ? (
            <>
              <Pressable
                style={[styles.button, styles.primaryButton]}
                onPress={handlePrintDemo}
                disabled={printer.printing}
              >
                <Text style={styles.buttonText}>
                  {printer.printing ? 'Printing...' : 'Print Demo Receipt'}
                </Text>
              </Pressable>
              <Pressable
                style={[styles.button, styles.accentButton]}
                onPress={handlePrintMultilingual}
                disabled={printer.printing}
              >
                <Text style={styles.buttonText}>
                  {printer.printing ? 'Printing...' : 'Print Multilingual Test'}
                </Text>
              </Pressable>
              <Pressable
                style={[styles.button, styles.dangerButton]}
                onPress={() => {
                  printer.disconnect().catch(() => {});
                }}
              >
                <Text style={styles.buttonText}>Disconnect</Text>
              </Pressable>
            </>
          ) : null}
        </View>

        {scan.scanning || printer.connecting ? (
          <ActivityIndicator color="#0066CC" />
        ) : null}

        <Text style={styles.sectionTitle}>Paired Devices</Text>
        {scan.pairedDevices.length === 0 ? (
          <Text style={styles.emptyText}>
            Tap &ldquo;Scan Printers&rdquo; to load paired devices.
          </Text>
        ) : null}
        {scan.pairedDevices.map((dev) => (
          <Pressable
            key={`paired-${dev.address}`}
            style={styles.deviceCard}
            onPress={() => {
              handleConnect(dev).catch(() => {});
            }}
          >
            <Text style={styles.deviceName}>
              {dev.name || 'Unnamed Printer'}
            </Text>
            <Text style={styles.deviceAddr}>{dev.address}</Text>
          </Pressable>
        ))}

        <Text style={styles.sectionTitle}>Discovered Devices</Text>
        {scan.devices.length === 0 ? (
          <Text style={styles.emptyText}>
            No nearby devices discovered yet.
          </Text>
        ) : null}
        {scan.devices.map((dev) => (
          <Pressable
            key={`found-${dev.address}`}
            style={styles.deviceCard}
            onPress={() => {
              handleConnect(dev).catch(() => {});
            }}
          >
            <Text style={styles.deviceName}>
              {dev.name || 'Unnamed Printer'}
            </Text>
            <Text style={styles.deviceAddr}>{dev.address}</Text>
          </Pressable>
        ))}
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: {
    flex: 1,
    backgroundColor: '#F4F6F9',
    paddingTop: StatusBar.currentHeight ?? 24,
  },
  container: {
    padding: 16,
    paddingBottom: 32,
    gap: 12,
  },
  headerCard: {
    backgroundColor: '#FFFFFF',
    borderRadius: 12,
    padding: 16,
    borderWidth: 1,
    borderColor: '#E5E7EB',
    gap: 8,
  },
  title: {
    fontSize: 20,
    fontWeight: '700',
    color: '#111827',
  },
  badgeRow: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 8,
  },
  badge: {
    paddingHorizontal: 10,
    paddingVertical: 4,
    borderRadius: 999,
  },
  badgeOk: {
    backgroundColor: '#DCFCE7',
  },
  badgeWarn: {
    backgroundColor: '#FEE2E2',
  },
  badgeNeutral: {
    backgroundColor: '#E5E7EB',
  },
  badgeText: {
    fontSize: 12,
    fontWeight: '600',
  },
  badgeTextOk: {
    color: '#166534',
  },
  badgeTextWarn: {
    color: '#991B1B',
  },
  badgeTextNeutral: {
    color: '#374151',
  },
  status: {
    fontSize: 13,
    fontWeight: '500',
    color: '#047857',
  },
  actions: {
    flexDirection: 'row',
    flexWrap: 'wrap',
    gap: 8,
  },
  button: {
    backgroundColor: '#1F2937',
    paddingHorizontal: 14,
    paddingVertical: 11,
    borderRadius: 8,
  },
  primaryButton: {
    backgroundColor: '#0066CC',
  },
  accentButton: {
    backgroundColor: '#6D28D9',
  },
  dangerButton: {
    backgroundColor: '#DC2626',
  },
  buttonText: {
    color: '#FFFFFF',
    fontWeight: '600',
    fontSize: 14,
  },
  sectionTitle: {
    marginTop: 8,
    fontSize: 15,
    fontWeight: '700',
    color: '#111827',
  },
  emptyText: {
    fontSize: 13,
    color: '#6B7280',
  },
  deviceCard: {
    backgroundColor: '#FFFFFF',
    padding: 14,
    borderWidth: 1,
    borderColor: '#E5E7EB',
    borderRadius: 10,
  },
  deviceName: {
    fontSize: 15,
    fontWeight: '600',
    color: '#111827',
  },
  deviceAddr: {
    fontSize: 12,
    color: '#6B7280',
    marginTop: 2,
  },
});
