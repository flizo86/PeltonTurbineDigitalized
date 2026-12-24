import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:easybis_usb_serial/easybis_usb_serial.dart';

/// Android USB host connection for the ESP32-WROOM CH340 (1A86:7523).
class AndroidUsbService {
  static const int vendorId = 0x1a86;
  static const int productId = 0x7523;
  UsbPort? _port;
  StreamSubscription<Uint8List>? _subscription;
  String _pending = '';
  bool get isOpen => _port != null;

  Future<List<UsbDevice>> devices() async {
    final all = await UsbSerial.listDevices();
    return all.where((d) => d.vid == vendorId && d.pid == productId).toList();
  }

  Future<void> connect({required void Function(String) onLine,
      required void Function() onDisconnected}) async {
    await disconnect();
    final found = await devices();
    if (found.isEmpty) throw StateError('CH340 (1A86:7523) not detected. Check USB-C OTG and cable.');
    final port = await found.first.create();
    if (port == null) throw StateError('Could not create CH340 serial port');
    if (!await port.open()) throw StateError('USB permission denied or port could not open');
    _port = port;
    await port.setPortParameters(115200, UsbPort.DATABITS_8,
        UsbPort.STOPBITS_1, UsbPort.PARITY_NONE);
    // CH340 generally does not need hardware flow control.
    await port.setFlowControl(UsbPort.FLOW_CONTROL_OFF);
    _pending = '';
    _subscription = port.inputStream?.listen((bytes) {
      _pending += utf8.decode(bytes, allowMalformed: true);
      // Serial chunks are arbitrary; deliver only complete lines.
      while (true) {
        final i = _pending.indexOf('\n');
        if (i < 0) break;
        final line = _pending.substring(0, i).trim();
        _pending = _pending.substring(i + 1);
        if (line.isNotEmpty) onLine(line);
      }
      if (_pending.length > 8192) _pending = '';
    }, onDone: onDisconnected, onError: (_) => onDisconnected(), cancelOnError: true);
  }

  Future<void> writeLine(String command) async {
    final port = _port;
    if (port == null) throw StateError('USB not connected');
    await port.write(Uint8List.fromList(utf8.encode('$command\n')));
  }

  Future<void> disconnect() async {
    final sub = _subscription;
    final port = _port;
    _subscription = null;
    _port = null;
    await sub?.cancel();
    await port?.close();
    _pending = '';
  }
}
