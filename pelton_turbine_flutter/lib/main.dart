import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:archive/archive.dart';
import 'package:flutter_libserialport/flutter_libserialport.dart';

void main() {
  runApp(const PeltonDashboardApp());
}

// ======================================================================
//  SENSOR / UNIT DEFINITIONS
//  The ESP32 always sends base units: L/min, m/s, RPM, Nm.
//  Every unit below says which base quantity it uses and how to convert.
// ======================================================================
class UnitDef {
  final String label; // shown in the dropdown and in the file header
  final String quantity; // key in the live data map
  final String qName; // human name of the quantity
  final double factor; // value_in_unit = base_value * factor
  const UnitDef(this.label, this.quantity, this.qName, this.factor);
}

class SensorDef {
  final String id;
  final String title;
  final String subtitle;
  final String? note;
  final IconData icon;
  final List<UnitDef> units;
  const SensorDef({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.units,
    this.note,
  });
}

const SensorDef kFlowSensor = SensorDef(
  id: 'flow',
  title: 'FS400A G1" Flowmeter',
  subtitle: 'Hall-effect water flow sensor',
  icon: Icons.water_drop,
  units: [
    UnitDef('L/min', 'flow_rate', 'Flow rate', 1.0),
    UnitDef('L/s', 'flow_rate', 'Flow rate', 1 / 60),
    UnitDef('m³/h', 'flow_rate', 'Flow rate', 0.06),
    UnitDef('m³/s', 'flow_rate', 'Flow rate', 1 / 60000),
    UnitDef('GPM', 'flow_rate', 'Flow rate', 0.264172),
    UnitDef('m/s', 'velocity', 'Flow velocity', 1.0),
    UnitDef('cm/s', 'velocity', 'Flow velocity', 100.0),
    UnitDef('ft/s', 'velocity', 'Flow velocity', 3.28084),
  ],
);

const SensorDef kRpmSensor = SensorDef(
  id: 'rpm',
  title: 'TCRT5000 Shaft Speed',
  subtitle: 'Reflective IR sensor',
  note: 'Not wired yet: shows 0 until the ESP32 firmware sends shaft_rpm.',
  icon: Icons.autorenew,
  units: [
    UnitDef('RPM', 'rpm', 'Shaft speed', 1.0),
    UnitDef('rev/s', 'rpm', 'Shaft speed', 1 / 60),
    UnitDef('rad/s', 'rpm', 'Shaft speed', 0.10471975512),
  ],
);

const SensorDef kTorqueSensor = SensorDef(
  id: 'torque',
  title: 'Torque Meter',
  subtitle: 'Shaft torque',
  note: 'Not wired yet: shows 0 until the ESP32 firmware sends torque_nm.',
  icon: Icons.bolt,
  units: [
    UnitDef('Nm', 'torque', 'Torque', 1.0),
    UnitDef('N·cm', 'torque', 'Torque', 100.0),
    UnitDef('N·mm', 'torque', 'Torque', 1000.0),
    UnitDef('kgf·cm', 'torque', 'Torque', 10.19716),
    UnitDef('lbf·in', 'torque', 'Torque', 8.850746),
  ],
);

const List<SensorDef> kSensors = [kFlowSensor, kRpmSensor, kTorqueSensor];

// Where the ESP32 data comes from.
enum DataSource { wifi, usb }

// Table preview: passive = rolling live log, active = the recording.
enum PreviewMode { passive, active }

// One column the user adds: a name + a unit, tied to one sensor.
class LogColumn {
  final SensorDef sensor;
  final TextEditingController name = TextEditingController();
  UnitDef unit;
  LogColumn(this.sensor) : unit = sensor.units.first;

  String get header {
    final n = name.text.trim();
    return '${n.isEmpty ? unit.qName : n} (${unit.label})';
  }
}

class LogRow {
  final String timestamp;
  final double elapsed; // seconds since recording started
  final List<double?> values; // null = no data from the ESP32 at that moment
  LogRow(this.timestamp, this.elapsed, this.values);
}

// Gives every row its time from the ESP32's own clock (t_ms in each packet),
// so network jitter or a delayed packet never changes the spacing of the rows.
class LogClock {
  DateTime wallStart = DateTime.now();
  int? _t0;            // ESP32 clock (ms) at the first row
  int _last = 0;
  double _carry = 0;   // seconds kept when the ESP32 restarts in the middle

  void reset() {
    wallStart = DateTime.now();
    _t0 = null;
    _last = 0;
    _carry = 0;
  }

  double _round(double v) => double.parse(v.toStringAsFixed(3));

  double elapsed(int? tMs) {
    if (tMs == null) {
      // Old firmware without t_ms: fall back to this computer's clock.
      return _round(DateTime.now().difference(wallStart).inMilliseconds / 1000.0);
    }
    if (_t0 == null) {
      _t0 = tMs;
      wallStart = DateTime.now();
    }
    if (tMs < _last) {
      // The ESP32 restarted: carry on from where we were.
      _carry += (_last - _t0!) / 1000.0;
      _t0 = tMs;
    }
    _last = tMs;
    return _round(_carry + (tMs - _t0!) / 1000.0);
  }

  DateTime wallAt(double elapsedSeconds) =>
      wallStart.add(Duration(milliseconds: (elapsedSeconds * 1000).round()));
}

// ======================================================================
//  APP
// ======================================================================
class PeltonDashboardApp extends StatelessWidget {
  const PeltonDashboardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pelton Turbine Rig Wizard',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        cardTheme: const CardThemeData(color: Color(0xFF1E1E1E)),
      ),
      home: const WizardScreen(),
    );
  }
}

class WizardScreen extends StatefulWidget {
  const WizardScreen({super.key});

  @override
  State<WizardScreen> createState() => _WizardScreenState();
}

class _WizardScreenState extends State<WizardScreen> {
  static const int _port = 5001;
  static const Duration _staleAfter = Duration(seconds: 6);
  static const Duration _usbStallAfter = Duration(seconds: 5); // open but silent -> retry
  static const int _usbMaxAttempts = 5;
  static const Color _sidebarColor = Color(0xFF0F4C81);
  static const Map<int, String> _intervals = {
    100: '0.1 s  (10 Hz)',
    200: '0.2 s  (5 Hz)',
    250: '0.25 s  (4 Hz)',
    500: '0.5 s  (2 Hz)',
    1000: '1 s  (1 Hz)',
    2000: '2 s  (0.5 Hz)',
    5000: '5 s  (0.2 Hz)',
  };

  int _page = 0; // 0 = connect, 1 = sensors & record

  // --- live data / connection ---
  DataSource _source = DataSource.wifi;
  RawDatagramSocket? _udpSocket;
  String? _bindError;

  // USB (serial) state
  List<String> _ports = [];
  String? _selectedPort;
  SerialPort? _serialPort;
  SerialPortReader? _serialReader;
  StreamSubscription<String>? _serialSub;
  String? _usbError;
  bool _usbBusy = false;
  String? _openPortName;
  DateTime? _usbOpenedAt;
  bool _usbAutoReconnect = false; // true after the user pressed Connect
  int _usbAttempts = 0;
  DateTime _usbNextTry = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _usbTimer;
  DateTime? _lastPacket;
  final Map<String, double> _live = {
    'flow_rate': 0.0,
    'velocity': 0.0,
    'rpm': 0.0,
    'torque': 0.0,
  };

  final TextEditingController _weight1 = TextEditingController(text: '500');
  final TextEditingController _weight2 = TextEditingController(text: '500');
  String _calibrationStatus = 'Ready to calibrate';
  bool _calibrationBusy = false;
  Timer? _calibrationTimeout;

  Future<void> _sendCalibration(String command) async {
    if (!_isConnected || _calibrationBusy || _isRecording) return;
    setState(() { _calibrationBusy = true; _calibrationStatus = 'Waiting for ESP32...'; });
    try {
      if (_source == DataSource.usb) {
        final port = _serialPort;
        if (port == null || !port.isOpen) throw StateError('USB not connected');
        final bytes = Uint8List.fromList(utf8.encode('$command\n'));
        if (port.write(bytes) != bytes.length) throw StateError('USB write failed');
        // USB firmware currently reports completion in its serial diagnostic text.
        _calibrationTimeout?.cancel();
        _calibrationTimeout = Timer(const Duration(seconds: 7), () {
          if (mounted && _calibrationBusy) setState(() { _calibrationBusy = false; _calibrationStatus = 'No USB calibration response'; });
        });
      } else {
        final socket = _udpSocket;
        if (socket == null) throw StateError('Wi-Fi socket unavailable');
        socket.send(utf8.encode(command), InternetAddress('192.168.4.1'), _port);
        _calibrationTimeout?.cancel();
        _calibrationTimeout = Timer(const Duration(seconds: 7), () {
          if (mounted && _calibrationBusy) setState(() { _calibrationBusy = false; _calibrationStatus = 'No calibration response from ESP32'; });
        });
      }
    } catch (e) {
      if (mounted) setState(() { _calibrationBusy = false; _calibrationStatus = 'Command failed: $e'; });
    }
  }

  void _calibrate(int cell) {
    final input = cell == 1 ? _weight1.text.trim() : _weight2.text.trim();
    final grams = double.tryParse(input);
    if (grams == null || !grams.isFinite || grams <= 0 || grams > 1000000) {
      setState(() => _calibrationStatus = 'Enter a valid positive weight in grams');
      return;
    }
    _sendCalibration('c$cell $grams');
  }

  Widget _torqueCalibration() => Card(
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('Torque calibration', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
        const SizedBox(height: 8),
        const Text('Remove calibration weights before ZERO. Then hang a known weight on each cell separately.'),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          ElevatedButton(onPressed: _isConnected && !_calibrationBusy && !_isRecording ? () => _sendCalibration('t') : null, child: const Text('ZERO BOTH')),
          OutlinedButton(onPressed: _isConnected && !_calibrationBusy && !_isRecording ? () => _sendCalibration('t1') : null, child: const Text('ZERO CELL 1')),
          OutlinedButton(onPressed: _isConnected && !_calibrationBusy && !_isRecording ? () => _sendCalibration('t2') : null, child: const Text('ZERO CELL 2')),
        ]),
        for (int cell = 1; cell <= 2; cell++) Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Wrap(spacing: 12, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(width: 180, child: TextField(
              controller: cell == 1 ? _weight1 : _weight2,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              decoration: InputDecoration(labelText: 'Cell $cell weight (g)', border: const OutlineInputBorder()),
            )),
            ElevatedButton(onPressed: _isConnected && !_calibrationBusy && !_isRecording ? () => _calibrate(cell) : null,
              child: Text('CALIBRATE CELL $cell')),
          ]),
        ),
        const SizedBox(height: 12),
        Text(_calibrationStatus, style: const TextStyle(color: Colors.lightBlueAccent)),
      ]),
    ),
  );

  // --- columns & recording ---
  final List<LogColumn> _columns = [];
  bool _isRecording = false;
  int _intervalMs = 1000;                   // chosen in "Sample every", sent to the ESP32
  Timer? _uiTimer;
  final Stopwatch _stopwatch = Stopwatch();
  final LogClock _recClock = LogClock();    // timing of the recorded rows

  // --- link to the ESP32's own interval ---
  int? _espIntervalMs;                      // what the ESP32 says it is using
  InternetAddress? _espAddress;             // where its packets come from (for replies over Wi-Fi)
  DateTime _lastIntervalSend = DateTime.fromMillisecondsSinceEpoch(0);
  List<String> _recordedHeaders = [];
  final List<LogRow> _rows = [];

  // --- table preview (right-hand side of page 2) ---
  PreviewMode _previewMode = PreviewMode.passive;
  static const int _previewMax = 500;          // rows kept in the passive buffer
  final List<LogRow> _previewRows = [];         // passive rows, newest last
  List<LogColumn> _previewCols = [];            // columns the passive rows belong to
  final LogClock _prevClock = LogClock();       // timing of the passive rows

  bool get _isConnected =>
      _lastPacket != null && DateTime.now().difference(_lastPacket!) < _staleAfter;

  @override
  void initState() {
    super.initState();
    _bindSocket();
    // Refreshes the connection status and the record timer twice a second.
    _uiTimer = Timer.periodic(const Duration(milliseconds: 500), (_) {
      if (!mounted) return;
      _syncIntervalTick();   // keep the ESP32 on the interval chosen in the app
      setState(() {});
    });
    // USB watchdog: refreshes the port list, detects unplugging, retries.
    _usbTimer = Timer.periodic(const Duration(seconds: 1), (_) => _usbTick());
    // Passive preview: logs every packet that arrives, all the time.
    _resetPreview();
  }

  @override
  void dispose() {
    _calibrationTimeout?.cancel();
    _weight1.dispose();
    _weight2.dispose();
    _uiTimer?.cancel();
    _usbTimer?.cancel();
    _udpSocket?.close();
    _closeUsb();
    for (final c in _columns) {
      c.name.dispose();
    }
    super.dispose();
  }

  // ------------------------------------------------------------------ UDP
  Future<void> _bindSocket() async {
    _udpSocket?.close();
    try {
      final socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        _port,
        reuseAddress: true,
      );
      if (_source != DataSource.wifi) {
        // The user switched to USB while we were binding.
        socket.close();
        return;
      }
      socket.listen((RawSocketEvent event) {
        if (event == RawSocketEvent.read) {
          Datagram? d = socket.receive();
          while (d != null) {
            if (_source == DataSource.wifi) {
              _espAddress = d.address;
              _parseSensorJson(utf8.decode(d.data, allowMalformed: true));
            }
            d = socket.receive();
          }
        }
      });
      _udpSocket = socket;
      if (mounted) setState(() => _bindError = null);
    } catch (e) {
      debugPrint('UDP bind failed: $e');
      if (mounted) setState(() => _bindError = '$e');
    }
  }

  void _parseSensorJson(String rawData) {
    double? grab(String key) {
      final m = RegExp('"$key":\\s*(-?[0-9.]+)').firstMatch(rawData);
      return m == null ? null : double.tryParse(m.group(1)!);
    }

    final flow = grab('flow_rate_lmin');
    final vel = grab('flow_velocity_ms');
    final tq = grab('torque_nm');
    final rpm = grab('shaft_rpm');
    final espInterval = grab('interval_ms'); // new firmware only
    final espTimeMs = grab('t_ms');          // ESP32 clock, for exact row timing
    if (!mounted) return;
    setState(() {
      _lastPacket = DateTime.now();
      if (_source == DataSource.usb) {
        _usbAttempts = 0;
        _usbError = null;
      }
      if (flow != null) _live['flow_rate'] = flow;
      if (vel != null) _live['velocity'] = vel;
      if (tq != null) _live['torque'] = tq;
      if (rpm != null) _live['rpm'] = rpm;
      _espIntervalMs = espInterval?.round();
      // One packet = one fresh reading = one row (passive buffer, plus the recording if it is on).
      _logReading(espTimeMs?.round());
    });
  }

  // ------------------------------------------------------------ SOURCE / USB
  String get _sourceLabel =>
      _source == DataSource.wifi ? 'Wi-Fi (UDP)' : 'USB cable (${_selectedPort ?? 'serial'})';

  Future<void> _setSource(DataSource next) async {
    if (next == _source) return;
    _usbAutoReconnect = false;
    _udpSocket?.close();
    _udpSocket = null;
    await _closeUsb();
    setState(() {
      _source = next;
      _espIntervalMs = null;
      _lastPacket = null;
      _bindError = null;
      _usbError = null;
      _live.updateAll((key, value) => 0.0);
    });
    if (next == DataSource.wifi) {
      await _bindSocket();
    } else {
      _refreshPorts();
    }
  }

  // Works on Windows (COM3...) and Linux (/dev/ttyUSB0...).
  void _refreshPorts() {
    try {
      final found = List<String>.from(SerialPort.availablePorts)..sort();
      setState(() {
        _ports = found;
        if (!found.contains(_selectedPort)) {
          _selectedPort = found.isEmpty ? null : found.first;
        }
      });
    } catch (e) {
      setState(() => _usbError = 'Could not list serial ports: $e');
    }
  }

  void _onSerialLine(String line) {
    final l = line.trim();
    if (_source == DataSource.usb && l.startsWith('[TORQUE]') && _calibrationBusy) {
      if (l.contains('zero set:') || l.contains('calibrated:')) {
        if (mounted) setState(() { _calibrationBusy = false; _calibrationStatus = 'ESP32: $l'; });
      } else if (l.contains('failed') || l.contains('did not change') || l.contains('usage:')) {
        if (mounted) setState(() { _calibrationBusy = false; _calibrationStatus = 'ESP32: $l'; });
      }
    }
    // Ignore the "CPU temperature" text lines and half-received lines.
    if (l.startsWith('{') && l.endsWith('}') && _source == DataSource.usb) {
      _parseSensorJson(l);
    }
  }

  Future<void> _connectUsb({bool auto = false}) async {
    final name = _selectedPort;
    if (name == null || _usbBusy) return;
    // Set busy before any await so the watchdog can never overlap with us.
    setState(() {
      _usbBusy = true;
      if (!auto) {
        _usbError = null;
        _usbAttempts = 0;
        _usbAutoReconnect = true;
      }
    });
    await _closeUsb();
    if (auto) {
      // Give the OS a moment to release the port before opening it again.
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    SerialPort? port;
    try {
      port = SerialPort(name);
      if (!port.openReadWrite()) {
        throw Exception('${SerialPort.lastError}');
      }
      // DTR/RTS off: on ESP32 boards these two lines are wired to the reset
      // (EN) and boot (GPIO0) pins, so toggling them can reset the board or
      // drop it into download mode.
      final cfg = SerialPortConfig()
        ..baudRate = 115200 // matches Serial.begin(115200) in the firmware
        ..bits = 8
        ..parity = SerialPortParity.none
        ..stopBits = 1
        ..rts = SerialPortRts.off
        ..dtr = SerialPortDtr.off;
      port.config = cfg;
      cfg.dispose();

      final reader = SerialPortReader(port);
      final openedPort = port;
      _serialPort = port;
      _serialReader = reader;
      _openPortName = name;
      _usbOpenedAt = DateTime.now();
      _serialSub = reader.stream
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
        _onSerialLine,
        onError: (Object e) {
          if (mounted && identical(_serialPort, openedPort)) {
            setState(() => _usbError = 'Serial error: $e');
          }
        },
        onDone: () {
          if (mounted && identical(_serialPort, openedPort)) {
            setState(() => _usbError ??= 'Serial port closed. Was the USB cable unplugged?');
          }
        },
      );
    } catch (e) {
      try {
        port?.dispose();
      } catch (_) {}
      _serialPort = null;
      _serialReader = null;
      _openPortName = null;
      _usbOpenedAt = null;
      _usbNextTry = DateTime.now().add(const Duration(seconds: 2));
      var msg = '$e'.replaceFirst('Exception: ', '');
      msg += '\nTip: close any other program using this port (PlatformIO / Arduino serial monitor).';
      if (Platform.isLinux && msg.toLowerCase().contains('permission')) {
        msg += '\nOn Linux add yourself to the group that owns the port (check with ls -l), then log out and back in.';
        _usbAutoReconnect = false; // retrying cannot fix a permission problem
      }
      if (mounted) setState(() => _usbError = msg);
    } finally {
      if (mounted) setState(() => _usbBusy = false);
    }
  }

  // Runs every second while USB is the selected source.
  Future<void> _usbTick() async {
    if (!mounted || _source != DataSource.usb || _usbBusy) return;

    List<String> found;
    try {
      found = List<String>.from(SerialPort.availablePorts)..sort();
    } catch (_) {
      return;
    }

    // Keep the port list fresh without pressing refresh.
    if (found.join(',') != _ports.join(',')) {
      setState(() {
        _ports = found;
        if (_serialPort == null && !found.contains(_selectedPort)) {
          _selectedPort = found.isEmpty ? null : found.first;
        }
      });
    }

    // 1) Cable pulled while the port was open: release it right away so the
    //    OS can reuse the same port name (no more USB4, USB5, USB6...).
    if (_serialPort != null && _openPortName != null && !found.contains(_openPortName)) {
      await _closeUsb();
      if (mounted) {
        setState(() {
          _lastPacket = null;
          _usbError = 'USB cable unplugged. Plug it back in and the app reconnects by itself.';
        });
      }
      return;
    }

    // 2) Port is open but nothing useful arrives (ESP32 stuck in its bootloader,
    //    or the port was opened at a bad moment): do the "unplug and replug" for you.
    if (_serialPort != null && _usbOpenedAt != null) {
      final opened = _usbOpenedAt!;
      final lastSign = (_lastPacket != null && _lastPacket!.isAfter(opened)) ? _lastPacket! : opened;
      if (DateTime.now().difference(lastSign) > _usbStallAfter) {
        if (_usbAttempts < _usbMaxAttempts) {
          _usbAttempts++;
          await _connectUsb(auto: true);
        } else if (_usbError == null && mounted) {
          setState(() => _usbError = 'The port opens but no data arrives after $_usbMaxAttempts tries. '
              'Press RST on the ESP32, or try another cable or USB port.');
        }
      }
      return;
    }

    // 3) Connect / reconnect automatically after the user pressed Connect once.
    if (_serialPort == null &&
        _usbAutoReconnect &&
        _selectedPort != null &&
        found.contains(_selectedPort) &&
        DateTime.now().isAfter(_usbNextTry)) {
      await _connectUsb(auto: true);
    }
  }

  Future<void> _closeUsb() async {
    final sub = _serialSub;
    final reader = _serialReader;
    final port = _serialPort;
    _serialSub = null;
    _serialReader = null;
    _serialPort = null;
    _openPortName = null;
    _usbOpenedAt = null;
    try {
      await sub?.cancel();
      reader?.close();
      if (port != null) {
        if (port.isOpen) port.close();
        port.dispose();
      }
    } catch (e) {
      debugPrint('Error closing serial port: $e');
    }
  }

  Future<void> _disconnectUsb() async {
    _usbAutoReconnect = false;
    _usbAttempts = 0;
    await _closeUsb();
    if (mounted) setState(() => _lastPacket = null);
  }

  // -------------------------------------------------------------- COLUMNS
  void _addColumn(SensorDef sensor) {
    setState(() {
      _columns.add(LogColumn(sensor));
      _resetPreview();
    });
  }

  void _removeColumn(LogColumn c) {
    setState(() {
      _columns.remove(c);
      _resetPreview();
    });
    c.name.dispose();
  }

  double _liveValue(LogColumn c) => (_live[c.unit.quantity] ?? 0.0) * c.unit.factor;

  // Live value text. Shaft speed gets more digits so 1103.40 is not shown as 1103.
  String _fmtLive(LogColumn c) {
    if (!_isConnected) return '-- ${c.unit.label}';
    final digits = c.unit.quantity == 'rpm' ? 6 : 4; // significant digits
    return '${_liveValue(c).toStringAsPrecision(digits)} ${c.unit.label}';
  }

  // -------------------------------------------------------------- PREVIEW
  void _resetPreview() {
    _previewRows.clear();
    _previewCols = List<LogColumn>.of(_columns);
    _prevClock.reset();
  }

  // Called for every packet (inside setState). The ESP32 sends one reading per
  // interval, so one packet = one fresh reading = one row: no repeated values.
  void _logReading(int? tMs) {
    if (_columns.isEmpty) return;
    final values = _columns
        .map<double?>((c) => double.parse(_liveValue(c).toStringAsPrecision(6)))
        .toList();

    // Passive: always logging into a rolling buffer, never saved to a file.
    final pe = _prevClock.elapsed(tMs);
    _previewRows.add(LogRow(_fmtTime(_prevClock.wallAt(pe)), pe, values));
    if (_previewRows.length > _previewMax) _previewRows.removeAt(0);

    // Active: the recording.
    if (_isRecording) {
      final re = _recClock.elapsed(tMs);
      _rows.add(LogRow(_fmtTime(_recClock.wallAt(re)), re, values));
    }
  }

  // ------------------------------------------------------- ESP32 INTERVAL
  // Sends one text line to the ESP32, over whichever link is selected.
  void _sendToEsp(String line) {
    final bytes = utf8.encode('$line\n');
    try {
      if (_source == DataSource.usb) {
        final port = _serialPort;
        if (port != null && port.isOpen) port.write(Uint8List.fromList(bytes));
      } else {
        final socket = _udpSocket;
        if (socket != null) {
          socket.send(bytes, _espAddress ?? InternetAddress('192.168.4.1'), _port);
        }
      }
    } catch (e) {
      debugPrint('Could not send "$line" to the ESP32: $e');
    }
  }

  // Makes the ESP32 use the interval chosen in "Sample every".
  void _syncIntervalNow() {
    if (!_isConnected) return;
    _lastIntervalSend = DateTime.now();
    _sendToEsp('interval $_intervalMs');
  }

  // Runs twice a second. If the ESP32 reports a different interval (after
  // connecting, after it reboots, or if a packet got lost), send it again.
  void _syncIntervalTick() {
    if (!_isConnected || _espIntervalMs == null || _espIntervalMs == _intervalMs) return;
    if (DateTime.now().difference(_lastIntervalSend) < const Duration(milliseconds: 1000)) return;
    _syncIntervalNow();
  }

  Widget _intervalStatus() {
    if (!_isConnected) return const SizedBox.shrink();
    String text;
    Color color;
    if (_espIntervalMs == null) {
      text = 'This ESP32 firmware does not report its interval, so "Sample every" cannot control it. Upload the new firmware.';
      color = Colors.orangeAccent;
    } else if (_espIntervalMs == _intervalMs) {
      text = 'ESP32 is sending a reading every $_espIntervalMs ms: every row is one fresh reading.';
      color = Colors.greenAccent;
    } else {
      text = 'Switching the ESP32 from $_espIntervalMs ms to $_intervalMs ms...';
      color = Colors.orangeAccent;
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Text(text, style: TextStyle(fontSize: 12, color: color)),
    );
  }

  String _fmtNum(double? v) {
    if (v == null) return '—';
    return v.abs() >= 100 ? v.toStringAsFixed(2) : v.toStringAsPrecision(5);
  }

  // ------------------------------------------------------------ RECORDING
  Future<void> _toggleRecording() async {
    if (_isRecording) {
      _stopRecording();
    } else {
      await _startRecording();
    }
  }

  Future<void> _startRecording() async {
    if (_rows.isNotEmpty) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Discard previous recording?'),
          content: Text('${_rows.length} rows are still in memory. Starting a new recording will replace them.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Discard & record')),
          ],
        ),
      );
      if (ok != true) return;
    }
    setState(() {
      _rows.clear();
      _recordedHeaders = _columns.map((c) => c.header).toList();
      _recClock.reset();
      _isRecording = true;
      _previewMode = PreviewMode.active;
    });
    _stopwatch
      ..reset()
      ..start();
    // From now on every packet from the ESP32 is added as a row (see _logReading).
  }

  void _stopRecording() {
    _stopwatch.stop();
    setState(() => _isRecording = false);
  }

  void _clearRows() {
    setState(() {
      _rows.clear();
      _stopwatch.reset();
    });
  }

  String _p2(int v) => v.toString().padLeft(2, '0');

  String _fmtTime(DateTime d) =>
      '${d.year}-${_p2(d.month)}-${_p2(d.day)} ${_p2(d.hour)}:${_p2(d.minute)}:${_p2(d.second)}'
      '.${d.millisecond.toString().padLeft(3, '0')}';

  String _fmtDur(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    return '${_p2(h)}:${_p2(m)}:${_p2(s)}';
  }

  // --------------------------------------------------------------- EXPORT
  List<String> get _allHeaders => ['Timestamp', 'Elapsed (s)', ..._recordedHeaders];

  String _csvField(String s) =>
      (s.contains(',') || s.contains('"') || s.contains('\n')) ? '"${s.replaceAll('"', '""')}"' : s;

  String _xmlEscape(String s) => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;');

  String _colLetter(int index) {
    var i = index + 1;
    var s = '';
    while (i > 0) {
      final r = (i - 1) % 26;
      s = String.fromCharCode(65 + r) + s;
      i = (i - 1) ~/ 26;
    }
    return s;
  }

  Uint8List _buildCsv() {
    final sb = StringBuffer()..writeln(_allHeaders.map(_csvField).join(','));
    for (final r in _rows) {
      final cells = <String>[
        r.timestamp,
        r.elapsed.toString(),
        ...r.values.map((v) => v == null ? '' : v.toString()),
      ];
      sb.writeln(cells.map(_csvField).join(','));
    }
    return Uint8List.fromList(utf8.encode(sb.toString()));
  }

  Uint8List _buildXlsx() {
    String sCell(String ref, String v, [int style = 0]) =>
        '<c r="$ref" t="inlineStr" s="$style"><is><t>${_xmlEscape(v)}</t></is></c>';
    String nCell(String ref, num v) => '<c r="$ref"><v>$v</v></c>';

    final headers = _allHeaders;
    final rows = StringBuffer('<row r="1">');
    for (var i = 0; i < headers.length; i++) {
      rows.write(sCell('${_colLetter(i)}1', headers[i], 1)); // style 1 = bold
    }
    rows.write('</row>');
    for (var i = 0; i < _rows.length; i++) {
      final r = _rows[i];
      final n = i + 2;
      rows.write('<row r="$n">');
      rows.write(sCell('A$n', r.timestamp));
      rows.write(nCell('B$n', r.elapsed));
      for (var j = 0; j < r.values.length; j++) {
        final v = r.values[j];
        if (v != null) rows.write(nCell('${_colLetter(j + 2)}$n', v));
      }
      rows.write('</row>');
    }

    const xmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
    final sheetXml = '$xmlHead<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<cols><col min="1" max="1" width="24" customWidth="1"/>'
        '<col min="2" max="${headers.length}" width="22" customWidth="1"/></cols>'
        '<sheetData>$rows</sheetData></worksheet>';

    const contentTypes = '$xmlHead<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
        '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
        '<Default Extension="xml" ContentType="application/xml"/>'
        '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
        '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
        '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
        '</Types>';

    const rootRels = '$xmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
        '</Relationships>';

    const workbook = '$xmlHead<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
        '<sheets><sheet name="Telemetry Log" sheetId="1" r:id="rId1"/></sheets></workbook>';

    const workbookRels = '$xmlHead<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
        '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
        '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
        '</Relationships>';

    const styles = '$xmlHead<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<fonts count="2"><font><sz val="11"/><name val="Calibri"/></font>'
        '<font><b/><sz val="11"/><name val="Calibri"/></font></fonts>'
        '<fills count="2"><fill><patternFill patternType="none"/></fill>'
        '<fill><patternFill patternType="gray125"/></fill></fills>'
        '<borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>'
        '<cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>'
        '<cellXfs count="2"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>'
        '<xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/></cellXfs>'
        '</styleSheet>';

    final archive = Archive();
    void add(String name, String content) {
      final b = utf8.encode(content);
      archive.addFile(ArchiveFile(name, b.length, b));
    }

    add('[Content_Types].xml', contentTypes);
    add('_rels/.rels', rootRels);
    add('xl/workbook.xml', workbook);
    add('xl/_rels/workbook.xml.rels', workbookRels);
    add('xl/styles.xml', styles);
    add('xl/worksheets/sheet1.xml', sheetXml);

    final zipped = ZipEncoder().encode(archive);
    if (zipped == null) throw Exception('Could not encode xlsx');
    return Uint8List.fromList(zipped);
  }

  Uint8List _buildOds() {
    const mime = 'application/vnd.oasis.opendocument.spreadsheet';

    String strCell(String v) =>
        '<table:table-cell office:value-type="string"><text:p>${_xmlEscape(v)}</text:p></table:table-cell>';
    String numCell(num v) =>
        '<table:table-cell office:value-type="float" office:value="$v"><text:p>$v</text:p></table:table-cell>';

    final rows = StringBuffer();
    rows.write('<table:table-row>${_allHeaders.map(strCell).join()}</table:table-row>');
    for (final r in _rows) {
      rows.write('<table:table-row>${strCell(r.timestamp)}${numCell(r.elapsed)}');
      for (final v in r.values) {
        rows.write(v == null ? '<table:table-cell/>' : numCell(v));
      }
      rows.write('</table:table-row>');
    }

    final contentXml = '<?xml version="1.0" encoding="UTF-8"?>'
        '<office:document-content '
        'xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
        'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
        'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" '
        'office:version="1.2">'
        '<office:body><office:spreadsheet>'
        '<table:table table:name="Telemetry Log">$rows</table:table>'
        '</office:spreadsheet></office:body></office:document-content>';

    final manifestXml = '<?xml version="1.0" encoding="UTF-8"?>'
        '<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" '
        'manifest:version="1.2">'
        '<manifest:file-entry manifest:full-path="/" manifest:media-type="$mime"/>'
        '<manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>'
        '</manifest:manifest>';

    final mimeBytes = utf8.encode(mime);
    final contentBytes = utf8.encode(contentXml);
    final manifestBytes = utf8.encode(manifestXml);

    final archive = Archive();
    archive.addFile(ArchiveFile('mimetype', mimeBytes.length, mimeBytes));
    archive.addFile(ArchiveFile('content.xml', contentBytes.length, contentBytes));
    archive.addFile(ArchiveFile('META-INF/manifest.xml', manifestBytes.length, manifestBytes));

    final zipped = ZipEncoder().encode(archive);
    if (zipped == null) throw Exception('Could not encode ods');
    return Uint8List.fromList(zipped);
  }

  Future<void> _export(String ext) async {
    if (_rows.isEmpty) return;
    try {
      final Uint8List bytes = switch (ext) {
        'xlsx' => _buildXlsx(),
        'ods' => _buildOds(),
        _ => _buildCsv(),
      };

      final resultUri = await FilePicker.saveFile(
        dialogTitle: 'Export Telemetry Log (.$ext)',
        fileName: 'pelton_run_${DateTime.now().millisecondsSinceEpoch}.$ext',
        type: FileType.custom,
        allowedExtensions: [ext],
        bytes: bytes,
      );
      if (resultUri == null) return; // dialog cancelled

      String outputFile = resultUri.path;
      if (!outputFile.toLowerCase().endsWith('.$ext')) outputFile += '.$ext';
      await File(outputFile).writeAsBytes(bytes);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved ${_rows.length} rows to $outputFile'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Export failed: $e'), backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  // ========================================================================
  //  UI
  // ========================================================================
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 760;
          return Column(
            children: [
              Expanded(
                child: wide
                    ? Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _sidebar(),
                          Expanded(child: _pageArea()),
                        ],
                      )
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _topSteps(),
                          Expanded(child: _pageArea()),
                        ],
                      ),
              ),
              _bottomBar(),
            ],
          );
        },
      ),
    );
  }

  // Left blue panel (wide windows), like the wizard in your screenshot.
  Widget _sidebar() {
    return Container(
      width: 210,
      color: _sidebarColor,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 8),
          const Text(
            'Pelton Rig\nWizard',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.white),
          ),
          const SizedBox(height: 24),
          _stepTile(0, 'Connect', Icons.wifi),
          _stepTile(1, 'Sensors & Record', Icons.sensors),
        ],
      ),
    );
  }

  // Compact step strip (narrow windows).
  Widget _topSteps() {
    return Container(
      color: _sidebarColor,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Row(
        children: [
          Expanded(child: _stepTile(0, 'Connect', Icons.wifi)),
          Expanded(child: _stepTile(1, 'Sensors & Record', Icons.sensors)),
        ],
      ),
    );
  }

  Widget _stepTile(int index, String label, IconData icon) {
    final active = _page == index;
    final done = _page > index;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: active ? Colors.white.withValues(alpha: 0.18) : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Icon(done ? Icons.check_circle : icon, size: 20, color: Colors.white),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              '${index + 1}. $label',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Colors.white,
                fontWeight: active ? FontWeight.bold : FontWeight.normal,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _pageArea() {
    final title = _page == 0 ? 'Connect to the ESP32' : 'Sensors & recording';
    final subtitle = _page == 0
        ? 'Choose how to receive data. Next unlocks once data is arriving.'
        : 'Source: $_sourceLabel. Pick the columns you want in the file, then record.';
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: Colors.lightBlueAccent),
          ),
          const SizedBox(height: 2),
          Text(subtitle, style: const TextStyle(color: Colors.grey)),
          const Divider(height: 24),
          Expanded(
            child: SingleChildScrollView(
              child: _page == 0 ? _connectPage() : _sensorsPage(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar() {
    return Container(
      color: const Color(0xFF1A1A1A),
      padding: const EdgeInsets.all(12),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.end,
        children: [
          OutlinedButton.icon(
            onPressed: (_page > 0 && !_isRecording) ? () => setState(() => _page--) : null,
            icon: const Icon(Icons.chevron_left),
            label: const Text('Back'),
          ),
          const SizedBox(width: 12),
          ElevatedButton(
            onPressed: (_page == 0 && _isConnected) ? () => setState(() => _page = 1) : null,
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [Text('Next'), Icon(Icons.chevron_right)],
            ),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ PAGE 1
  Widget _connectPage() {
    final isWifi = _source == DataSource.wifi;
    final connected = _isConnected;
    final error = isWifi ? _bindError : _usbError;
    final hasError = error != null;
    final color = connected ? Colors.greenAccent : (hasError ? Colors.redAccent : Colors.orangeAccent);

    String title;
    String detail;
    if (connected) {
      title = 'Connected to the ESP32';
      detail = isWifi
          ? 'Receiving data over Wi-Fi on UDP port $_port. Press Next to continue.'
          : 'Receiving data over USB ($_selectedPort). Press Next to continue.';
    } else if (hasError) {
      title = isWifi ? 'Could not open UDP port $_port' : 'USB connection problem';
      detail = isWifi ? 'Something else may be using the port.' : 'See the message below.';
    } else if (isWifi) {
      title = 'Waiting for the ESP32...';
      detail = 'No data received yet on UDP port $_port.';
    } else if (_serialPort == null) {
      title = 'Not connected';
      detail = 'Pick the serial port below and press Connect.';
    } else {
      title = 'Waiting for data from USB...';
      detail = 'The port is open but no data yet (try ${_usbAttempts + 1} of $_usbMaxAttempts). The app retries by itself.';
    }
    final age = _lastPacket == null ? null : DateTime.now().difference(_lastPacket!);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Data source', style: TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        SegmentedButton<DataSource>(
          segments: const [
            ButtonSegment(value: DataSource.wifi, icon: Icon(Icons.wifi), label: Text('Wi-Fi')),
            ButtonSegment(value: DataSource.usb, icon: Icon(Icons.usb), label: Text('USB cable')),
          ],
          selected: {_source},
          onSelectionChanged: _isRecording ? null : (sel) => _setSource(sel.first),
        ),
        const SizedBox(height: 16),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Row(
              children: [
                Icon(
                  connected ? (isWifi ? Icons.wifi : Icons.usb) : (isWifi ? Icons.wifi_off : Icons.usb_off),
                  size: 48,
                  color: color,
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(detail, style: const TextStyle(color: Colors.grey)),
                      if (age != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'Last packet: ${(age.inMilliseconds / 1000).toStringAsFixed(1)} s ago',
                            style: const TextStyle(color: Colors.grey, fontSize: 12),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (!isWifi) _usbPanel(),
        if (hasError)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(error, style: const TextStyle(color: Colors.redAccent)),
                  if (isWifi) ...[
                    const SizedBox(height: 8),
                    ElevatedButton.icon(
                      onPressed: _bindSocket,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Retry'),
                    ),
                  ],
                ],
              ),
            ),
          ),
        if (isWifi && !connected)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('How to connect', style: TextStyle(fontWeight: FontWeight.bold)),
                  SizedBox(height: 8),
                  Text('1. Power on the ESP32.'),
                  Text('2. Join the Wi-Fi network "Group09" in your system settings.'),
                  Text('3. Wait a few seconds. This page detects the data stream automatically.'),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _usbPanel() {
    final open = _serialPort != null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Serial port', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 280,
                  child: _ports.isEmpty
                      ? const Text(
                          'No serial ports found. Plug in the ESP32 with a USB data cable, then press refresh.',
                          style: TextStyle(color: Colors.grey),
                        )
                      : DropdownButton<String>(
                          isExpanded: true,
                          value: _selectedPort,
                          items: _ports.map((p) => DropdownMenuItem<String>(value: p, child: Text(p))).toList(),
                          onChanged: open ? null : (p) => setState(() => _selectedPort = p),
                        ),
                ),
                IconButton(
                  tooltip: 'Refresh ports',
                  icon: const Icon(Icons.refresh),
                  onPressed: open ? null : _refreshPorts,
                ),
                ElevatedButton.icon(
                  onPressed: (_usbBusy || _isRecording)
                      ? null
                      : (open ? _disconnectUsb : (_selectedPort == null ? null : () => _connectUsb())),
                  icon: Icon(open ? Icons.link_off : Icons.usb),
                  label: Text(open ? 'Disconnect' : 'Connect'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Baud rate 115200 (matches the firmware). The port list updates by itself, and after you press Connect the app reconnects if the cable is replugged or the ESP32 stays silent. Close the PlatformIO/Arduino serial monitor first, since only one program can use the port.',
              style: TextStyle(color: Colors.grey, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------ PAGE 2
  Widget _sensorsPage() {
    final left = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
          for (final s in kSensors) ...[_sensorSection(s), if (s.id == 'torque') _torqueCalibration()],
        const SizedBox(height: 4),
        _recordBar(),
        const SizedBox(height: 12),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth >= 1000) {
          // Wide window: preview on the side.
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: 11, child: left),
              const SizedBox(width: 16),
              Expanded(flex: 9, child: _previewPanel(height: 640)),
            ],
          );
        }
        // Narrow window: preview below.
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [left, _previewPanel(height: 420)],
        );
      },
    );
  }

  Widget _previewPanel({required double height}) {
    final active = _previewMode == PreviewMode.active;
    final freq = _intervals[_intervalMs] ?? '$_intervalMs ms';
    final rows = active ? _rows : _previewRows;
    final headers = active
        ? (_recordedHeaders.isNotEmpty ? _recordedHeaders : _columns.map((c) => c.header).toList())
        : _previewCols.map((c) => c.header).toList();

    String desc;
    Color descColor = Colors.grey;
    if (active) {
      if (_isRecording) {
        desc = 'RECORDING: these rows are saved by Export As. New row every $freq.';
        descColor = Colors.redAccent;
      } else {
        desc = 'Recorded rows (${_rows.length}), saved by Export As. Sampled every $freq.';
      }
    } else {
      desc = 'Live rolling log (last $_previewMax rows), new row every $freq. Not saved.';
    }

    String? emptyMsg;
    if (active && _rows.isEmpty) {
      emptyMsg = 'Press Record to start logging here.';
    } else if (!active && _columns.isEmpty) {
      emptyMsg = 'Add at least one column to start the live preview.';
    } else if (!active && _previewRows.isEmpty) {
      emptyMsg = 'Waiting for ESP32 data...';
    }

    return SizedBox(
      height: height,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.table_chart, color: Colors.blueAccent),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('Table preview', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                  ),
                  if (!active)
                    TextButton(
                      onPressed: _previewRows.isEmpty ? null : () => setState(_resetPreview),
                      child: const Text('Clear'),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              SegmentedButton<PreviewMode>(
                segments: const [
                  ButtonSegment(value: PreviewMode.passive, icon: Icon(Icons.visibility), label: Text('Passive')),
                  ButtonSegment(value: PreviewMode.active, icon: Icon(Icons.fiber_manual_record), label: Text('Active')),
                ],
                selected: {_previewMode},
                onSelectionChanged: (sel) => setState(() => _previewMode = sel.first),
              ),
              const SizedBox(height: 6),
              Text(desc, style: TextStyle(fontSize: 12, color: descColor)),
              const Divider(height: 16),
              Expanded(
                child: emptyMsg != null
                    ? Center(child: Text(emptyMsg, style: const TextStyle(color: Colors.grey)))
                    : _previewTable(headers, rows),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Newest row on top, so you never have to scroll to see the latest values.
  Widget _previewTable(List<String> headers, List<LogRow> rows) {
    const double wTime = 100, wElapsed = 80, wVal = 120;
    const headStyle = TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: Colors.lightBlueAccent);
    const bodyStyle = TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()]);

    Widget cell(String t, double w, {TextStyle style = bodyStyle, TextAlign align = TextAlign.right}) {
      return SizedBox(
        width: w,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
          child: Text(t, textAlign: align, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
        ),
      );
    }

    final natural = wTime + wElapsed + headers.length * wVal;
    final count = rows.length > 300 ? 300 : rows.length; // show the latest 300

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = natural > constraints.maxWidth ? natural : constraints.maxWidth;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            child: Column(
              children: [
                Row(
                  children: [
                    cell('Time', wTime, style: headStyle, align: TextAlign.left),
                    cell('Elapsed (s)', wElapsed, style: headStyle),
                    for (final h in headers) cell(h, wVal, style: headStyle),
                  ],
                ),
                const Divider(height: 1),
                Expanded(
                  child: ListView.builder(
                    itemCount: count,
                    itemBuilder: (context, i) {
                      final r = rows[rows.length - 1 - i];
                      final time = r.timestamp.length > 11 ? r.timestamp.substring(11) : r.timestamp;
                      final el = r.elapsed == r.elapsed.roundToDouble()
                          ? r.elapsed.toStringAsFixed(0)
                          : r.elapsed.toStringAsFixed(2);
                      return Container(
                        color: i.isEven ? Colors.white.withValues(alpha: 0.04) : null,
                        child: Row(
                          children: [
                            cell(time, wTime, align: TextAlign.left),
                            cell(el, wElapsed),
                            for (final v in r.values) cell(_fmtNum(v), wVal),
                          ],
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _sensorSection(SensorDef s) {
    final cols = _columns.where((c) => c.sensor.id == s.id).toList();
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(s.icon, color: Colors.blueAccent, size: 28),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s.title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      Text(s.subtitle, style: const TextStyle(fontSize: 12, color: Colors.grey)),
                    ],
                  ),
                ),
              ],
            ),
            if (s.note != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(s.note!, style: const TextStyle(fontSize: 12, color: Colors.orangeAccent)),
              ),
            const SizedBox(height: 8),
            if (cols.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 4),
                child: Text('No columns yet.', style: TextStyle(color: Colors.grey)),
              ),
            for (final c in cols) _columnRow(c),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _isRecording ? null : () => _addColumn(s),
                icon: const Icon(Icons.add),
                label: const Text('Add Column'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _columnRow(LogColumn c) {
    final units = c.sensor.units;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 240,
            child: TextField(
              controller: c.name,
              enabled: !_isRecording,
              decoration: InputDecoration(
                isDense: true,
                border: const OutlineInputBorder(),
                labelText: 'Column name',
                hintText: c.unit.qName,
              ),
            ),
          ),
          SizedBox(
            width: 200,
            child: DropdownButton<UnitDef>(
              isExpanded: true,
              value: c.unit,
              items: units
                  .map((u) => DropdownMenuItem<UnitDef>(
                        value: u,
                        child: Text('${u.label}  (${u.qName.toLowerCase()})'),
                      ))
                  .toList(),
              selectedItemBuilder: (_) => units
                  .map((u) => Align(alignment: Alignment.centerLeft, child: Text(u.label)))
                  .toList(),
              onChanged: _isRecording
                  ? null
                  : (u) {
                      if (u != null) {
                        setState(() {
                          c.unit = u;
                          _resetPreview();
                        });
                      }
                    },
            ),
          ),
          SizedBox(
            width: 120,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerRight,
              child: Text(
                _fmtLive(c),
                style: const TextStyle(color: Colors.greenAccent, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          IconButton(
            tooltip: 'Remove column',
            icon: const Icon(Icons.close),
            onPressed: _isRecording ? null : () => _removeColumn(c),
          ),
        ],
      ),
    );
  }

  Widget _recordBar() {
    final canExport = !_isRecording && _rows.isNotEmpty;
    // Needs at least one column (from ANY sensor) and data seen at least once.
    // A short dropout no longer greys the button out.
    final canRecord = _isRecording || (_lastPacket != null && _columns.isNotEmpty);

    String hint;
    Color hintColor = Colors.grey;
    if (_isRecording && !_isConnected) {
      hint = 'No data from the ESP32 right now: nothing is recorded until it returns.';
      hintColor = Colors.orangeAccent;
    } else if (!_isRecording && _columns.isEmpty) {
      hint = 'Add at least one column (any sensor) to enable recording.';
    } else if (!_isRecording && _lastPacket == null) {
      hint = 'No ESP32 data yet. Go back and check the connection.';
      hintColor = Colors.orangeAccent;
    } else if (!_isRecording && !_isConnected) {
      hint = 'The ESP32 stopped sending. Nothing is recorded until data returns.';
      hintColor = Colors.orangeAccent;
    } else {
      hint = '${_rows.length} rows recorded';
    }

    return Card(
      color: const Color(0xFF161616),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 12,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                const Text('Sample every'),
                DropdownButton<int>(
                  value: _intervalMs,
                  items: _intervals.entries
                      .map((e) => DropdownMenuItem<int>(value: e.key, child: Text(e.value)))
                      .toList(),
                  onChanged: _isRecording
                      ? null
                      : (v) {
                          if (v != null) {
                            setState(() {
                              _intervalMs = v;
                              _resetPreview();
                            });
                            _syncIntervalNow();
                          }
                        },
                ),
                ElevatedButton.icon(
                  onPressed: canRecord ? _toggleRecording : null,
                  icon: Icon(_isRecording ? Icons.stop : Icons.fiber_manual_record, color: Colors.redAccent),
                  label: Text(_isRecording ? 'Stop Record' : 'Record'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isRecording ? Colors.red.withValues(alpha: 0.2) : null,
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.timer, color: _isRecording ? Colors.redAccent : Colors.grey),
                    const SizedBox(width: 6),
                    Text(
                      _fmtDur(_stopwatch.elapsed),
                      style: const TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.bold,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
                PopupMenuButton<String>(
                  enabled: canExport,
                  tooltip: 'Choose export format',
                  onSelected: _export,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: 'xlsx', child: Text('Excel Workbook (.xlsx)')),
                    PopupMenuItem(value: 'ods', child: Text('LibreOffice Spreadsheet (.ods)')),
                    PopupMenuItem(value: 'csv', child: Text('CSV (.csv)')),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    decoration: BoxDecoration(
                      color: canExport ? Colors.blueGrey.shade700 : Colors.grey.shade800,
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.save_as, color: canExport ? Colors.white : Colors.grey),
                        const SizedBox(width: 8),
                        Text('Export As...', style: TextStyle(color: canExport ? Colors.white : Colors.grey)),
                        Icon(Icons.arrow_drop_down, color: canExport ? Colors.white : Colors.grey),
                      ],
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: (_rows.isNotEmpty && !_isRecording) ? _clearRows : null,
                  icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                  label: const Text('Clear', style: TextStyle(color: Colors.redAccent)),
                ),
              ],
            ),
            const SizedBox(height: 10),
            _intervalStatus(),
            Text(hint, style: TextStyle(color: hintColor)),
          ],
        ),
      ),
    );
  }
}