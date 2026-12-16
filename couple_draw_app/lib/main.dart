import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';

void main() => runApp(const MaterialApp(
      debugShowCheckedModeBanner: false,
      home: CoupleDrawApp(),
    ));

class CoupleDrawApp extends StatefulWidget {
  const CoupleDrawApp({super.key});

  @override
  State<CoupleDrawApp> createState() => _CoupleDrawAppState();
}

class _CoupleDrawAppState extends State<CoupleDrawApp> {
  final String firebaseUrl =
      'https://noticat-4a3a4-default-rtdb.asia-southeast1.firebasedatabase.app/';

  final TextEditingController _roomController =
      TextEditingController(text: 'phong_cua_hai_dua');

  final List<List<Offset>> _myStrokes = [];
  List<Offset> _currentStroke = [];
  List<List<Offset>> _partnerStrokes = [];
  Color _partnerColor = Colors.pinkAccent;

  Color _selectedColor = Colors.white;
  String _statusText = 'Sẵn sàng vẽ';
  Timer? _syncTimer;

  final double canvasWidth = 220;
  final double canvasHeight = 460;

  @override
  void initState() {
    super.initState();
    _syncTimer = Timer.periodic(
        const Duration(seconds: 2), (_) => _fetchPartnerDrawing());
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _roomController.dispose();
    super.dispose();
  }

  Future<void> _sendDrawing() async {
    final room = _roomController.text.trim();
    if (room.isEmpty || _myStrokes.isEmpty) return;

    setState(() => _statusText = 'Đang gửi...');
    try {
      final compactData = _myStrokes
          .map((stroke) =>
              stroke.map((p) => [p.dx.round(), p.dy.round()]).toList())
          .toList();

      final payload = jsonEncode({
        'strokes': compactData,
        'color': _selectedColor.toARGB32(),
        'updatedAt': DateTime.now().millisecondsSinceEpoch,
      });

      final uri = Uri.parse('${firebaseUrl}rooms/$room/latest.json');
      final client = HttpClient();
      final request = await client.putUrl(uri);
      request.headers.contentType = ContentType.json;
      request.write(payload);
      final response = await request.close();

      if (response.statusCode == 200) {
        setState(() => _statusText = 'Đã gửi thành công!');
      } else {
        setState(() => _statusText = 'Lỗi gửi: ${response.statusCode}');
      }
    } catch (e) {
      setState(() => _statusText = 'Lỗi mạng: $e');
    }
  }

  Future<void> _fetchPartnerDrawing() async {
    final room = _roomController.text.trim();
    if (room.isEmpty) return;

    try {
      final uri = Uri.parse('${firebaseUrl}rooms/$room/latest.json');
      final client = HttpClient();
      final request = await client.getUrl(uri);
      final response = await request.close();

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        if (body == 'null' || body.isEmpty) return;

        final data = jsonDecode(body);
        final rawStrokes = data['strokes'] as List<dynamic>?;
        final colorVal = data['color'] as int?;

        if (rawStrokes != null) {
          final loaded = rawStrokes.map<List<Offset>>((s) {
            return (s as List<dynamic>).map<Offset>((pt) {
              return Offset(
                  (pt[0] as num).toDouble(), (pt[1] as num).toDouble());
            }).toList();
          }).toList();

          if (mounted) {
            setState(() {
              _partnerStrokes = loaded;
              if (colorVal != null) {
                _partnerColor = Color(colorVal);
              }
            });
          }
        }
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          title: SizedBox(
            height: 36,
            child: TextField(
              controller: _roomController,
              style: const TextStyle(color: Colors.tealAccent, fontSize: 14),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.vpn_key,
                    color: Colors.tealAccent, size: 16),
                contentPadding: const EdgeInsets.symmetric(horizontal: 10),
                filled: true,
                fillColor: const Color(0xFF1E1E1E),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(20),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          bottom: const TabBar(
            indicatorColor: Colors.tealAccent,
            labelColor: Colors.tealAccent,
            unselectedLabelColor: Colors.grey,
            tabs: [
              Tab(icon: Icon(Icons.brush), text: 'Bảng vẽ của bạn'),
              Tab(icon: Icon(Icons.favorite), text: 'Hình nhận được'),
            ],
          ),
        ),
        body: TabBarView(
          physics: const NeverScrollableScrollPhysics(),
          children: [
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _colorDot(Colors.white),
                    _colorDot(Colors.pinkAccent),
                    _colorDot(Colors.tealAccent),
                    _colorDot(Colors.amberAccent),
                    const SizedBox(width: 12),
                    IconButton(
                      icon: const Icon(Icons.undo, color: Colors.white70),
                      onPressed: _myStrokes.isEmpty
                          ? null
                          : () => setState(() => _myStrokes.removeLast()),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline,
                          color: Colors.redAccent),
                      onPressed: () => setState(() => _myStrokes.clear()),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Container(
                  width: canvasWidth,
                  height: canvasHeight,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(36),
                    border: Border.all(color: Colors.tealAccent, width: 2),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(34),
                    child: GestureDetector(
                      onPanStart: (d) => setState(() {
                        _currentStroke = [d.localPosition];
                        _myStrokes.add(_currentStroke);
                      }),
                      onPanUpdate: (d) {
                        final p = d.localPosition;
                        if (p.dx >= 0 &&
                            p.dx <= canvasWidth &&
                            p.dy >= 0 &&
                            p.dy <= canvasHeight) {
                          setState(() => _currentStroke.add(p));
                        }
                      },
                      child: CustomPaint(
                        painter: DrawPainter(_myStrokes, _selectedColor),
                        size: Size(canvasWidth, canvasHeight),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.tealAccent,
                    foregroundColor: Colors.black,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 24, vertical: 12),
                  ),
                  onPressed: _myStrokes.isEmpty ? null : _sendDrawing,
                  icon: const Icon(Icons.send),
                  label: const Text('Gửi ngay',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
                const SizedBox(height: 6),
                Text(_statusText,
                    style: const TextStyle(color: Colors.grey, fontSize: 12)),
              ],
            ),
            Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Text(
                  'Tự động cập nhật mỗi 2 giây',
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                ),
                const SizedBox(height: 12),
                Container(
                  width: canvasWidth,
                  height: canvasHeight,
                  decoration: BoxDecoration(
                    color: Colors.black,
                    borderRadius: BorderRadius.circular(36),
                    border: Border.all(color: Colors.pinkAccent, width: 2),
                  ),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(34),
                    child: CustomPaint(
                      painter: DrawPainter(_partnerStrokes, _partnerColor),
                      size: Size(canvasWidth, canvasHeight),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _colorDot(Color color) {
    final isSelected = _selectedColor == color;
    return GestureDetector(
      onTap: () => setState(() => _selectedColor = color),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 6),
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border:
              isSelected ? Border.all(color: Colors.blueAccent, width: 3) : null,
        ),
      ),
    );
  }
}

class DrawPainter extends CustomPainter {
  final List<List<Offset>> strokes;
  final Color color;
  DrawPainter(this.strokes, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 4.5
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;

    for (final stroke in strokes) {
      if (stroke.length > 1) {
        final path = Path()..moveTo(stroke.first.dx, stroke.first.dy);
        for (int i = 1; i < stroke.length; i++) {
          path.lineTo(stroke[i].dx, stroke[i].dy);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}