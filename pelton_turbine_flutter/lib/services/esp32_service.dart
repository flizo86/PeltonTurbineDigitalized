import 'dart:convert';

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
}