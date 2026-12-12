import 'dart:convert';
import 'dart:io';
import 'dart:typed_data'; // <--- ADD THIS SYSTEM IMPORT
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:archive/archive.dart';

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

  // --- RECORDING ENGINE STATES ---
  bool _isRecording = false;
  final List<Map<String, dynamic>> _sessionCache = [];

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
        debugPrint('UDP bind failed: $e');   
        _disconnect();
      }
    } else {
      _disconnect();
    }
  }

  int _lastLoggedSecond = -1;

  void _parseSensorJson(String rawData) {
    try {
      final cleanText = rawData.trim();

      final flowMatch     = RegExp(r'"flow_rate_lmin":\s*([0-9.]+)').firstMatch(cleanText);
      final velocityMatch = RegExp(r'"flow_velocity_ms":\s*([0-9.]+)').firstMatch(cleanText);
      final torqueMatch   = RegExp(r'"torque_nm":\s*([0-9.]+)').firstMatch(cleanText);
      final rpmMatch      = RegExp(r'"shaft_rpm":\s*([0-9.]+)').firstMatch(cleanText);

      final now = DateTime.now();

      setState(() {
        if (flowMatch != null) _flowRate = double.tryParse(flowMatch.group(1)!) ?? 0.0;
        if (velocityMatch != null) _velocity = double.tryParse(velocityMatch.group(1)!) ?? 0.0;
        if (torqueMatch != null) _torque = double.tryParse(torqueMatch.group(1)!) ?? 0.0;
        if (rpmMatch != null) _rpm = double.tryParse(rpmMatch.group(1)!) ?? 0.0;

        // Throttling Layer: Only commit to the cache list if a new second has occurred
        if (_isRecording && now.second != _lastLoggedSecond) {
          _lastLoggedSecond = now.second;
          _sessionCache.add({
            'timestamp': now.toIso8601String(),
            'flow_rate': _flowRate,
            'velocity': _velocity,
            'torque': _torque,
            'rpm': _rpm,
          });
        }
      });
    } catch (e) {
      // Prevent UI crash
    }
  }

  void _toggleRecording() {
    setState(() {
      _isRecording = !_isRecording;
    });
  }

  void _exportSpreadsheet() async {
    if (_sessionCache.isEmpty) return;

    String? outputFile = await FilePicker.platform.saveFile(
      dialogTitle: 'Export Telemetry Log Spreadsheet',
      fileName: 'pelton_run_${DateTime.now().millisecondsSinceEpoch}.ods',
      type: FileType.custom,
      allowedExtensions: ['ods', 'csv'],
    );

    if (outputFile == null) return;

    Uint8List finalBytes;

    if (outputFile.toLowerCase().endsWith('.csv')) {
      StringBuffer csvBuffer = StringBuffer();
      csvBuffer.writeln('Timestamp,Flow Rate (L/min),Flow Velocity (m/s),Torque (Nm),Shaft Speed (RPM)');
      for (var row in _sessionCache) {
        csvBuffer.writeln('${row['timestamp']},${row['flow_rate']},${row['velocity']},${row['torque']},${row['rpm']}');
      }
      finalBytes = Uint8List.fromList(utf8.encode(csvBuffer.toString()));
    } else {
      if (!outputFile.toLowerCase().endsWith('.ods')) {
        outputFile += '.ods';
      }

      // --- COMPILE A GENUINE OPEN DOCUMENT SPREADSHEET ZIP ARCHIVE ---
      final archive = Archive();

      // File A: Define content payload schema parameters
      final contentXml = '''<?xml version="1.0" encoding="UTF-8"?>
<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0" office:version="1.2">
  <office:body>
    <office:spreadsheet>
      <table:table table:name="Telemetry Log">
        <table:table-row>
          <table:table-cell office:value-type="string"><text:p>Timestamp</text:p></table:table-cell>
          <table:table-cell office:value-type="string"><text:p>Flow Rate (L/min)</text:p></table:table-cell>
          <table:table-cell office:value-type="string"><text:p>Flow Velocity (m/s)</text:p></table:table-cell>
          <table:table-cell office:value-type="string"><text:p>Torque (Nm)</text:p></table:table-cell>
          <table:table-cell office:value-type="string"><text:p>Shaft Speed (RPM)</text:p></table:table-cell>
        </table:table-row>
        ${_sessionCache.map((row) => '''
        <table:table-row>
          <table:table-cell office:value-type="string"><text:p>${row['timestamp']}</text:p></table:table-cell>
          <table:table-cell office:value="${row['flow_rate']}" office:value-type="float"><text:p>${row['flow_rate']}</text:p></table:table-cell>
          <table:table-cell office:value="${row['velocity']}" office:value-type="float"><text:p>${row['velocity']}</text:p></table:table-cell>
          <table:table-cell office:value="${row['torque']}" office:value-type="float"><text:p>${row['torque']}</text:p></table:table-cell>
          <table:table-cell office:value="${row['rpm']}" office:value-type="float"><text:p>${row['rpm']}</text:p></table:table-cell>
        </table:table-row>''').join('')}
      </table:table>
    </office:spreadsheet>
  </office:body>
</office:document-content>''';

      // File B: Add standard system manifest tracking entries
      final manifestXml = '''<?xml version="1.0" encoding="UTF-8"?>
<manifest:manifest xmlns:manifest="urn:oasis:names:tc:opendocument:xmlns:manifest:1.0" manifest:version="1.2">
  <manifest:file-entry manifest:full-path="/" manifest:media-type="application/vnd.oasis:opendocument.spreadsheet"/>
  <manifest:file-entry manifest:full-path="content.xml" manifest:media-type="text/xml"/>
</manifest:manifest>''';

      // Package everything into the internal zip folder parameters
      archive.addFile(ArchiveFile('mimetype', 38, utf8.encode('application/vnd.oasis:opendocument.spreadsheet')));
      archive.addFile(ArchiveFile('content.xml', contentXml.length, utf8.encode(contentXml)));
      archive.addFile(ArchiveFile('META-INF/manifest.xml', manifestXml.length, utf8.encode(manifestXml)));

      finalBytes = Uint8List.fromList(ZipEncoder().encode(archive)!);
    }

    try {
      await File(outputFile).writeAsBytes(finalBytes);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Spreadsheet saved successfully!'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Error writing file: $e'), backgroundColor: Colors.redAccent),
        );
      }
    }
  }

  void _clearCache() {
    setState(() {
      _sessionCache.clear();
    });
  }

  void _disconnect() {
    setState(() {
      _isConnected = false;
      _isRecording = false;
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
            const SizedBox(height: 12),
            
            // --- DATA RECORDER COMMAND COCKPIT PANEL ---
            Card(
              color: const Color(0xFF161616),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                child: Row(
                  children: [
                    Icon(
                      _isRecording ? Icons.fiber_manual_record : Icons.radio_button_off,
                      color: _isRecording ? Colors.redAccent : Colors.grey,
                    ),
                    const SizedBox(width: 12),
                    Text(
                      'Data Logger Cache: ${_sessionCache.length} frames recorded',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    const Spacer(),
                    // Clean single button layout that opens the system Save As window
                    // INSERT THIS RECORD BUTTON RIGHT HERE:
                    ElevatedButton.icon(
                      onPressed: _isConnected ? _toggleRecording : null,
                      icon: Icon(_isRecording ? Icons.stop : Icons.fiber_manual_record),
                      label: Text(_isRecording ? 'Stop Logging' : 'Start Record'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isRecording ? Colors.red.withOpacity(0.2) : null,
                      ),
                    ),
                    const SizedBox(width: 12), // Spacing helper
                    ElevatedButton.icon(
                      onPressed: (!_isRecording && _sessionCache.isNotEmpty) ? _exportSpreadsheet : null,
                      icon: const Icon(Icons.save_as),
                      label: const Text('Export Spreadsheet'),
                    ),
                    const SizedBox(width: 12),
                    TextButton.icon(
                      onPressed: _sessionCache.isNotEmpty ? _clearCache : null,
                      icon: const Icon(Icons.delete_forever, color: Colors.redAccent),
                      label: const Text('Clear', style: TextStyle(color: Colors.redAccent)),
                    ),
                  ],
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
