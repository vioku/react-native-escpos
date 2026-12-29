import { useCallback, useState } from 'react';
import {
  ActivityIndicator,
  Alert,
  Platform,
  Pressable,
  ScrollView,
  StatusBar,
  StyleSheet,
  Text,
  TextInput,
  View,
} from 'react-native';
import {
  Ble,
  Escpos,
  EscposError,
  type BleDevice,
  type PrinterDevice,
  type TcpDevice,
  type UsbDevice,
} from '@vioku/react-native-escpos';
import {
  useBlePrinter,
  useBleScan,
  useBleState,
  useBluetoothScan,
  useBluetoothState,
  usePrinter,
  useTcpPrinter,
  useTcpScan,
  useUsbDevices,
  useUsbPrinter,
} from '@vioku/react-native-escpos/react';
import { EngineLab } from './EngineLab';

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
  const [mode, setMode] = useState<'engine' | 'spp' | 'ble' | 'tcp' | 'usb'>(
    Platform.OS === 'ios' ? 'engine' : 'spp'
  );
  const [tcpHost, setTcpHost] = useState<string>('192.168.1.100');
  const [tcpPort, setTcpPort] = useState<string>('9100');
  const bt = useBluetoothState();
  const bleState = useBleState();
  const sppScan = useBluetoothScan();
  const sppPrinter = usePrinter();
  const bleScan = useBleScan();
  const blePrinter = useBlePrinter();
  const tcpScan = useTcpScan();
  const tcpPrinter = useTcpPrinter();
  const usbDevices = useUsbDevices();
  const usbPrinter = useUsbPrinter();
  const [statusMessage, setStatusMessage] = useState<string>('');
  const radioState = mode === 'ble' || Platform.OS === 'ios' ? bleState : bt;

  const activePrinter =
    mode === 'ble'
      ? blePrinter
      : mode === 'tcp'
        ? tcpPrinter
        : mode === 'usb'
          ? usbPrinter
          : sppPrinter;
  const isScanning =
    mode === 'ble'
      ? bleScan.scanning
      : mode === 'tcp'
        ? tcpScan.scanning
        : mode === 'usb'
          ? usbDevices.loading
          : sppScan.scanning;

  const connectedLabel = activePrinter.connected
    ? mode === 'tcp'
      ? tcpPrinter.device?.name || tcpPrinter.device?.id
      : mode === 'usb'
        ? usbPrinter.device?.productName || usbPrinter.device?.id
        : mode === 'ble'
          ? blePrinter.device?.name || blePrinter.device?.address
          : sppPrinter.device?.name || sppPrinter.device?.address
    : null;

  const handleInitScan = useCallback(async () => {
    try {
      if (mode === 'usb') {
        await usbDevices.refresh();
        return;
      }
      if (mode === 'tcp') {
        const parsedPorts = tcpPort
          .split(',')
          .map((p) => Number.parseInt(p.trim(), 10))
          .filter((p) => Number.isInteger(p) && p >= 1 && p <= 65535);
        await tcpScan.startScan({
          ports: parsedPorts.length > 0 ? parsedPorts : [9100],
        });
        return;
      }
      if (mode === 'ble') {
        const bleGranted = await Ble.requestPermissions();
        if (!bleGranted) {
          Alert.alert(
            'Permission',
            'Bluetooth permission is required to scan BLE printers.'
          );
          return;
        }
        const bleEnabled = await Ble.isEnabled();
        if (!bleEnabled) {
          const enabled = await Ble.requestEnable();
          if (!enabled) {
            Alert.alert('Bluetooth Off', 'Please turn on Bluetooth first.');
            return;
          }
        }
        await bleScan.startScan({ timeoutMs: 10_000 });
        return;
      }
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
      await sppScan.refreshPaired();
      await sppScan.startScan();
    } catch (err) {
      Alert.alert('Scan Error', formatError(err));
    }
  }, [bt, mode, bleScan, sppScan, tcpScan, tcpPort, usbDevices]);

  const handleConnect = useCallback(
    async (device: PrinterDevice | BleDevice) => {
      try {
        if (mode === 'ble') {
          await bleScan.stopScan();
          await blePrinter.connect(device.address, { timeoutMs: 10_000 });
        } else {
          await sppScan.stopScan();
          await sppPrinter.connect(device.address, { timeoutMs: 8000 });
        }
        setStatusMessage(
          `Connected (${mode.toUpperCase()}) to ${device.name || device.address}`
        );
      } catch (err) {
        Alert.alert('Connect Failed', formatError(err));
      }
    },
    [mode, bleScan, blePrinter, sppScan, sppPrinter]
  );

  const handleConnectTcp = useCallback(
    async (host: string, port: number) => {
      try {
        await tcpScan.stopScan();
        await tcpPrinter.connect(host, { port, timeoutMs: 5000 });
        setStatusMessage(`Connected (TCP) to ${host}:${port}`);
      } catch (err) {
        Alert.alert('TCP Connect Failed', formatError(err));
      }
    },
    [tcpScan, tcpPrinter]
  );

  const handlePingTcp = useCallback(async () => {
    try {
      const port = Number.parseInt(tcpPort, 10) || 9100;
      const reachable = await tcpPrinter.ping(tcpHost, {
        port,
        timeoutMs: 3000,
      });
      setStatusMessage(
        reachable
          ? `Ping OK: ${tcpHost}:${port} is reachable`
          : `Ping failed: ${tcpHost}:${port} is unreachable`
      );
    } catch (err) {
      Alert.alert('TCP Ping Error', formatError(err));
    }
  }, [tcpHost, tcpPort, tcpPrinter]);

  const handleConnectTcpDevice = useCallback(
    async (dev: TcpDevice) => {
      setTcpHost(dev.host);
      setTcpPort(String(dev.port));
      await handleConnectTcp(dev.host, dev.port);
    },
    [handleConnectTcp]
  );

  const handleConnectUsbDevice = useCallback(
    async (dev: UsbDevice) => {
      try {
        await usbPrinter.connect(dev.id, {
          autoRequestPermission: true,
          timeoutMs: 5000,
        });
        setStatusMessage(`Connected (USB) to ${dev.productName || dev.id}`);
      } catch (err) {
        Alert.alert('USB Connect Failed', formatError(err));
      }
    },
    [usbPrinter]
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

      const written =
        mode === 'tcp'
          ? await tcpPrinter.send(tcpPrinter.device?.host || tcpHost, receipt, {
              port:
                tcpPrinter.device?.port || Number.parseInt(tcpPort, 10) || 9100,
              timeoutMs: 5000,
            })
          : await activePrinter.print(
              receipt,
              mode === 'ble' ? { delayMs: 5 } : { chunkSize: 512, delayMs: 10 }
            );
      setStatusMessage(
        `Printed demo receipt via ${mode.toUpperCase()} (${written} bytes)`
      );
    } catch (err) {
      Alert.alert('Print Failed', formatError(err));
    }
  }, [activePrinter, mode, tcpPrinter, tcpHost, tcpPort]);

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

      const written =
        mode === 'tcp'
          ? await tcpPrinter.send(tcpPrinter.device?.host || tcpHost, receipt, {
              port:
                tcpPrinter.device?.port || Number.parseInt(tcpPort, 10) || 9100,
              timeoutMs: 5000,
            })
          : await activePrinter.print(
              receipt,
              mode === 'ble' ? { delayMs: 5 } : { chunkSize: 512, delayMs: 15 }
            );
      setStatusMessage(
        `Printed multilingual test via ${mode.toUpperCase()} (${written} bytes)`
      );
    } catch (err) {
      Alert.alert('Print Failed', formatError(err));
    }
  }, [activePrinter, mode, tcpPrinter, tcpHost, tcpPort]);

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
                radioState.enabled ? styles.badgeOk : styles.badgeWarn,
              ]}
            >
              <Text
                style={[
                  styles.badgeText,
                  radioState.enabled
                    ? styles.badgeTextOk
                    : styles.badgeTextWarn,
                ]}
              >
                {mode === 'ble' || Platform.OS === 'ios' ? 'BLE' : 'Bluetooth'}:{' '}
                {radioState.supported
                  ? radioState.enabled
                    ? 'ON'
                    : 'OFF'
                  : 'Unsupported'}
              </Text>
            </View>
            <View
              style={[
                styles.badge,
                activePrinter.connected ? styles.badgeOk : styles.badgeNeutral,
              ]}
            >
              <Text
                style={[
                  styles.badgeText,
                  activePrinter.connected
                    ? styles.badgeTextOk
                    : styles.badgeTextNeutral,
                ]}
              >
                {activePrinter.connected
                  ? `Connected (${mode.toUpperCase()}): ${connectedLabel}`
                  : 'Disconnected'}
              </Text>
            </View>
          </View>
          <View style={styles.modeRow}>
            <Pressable
              style={[
                styles.modeButton,
                mode === 'engine' && styles.modeActive,
              ]}
              onPress={() => setMode('engine')}
            >
              <Text
                style={[
                  styles.modeText,
                  mode === 'engine' && styles.modeTextActive,
                ]}
              >
                Engine
              </Text>
            </Pressable>
            <Pressable
              style={[styles.modeButton, mode === 'spp' && styles.modeActive]}
              onPress={() => setMode('spp')}
            >
              <Text
                style={[
                  styles.modeText,
                  mode === 'spp' && styles.modeTextActive,
                ]}
              >
                SPP
              </Text>
            </Pressable>
            <Pressable
              style={[styles.modeButton, mode === 'ble' && styles.modeActive]}
              onPress={() => setMode('ble')}
            >
              <Text
                style={[
                  styles.modeText,
                  mode === 'ble' && styles.modeTextActive,
                ]}
              >
                BLE
              </Text>
            </Pressable>
            <Pressable
              style={[styles.modeButton, mode === 'tcp' && styles.modeActive]}
              onPress={() => setMode('tcp')}
            >
              <Text
                style={[
                  styles.modeText,
                  mode === 'tcp' && styles.modeTextActive,
                ]}
              >
                Wi-Fi
              </Text>
            </Pressable>
            <Pressable
              style={[styles.modeButton, mode === 'usb' && styles.modeActive]}
              onPress={() => setMode('usb')}
            >
              <Text
                style={[
                  styles.modeText,
                  mode === 'usb' && styles.modeTextActive,
                ]}
              >
                USB
              </Text>
            </Pressable>
          </View>
          {statusMessage ? (
            <Text style={styles.status}>{statusMessage}</Text>
          ) : null}
        </View>

        {mode === 'engine' ? (
          <EngineLab />
        ) : (
          <>
            <View style={styles.actions}>
              <Pressable style={styles.button} onPress={handleInitScan}>
                <Text style={styles.buttonText}>
                  {isScanning
                    ? 'Scanning...'
                    : mode === 'ble'
                      ? 'Scan BLE Printers'
                      : mode === 'tcp'
                        ? 'Scan LAN Printers'
                        : mode === 'usb'
                          ? 'Refresh USB Printers'
                          : 'Scan SPP Printers'}
                </Text>
              </Pressable>

              {activePrinter.connected ? (
                <>
                  <Pressable
                    style={[styles.button, styles.primaryButton]}
                    onPress={handlePrintDemo}
                    disabled={activePrinter.printing}
                  >
                    <Text style={styles.buttonText}>
                      {activePrinter.printing
                        ? 'Printing...'
                        : 'Print Demo Receipt'}
                    </Text>
                  </Pressable>
                  <Pressable
                    style={[styles.button, styles.accentButton]}
                    onPress={handlePrintMultilingual}
                    disabled={activePrinter.printing}
                  >
                    <Text style={styles.buttonText}>
                      {activePrinter.printing
                        ? 'Printing...'
                        : 'Print Multilingual Test'}
                    </Text>
                  </Pressable>
                  <Pressable
                    style={[styles.button, styles.dangerButton]}
                    onPress={() => {
                      activePrinter.disconnect().catch(() => {});
                    }}
                  >
                    <Text style={styles.buttonText}>Disconnect</Text>
                  </Pressable>
                </>
              ) : null}
            </View>

            {isScanning || activePrinter.connecting ? (
              <ActivityIndicator color="#0066CC" />
            ) : null}

            {mode === 'spp' ? (
              <>
                <Text style={styles.sectionTitle}>Paired Devices (SPP)</Text>
                {sppScan.pairedDevices.length === 0 ? (
                  <Text style={styles.emptyText}>
                    Tap &ldquo;Scan SPP Printers&rdquo; to load paired devices.
                  </Text>
                ) : null}
                {sppScan.pairedDevices.map((dev) => (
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

                <Text style={styles.sectionTitle}>
                  Discovered Devices (SPP)
                </Text>
                {sppScan.devices.length === 0 ? (
                  <Text style={styles.emptyText}>
                    No nearby devices discovered yet.
                  </Text>
                ) : null}
                {sppScan.devices.map((dev) => (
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
              </>
            ) : mode === 'ble' ? (
              <>
                <Text style={styles.sectionTitle}>Discovered BLE Devices</Text>
                {bleScan.error ? (
                  <Text style={styles.status}>
                    Scan warning: {formatError(bleScan.error)}
                  </Text>
                ) : null}
                {bleScan.devices.length === 0 ? (
                  <Text style={styles.emptyText}>
                    Tap &ldquo;Scan BLE Printers&rdquo; to find nearby BLE
                    printers.
                  </Text>
                ) : null}
                {bleScan.devices.map((dev) => (
                  <Pressable
                    key={`ble-${dev.address}`}
                    style={styles.deviceCard}
                    onPress={() => {
                      handleConnect(dev).catch(() => {});
                    }}
                  >
                    <Text style={styles.deviceName}>
                      {dev.name || 'Unnamed BLE Device'}
                    </Text>
                    <Text style={styles.deviceAddr}>
                      {dev.address} · RSSI {dev.rssi} dBm
                    </Text>
                  </Pressable>
                ))}
              </>
            ) : mode === 'tcp' ? (
              <>
                <Text style={styles.sectionTitle}>
                  Direct Wi-Fi / LAN (TCP)
                </Text>
                <View style={styles.tcpForm}>
                  <TextInput
                    style={[styles.input, styles.hostInput]}
                    value={tcpHost}
                    onChangeText={setTcpHost}
                    placeholder="Printer IP (e.g. 192.168.1.100)"
                    placeholderTextColor="#9CA3AF"
                    autoCapitalize="none"
                    autoCorrect={false}
                  />
                  <TextInput
                    style={[styles.input, styles.portInput]}
                    value={tcpPort}
                    onChangeText={setTcpPort}
                    placeholder="9100 or 9100,9101"
                    placeholderTextColor="#9CA3AF"
                  />
                </View>
                <View style={styles.modeRow}>
                  <Pressable
                    style={[styles.button, styles.flexButton]}
                    onPress={() => {
                      handlePingTcp().catch(() => {});
                    }}
                  >
                    <Text style={styles.buttonText}>Ping</Text>
                  </Pressable>
                  <Pressable
                    style={[
                      styles.button,
                      styles.primaryButton,
                      styles.flexButton,
                    ]}
                    onPress={() => {
                      const port = Number.parseInt(tcpPort, 10) || 9100;
                      handleConnectTcp(tcpHost, port).catch(() => {});
                    }}
                  >
                    <Text style={styles.buttonText}>Connect IP</Text>
                  </Pressable>
                </View>

                <Text style={styles.sectionTitle}>Discovered LAN Printers</Text>
                {tcpScan.error ? (
                  <Text style={styles.status}>
                    Scan warning: {formatError(tcpScan.error)}
                  </Text>
                ) : null}
                {tcpScan.devices.length === 0 ? (
                  <Text style={styles.emptyText}>
                    Tap &ldquo;Scan LAN Printers&rdquo; (mDNS + /24 subnet) or
                    enter an IP above.
                  </Text>
                ) : null}
                {tcpScan.devices.map((dev) => (
                  <Pressable
                    key={`tcp-${dev.id}`}
                    style={styles.deviceCard}
                    onPress={() => {
                      handleConnectTcpDevice(dev).catch(() => {});
                    }}
                  >
                    <Text style={styles.deviceName}>
                      {dev.name || 'LAN Thermal Printer'}
                    </Text>
                    <Text style={styles.deviceAddr}>
                      {dev.id} · {dev.source.toUpperCase()}
                    </Text>
                  </Pressable>
                ))}
              </>
            ) : (
              <>
                <Text style={styles.sectionTitle}>
                  Attached USB / OTG Printers
                </Text>
                {!usbDevices.supported ? (
                  <Text style={styles.emptyText}>
                    USB Host (OTG) is not supported on this Android device.
                  </Text>
                ) : usbDevices.devices.length === 0 ? (
                  <Text style={styles.emptyText}>
                    Connect a USB printer via OTG cable and tap &ldquo;Refresh
                    USB Printers&rdquo;.
                  </Text>
                ) : null}
                {usbDevices.devices.map((dev) => (
                  <Pressable
                    key={`usb-${dev.id}`}
                    style={styles.deviceCard}
                    onPress={() => {
                      handleConnectUsbDevice(dev).catch(() => {});
                    }}
                  >
                    <Text style={styles.deviceName}>
                      {dev.productName || dev.manufacturerName || 'USB Printer'}
                    </Text>
                    <Text style={styles.deviceAddr}>
                      VID:0x{dev.vendorId.toString(16).padStart(4, '0')} ·
                      PID:0x
                      {dev.productId.toString(16).padStart(4, '0')} ·{' '}
                      {dev.hasPermission ? 'Permitted' : 'Needs Permission'}
                    </Text>
                  </Pressable>
                ))}
              </>
            )}
          </>
        )}
      </ScrollView>
    </View>
  );
}

const styles = StyleSheet.create({
  screen: {
    flex: 1,
    backgroundColor: '#F4F6F9',
    paddingTop: Platform.OS === 'ios' ? 54 : (StatusBar.currentHeight ?? 24),
  },
  modeRow: {
    flexDirection: 'row',
    gap: 8,
    marginTop: 10,
  },
  modeButton: {
    flex: 1,
    paddingVertical: 8,
    borderRadius: 8,
    backgroundColor: '#E8EDF3',
    alignItems: 'center',
  },
  modeActive: {
    backgroundColor: '#0066CC',
  },
  modeText: {
    fontSize: 13,
    fontWeight: '600',
    color: '#334155',
  },
  modeTextActive: {
    color: '#FFFFFF',
  },
  tcpForm: {
    flexDirection: 'row',
    gap: 8,
  },
  input: {
    backgroundColor: '#FFFFFF',
    borderWidth: 1,
    borderColor: '#D1D5DB',
    borderRadius: 8,
    paddingHorizontal: 12,
    paddingVertical: 10,
    fontSize: 14,
    color: '#111827',
  },
  hostInput: {
    flex: 3,
  },
  portInput: {
    flex: 1,
  },
  flexButton: {
    flex: 1,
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
