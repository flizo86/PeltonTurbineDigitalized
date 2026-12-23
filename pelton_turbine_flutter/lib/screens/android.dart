import 'package:flutter/material.dart';

import '../services/esp32_service.dart';

class AndroidDashboard extends StatefulWidget {
  const AndroidDashboard({super.key});

  @override
  State<AndroidDashboard> createState() =>
      _AndroidDashboardState();
}

class _AndroidDashboardState extends State<AndroidDashboard> {
  int _selectedPage = 0;

    final Esp32Service _esp32 = Esp32Service();

    final Map<String, double> _live = {};

    bool _connected = false;
    String _connectionStatus = 'Waiting for ESP32...';
    DateTime? _lastPacket;

    final List<String> _titles = [
    'Dashboard',
    'Calibration',
    'Recording',
    'Connection',
  ];

@override
void initState() {
  super.initState();
  _connectEsp32();
}

Future<void> _connectEsp32() async {
  try {
    await _esp32.connect(
      onMessage: (message) {
        final readings = Esp32Service.parseSensorData(message);

        if (readings.isEmpty || !mounted) return;

        setState(() {
          _live.addAll(readings);
          _lastPacket = DateTime.now();
          _connected = true;
          _connectionStatus = 'Receiving ESP32 data';
        });
      },
    );
  } catch (e) {
    if (!mounted) return;

    setState(() {
      _connected = false;
      _connectionStatus = 'Connection failed: $e';
    });
  }
}

@override
void dispose() {
  _esp32.disconnect();
  super.dispose();
}

String _reading(String key) {
  final value = _live[key];

  if (!_connected || value == null) {
    return '--';
  }

  return value.toStringAsFixed(3);
}

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_titles[_selectedPage]),
        centerTitle: false,
      ),

      body: SafeArea(
        child: IndexedStack(
          index: _selectedPage,
          children: [
            _dashboardPage(),
            _calibrationPage(),
            _recordingPage(),
            _connectionPage(),
          ],
        ),
      ),

      bottomNavigationBar: NavigationBar(
        selectedIndex: _selectedPage,

        onDestinationSelected: (index) {
          setState(() {
            _selectedPage = index;
          });
        },

        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard),
            label: 'Dashboard',
          ),

          NavigationDestination(
            icon: Icon(Icons.tune),
            label: 'Calibration',
          ),

          NavigationDestination(
            icon: Icon(Icons.table_chart_outlined),
            label: 'Recording',
          ),

          NavigationDestination(
            icon: Icon(Icons.wifi),
            label: 'Connection',
          ),
        ],
      ),
    );
  }

  Widget _dashboardPage() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        const Text(
          'Pelton Turbine Monitoring',
          style: TextStyle(
            fontSize: 22,
            fontWeight: FontWeight.bold,
          ),
        ),

        const SizedBox(height: 16),

        _sensorCard('Flow Rate', '--', 'L/min'),
        _sensorCard('Flow Velocity', '--', 'm/s'),
        _sensorCard('Shaft Speed', '--', 'RPM'),
        _sensorCard('Load Cell 1', '--', 'N'),
        _sensorCard('Load Cell 2', '--', 'N'),
        _sensorCard('Torque', '--', 'Nm'),
      ],
    );
  }

  Widget _sensorCard(
    String title,
    String value,
    String unit,
  ) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),

      child: Padding(
        padding: const EdgeInsets.all(20),

        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: Colors.grey,
                fontSize: 14,
              ),
            ),

            const SizedBox(height: 8),

            Text(
              '$value $unit',
              style: const TextStyle(
                fontSize: 28,
                fontWeight: FontWeight.bold,
                color: Colors.greenAccent,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _calibrationPage() {
    return const Center(
      child: Text('Torque Calibration'),
    );
  }

  Widget _recordingPage() {
    return const Center(
      child: Text('Data Recording'),
    );
  }

  Widget _connectionPage() {
    return const Center(
      child: Text('ESP32 Wi-Fi Connection'),
    );
  }
}