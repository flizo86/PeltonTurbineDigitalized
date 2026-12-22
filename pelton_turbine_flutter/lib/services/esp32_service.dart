import 'dart:async';
import 'dart:convert';
import 'dart:io';

class Esp32Service {
  // Converts ESP32 JSON into sensor readings.
  static Map<String, double> parseSensorData(String rawData) {
    final Map<String, double> readings = {};

    try {
      final decoded = jsonDecode(rawData);

      if (decoded is! Map<String, dynamic>) {
        return readings;
      }

      void addReading(String esp32Key, String flutterKey) {
        final value = decoded[esp32Key];

        if (value is num) {
          final number = value.toDouble();

          if (number.isFinite) {
            readings[flutterKey] = number;
          }
        }
      }

      addReading('flow_rate_lmin', 'flow_rate');
      addReading('flow_velocity_ms', 'velocity');
      addReading('shaft_rpm', 'rpm');
      addReading('force1_n', 'force1');
      addReading('force2_n', 'force2');
      addReading('torque_nm', 'torque');

    } catch (_) {
      // Ignore malformed JSON packets.
    }

    return readings;
  }

  static const int port = 5001;
  static const String esp32Address = '192.168.4.1';

  RawDatagramSocket? _socket;
  StreamSubscription<RawSocketEvent>? _subscription;

  bool get isOpen => _socket != null;

  Future<void> connect({
    required void Function(String) onMessage,
  }) async {
    await disconnect();

    final socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      port,
      reuseAddress: true,
    );

    _socket = socket;

    _subscription = socket.listen((event) {
      if (event != RawSocketEvent.read) return;

      Datagram? packet = socket.receive();

      while (packet != null) {
        final message = utf8.decode(
          packet.data,
          allowMalformed: true,
        );

        onMessage(message);

        packet = socket.receive();
      }
    });
  }

  void sendCommand(String command) {
    final socket = _socket;

    if (socket == null) {
      throw StateError('ESP32 Wi-Fi connection is not open');
    }

    final bytes = utf8.encode(command);

    final sent = socket.send(
      bytes,
      InternetAddress(esp32Address),
      port,
    );

    if (sent != bytes.length) {
      throw StateError('Could not send ESP32 command');
    }
  }

  Future<void> disconnect() async {
    final subscription = _subscription;
    final socket = _socket;

    _subscription = null;
    _socket = null;

    await subscription?.cancel();
    socket?.close();
  }
}