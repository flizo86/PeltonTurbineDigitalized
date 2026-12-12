import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';

void main() {
  runApp(const PeltonDashboardApp());
}

class PeltonDashboardApp extends StatelessWidget {
  const PeltonDashboardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Pelton Turbine Rig Dashboard',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF121212),
        cardTheme: const CardThemeData(
          color: Color(0xFF1E1E1E),
        ),
      ),
      home: const DashboardScreen(),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  bool _isConnected = false;
  RawDatagramSocket? _udpSocket;

  // Live fields matching the ESP32 data packet profile
  double _rpm = 0.0;
  double _flowRate = 0.0;
  double _velocity = 0.0;
  double _torque = 0.0;

  final int _port = 5001; 

  void _toggleConnection() async {
    if (!_isConnected) {
      try {
        _udpSocket = await RawDatagramSocket.bind(
          InternetAddress.anyIPv4,
          _port,
          reuseAddress: true,
        );
        _udpSocket!.listen((RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            final datagram = _udpSocket?.receive();
            if (datagram != null) {
              _parseSensorJson(utf8.decode(datagram.data));
            }
          }
        });
        setState(() => _isConnected = true);
      } catch (e) {
        debugPrint('UDP bind failed: $e');   // don't swallow errors
        _disconnect();
      }
    } else {
      _disconnect();
    }
  }

  void _parseSensorJson(String rawData) {
    try {
      // Clean up whitespace frames
      final cleanText = rawData.trim();

      // Use a simple, robust regular expression to find numbers next to our sensor keys
      final flowMatch     = RegExp(r'"flow_rate_lmin":\s*([0-9.]+)').firstMatch(cleanText);
      final velocityMatch = RegExp(r'"flow_velocity_ms":\s*([0-9.]+)').firstMatch(cleanText);
      final torqueMatch   = RegExp(r'"torque_nm":\s*([0-9.]+)').firstMatch(cleanText);
      final rpmMatch      = RegExp(r'"shaft_rpm":\s*([0-9.]+)').firstMatch(cleanText);

      setState(() {
        if (flowMatch != null) {
          _flowRate = double.tryParse(flowMatch.group(1)!) ?? 0.0;
        }
        if (velocityMatch != null) {
          _velocity = double.tryParse(velocityMatch.group(1)!) ?? 0.0;
        }
        if (torqueMatch != null) {
          _torque = double.tryParse(torqueMatch.group(1)!) ?? 0.0;
        }
        if (rpmMatch != null) {
          _rpm = double.tryParse(rpmMatch.group(1)!) ?? 0.0;
        }
      });
    } catch (e) {
      // Prevent the application interface from crashing over incomplete network frames
    }
  }

  void _disconnect() {
    setState(() {
      _isConnected = false;
      _udpSocket?.close();
      _rpm = 0.0;
      _flowRate = 0.0;
      _velocity = 0.0;
      _torque = 0.0;
    });
  }

  @override
  void dispose() {
    _udpSocket?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pelton Turbine Digitalization Dashboard'),
        backgroundColor: const Color(0xFF1A1A1A),
        actions: [
          IconButton(
            icon: Icon(Icons.refresh, color: _isConnected ? Colors.greenAccent : Colors.grey),
            onPressed: _isConnected ? null : _toggleConnection, 
          ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Card(
              child: ListTile(
                leading: Icon(
                  Icons.circle, 
                  color: _isConnected ? Colors.greenAccent : Colors.redAccent
                ),
                title: const Text('ESP32 UDP Stream Status'),
                subtitle: Text(_isConnected 
                  ? 'Listening - Bound to UDP Port $_port' 
                  : 'Disconnected - Connect to \"PeltonTurbineESP32\" Wi-Fi first'),
                trailing: ElevatedButton(
                  onPressed: _toggleConnection,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isConnected ? Colors.redAccent.withOpacity(0.2) : null,
                  ),
                  child: Text(_isConnected ? 'Disconnect' : 'Connect'),
                ),
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              'Real-Time Telemetry Readouts',
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: GridView.count(
                crossAxisCount: 4,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
                childAspectRatio: 1.1,
                children: [
                  _buildTelemetryCard('Water Flow Rate', _flowRate.toStringAsFixed(2), 'L/min', Icons.water_drop),
                  _buildTelemetryCard('Flow Velocity', _velocity.toStringAsFixed(2), 'm/s', Icons.speed),
                  _buildTelemetryCard('Shaft Speed', _rpm.toStringAsFixed(1), 'RPM', Icons.autorenew),
                  _buildTelemetryCard('Torque Output', _torque.toStringAsFixed(2), 'Nm', Icons.bolt),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTelemetryCard(String title, String value, String unit, IconData icon) {
    return Card(
      elevation: 4,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 40, color: Colors.blueAccent),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 16, color: Colors.grey)),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text(value, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
                const SizedBox(width: 4),
                Text(unit, style: const TextStyle(fontSize: 16, color: Colors.grey)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
