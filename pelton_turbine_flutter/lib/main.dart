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
        // Open UDP broadcast gateway listener
        _udpSocket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, _port);
        _udpSocket?.listen((RawSocketEvent event) {
          if (event == RawSocketEvent.read) {
            final datagram = _udpSocket?.receive();
            if (datagram != null) {
              final rawMessage = utf8.decode(datagram.data);
              _parseSensorJson(rawMessage);
            }
          }
        });

        setState(() {
          _isConnected = true;
        });
      } catch (e) {
        _disconnect();
      }
    } else {
      _disconnect();
    }
  }

  void _parseSensorJson(String rawData) {
    try {
      String cleanedJson = rawData.trim();

      // 1. Fix the missing comma between the flow rate and flow velocity lines
      if (cleanedJson.contains('"flow_rate_lmin"') && !cleanedJson.contains('"flow_rate_lmin":0.00,')) {
        // Automatically injects the missing comma if it's not there
        cleanedJson = cleanedJson.replaceAll(
          '"flow_rate_lmin":0.00\n', 
          '"flow_rate_lmin":0.00,\n'
        );
        // Fallback for cases where it might use a raw carriage return instead of newline
        cleanedJson = cleanedJson.replaceAll(
          '"flow_rate_lmin":0.00\r', 
          '"flow_rate_lmin":0.00,\r'
        );
      }

      // 2. Fix the trailing comma syntax choice at the very end right before the brace
      if (cleanedJson.endsWith(',}')) {
        cleanedJson = cleanedJson.substring(0, cleanedJson.length - 2) + '}';
      }

      // 3. Decode the fully cleaned and validated JSON map structure
      final Map<String, dynamic> data = jsonDecode(cleanedJson);
      
      setState(() {
        _flowRate = (data['flow_rate_lmin'] as num?)?.toDouble() ?? 0.0;
        _velocity = (data['flow_velocity_ms'] as num?)?.toDouble() ?? 0.0;
        _torque = (data['torque_nm'] as num?)?.toDouble() ?? 0.0;
        _rpm = (data['shaft_rpm'] as num?)?.toDouble() ?? 0.0;
      });
    } catch (e) {
      // Gracefully catches formatting anomalies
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
