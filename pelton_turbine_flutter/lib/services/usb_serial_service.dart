import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter_libserialport/flutter_libserialport.dart';

class UsbSerialService {
  static const int baudRate = 115200;
  static const Duration stallAfter = Duration(seconds: 5);
  static const int maxAttempts = 5;

  final void Function(String line) onLine;
  final void Function(List<String> ports)? onPortsChanged;
  final void Function(String message)? onError;
  final void Function(String message)? onDisconnected;
  final void Function(int attempt, int maxAttempts)? onAttemptChanged;

  UsbSerialService({
    required this.onLine,
    this.onPortsChanged,
    this.onError,
    this.onDisconnected,
    this.onAttemptChanged,
  });

  List<String> _ports = [];
  String? _selectedPort;
  SerialPort? _port;
  SerialPortReader? _reader;
  StreamSubscription<String>? _sub;
  Timer? _watchdog;

  bool _busy = false;
  bool _disposed = false;
  bool _autoReconnect = false;
  int _attempts = 0;
  String? _openPortName;
  DateTime? _openedAt;
  DateTime? _lastDataAt;
  DateTime _nextTry = DateTime.fromMillisecondsSinceEpoch(0);

  List<String> get ports => List.unmodifiable(_ports);
  String? get selectedPort => _selectedPort;
  bool get isOpen => _port != null;
  bool get isBusy => _busy;
  int get attempts => _attempts;

  void startWatchdog() {
    _watchdog?.cancel();
    refreshPorts();
    _watchdog = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_tick());
    });
  }

  void selectPort(String? portName) {
    if (_port != null) return;
    _selectedPort = portName;
  }

  void refreshPorts() {
    try {
      final found = List<String>.from(SerialPort.availablePorts)..sort();
      final changed = found.join(',') != _ports.join(',');
      _ports = found;
      if (_port == null && !found.contains(_selectedPort)) {
        _selectedPort = found.isEmpty ? null : found.first;
      }
      if (changed) {
        onPortsChanged?.call(ports);
      }
    } catch (e) {
      onError?.call('Could not list serial ports: $e');
    }
  }

  void notifyDataReceived() {
    _lastDataAt = DateTime.now();
    _attempts = 0;
    onAttemptChanged?.call(0, maxAttempts);
  }

  void writeLine(String command) {
    final port = _port;
    if (port == null || !port.isOpen) {
      throw StateError('USB not connected');
    }
    final bytes = Uint8List.fromList(utf8.encode('$command\n'));
    if (port.write(bytes) != bytes.length) {
      throw StateError('USB write failed');
    }
  }

  Future<void> connect({bool auto = false}) async {
    final name = _selectedPort;
    if (name == null || _busy || _disposed) return;

    _busy = true;
    if (!auto) {
      _attempts = 0;
      _autoReconnect = true;
      onAttemptChanged?.call(0, maxAttempts);
    }

    await _closePortOnly();

    if (auto) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }

    SerialPort? port;
    try {
      port = SerialPort(name);
      if (!port.openReadWrite()) {
        throw Exception('${SerialPort.lastError}');
      }

      // Keep DTR/RTS off so ESP32 EN/GPIO0 are not toggled on open.
      final cfg = SerialPortConfig()
        ..baudRate = baudRate
        ..bits = 8
        ..parity = SerialPortParity.none
        ..stopBits = 1
        ..rts = SerialPortRts.off
        ..dtr = SerialPortDtr.off;
      port.config = cfg;
      cfg.dispose();

      final reader = SerialPortReader(port);
      final openedPort = port;
      _port = port;
      _reader = reader;
      _openPortName = name;
      _openedAt = DateTime.now();

      _sub = reader.stream
          .cast<List<int>>()
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(
            onLine,
            onError: (Object e) {
              if (!_disposed && identical(_port, openedPort)) {
                onError?.call('Serial error: $e');
              }
            },
            onDone: () {
              if (!_disposed && identical(_port, openedPort)) {
                onDisconnected?.call(
                  'Serial port closed. Was the USB cable unplugged?',
                );
              }
            },
          );
    } catch (e) {
      try {
        port?.dispose();
      } catch (_) {}
      _port = null;
      _reader = null;
      _openPortName = null;
      _openedAt = null;
      _nextTry = DateTime.now().add(const Duration(seconds: 2));

      var msg = '$e'.replaceFirst('Exception: ', '');
      msg +=
          '\nTip: close any other program using this port (PlatformIO / Arduino serial monitor).';
      if (Platform.isLinux && msg.toLowerCase().contains('permission')) {
        msg +=
            '\nOn Linux add yourself to the group that owns the port (check with ls -l), then log out and back in.';
        _autoReconnect = false;
      }
      if (!_disposed) {
        onError?.call(msg);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> disconnect() async {
    _autoReconnect = false;
    _attempts = 0;
    onAttemptChanged?.call(0, maxAttempts);
    await _closePortOnly();
  }

  Future<void> dispose() async {
    _disposed = true;
    _watchdog?.cancel();
    _watchdog = null;
    await _closePortOnly();
  }

  Future<void> _tick() async {
    if (_disposed || _busy) return;

    List<String> found;
    try {
      found = List<String>.from(SerialPort.availablePorts)..sort();
    } catch (_) {
      return;
    }

    if (found.join(',') != _ports.join(',')) {
      _ports = found;
      if (_port == null && !found.contains(_selectedPort)) {
        _selectedPort = found.isEmpty ? null : found.first;
      }
      onPortsChanged?.call(ports);
    }

    // Cable unplugged while open: release immediately so OS reuses the name.
    if (_port != null && _openPortName != null && !found.contains(_openPortName)) {
      await _closePortOnly();
      if (!_disposed) {
        onDisconnected?.call(
          'USB cable unplugged. Plug it back in and the app reconnects by itself.',
        );
      }
      return;
    }

    // Open but silent: retry up to maxAttempts.
    if (_port != null && _openedAt != null) {
      final opened = _openedAt!;
      final lastSign =
          (_lastDataAt != null && _lastDataAt!.isAfter(opened))
              ? _lastDataAt!
              : opened;
      if (DateTime.now().difference(lastSign) > stallAfter) {
        if (_attempts < maxAttempts) {
          _attempts++;
          onAttemptChanged?.call(_attempts, maxAttempts);
          await connect(auto: true);
        } else if (!_disposed) {
          onError?.call(
            'The port opens but no data arrives after $maxAttempts tries. '
            'Press RST on the ESP32, or try another cable or USB port.',
          );
        }
      }
      return;
    }

    // Auto-reconnect after manual Connect.
    if (_port == null &&
        _autoReconnect &&
        _selectedPort != null &&
        found.contains(_selectedPort) &&
        DateTime.now().isAfter(_nextTry)) {
      await connect(auto: true);
    }
  }

  Future<void> _closePortOnly() async {
    final sub = _sub;
    final reader = _reader;
    final port = _port;

    _sub = null;
    _reader = null;
    _port = null;
    _openPortName = null;
    _openedAt = null;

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
}
