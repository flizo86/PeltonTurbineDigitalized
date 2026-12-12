import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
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
  Timer? _recordTimer;
  DateTime? _firstSampleTime;

  static const List<String> _headers = [
    'Timestamp',
    'Elapsed (s)',
    'Flow Rate (L/min)',
    'Flow Velocity (m/s)',
    'Torque (Nm)',
    'Shaft Speed (RPM)',
  ];

  // ---------------------------------------------------------------- UDP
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

  void _parseSensorJson(String rawData) {
    try {
      final cleanText = rawData.trim();

      final flowMatch = RegExp(r'"flow_rate_lmin":\s*([0-9.]+)').firstMatch(cleanText);
      final velocityMatch = RegExp(r'"flow_velocity_ms":\s*([0-9.]+)').firstMatch(cleanText);
      final torqueMatch = RegExp(r'"torque_nm":\s*([0-9.]+)').firstMatch(cleanText);
      final rpmMatch = RegExp(r'"shaft_rpm":\s*([0-9.]+)').firstMatch(cleanText);

      // Only updates the live readouts. Logging is handled by its own timer.
      setState(() {
        if (flowMatch != null) _flowRate = double.tryParse(flowMatch.group(1)!) ?? 0.0;
        if (velocityMatch != null) _velocity = double.tryParse(velocityMatch.group(1)!) ?? 0.0;
        if (torqueMatch != null) _torque = double.tryParse(torqueMatch.group(1)!) ?? 0.0;
        if (rpmMatch != null) _rpm = double.tryParse(rpmMatch.group(1)!) ?? 0.0;
      });
    } catch (e) {
      // Prevent UI crash on incomplete frames
    }
  }

  // ---------------------------------------------------------- RECORDING
  // A fixed 1 s timer samples the latest values, so every row is exactly
  // one second apart no matter when the Wi-Fi packets arrive.
  void _toggleRecording() {
    if (_isRecording) {
      _stopRecording();
    } else {
      _startRecording();
    }
  }

  void _startRecording() {
    setState(() => _isRecording = true);
    _takeSample(); // first row immediately
    _recordTimer = Timer.periodic(const Duration(seconds: 1), (_) => _takeSample());
  }

  void _stopRecording() {
    _recordTimer?.cancel();
    _recordTimer = null;
    if (mounted) setState(() => _isRecording = false);
  }

  void _takeSample() {
    final now = DateTime.now();
    _firstSampleTime ??= DateTime(now.year, now.month, now.day, now.hour, now.minute, now.second);
    final n = _sessionCache.length; // row index = whole seconds since the first row
    final t = _firstSampleTime!.add(Duration(seconds: n));
    setState(() {
      _sessionCache.add({
        'timestamp': _fmt(t),
        'elapsed': n,
        'flow_rate': _flowRate,
        'velocity': _velocity,
        'torque': _torque,
        'rpm': _rpm,
      });
    });
  }

  void _clearCache() {
    setState(() {
      _sessionCache.clear();
      _firstSampleTime = null;
    });
  }

  String _p2(int v) => v.toString().padLeft(2, '0');

  String _fmt(DateTime d) =>
      '${d.year}-${_p2(d.month)}-${_p2(d.day)} ${_p2(d.hour)}:${_p2(d.minute)}:${_p2(d.second)}';

  // ------------------------------------------------------------- EXPORT
  Uint8List _buildCsv() {
    final sb = StringBuffer();
    sb.writeln(_headers.join(','));
    for (final r in _sessionCache) {
      sb.writeln('${r['timestamp']},${r['elapsed']},${r['flow_rate']},'
          '${r['velocity']},${r['torque']},${r['rpm']}');
    }
    return Uint8List.fromList(utf8.encode(sb.toString()));
  }

  Uint8List _buildXlsx() {
    // Hand-built .xlsx (a zip of XML files), so no extra package is needed.
    const cols = ['A', 'B', 'C', 'D', 'E', 'F'];
    String sCell(String ref, String v, [int style = 0]) =>
        '<c r="$ref" t="inlineStr" s="$style"><is><t>${_xmlEscape(v)}</t></is></c>';
    String nCell(String ref, num v) => '<c r="$ref"><v>$v</v></c>';

    final rows = StringBuffer('<row r="1">');
    for (var i = 0; i < _headers.length; i++) {
      rows.write(sCell('${cols[i]}1', _headers[i], 1)); // style 1 = bold
    }
    rows.write('</row>');
    for (var i = 0; i < _sessionCache.length; i++) {
      final r = _sessionCache[i];
      final n = i + 2;
      rows.write('<row r="$n">'
          '${sCell('A$n', r['timestamp'] as String)}'
          '${nCell('B$n', r['elapsed'] as int)}'
          '${nCell('C$n', r['flow_rate'] as double)}'
          '${nCell('D$n', r['velocity'] as double)}'
          '${nCell('E$n', r['torque'] as double)}'
          '${nCell('F$n', r['rpm'] as double)}'
          '</row>');
    }

    const xmlHead = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>';
    final sheetXml = '$xmlHead<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
        '<cols><col min="1" max="1" width="22" customWidth="1"/>'
        '<col min="2" max="6" width="20" customWidth="1"/></cols>'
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

  String _xmlEscape(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');

  Uint8List _buildOds() {
    const mime = 'application/vnd.oasis.opendocument.spreadsheet'; // dot, not colon!

    String strCell(String v) =>
        '<table:table-cell office:value-type="string"><text:p>${_xmlEscape(v)}</text:p></table:table-cell>';
    String numCell(num v) =>
        '<table:table-cell office:value-type="float" office:value="$v"><text:p>$v</text:p></table:table-cell>';

    final rows = StringBuffer();
    rows.write('<table:table-row>${_headers.map(strCell).join()}</table:table-row>');
    for (final r in _sessionCache) {
      rows.write('<table:table-row>'
          '${strCell(r['timestamp'] as String)}'
          '${numCell(r['elapsed'] as int)}'
          '${numCell(r['flow_rate'] as double)}'
          '${numCell(r['velocity'] as double)}'
          '${numCell(r['torque'] as double)}'
          '${numCell(r['rpm'] as double)}'
          '</table:table-row>');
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

    // Use real byte lengths (not string lengths); 'mimetype' must be the first entry.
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
    if (_sessionCache.isEmpty) return;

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
      if (!outputFile.toLowerCase().endsWith('.$ext')) {
        outputFile += '.$ext';
      }

      await File(outputFile).writeAsBytes(bytes);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Saved ${_sessionCache.length} rows to $outputFile'), backgroundColor: Colors.green),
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

  // --------------------------------------------------------- LIFECYCLE
  void _disconnect() {
    _recordTimer?.cancel();
    _recordTimer = null;
    _udpSocket?.close();
    if (!mounted) return;
    setState(() {
      _isConnected = false;
      _isRecording = false;
      _rpm = 0.0;
      _flowRate = 0.0;
      _velocity = 0.0;
      _torque = 0.0;
    });
  }

  @override
  void dispose() {
    _recordTimer?.cancel();
    _udpSocket?.close();
    super.dispose();
  }

  // ---------------------------------------------------------------- UI
  @override
  Widget build(BuildContext context) {
    final canExport = !_isRecording && _sessionCache.isNotEmpty;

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
      // Scrollable body: resizing the window can never cause an overflow.
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Card(
              child: ListTile(
                leading: Icon(
                  Icons.circle,
                  color: _isConnected ? Colors.greenAccent : Colors.redAccent,
                ),
                title: const Text('ESP32 UDP Stream Status'),
                subtitle: Text(_isConnected
                    ? 'Listening - Bound to UDP Port $_port'
                    : 'Disconnected - Connect to "PeltonTurbineESP32" Wi-Fi first'),
                trailing: ElevatedButton(
                  onPressed: _toggleConnection,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _isConnected ? Colors.redAccent.withValues(alpha: 0.2) : null,
                  ),
                  child: Text(_isConnected ? 'Disconnect' : 'Connect'),
                ),
              ),
            ),
            const SizedBox(height: 12),

            // --- DATA RECORDER PANEL (Wrap = buttons flow onto a new line when narrow) ---
            Card(
              color: const Color(0xFF161616),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16.0, vertical: 12.0),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Icon(
                      _isRecording ? Icons.fiber_manual_record : Icons.radio_button_off,
                      color: _isRecording ? Colors.redAccent : Colors.grey,
                    ),
                    Text(
                      'Data Logger Cache: ${_sessionCache.length} rows recorded',
                      style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                    ElevatedButton.icon(
                      onPressed: _isConnected ? _toggleRecording : null,
                      icon: Icon(_isRecording ? Icons.stop : Icons.fiber_manual_record),
                      label: Text(_isRecording ? 'Stop Logging' : 'Start Record'),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isRecording ? Colors.red.withValues(alpha: 0.2) : null,
                      ),
                    ),
                    // Format picker: choose the file type, then the save dialog opens.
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
                            Text(
                              'Export As...',
                              style: TextStyle(color: canExport ? Colors.white : Colors.grey),
                            ),
                            Icon(Icons.arrow_drop_down, color: canExport ? Colors.white : Colors.grey),
                          ],
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: _sessionCache.isNotEmpty && !_isRecording ? _clearCache : null,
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

            // Fixed card height + as many columns as fit: no aspect-ratio overflow.
            GridView(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 320,
                mainAxisExtent: 190,
                crossAxisSpacing: 16,
                mainAxisSpacing: 16,
              ),
              children: [
                _buildTelemetryCard('Water Flow Rate', _flowRate.toStringAsFixed(2), 'L/min', Icons.water_drop),
                _buildTelemetryCard('Flow Velocity', _velocity.toStringAsFixed(2), 'm/s', Icons.speed),
                _buildTelemetryCard('Shaft Speed', _rpm.toStringAsFixed(1), 'RPM', Icons.autorenew),
                _buildTelemetryCard('Torque Output', _torque.toStringAsFixed(2), 'Nm', Icons.bolt),
              ],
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
            Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, color: Colors.grey),
            ),
            const SizedBox(height: 8),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Text(value, style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
                  const SizedBox(width: 4),
                  Text(unit, style: const TextStyle(fontSize: 16, color: Colors.grey)),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
