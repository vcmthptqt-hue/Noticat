import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const NoticatApp());
}

// ============================================================================
// DATA MODELS
// ============================================================================

class StrokeModel {
  final List<Offset> points;
  final Color color;
  final double strokeWidth;

  StrokeModel({
    required this.points,
    required this.color,
    required this.strokeWidth,
  });

  Map<String, dynamic> toJson() => {
        'p': points.map((pt) => [pt.dx.round(), pt.dy.round()]).toList(),
        'c': color.value,
        'w': strokeWidth,
      };

  factory StrokeModel.fromJson(Map<String, dynamic> json) {
    final rawPoints = json['p'] as List<dynamic>? ?? [];
    final points = rawPoints
        .map((pt) => Offset(
              (pt[0] as num).toDouble(),
              (pt[1] as num).toDouble(),
            ))
        .toList();
    return StrokeModel(
      points: points,
      color: Color(json['c'] as int? ?? 0xFFFFFFFF),
      strokeWidth: (json['w'] as num? ?? 4.5).toDouble(),
    );
  }
}

class BandContent {
  final String type; // 'drawing' hoặc 'image'
  final List<StrokeModel> strokes;
  final String? imageBase64;
  final int updatedAt;
  final String senderId;

  BandContent({
    required this.type,
    this.strokes = const [],
    this.imageBase64,
    required this.updatedAt,
    required this.senderId,
  });

  Map<String, dynamic> toJson() => {
        'type': type,
        'strokes': strokes.map((s) => s.toJson()).toList(),
        'imageBase64': imageBase64,
        'updatedAt': updatedAt,
        'senderId': senderId,
      };

  factory BandContent.fromJson(Map<String, dynamic> json) {
    final rawStrokes = json['strokes'] as List<dynamic>? ?? [];
    return BandContent(
      type: json['type'] as String? ?? 'drawing',
      strokes: rawStrokes
          .map((s) => StrokeModel.fromJson(Map<String, dynamic>.from(s)))
          .toList(),
      imageBase64: json['imageBase64'] as String?,
      updatedAt: json['updatedAt'] as int? ?? 0,
      senderId: json['senderId'] as String? ?? '',
    );
  }
}

enum BgTheme { beach, spring, starry }

// ============================================================================
// MAIN APP WIDGET
// ============================================================================

class NoticatApp extends StatefulWidget {
  const NoticatApp({super.key});

  @override
  State<NoticatApp> createState() => _NoticatAppState();
}

class _NoticatAppState extends State<NoticatApp> {
  bool _isAmoledBlack = false;
  BgTheme _bgTheme = BgTheme.starry;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _isAmoledBlack = prefs.getBool('amoled_black') ?? false;
      final themeIdx = prefs.getInt('bg_theme') ?? 2;
      _bgTheme = BgTheme.values[themeIdx.clamp(0, 2)];
    });
  }

  Future<void> _updateAmoled(bool val) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('amoled_black', val);
    setState(() => _isAmoledBlack = val);
  }

  Future<void> _updateBgTheme(BgTheme theme) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('bg_theme', theme.index);
    setState(() => _bgTheme = theme);
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Noticat',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor:
            _isAmoledBlack ? Colors.black : const Color(0xFF0E1015),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF1DB954),
          secondary: Color(0xFFFF6B9D),
        ),
      ),
      home: NoticatHomeScreen(
        isAmoledBlack: _isAmoledBlack,
        bgTheme: _bgTheme,
        onAmoledChanged: _updateAmoled,
        onBgThemeChanged: _updateBgTheme,
      ),
    );
  }
}

// ============================================================================
// HOME SCREEN & STATE MANAGEMENT
// ============================================================================

class NoticatHomeScreen extends StatefulWidget {
  final bool isAmoledBlack;
  final BgTheme bgTheme;
  final ValueChanged<bool> onAmoledChanged;
  final ValueChanged<BgTheme> onBgThemeChanged;

  const NoticatHomeScreen({
    super.key,
    required this.isAmoledBlack,
    required this.bgTheme,
    required this.onAmoledChanged,
    required this.onBgThemeChanged,
  });

  @override
  State<NoticatHomeScreen> createState() => _NoticatHomeScreenState();
}

class _NoticatHomeScreenState extends State<NoticatHomeScreen> {
  static const String firebaseUrl =
      'https://noticat-4a3a4-default-rtdb.asia-southeast1.firebasedatabase.app/';

  static const MethodChannel _miBandChannel =
      MethodChannel('com.noticat.miband/notify');

  static const double bandWidth = 190.0;
  static const double bandHeight = 446.0;

  final TextEditingController _roomController =
      TextEditingController(text: 'phong_cua_hai_dua');

  String _myDeviceId = '';
  int _currentTab = 0;
  int _targetIndex = 0;

  // Thông số kết nối Mi Band trích xuất từ file Mi Fitness
  String _bandMacAddress = '';
  String _bandAuthKey = '';

  // Tab 1: Vẽ
  final List<StrokeModel> _strokes = [];
  List<Offset> _currentPoints = [];
  Color _selectedColor = Colors.white;
  double _strokeWidth = 5.0;
  bool _isDrawing = false;

  // Tab 2: Ảnh
  Uint8List? _selectedImageBytes;
  String? _compressedBase64Image;

  // Tab 3: Mặt đồng hồ
  BandContent? _myBandContent;
  BandContent? _partnerBandContent;
  int _lastPushedTimestamp = 0;

  String _statusMessage = 'Sẵn sàng kết nối Mi Band 10/11';
  bool _isSending = false;
  Timer? _pollingTimer;

  @override
  void initState() {
    super.initState();
    _initDeviceIdentity();
  }

  Future<void> _initDeviceIdentity() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('noticat_device_id');
    if (id == null || id.isEmpty) {
      id =
          'dev_${DateTime.now().millisecondsSinceEpoch}_${math.Random().nextInt(9999)}';
      await prefs.setString('noticat_device_id', id);
    }
    final savedRoom = prefs.getString('noticat_room_code');
    if (savedRoom != null && savedRoom.isNotEmpty) {
      _roomController.text = savedRoom;
    }
    _lastPushedTimestamp = prefs.getInt('last_pushed_ts') ?? 0;
    _bandMacAddress = prefs.getString('miband_mac') ?? '';
    _bandAuthKey = prefs.getString('miband_auth_key') ?? '';

    if (!mounted) return;
    setState(() => _myDeviceId = id!);
    _fetchRoomState();
    _pollingTimer =
        Timer.periodic(const Duration(seconds: 2), (_) => _fetchRoomState());
  }

  Future<void> _saveRoomCode(String code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('noticat_room_code', code.trim());
  }

  @override
  void dispose() {
    _pollingTimer?.cancel();
    _roomController.dispose();
    super.dispose();
  }

  // --------------------------------------------------------------------------
  // MI FITNESS FILE IMPORT & MI BAND DIRECT BRIDGE
  // --------------------------------------------------------------------------

  Future<void> _importMiFitnessFolder() async {
    try {
      final result = await _miBandChannel.invokeMethod('importMiFitnessFolder');
      if (result is Map) {
        final mac = result['macAddress']?.toString() ?? '';
        final key = result['authKey']?.toString() ?? '';
        final err = result['error']?.toString() ?? '';

        if (err.isNotEmpty) {
          setState(() => _statusMessage = 'Lỗi đọc file: $err');
          return;
        }

        if (mac.isNotEmpty || key.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('miband_mac', mac);
          await prefs.setString('miband_auth_key', key);
          setState(() {
            _bandMacAddress = mac;
            _bandAuthKey = key;
            _statusMessage = 'Đã nhập cấu hình Mi Band từ Mi Fitness!';
          });
        } else {
          setState(() => _statusMessage =
              'Không tìm thấy MAC/AuthKey trong tệp đã chọn');
        }
      }
    } catch (e) {
      setState(() => _statusMessage = 'Đã hủy chọn tệp Mi Fitness');
    }
  }

  Future<Uint8List?> _renderContentToPngBytes(BandContent content) async {
    if (content.type == 'image' && content.imageBase64 != null) {
      try {
        return base64Decode(content.imageBase64!);
      } catch (_) {
        return null;
      }
    }

    final recorder = ui.PictureRecorder();
    final canvas = Canvas(
      recorder,
      Rect.fromLTWH(0, 0, bandWidth, bandHeight),
    );

    canvas.drawRect(
      Rect.fromLTWH(0, 0, bandWidth, bandHeight),
      Paint()..color = Colors.black,
    );

    final painter = MultiColorStrokePainter(content.strokes);
    painter.paint(canvas, const Size(bandWidth, bandHeight));

    final picture = recorder.endRecording();
    final img =
        await picture.toImage(bandWidth.toInt(), bandHeight.toInt());
    final byteData = await img.toByteData(format: ui.ImageByteFormat.png);
    return byteData?.buffer.asUint8List();
  }

  Future<void> _pushContentToMiBand(
    BandContent content, {
    String senderLabel = 'Người ấy',
  }) async {
    try {
      final pngBytes = await _renderContentToPngBytes(content);
      if (pngBytes == null) return;

      await _miBandChannel.invokeMethod('sendDrawingToBand', {
        'imageBytes': pngBytes,
        'sender': senderLabel,
        'macAddress': _bandMacAddress,
        'authKey': _bandAuthKey,
      });
    } catch (e) {
      debugPrint('Lỗi đẩy dữ liệu sang Mi Band: $e');
    }
  }

  // --------------------------------------------------------------------------
  // FIREBASE REST API COMMUNICATION
  // --------------------------------------------------------------------------

  Future<void> _sendContentToFirebase(BandContent content) async {
    final room = _roomController.text.trim();
    if (room.isEmpty) {
      setState(() => _statusMessage = 'Vui lòng nhập mã phòng!');
      return;
    }
    await _saveRoomCode(room);

    setState(() {
      _isSending = true;
      _statusMessage = 'Đang đồng bộ lên đám mây...';
    });

    try {
      final String nodeKey = _targetIndex == 0
          ? 'for_partner_from_$_myDeviceId'
          : 'self_$_myDeviceId';

      final uri = Uri.parse('${firebaseUrl}rooms/$room/slots/$nodeKey.json');
      final client = HttpClient();
      final request = await client.putUrl(uri);
      request.headers.contentType = ContentType.json;
      request.write(jsonEncode(content.toJson()));
      final response = await request.close();

      if (response.statusCode == 200) {
        if (_targetIndex == 1) {
          _lastPushedTimestamp = content.updatedAt;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setInt('last_pushed_ts', _lastPushedTimestamp);
          await _pushContentToMiBand(content, senderLabel: 'Noticat (Bạn)');
        }

        setState(() {
          _statusMessage = _targetIndex == 0
              ? 'Đã gửi tới đồng hồ của đối phương!'
              : 'Đã đẩy thẳng lên Mi Band của bạn!';
          if (_targetIndex == 1) {
            _myBandContent = content;
          }
        });
        _fetchRoomState();
      } else {
        setState(() =>
            _statusMessage = 'Lỗi máy chủ Firebase (${response.statusCode})');
      }
    } catch (e) {
      setState(() => _statusMessage = 'Lỗi kết nối mạng: $e');
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future<void> _fetchRoomState() async {
    final room = _roomController.text.trim();
    if (room.isEmpty || _myDeviceId.isEmpty) return;

    try {
      final uri = Uri.parse('${firebaseUrl}rooms/$room/slots.json');
      final client = HttpClient();
      final request = await client.getUrl(uri);
      final response = await request.close();

      if (response.statusCode == 200) {
        final body = await response.transform(utf8.decoder).join();
        if (body == 'null' || body.isEmpty) return;

        final Map<String, dynamic> slots = jsonDecode(body);

        BandContent? latestForMe;
        BandContent? latestForPartner;

        slots.forEach((key, value) {
          if (value is Map<String, dynamic>) {
            final item = BandContent.fromJson(value);

            if (key == 'self_$_myDeviceId' ||
                (key.startsWith('for_partner_from_') &&
                    item.senderId != _myDeviceId)) {
              if (latestForMe == null ||
                  item.updatedAt > latestForMe!.updatedAt) {
                latestForMe = item;
              }
            }

            if (key == 'for_partner_from_$_myDeviceId' ||
                (key.startsWith('self_') && item.senderId != _myDeviceId)) {
              if (latestForPartner == null ||
                  item.updatedAt > latestForPartner!.updatedAt) {
                latestForPartner = item;
              }
            }
          }
        });

        if (latestForMe != null &&
            latestForMe!.updatedAt > _lastPushedTimestamp &&
            latestForMe!.senderId != _myDeviceId) {
          _lastPushedTimestamp = latestForMe!.updatedAt;
          final prefs = await SharedPreferences.getInstance();
          await prefs.setInt('last_pushed_ts', _lastPushedTimestamp);
          await _pushContentToMiBand(latestForMe!, senderLabel: 'Người ấy');
        }

        if (mounted) {
          setState(() {
            _myBandContent = latestForMe;
            _partnerBandContent = latestForPartner;
          });
        }
      }
    } catch (_) {}
  }

  // --------------------------------------------------------------------------
  // IMAGE PICKING & COMPRESSION
  // --------------------------------------------------------------------------

  Future<void> _pickAndCompressImage(ImageSource source) async {
    try {
      final picker = ImagePicker();
      final XFile? picked = await picker.pickImage(
        source: source,
        maxWidth: 320,
        maxHeight: 640,
        imageQuality: 65,
      );
      if (picked == null) return;

      final bytes = await picked.readAsBytes();
      final codec = await ui.instantiateImageCodec(
        bytes,
        targetWidth: 200,
      );
      final frame = await codec.getNextFrame();
      final byteData =
          await frame.image.toByteData(format: ui.ImageByteFormat.png);

      if (byteData != null) {
        final finalBytes = byteData.buffer.asUint8List();
        setState(() {
          _selectedImageBytes = finalBytes;
          _compressedBase64Image = base64Encode(finalBytes);
          _statusMessage =
              'Đã nén ảnh (${(finalBytes.length / 1024).toStringAsFixed(1)} KB)';
        });
      }
    } catch (e) {
      setState(() => _statusMessage = 'Lỗi truy cập ảnh/camera: $e');
    }
  }

  // --------------------------------------------------------------------------
  // UI BUILDERS
  // --------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Positioned.fill(
            child: AnimatedBackgroundLayer(
              theme: widget.bgTheme,
              isAmoledBlack: widget.isAmoledBlack,
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                _buildHeader(),
                Expanded(
                  child: IndexedStack(
                    index: _currentTab,
                    children: [
                      _buildDrawTab(),
                      _buildPhotoTab(),
                      _buildWatchPreviewTab(),
                      _buildSettingsTab(),
                    ],
                  ),
                ),
                _buildFloatingNavBar(),
                _buildFooter(),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: const Color(0xFF1DB954).withValues(alpha: 0.5)),
                ),
                child: CustomPaint(
                  painter: NoticatMascotPainter(),
                ),
              ),
              const SizedBox(width: 10),
              const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Noticat',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0.5,
                      color: Colors.white,
                    ),
                  ),
                  Text(
                    'Mi Band 10 / 11 Sync',
                    style: TextStyle(
                      fontSize: 11,
                      color: Color(0xFF1DB954),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Container(
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(24),
                    border: Border.all(
                        color: Colors.white.withValues(alpha: 0.12)),
                  ),
                  child: TextField(
                    controller: _roomController,
                    onChanged: (_) => _fetchRoomState(),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Nhập mã phòng...',
                      hintStyle:
                          TextStyle(color: Colors.white.withValues(alpha: 0.4)),
                      prefixIcon: const Icon(Icons.tag_rounded,
                          color: Color(0xFF1DB954), size: 18),
                      suffixIcon: IconButton(
                        icon: const Icon(Icons.sync_rounded,
                            color: Colors.white70, size: 18),
                        tooltip: 'Làm mới kết nối',
                        onPressed: _fetchRoomState,
                      ),
                      border: InputBorder.none,
                      contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            height: 38,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
            ),
            child: Row(
              children: [
                _buildTargetPillOption(
                  index: 0,
                  icon: Icons.favorite_rounded,
                  label: 'Đồng hồ của đối phương',
                  activeColor: const Color(0xFFFF6B9D),
                ),
                _buildTargetPillOption(
                  index: 1,
                  icon: Icons.watch_rounded,
                  label: 'Đồng hồ của mình',
                  activeColor: const Color(0xFF1DB954),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTargetPillOption({
    required int index,
    required IconData icon,
    required String label,
    required Color activeColor,
  }) {
    final bool isSelected = _targetIndex == index;
    return Expanded(
      child: GestureDetector(
        onTap: () => setState(() => _targetIndex = index),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          decoration: BoxDecoration(
            color: isSelected
                ? activeColor.withValues(alpha: 0.25)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(20),
            border: isSelected
                ? Border.all(color: activeColor.withValues(alpha: 0.8))
                : null,
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon,
                  size: 15, color: isSelected ? activeColor : Colors.white54),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                    color: isSelected ? Colors.white : Colors.white60,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDrawTab() {
    final colors = [
      Colors.white,
      const Color(0xFFFF6B9D),
      const Color(0xFF1DB954),
      const Color(0xFF38BDF8),
      const Color(0xFFFACC15),
      const Color(0xFFA855F7),
      const Color(0xFFFB923C),
    ];

    return SingleChildScrollView(
      physics: _isDrawing
          ? const NeverScrollableScrollPhysics()
          : const ClampingScrollPhysics(),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: Column(
        children: [
          _glassCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Row(
                      children: colors.map((c) {
                        final selected = _selectedColor == c;
                        return GestureDetector(
                          onTap: () => setState(() => _selectedColor = c),
                          child: AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            margin: const EdgeInsets.only(right: 7),
                            width: selected ? 26 : 22,
                            height: selected ? 26 : 22,
                            decoration: BoxDecoration(
                              color: c,
                              shape: BoxShape.circle,
                              border: selected
                                  ? Border.all(color: Colors.white, width: 2.5)
                                  : null,
                              boxShadow: selected
                                  ? [
                                      BoxShadow(
                                          color: c.withValues(alpha: 0.6),
                                          blurRadius: 8)
                                    ]
                                  : null,
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                    Row(
                      children: [
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.undo_rounded,
                              color: Colors.white70, size: 20),
                          onPressed: _strokes.isEmpty
                              ? null
                              : () => setState(() => _strokes.removeLast()),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          icon: const Icon(Icons.delete_sweep_rounded,
                              color: Colors.redAccent, size: 20),
                          onPressed: _strokes.isEmpty
                              ? null
                              : () => setState(() => _strokes.clear()),
                        ),
                      ],
                    ),
                  ],
                ),
                Row(
                  children: [
                    const Icon(Icons.line_weight_rounded,
                        size: 16, color: Colors.white54),
                    Expanded(
                      child: Slider(
                        value: _strokeWidth,
                        min: 2.0,
                        max: 14.0,
                        activeColor: _selectedColor,
                        inactiveColor: Colors.white12,
                        onChanged: (v) => setState(() => _strokeWidth = v),
                      ),
                    ),
                    Text(
                      '${_strokeWidth.round()}px',
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white70),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          Listener(
            onPointerDown: (_) {
              if (!_isDrawing) setState(() => _isDrawing = true);
            },
            onPointerUp: (_) {
              if (_isDrawing) setState(() => _isDrawing = false);
            },
            onPointerCancel: (_) {
              if (_isDrawing) setState(() => _isDrawing = false);
            },
            child: Container(
              width: bandWidth,
              height: bandHeight,
              decoration: BoxDecoration(
                color: Colors.black,
                borderRadius: BorderRadius.circular(95),
                border: Border.all(
                  color: _targetIndex == 0
                      ? const Color(0xFFFF6B9D)
                      : const Color(0xFF1DB954),
                  width: 3,
                ),
                boxShadow: [
                  BoxShadow(
                    color: (_targetIndex == 0
                            ? const Color(0xFFFF6B9D)
                            : const Color(0xFF1DB954))
                        .withValues(alpha: 0.25),
                    blurRadius: 20,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(92),
                child: RawGestureDetector(
                  behavior: HitTestBehavior.opaque,
                  gestures: <Type, GestureRecognizerFactory>{
                    _EagerPanGestureRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                            _EagerPanGestureRecognizer>(
                      () => _EagerPanGestureRecognizer(),
                      (_EagerPanGestureRecognizer instance) {
                        instance.onStart = (details) {
                          setState(() {
                            _isDrawing = true;
                            _currentPoints = [details.localPosition];
                            _strokes.add(StrokeModel(
                              points: _currentPoints,
                              color: _selectedColor,
                              strokeWidth: _strokeWidth,
                            ));
                          });
                        };
                        instance.onUpdate = (details) {
                          final pos = details.localPosition;
                          if (pos.dx >= 0 &&
                              pos.dx <= bandWidth &&
                              pos.dy >= 0 &&
                              pos.dy <= bandHeight) {
                            setState(() => _currentPoints.add(pos));
                          }
                        };
                        instance.onEnd = (_) {
                          setState(() => _isDrawing = false);
                        };
                        instance.onCancel = () {
                          setState(() => _isDrawing = false);
                        };
                      },
                    ),
                  },
                  child: CustomPaint(
                    painter: MultiColorStrokePainter(_strokes),
                    size: const Size(bandWidth, bandHeight),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: 240,
            height: 46,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _targetIndex == 0
                    ? const Color(0xFFFF6B9D)
                    : const Color(0xFF1DB954),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
                elevation: 6,
              ),
              onPressed: (_strokes.isEmpty || _isSending)
                  ? null
                  : () {
                      final content = BandContent(
                        type: 'drawing',
                        strokes: List.from(_strokes),
                        updatedAt: DateTime.now().millisecondsSinceEpoch,
                        senderId: _myDeviceId,
                      );
                      _sendContentToFirebase(content);
                    },
              icon: _isSending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.black),
                    )
                  : const Icon(Icons.send_rounded),
              label: const Text(
                'Gửi lên đồng hồ',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _statusMessage,
            style: const TextStyle(fontSize: 11, color: Colors.white60),
          ),
        ],
      ),
    );
  }

  Widget _buildPhotoTab() {
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        children: [
          _glassCard(
            padding: const EdgeInsets.all(10),
            child: Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.12),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () =>
                        _pickAndCompressImage(ImageSource.gallery),
                    icon: const Icon(Icons.photo_library_rounded, size: 18),
                    label:
                        const Text('Thư viện', style: TextStyle(fontSize: 13)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white.withValues(alpha: 0.12),
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(20),
                      ),
                    ),
                    onPressed: () => _pickAndCompressImage(ImageSource.camera),
                    icon: const Icon(Icons.camera_alt_rounded, size: 18),
                    label:
                        const Text('Chụp ảnh', style: TextStyle(fontSize: 13)),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: bandWidth,
            height: bandHeight,
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(95),
              border: Border.all(color: Colors.white30, width: 3),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(92),
              child: _selectedImageBytes != null
                  ? Image.memory(
                      _selectedImageBytes!,
                      fit: BoxFit.cover,
                      width: bandWidth,
                      height: bandHeight,
                    )
                  : Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(Icons.add_photo_alternate_outlined,
                            size: 44,
                            color: Colors.white.withValues(alpha: 0.3)),
                        const SizedBox(height: 8),
                        Text(
                          'Khung tỷ lệ\nMi Band 10 / 11',
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.4),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
          const SizedBox(height: 14),
          SizedBox(
            width: 240,
            height: 46,
            child: ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: const Color(0xFF1DB954),
                foregroundColor: Colors.black,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(28),
                ),
              ),
              onPressed: (_compressedBase64Image == null || _isSending)
                  ? null
                  : () {
                      final content = BandContent(
                        type: 'image',
                        imageBase64: _compressedBase64Image,
                        updatedAt: DateTime.now().millisecondsSinceEpoch,
                        senderId: _myDeviceId,
                      );
                      _sendContentToFirebase(content);
                    },
              icon: const Icon(Icons.cloud_upload_rounded),
              label: const Text(
                'Gửi ảnh ngay',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            _statusMessage,
            style: const TextStyle(fontSize: 11, color: Colors.white60),
          ),
        ],
      ),
    );
  }

  Widget _buildWatchPreviewTab() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          _glassCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Row(
                  children: [
                    Icon(Icons.sensors_rounded,
                        color: Color(0xFF1DB954), size: 16),
                    SizedBox(width: 8),
                    Text(
                      'Mô phỏng 2 mặt đồng hồ',
                      style:
                          TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                TextButton.icon(
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    foregroundColor: const Color(0xFF1DB954),
                  ),
                  onPressed: _myBandContent == null
                      ? null
                      : () async {
                          await _pushContentToMiBand(
                            _myBandContent!,
                            senderLabel: 'Noticat Test',
                          );
                          setState(() => _statusMessage =
                              'Đã đẩy lại ảnh sang Mi Band 10/11!');
                        },
                  icon: const Icon(Icons.watch_rounded, size: 15),
                  label: const Text('Đẩy lại Band',
                      style: TextStyle(fontSize: 11)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          Expanded(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _buildMiBand10HardwareMockup(
                  title: 'Của bạn',
                  accentColor: const Color(0xFF1DB954),
                  content: _myBandContent,
                ),
                _buildMiBand10HardwareMockup(
                  title: 'Đối phương',
                  accentColor: const Color(0xFFFF6B9D),
                  content: _partnerBandContent,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMiBand10HardwareMockup({
    required String title,
    required Color accentColor,
    required BandContent? content,
  }) {
    const double previewW = 144;
    const double previewH = 338;

    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(
          title,
          style: TextStyle(
            color: accentColor,
            fontWeight: FontWeight.bold,
            fontSize: 14,
          ),
        ),
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(78),
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFF94A3B8),
                Color(0xFF334155),
                Color(0xFFCBD5E1),
                Color(0xFF1E293B),
              ],
            ),
            boxShadow: [
              BoxShadow(
                color: accentColor.withValues(alpha: 0.25),
                blurRadius: 18,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Container(
            width: previewW,
            height: previewH,
            decoration: BoxDecoration(
              color: Colors.black,
              borderRadius: BorderRadius.circular(72),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(72),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: _renderBandContent(content, previewW, previewH),
                  ),
                  Positioned(
                    top: 12,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 2),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _formatClockNow(),
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 10,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Text(
          content != null && content.updatedAt > 0
              ? 'Cập nhật: ${_formatTimestamp(content.updatedAt)}'
              : 'Chưa có dữ liệu',
          style: const TextStyle(fontSize: 11, color: Colors.white60),
        ),
      ],
    );
  }

  Widget _renderBandContent(
      BandContent? content, double targetW, double targetH) {
    if (content == null) {
      return Center(
        child: Text(
          'Trống',
          style: TextStyle(color: Colors.white.withValues(alpha: 0.25)),
        ),
      );
    }

    if (content.type == 'image' && content.imageBase64 != null) {
      try {
        final bytes = base64Decode(content.imageBase64!);
        return Image.memory(bytes, fit: BoxFit.cover);
      } catch (_) {
        return const Center(
            child: Icon(Icons.broken_image, color: Colors.grey));
      }
    }

    final scaleX = targetW / bandWidth;
    final scaleY = targetH / bandHeight;

    return CustomPaint(
      painter: MultiColorStrokePainter(
        content.strokes,
        scaleX: scaleX,
        scaleY: scaleY,
      ),
    );
  }

  Widget _buildSettingsTab() {
    final bool hasBandConfig =
        _bandMacAddress.isNotEmpty || _bandAuthKey.isNotEmpty;

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      children: [
        _glassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Row(
                children: [
                  Icon(Icons.watch_rounded,
                      color: Color(0xFF1DB954), size: 20),
                  SizedBox(width: 8),
                  Text(
                    'Kết nối Mi Band 10 / 11 (Chuẩn GNavi)',
                    style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                hasBandConfig
                    ? 'MAC: ${_bandMacAddress.isNotEmpty ? _bandMacAddress : "Đã nhận"}\n'
                        'AuthKey: ${_bandAuthKey.isNotEmpty ? "${_bandAuthKey.substring(0, math.min(8, _bandAuthKey.length))}••••••••" : "Đã nhận"}'
                    : 'Chọn tệp log / dữ liệu của app Mi Fitness để lấy khóa kết nối trực tiếp tới Mini-App noticat.rpk.',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                height: 42,
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF1DB954),
                    foregroundColor: Colors.black,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(20),
                    ),
                  ),
                  onPressed: _importMiFitnessFolder,
                  icon: const Icon(Icons.folder_open_rounded, size: 18),
                  label: Text(
                    hasBandConfig
                        ? 'Cập nhật lại file Mi Fitness'
                        : 'Nhập file của app Mi Fitness',
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _glassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Chế độ hiển thị',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 6),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('AMOLED Pure Black',
                    style: TextStyle(fontSize: 14)),
                subtitle: const Text(
                  'Tối ưu tiết kiệm pin cho màn hình OLED',
                  style: TextStyle(fontSize: 12, color: Colors.white60),
                ),
                activeThumbColor: const Color(0xFF1DB954),
                value: widget.isAmoledBlack,
                onChanged: widget.onAmoledChanged,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _glassCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Hình nền động (Animated Canvas)',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 12),
              _buildBgThemeOption(
                theme: BgTheme.beach,
                icon: Icons.waves_rounded,
                title: 'Bãi biển (Beach)',
                subtitle: 'Sóng biển nhấp nhô & ánh nắng lung linh',
              ),
              const SizedBox(height: 8),
              _buildBgThemeOption(
                theme: BgTheme.spring,
                icon: Icons.local_florist_rounded,
                title: 'Mùa xuân (Spring)',
                subtitle: 'Cánh hoa anh đào rơi bay lơ lửng trong gió',
              ),
              const SizedBox(height: 8),
              _buildBgThemeOption(
                theme: BgTheme.starry,
                icon: Icons.nights_stay_rounded,
                title: 'Bầu trời sao (Starry Night)',
                subtitle: 'Các vì sao lấp lánh & sao băng bay ngang đêm',
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _glassCard(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              const Icon(Icons.fingerprint_rounded,
                  color: Color(0xFF1DB954), size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Mã định danh thiết bị: $_myDeviceId',
                  style: const TextStyle(fontSize: 11, color: Colors.white60),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildBgThemeOption({
    required BgTheme theme,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    final selected = widget.bgTheme == theme;
    return GestureDetector(
      onTap: () => widget.onBgThemeChanged(theme),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: selected
              ? const Color(0xFF1DB954).withValues(alpha: 0.18)
              : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: selected
                ? const Color(0xFF1DB954)
                : Colors.white.withValues(alpha: 0.08),
          ),
        ),
        child: Row(
          children: [
            Icon(icon,
                color: selected ? const Color(0xFF1DB954) : Colors.white70),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.bold, fontSize: 13)),
                  Text(subtitle,
                      style:
                          const TextStyle(fontSize: 11, color: Colors.white60)),
                ],
              ),
            ),
            if (selected)
              const Icon(Icons.check_circle_rounded,
                  color: Color(0xFF1DB954), size: 20),
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingNavBar() {
    final items = [
      (Icons.brush_rounded, 'Vẽ & Gửi'),
      (Icons.camera_rounded, 'Chụp & Gửi'),
      (Icons.watch_rounded, 'Mặt đồng hồ'),
      (Icons.tune_rounded, 'Cài đặt'),
    ];

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFF181A20).withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(32),
        border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.45),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceAround,
        children: List.generate(items.length, (idx) {
          final isSelected = _currentTab == idx;
          return GestureDetector(
            onTap: () => setState(() => _currentTab = idx),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              padding: EdgeInsets.symmetric(
                horizontal: isSelected ? 14 : 10,
                vertical: 8,
              ),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF1DB954).withValues(alpha: 0.2)
                    : Colors.transparent,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                children: [
                  Icon(
                    items[idx].$1,
                    size: 20,
                    color: isSelected
                        ? const Color(0xFF1DB954)
                        : Colors.white60,
                  ),
                  if (isSelected) ...[
                    const SizedBox(width: 6),
                    Text(
                      items[idx].$2,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          );
        }),
      ),
    );
  }

  Widget _buildFooter() {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6, top: 2),
      child: Text(
        'Mọi thông tin xin liên hệ @minhtayson',
        style: TextStyle(
          fontSize: 11,
          color: Colors.white.withValues(alpha: 0.45),
          letterSpacing: 0.3,
        ),
      ),
    );
  }

  Widget _glassCard({required Widget child, EdgeInsetsGeometry? padding}) {
    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Colors.white.withValues(alpha: 0.1)),
      ),
      child: child,
    );
  }

  String _formatTimestamp(int ms) {
    final dt = DateTime.fromMillisecondsSinceEpoch(ms);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  String _formatClockNow() {
    final now = DateTime.now();
    return '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }
}

// ============================================================================
// CUSTOM GESTURE RECOGNIZER (LOCK SCROLL WHILE DRAWING)
// ============================================================================

class _EagerPanGestureRecognizer extends PanGestureRecognizer {
  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    resolve(GestureDisposition.accepted);
  }
}

// ============================================================================
// CUSTOM PAINTERS
// ============================================================================

class NoticatMascotPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final cx = w / 2;
    final cy = h * 0.56;

    final fillPaint = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.fill;

    final accentPaint = Paint()
      ..color = const Color(0xFF1DB954)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.2
      ..strokeCap = StrokeCap.round;

    final antennaPath = Path()
      ..moveTo(cx, cy - h * 0.24)
      ..quadraticBezierTo(cx + w * 0.05, h * 0.12, cx + w * 0.22, h * 0.16);
    canvas.drawPath(antennaPath, accentPaint);
    canvas.drawCircle(
      Offset(cx + w * 0.24, h * 0.16),
      2.6,
      Paint()..color = const Color(0xFFFF6B9D),
    );

    final leftEar = Path()
      ..moveTo(cx - w * 0.28, cy - h * 0.08)
      ..lineTo(cx - w * 0.26, cy - h * 0.30)
      ..lineTo(cx - w * 0.08, cy - h * 0.20)
      ..close();
    final rightEar = Path()
      ..moveTo(cx + w * 0.28, cy - h * 0.08)
      ..lineTo(cx + w * 0.26, cy - h * 0.30)
      ..lineTo(cx + w * 0.08, cy - h * 0.20)
      ..close();
    canvas.drawPath(leftEar, fillPaint);
    canvas.drawPath(rightEar, fillPaint);

    canvas.drawOval(
      Rect.fromCenter(center: Offset(cx, cy), width: w * 0.64, height: h * 0.46),
      fillPaint,
    );

    final eyePaint = Paint()..color = const Color(0xFF0E1015);
    canvas.drawCircle(Offset(cx - w * 0.13, cy - h * 0.01), 3.0, eyePaint);
    canvas.drawCircle(Offset(cx + w * 0.13, cy - h * 0.01), 3.0, eyePaint);

    final whiskerPaint = Paint()
      ..color = Colors.white70
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
        Offset(cx - w * 0.32, cy), Offset(cx - w * 0.42, cy - 2), whiskerPaint);
    canvas.drawLine(
        Offset(cx + w * 0.32, cy), Offset(cx + w * 0.42, cy - 2), whiskerPaint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class MultiColorStrokePainter extends CustomPainter {
  final List<StrokeModel> strokes;
  final double scaleX;
  final double scaleY;

  MultiColorStrokePainter(
    this.strokes, {
    this.scaleX = 1.0,
    this.scaleY = 1.0,
  });

  @override
  void paint(Canvas canvas, Size size) {
    for (final stroke in strokes) {
      if (stroke.points.isEmpty) continue;
      final paint = Paint()
        ..color = stroke.color
        ..strokeWidth = stroke.strokeWidth * ((scaleX + scaleY) / 2)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;

      if (stroke.points.length == 1) {
        canvas.drawCircle(
          Offset(stroke.points.first.dx * scaleX,
              stroke.points.first.dy * scaleY),
          paint.strokeWidth / 2,
          paint..style = PaintingStyle.fill,
        );
      } else {
        final path = Path()
          ..moveTo(stroke.points.first.dx * scaleX,
              stroke.points.first.dy * scaleY);
        for (int i = 1; i < stroke.points.length; i++) {
          path.lineTo(
              stroke.points[i].dx * scaleX, stroke.points[i].dy * scaleY);
        }
        canvas.drawPath(path, paint);
      }
    }
  }

  @override
  bool shouldRepaint(covariant MultiColorStrokePainter oldDelegate) => true;
}

class AnimatedBackgroundLayer extends StatefulWidget {
  final BgTheme theme;
  final bool isAmoledBlack;

  const AnimatedBackgroundLayer({
    super.key,
    required this.theme,
    required this.isAmoledBlack,
  });

  @override
  State<AnimatedBackgroundLayer> createState() =>
      _AnimatedBackgroundLayerState();
}

class _AnimatedBackgroundLayerState extends State<AnimatedBackgroundLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    )..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        return CustomPaint(
          painter: _BackgroundThemePainter(
            progress: _controller.value,
            theme: widget.theme,
            isAmoledBlack: widget.isAmoledBlack,
          ),
        );
      },
    );
  }
}

class _BackgroundThemePainter extends CustomPainter {
  final double progress;
  final BgTheme theme;
  final bool isAmoledBlack;

  _BackgroundThemePainter({
    required this.progress,
    required this.theme,
    required this.isAmoledBlack,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;

    if (isAmoledBlack) {
      canvas.drawRect(rect, Paint()..color = Colors.black);
    }

    switch (theme) {
      case BgTheme.beach:
        _paintBeach(canvas, size, rect);
        break;
      case BgTheme.spring:
        _paintSpring(canvas, size, rect);
        break;
      case BgTheme.starry:
        _paintStarryNight(canvas, size, rect);
        break;
    }
  }

  void _paintBeach(Canvas canvas, Size size, Rect rect) {
    if (!isAmoledBlack) {
      final bg = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF0F2942), Color(0xFF0C4A6E), Color(0xFF082F49)],
        ).createShader(rect);
      canvas.drawRect(rect, bg);
    }

    final sunGlow = Paint()
      ..shader = RadialGradient(
        colors: [
          const Color(0xFFFDE047).withValues(alpha: 0.22),
          Colors.transparent,
        ],
      ).createShader(Rect.fromCircle(
        center: Offset(size.width * 0.78, size.height * 0.16),
        radius: 140,
      ));
    canvas.drawCircle(
        Offset(size.width * 0.78, size.height * 0.16), 140, sunGlow);

    for (int layer = 0; layer < 3; layer++) {
      final wavePaint = Paint()
        ..color = const Color(0xFF38BDF8)
            .withValues(alpha: 0.08 + layer * 0.04);
      final path = Path()..moveTo(0, size.height);
      final baseHeight = size.height * (0.72 + layer * 0.07);
      final phase = progress * 2 * math.pi + layer * 1.4;

      for (double x = 0; x <= size.width; x += 8) {
        final y = baseHeight +
            math.sin((x / size.width * 2 * math.pi) + phase) * (10 + layer * 3);
        path.lineTo(x, y);
      }
      path.lineTo(size.width, size.height);
      path.close();
      canvas.drawPath(path, wavePaint);
    }
  }

  void _paintSpring(Canvas canvas, Size size, Rect rect) {
    if (!isAmoledBlack) {
      final bg = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1F1124), Color(0xFF2D1635), Color(0xFF140D1A)],
        ).createShader(rect);
      canvas.drawRect(rect, bg);
    }

    final petalPaint = Paint()
      ..color = const Color(0xFFF9A8D4).withValues(alpha: 0.35);

    for (int i = 0; i < 24; i++) {
      final seed = i * 37.0;
      final t = (progress + (i / 24.0)) % 1.0;
      final startX = (seed * 29) % size.width;
      final sway = math.sin(t * 2 * math.pi + i) * 28;
      final x = (startX + sway) % size.width;
      final y = t * size.height;

      canvas.save();
      canvas.translate(x, y);
      canvas.rotate(t * 4 * math.pi + i);
      canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: 9, height: 5),
        petalPaint,
      );
      canvas.restore();
    }
  }

  void _paintStarryNight(Canvas canvas, Size size, Rect rect) {
    if (!isAmoledBlack) {
      final bg = Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF070913), Color(0xFF0F172A), Color(0xFF090D16)],
        ).createShader(rect);
      canvas.drawRect(rect, bg);
    }

    for (int i = 0; i < 45; i++) {
      final x = ((i * 73) % 100) / 100.0 * size.width;
      final y = ((i * 139) % 100) / 100.0 * size.height;
      final twinkle =
          0.25 + 0.75 * (0.5 + 0.5 * math.sin(progress * 2 * math.pi + i));
      final starPaint = Paint()
        ..color = Colors.white.withValues(alpha: twinkle * 0.7);
      canvas.drawCircle(Offset(x, y), (i % 3 == 0) ? 1.8 : 1.1, starPaint);
    }

    final meteorT = (progress * 2.0) % 1.0;
    if (meteorT < 0.35) {
      final norm = meteorT / 0.35;
      final startX = size.width * (0.85 - norm * 0.65);
      final startY = size.height * (0.10 + norm * 0.35);
      final tailX = startX + 55;
      final tailY = startY - 30;

      final meteorPaint = Paint()
        ..shader = LinearGradient(
          colors: [
            Colors.white.withValues(alpha: 0.85),
            Colors.transparent,
          ],
        ).createShader(Rect.fromPoints(
            Offset(startX, startY), Offset(tailX, tailY)))
        ..strokeWidth = 2.0
        ..strokeCap = StrokeCap.round;

      canvas.drawLine(
          Offset(startX, startY), Offset(tailX, tailY), meteorPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _BackgroundThemePainter oldDelegate) => true;
}