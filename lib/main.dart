import 'dart:async';
import 'dart:io';
import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models.dart';
import 'services/auto_subtitle_service.dart';
import 'services/video_export_service.dart';
import 'widgets/studio_canvas.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const LyricBeatApp());
}

class LyricBeatApp extends StatelessWidget {
  const LyricBeatApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'LyricBeat Studio',
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark(useMaterial3: true).copyWith(
        scaffoldBackgroundColor: const Color(0xFF090912),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF9D4EDD),
          secondary: Color(0xFFFF4D8D),
          tertiary: Color(0xFF00E5FF),
          surface: Color(0xFF141422),
        ),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0D0D1A),
          elevation: 0,
        ),
      ),
      home: const StudioHomePage(),
    );
  }
}

class StudioHomePage extends StatefulWidget {
  const StudioHomePage({super.key});

  @override
  State<StudioHomePage> createState() => _StudioHomePageState();
}

class _StudioHomePageState extends State<StudioHomePage> with SingleTickerProviderStateMixin {
  final AudioPlayer _player = AudioPlayer();
  late final Ticker _ticker;

  // High-frequency time notifier drives ONLY the CustomPaint canvas (zero widget rebuilds!)
  final ValueNotifier<double> _timeNotifier = ValueNotifier<double>(0.0);
  // Low-frequency notifier (4 Hz) drives ONLY the slider & timer text
  final ValueNotifier<double> _uiTimeNotifier = ValueNotifier<double>(0.0);
  double _lastUiSyncSec = 0.0;
  double _frameAccum = 0.0;

  // Audio state
  String? _audioPath;
  String _songTitle = 'Demo Ritim Önizleme';
  bool _isPlaying = true; // Demo beat plays immediately on open
  double _durationSec = 32.0;
  Duration _lastTick = Duration.zero;

  // Mode & performance
  bool _pureEditorMode = false;
  bool _ecoMode = false; // true = 30fps ultra-light mode for weak/hot devices
  int _studioTab = 0; // 0: Obje, 1: Şablon, 2: Arka Plan, 3: Sözler
  int _tapSyncIndex = 0;

  // Visual settings
  VisualizerType _visualizer = VisualizerType.pulseOrb;
  LyricTemplate _template = LyricTemplate.blender;
  LyricAnimation _animation = LyricAnimation.pop;
  FontOption _fontOption = kFontOptions.first;
  double _lyricFontSize = 28.0;
  Color _accentColor = const Color(0xFFB5179E);

  // Timeline keyframes (background colors by second)
  late List<BgColorKeyframe> _keyframes;
  late List<LyricLine> _lyrics;

  // API Settings (saved locally via SharedPreferences)
  String _geminiKey = '';
  String _geminiModel = 'gemini-2.5-flash';
  String _whisperKey = '';
  String _whisperEndpoint = 'https://api.openai.com/v1/audio/transcriptions';
  String _whisperModel = 'whisper-1';

  // Cached model lists from live API discovery
  List<ModelInfo> _geminiModels = kDefaultGeminiModels;
  List<ModelInfo> _whisperModels = kWhisperPresets.first.fallbackModels;

  bool _busy = false;
  String _busyText = '';

  static const _accentPalette = [
    Color(0xFFB5179E),
    Color(0xFFFF4D8D),
    Color(0xFF00E5FF),
    Color(0xFF7B2CBF),
    Color(0xFFFF9E00),
    Color(0xFF2EC4B6),
  ];

  double get _currentSec => _timeNotifier.value;

  @override
  void initState() {
    super.initState();
    _initDemoData();
    _loadPrefs();
    _bindAudioListeners();
    _ticker = createTicker((elapsed) {
      if (_lastTick == Duration.zero) {
        _lastTick = elapsed;
        return;
      }
      final dt = (elapsed - _lastTick).inMicroseconds / 1e6;
      _lastTick = elapsed;
      if (!_isPlaying) return;

      // Throttle to 30fps in ecoMode to save battery & eliminate frame drops on entry-level GPUs
      if (_ecoMode) {
        _frameAccum += dt;
        if (_frameAccum < 0.032) return;
        final step = _frameAccum;
        _frameAccum = 0.0;
        _advanceTime(step);
      } else {
        _advanceTime(dt);
      }
    })..start();
  }

  void _advanceTime(double dt) {
    var next = _timeNotifier.value + dt;
    if (_audioPath == null) {
      if (next >= _durationSec) next = 0.0;
    } else {
      if (next > _durationSec) next = _durationSec;
    }
    _timeNotifier.value = next; // Repaints ONLY the CustomPaint canvas!

    // Update slider & timer text at most ~4 times/second
    if ((next - _lastUiSyncSec).abs() >= 0.25) {
      _lastUiSyncSec = next;
      _uiTimeNotifier.value = next;
    }
  }

  void _initDemoData() {
    _keyframes = [
      BgColorKeyframe(
        id: 'kf_1',
        startSec: 0,
        endSec: 10,
        colorTop: const Color(0xFF1A0B2E),
        colorBottom: const Color(0xFF090D24),
        fadeSec: 1.5,
      ),
      BgColorKeyframe(
        id: 'kf_2',
        startSec: 10,
        endSec: 21,
        colorTop: const Color(0xFF3C093C),
        colorBottom: const Color(0xFF160B29),
        fadeSec: 2.0,
      ),
      BgColorKeyframe(
        id: 'kf_3',
        startSec: 21,
        endSec: 32,
        colorTop: const Color(0xFF0A2A43),
        colorBottom: const Color(0xFF1E0836),
        fadeSec: 2.0,
      ),
    ];

    _lyrics = [
      LyricLine(id: 'd1', startSec: 0.0, endSec: 4.5, text: 'Ritim başlasın, ışıklar yansın'),
      LyricLine(id: 'd2', startSec: 4.6, endSec: 9.5, text: 'Her vuruşta kalbim yeniden atsın'),
      LyricLine(id: 'd3', startSec: 9.6, endSec: 15.0, text: 'Gece mor, sahne neon parlıyor'),
      LyricLine(id: 'd4', startSec: 15.1, endSec: 21.0, text: 'Aşkın sesiyle her yer canlanıyor'),
      LyricLine(id: 'd5', startSec: 21.1, endSec: 26.5, text: 'Blender stilinde sözler parlar'),
      LyricLine(id: 'd6', startSec: 26.6, endSec: 32.0, text: 'Kendi şarkını yükle, videonu kaydet'),
    ];
  }

  Future<void> _loadPrefs() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _geminiKey = p.getString('gemini_key') ?? '';
      _geminiModel = p.getString('gemini_model') ?? 'gemini-2.5-flash';
      _whisperKey = p.getString('whisper_key') ?? '';
      _whisperEndpoint = p.getString('whisper_endpoint') ?? 'https://api.openai.com/v1/audio/transcriptions';
      _whisperModel = p.getString('whisper_model') ?? 'whisper-1';
      _ecoMode = p.getBool('eco_mode') ?? false;
    });
  }

  Future<void> _savePrefs() async {
    final p = await SharedPreferences.getInstance();
    await p.setString('gemini_key', _geminiKey);
    await p.setString('gemini_model', _geminiModel);
    await p.setString('whisper_key', _whisperKey);
    await p.setString('whisper_endpoint', _whisperEndpoint);
    await p.setString('whisper_model', _whisperModel);
    await p.setBool('eco_mode', _ecoMode);
  }

  void _bindAudioListeners() {
    _player.onDurationChanged.listen((d) {
      if (!mounted || d.inMilliseconds <= 0) return;
      setState(() {
        _durationSec = d.inMilliseconds / 1000.0;
        if (_keyframes.isNotEmpty) {
          _keyframes.last.endSec = _durationSec;
        }
      });
    });
    _player.onPositionChanged.listen((pos) {
      if (!mounted) return;
      final sec = pos.inMilliseconds / 1000.0;
      // Only snap when drift > 0.25s so playback stays silky-smooth
      if ((sec - _timeNotifier.value).abs() > 0.25) {
        _timeNotifier.value = sec;
      }
    });
    _player.onPlayerStateChanged.listen((state) {
      if (!mounted) return;
      final playing = state == PlayerState.playing;
      if (playing != _isPlaying) {
        setState(() => _isPlaying = playing);
      }
    });
    _player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _isPlaying = false;
      });
      _timeNotifier.value = 0.0;
      _uiTimeNotifier.value = 0.0;
      _lastUiSyncSec = 0.0;
    });
  }

  @override
  void dispose() {
    _ticker.dispose();
    _timeNotifier.dispose();
    _uiTimeNotifier.dispose();
    _player.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? const Color(0xFFB00020) : const Color(0xFF282046),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _pickAudio() async {
    try {
      final files = await FilePicker.pickFiles(type: FileType.audio);
      if (files.isEmpty) return;
      final picked = files.first;
      final path = picked.path;
      if (path == null) return;
      await _player.stop();
      await _player.setSource(DeviceFileSource(path));
      final name = picked.name.replaceAll(RegExp(r'\.[^.]+$'), '');
      setState(() {
        _audioPath = path;
        _songTitle = name;
      });
      _timeNotifier.value = 0.0;
      _uiTimeNotifier.value = 0.0;
      _lastUiSyncSec = 0.0;
      await _player.resume();
      _snack('Şarkı yüklendi: $name');
    } catch (e) {
      _snack('Şarkı yüklenemedi: $e', error: true);
    }
  }

  Future<void> _togglePlay() async {
    if (_audioPath == null) {
      setState(() => _isPlaying = !_isPlaying);
      return;
    }
    if (_isPlaying) {
      await _player.pause();
    } else {
      await _player.resume();
    }
  }

  Future<void> _seekTo(double sec) async {
    final clamped = sec.clamp(0.0, _durationSec > 0 ? _durationSec : 1.0);
    _timeNotifier.value = clamped;
    _uiTimeNotifier.value = clamped;
    _lastUiSyncSec = clamped;
    if (_audioPath != null) {
      await _player.seek(Duration(milliseconds: (clamped * 1000).round()));
    }
  }

  Future<void> _importSubtitleFile() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['lrc', 'srt', 'txt'],
      );
      if (files.isEmpty) return;
      final path = files.first.path;
      if (path == null) return;
      final content = await File(path).readAsString();
      final parsed = SubtitleCodec.parse(content, totalDurationSec: _durationSec);
      if (parsed.isEmpty) {
        _snack('Dosyada geçerli LRC/SRT satırı bulunamadı.', error: true);
        return;
      }
      setState(() {
        _lyrics = parsed;
        _tapSyncIndex = 0;
      });
      _snack('${parsed.length} altyazı satırı içe aktarıldı!');
    } catch (e) {
      _snack('Dosya okunamadı: $e', error: true);
    }
  }

  Future<void> _exportSubtitleFile(bool asSrt) async {
    try {
      final dir = await getExternalStorageDirectory() ?? await getApplicationDocumentsDirectory();
      final ext = asSrt ? 'srt' : 'lrc';
      final content = asSrt ? SubtitleCodec.toSrt(_lyrics) : SubtitleCodec.toLrc(_lyrics);
      final safeName = _songTitle.replaceAll(RegExp(r'[^\w\-]'), '_');
      final file = File('${dir.path}/${safeName}_${DateTime.now().millisecondsSinceEpoch}.$ext');
      await file.writeAsString(content);
      _snack('Kaydedildi: ${file.path}');
    } catch (e) {
      _snack('Kaydetme hatası: $e', error: true);
    }
  }

  Future<void> _runGeminiAutoSubtitle() async {
    if (_audioPath == null) {
      _snack('Önce bir şarkı/ses dosyası yükle.', error: true);
      return;
    }
    if (_geminiKey.trim().isEmpty) {
      _openSettingsSheet();
      _snack('Önce Ayarlar\'dan Gemini API anahtarını gir.', error: true);
      return;
    }
    setState(() {
      _busy = true;
      _busyText = 'Gemini ($_geminiModel) sesi dinliyor ve altyazı çıkarıyor...';
    });
    try {
      final lines = await AutoSubtitleService.transcribeWithGemini(
        audioPath: _audioPath!,
        apiKey: _geminiKey,
        model: _geminiModel,
      );
      if (lines.isEmpty) throw Exception('Altyazı satırı çıkarılamadı.');
      setState(() {
        _lyrics = lines;
        _tapSyncIndex = 0;
      });
      _snack('Gemini ile ${lines.length} otomatik altyazı oluşturuldu!');
    } catch (e) {
      _snack('Gemini hatası: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _runWhisperAutoSubtitle() async {
    if (_audioPath == null) {
      _snack('Önce bir şarkı/ses dosyası yükle.', error: true);
      return;
    }
    if (_whisperKey.trim().isEmpty) {
      _openSettingsSheet();
      _snack('Önce Ayarlar\'dan Whisper API anahtarını gir.', error: true);
      return;
    }
    setState(() {
      _busy = true;
      _busyText = 'Whisper ($_whisperModel) altyazıları oluşturuyor...';
    });
    try {
      final lines = await AutoSubtitleService.transcribeWithWhisper(
        audioPath: _audioPath!,
        apiKey: _whisperKey,
        endpoint: _whisperEndpoint,
        model: _whisperModel,
      );
      setState(() {
        _lyrics = lines;
        _tapSyncIndex = 0;
      });
      _snack('Whisper ile ${lines.length} altyazı oluşturuldu!');
    } catch (e) {
      _snack('Whisper hatası: $e', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _openAutoSubtitleSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF151526),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => Padding(
        padding: EdgeInsets.fromLTRB(20, 18, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Otomatik Altyazı Stüdyosu', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            const Text('CapCut tarzı ses → metin, LRC/SRT veya hızlı dağıtım', style: TextStyle(color: Colors.white60, fontSize: 13)),
            const SizedBox(height: 16),
            _SheetActionTile(
              icon: Icons.auto_awesome_rounded,
              color: const Color(0xFF00E5FF),
              title: 'Gemini API ile Otomatik Altyazı',
              subtitle: _geminiKey.isEmpty ? 'Önerilen • Ayarlardan API anahtarı ekle' : 'Hazır ($_geminiModel) • Sesi analiz eder',
              onTap: () {
                Navigator.pop(ctx);
                _runGeminiAutoSubtitle();
              },
            ),
            const SizedBox(height: 10),
            _SheetActionTile(
              icon: Icons.graphic_eq_rounded,
              color: const Color(0xFF9D4EDD),
              title: 'Whisper / OpenAI / Groq API',
              subtitle: _whisperKey.isEmpty ? 'Tüm modeller • Anahtar gerekli' : 'Hazır ($_whisperModel)',
              onTap: () {
                Navigator.pop(ctx);
                _runWhisperAutoSubtitle();
              },
            ),
            const SizedBox(height: 10),
            _SheetActionTile(
              icon: Icons.upload_file_rounded,
              color: const Color(0xFFFF4D8D),
              title: '.LRC / .SRT Dosyası İçe Aktar',
              subtitle: 'Hazır zamanlamalı şarkı sözlerini yükle',
              onTap: () {
                Navigator.pop(ctx);
                _importSubtitleFile();
              },
            ),
            const SizedBox(height: 10),
            _SheetActionTile(
              icon: Icons.edit_note_rounded,
              color: const Color(0xFFFFB703),
              title: 'Sözleri Yapıştır & Otomatik Dağıt',
              subtitle: 'Satırları şarkı süresine göre otomatik yerleştir',
              onTap: () {
                Navigator.pop(ctx);
                _openPasteLyricsDialog();
              },
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _exportSubtitleFile(true);
                    },
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('.SRT Kaydet'),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      _exportSubtitleFile(false);
                    },
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('.LRC Kaydet'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _openPasteLyricsDialog() {
    final ctrl = TextEditingController(text: _lyrics.map((e) => e.text).join('\n'));
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF18182B),
        title: const Text('Şarkı Sözlerini Yapıştır'),
        content: TextField(
          controller: ctrl,
          maxLines: 10,
          decoration: const InputDecoration(
            hintText: 'Her satıra bir söz yaz...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('İptal')),
          FilledButton(
            onPressed: () {
              final lines = SubtitleCodec.autoDistribute(ctrl.text, _durationSec);
              if (lines.isNotEmpty) {
                setState(() {
                  _lyrics = lines;
                  _tapSyncIndex = 0;
                });
                _snack('${lines.length} satır otomatik dağıtıldı!');
              }
              Navigator.pop(ctx);
            },
            child: const Text('Dağıt'),
          ),
        ],
      ),
    );
  }

  /// Opens a searchable picker showing ALL models fetched from the API.
  Future<void> _showModelPicker({
    required String title,
    required List<ModelInfo> models,
    required String selectedId,
    required void Function(String id) onSelect,
  }) async {
    var query = '';
    await showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF151526),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setM) {
          final filtered = models.where((m) {
            if (query.isEmpty) return true;
            final q = query.toLowerCase();
            return m.id.toLowerCase().contains(q) || m.displayName.toLowerCase().contains(q);
          }).toList();

          return DraggableScrollableSheet(
            expand: false,
            initialChildSize: 0.72,
            maxChildSize: 0.92,
            minChildSize: 0.45,
            builder: (ctx, scrollCtrl) => Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text('$title (${filtered.length})', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 10),
                      TextField(
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search_rounded),
                          hintText: 'Model ara...',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (v) => setM(() => query = v.trim()),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: ListView.builder(
                    controller: scrollCtrl,
                    itemCount: filtered.length,
                    itemBuilder: (ctx, i) {
                      final m = filtered[i];
                      final isSel = m.id == selectedId;
                      return ListTile(
                        dense: true,
                        selected: isSel,
                        leading: Icon(
                          isSel ? Icons.check_circle_rounded : Icons.smart_toy_outlined,
                          color: isSel ? const Color(0xFF00E5FF) : Colors.white54,
                        ),
                        title: Text(m.id, style: TextStyle(fontWeight: isSel ? FontWeight.bold : FontWeight.w500)),
                        subtitle: m.displayName != m.id
                            ? Text(m.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))
                            : (m.description.isNotEmpty
                                ? Text(m.description, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11))
                                : null),
                        onTap: () {
                          onSelect(m.id);
                          Navigator.pop(ctx);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  void _openSettingsSheet() {
    final gemKeyCtrl = TextEditingController(text: _geminiKey);
    final gemModelCtrl = TextEditingController(text: _geminiModel);
    final whKeyCtrl = TextEditingController(text: _whisperKey);
    final whEndCtrl = TextEditingController(text: _whisperEndpoint);
    final whModelCtrl = TextEditingController(text: _whisperModel);
    bool loadingGemModels = false;
    bool loadingWhModels = false;
    String gemStatus = '${_geminiModels.length} model hazır';
    String whStatus = '${_whisperModels.length} model hazır';

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF151526),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => Padding(
          padding: EdgeInsets.fromLTRB(20, 18, 20, MediaQuery.of(ctx).viewInsets.bottom + 24),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text('API & Model Seçici', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                const Text('Anahtarlar sadece telefonunda saklanır.', style: TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 14),

                // --- GEMINI SECTION ---
                const Text('Gemini API (Önerilen)', style: TextStyle(color: Color(0xFF00E5FF), fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 6),
                TextField(
                  controller: gemKeyCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'Gemini API Anahtarı',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: gemModelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Seçili Gemini Model',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: loadingGemModels
                          ? null
                          : () async {
                              setS(() {
                                loadingGemModels = true;
                                gemStatus = 'Canlı model listesi çekiliyor...';
                              });
                              try {
                                final list = await AutoSubtitleService.fetchGeminiModels(gemKeyCtrl.text);
                                setState(() => _geminiModels = list);
                                setS(() {
                                  loadingGemModels = false;
                                  gemStatus = '${list.length} desteklenen model bulundu';
                                });
                                if (!ctx.mounted) return;
                                await _showModelPicker(
                                  title: 'Gemini Modelleri',
                                  models: list,
                                  selectedId: gemModelCtrl.text.trim(),
                                  onSelect: (id) => setS(() => gemModelCtrl.text = id),
                                );
                              } catch (e) {
                                setS(() {
                                  loadingGemModels = false;
                                  gemStatus = 'Liste alınamadı (varsayılan gösteriliyor)';
                                });
                                if (!ctx.mounted) return;
                                await _showModelPicker(
                                  title: 'Gemini Modelleri (Varsayılan)',
                                  models: _geminiModels,
                                  selectedId: gemModelCtrl.text.trim(),
                                  onSelect: (id) => setS(() => gemModelCtrl.text = id),
                                );
                              }
                            },
                      icon: loadingGemModels
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.list_rounded, size: 18),
                      label: const Text('Seç'),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(gemStatus, style: const TextStyle(fontSize: 11, color: Colors.white54)),
                ),

                const Divider(height: 28),

                // --- WHISPER / OPENAI / GROQ SECTION ---
                const Text('Diğer API (OpenAI / Groq / Özel)', style: TextStyle(color: Color(0xFF9D4EDD), fontWeight: FontWeight.w700, fontSize: 13)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: kWhisperPresets.map((preset) {
                    final active = whEndCtrl.text.trim() == preset.endpoint;
                    return ChoiceChip(
                      label: Text(preset.label, style: const TextStyle(fontSize: 12)),
                      selected: active,
                      onSelected: (_) => setS(() {
                        whEndCtrl.text = preset.endpoint;
                        whModelCtrl.text = preset.defaultModel;
                        _whisperModels = preset.fallbackModels;
                        whStatus = '${preset.fallbackModels.length} varsayılan model hazır';
                      }),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: whKeyCtrl,
                  obscureText: true,
                  decoration: const InputDecoration(
                    labelText: 'API Anahtarı (Bearer)',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: whEndCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Endpoint URL',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: whModelCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Seçili Model',
                          isDense: true,
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    FilledButton.tonalIcon(
                      onPressed: loadingWhModels
                          ? null
                          : () async {
                              setS(() {
                                loadingWhModels = true;
                                whStatus = 'API\'den tüm modeller alınıyor...';
                              });
                              try {
                                final list = await AutoSubtitleService.fetchOpenAiCompatibleModels(
                                  transcriptionEndpoint: whEndCtrl.text,
                                  apiKey: whKeyCtrl.text,
                                );
                                setState(() => _whisperModels = list);
                                setS(() {
                                  loadingWhModels = false;
                                  whStatus = '${list.length} desteklenen model bulundu';
                                });
                                if (!ctx.mounted) return;
                                await _showModelPicker(
                                  title: 'API Modelleri',
                                  models: list,
                                  selectedId: whModelCtrl.text.trim(),
                                  onSelect: (id) => setS(() => whModelCtrl.text = id),
                                );
                              } catch (_) {
                                setS(() {
                                  loadingWhModels = false;
                                  whStatus = 'Liste alınamadı (varsayılan gösteriliyor)';
                                });
                                if (!ctx.mounted) return;
                                await _showModelPicker(
                                  title: 'API Modelleri (Varsayılan)',
                                  models: _whisperModels,
                                  selectedId: whModelCtrl.text.trim(),
                                  onSelect: (id) => setS(() => whModelCtrl.text = id),
                                );
                              }
                            },
                      icon: loadingWhModels
                          ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.list_rounded, size: 18),
                      label: const Text('Seç'),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text(whStatus, style: const TextStyle(fontSize: 11, color: Colors.white54)),
                ),

                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () {
                    setState(() {
                      _geminiKey = gemKeyCtrl.text.trim();
                      _geminiModel = gemModelCtrl.text.trim().isEmpty ? 'gemini-2.5-flash' : gemModelCtrl.text.trim();
                      _whisperKey = whKeyCtrl.text.trim();
                      _whisperEndpoint = whEndCtrl.text.trim().isEmpty
                          ? 'https://api.openai.com/v1/audio/transcriptions'
                          : whEndCtrl.text.trim();
                      _whisperModel = whModelCtrl.text.trim().isEmpty ? 'whisper-1' : whModelCtrl.text.trim();
                    });
                    _savePrefs();
                    Navigator.pop(ctx);
                    _snack('Ayarlar kaydedildi.');
                  },
                  icon: const Icon(Icons.save_rounded),
                  label: const Text('Kaydet'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openExportVideoSheet() {
    ExportAspect aspect = ExportAspect.vertical;
    ExportResolution resolution = ExportResolution.p720;
    bool exporting = false;
    bool cancelled = false;
    double progress = 0.0;
    String status = 'Hazır';
    String? savedPath;

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF151526),
      isDismissible: false,
      enableDrag: false,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const Expanded(child: Text('MP4 Video Kaydet', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
                  if (!exporting) IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                ],
              ),
              const SizedBox(height: 12),
              if (!exporting && savedPath == null) ...[
                const Text('Format', style: TextStyle(color: Colors.white70, fontSize: 13)),
                const SizedBox(height: 8),
                Row(
                  children: ExportAspect.values.map((a) {
                    final sel = a == aspect;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: ChoiceChip(
                          label: Text('${a.label}\n${a.subtitle}', textAlign: TextAlign.center, style: const TextStyle(fontSize: 11)),
                          selected: sel,
                          onSelected: (_) => setModalState(() => aspect = a),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),
                const Text('Çözünürlük', style: TextStyle(color: Colors.white70, fontSize: 13)),
                const SizedBox(height: 8),
                Row(
                  children: ExportResolution.values.map((r) {
                    final sel = r == resolution;
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: ChoiceChip(
                          label: Text('${r.label} • ${r.subtitle}', style: const TextStyle(fontSize: 12)),
                          selected: sel,
                          onSelected: (_) => setModalState(() => resolution = r),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () async {
                    setModalState(() {
                      exporting = true;
                      progress = 0.0;
                      status = 'Başlatılıyor...';
                    });
                    if (_isPlaying) await _togglePlay();
                    try {
                      final out = await VideoExportService.exportMp4(
                        audioPath: _audioPath,
                        durationSec: _durationSec,
                        aspect: aspect,
                        resolution: resolution,
                        keyframes: _keyframes,
                        visualizer: _visualizer,
                        showVisualizer: !_pureEditorMode,
                        lyrics: _lyrics,
                        template: _template,
                        animation: _animation,
                        fontOption: _fontOption,
                        lyricFontSize: _lyricFontSize,
                        accentColor: _accentColor,
                        songTitle: _songTitle,
                        fps: _ecoMode ? 20 : 24,
                        isCancelled: () => cancelled,
                        onProgress: (p, s) {
                          setModalState(() {
                            progress = p;
                            status = s;
                          });
                        },
                      );
                      setModalState(() {
                        exporting = false;
                        savedPath = out;
                      });
                    } catch (e) {
                      setModalState(() {
                        exporting = false;
                        status = 'Hata: $e';
                      });
                      _snack('Video hatası: $e', error: true);
                    }
                  },
                  icon: const Icon(Icons.movie_creation_rounded),
                  label: const Text('Videoyu Oluştur (MP4)'),
                ),
              ] else if (exporting) ...[
                LinearProgressIndicator(value: progress, minHeight: 8, borderRadius: BorderRadius.circular(8)),
                const SizedBox(height: 10),
                Text('$status (${(progress * 100).round()}%)', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white70)),
                const SizedBox(height: 16),
                OutlinedButton(
                  onPressed: () => setModalState(() => cancelled = true),
                  child: const Text('İptal Et'),
                ),
              ] else ...[
                const Icon(Icons.check_circle_rounded, color: Color(0xFF00E676), size: 48),
                const SizedBox(height: 10),
                const Text('Video Kaydedildi!', textAlign: TextAlign.center, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Text(savedPath ?? '', textAlign: TextAlign.center, style: const TextStyle(color: Colors.white60, fontSize: 12)),
                const SizedBox(height: 16),
                FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Kapat')),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _tapSyncCurrentLine() {
    if (_lyrics.isEmpty) return;
    setState(() {
      final i = _tapSyncIndex.clamp(0, _lyrics.length - 1);
      final now = double.parse(_currentSec.toStringAsFixed(2));
      _lyrics[i].startSec = now;
      if (i > 0) {
        _lyrics[i - 1].endSec = (now - 0.05).clamp(_lyrics[i - 1].startSec + 0.3, _durationSec);
      }
      _lyrics[i].endSec = (now + 3.5).clamp(now + 0.5, _durationSec > now ? _durationSec : now + 3.5);
      if (_tapSyncIndex < _lyrics.length - 1) {
        _tapSyncIndex++;
      } else {
        _tapSyncIndex = 0;
      }
    });
  }

  void _editKeyframeDialog(BgColorKeyframe? existing) {
    final startCtrl = TextEditingController(text: (existing?.startSec ?? _currentSec).toStringAsFixed(1));
    final endCtrl = TextEditingController(text: (existing?.endSec ?? (_currentSec + 8).clamp(0, _durationSec)).toStringAsFixed(1));
    final fadeCtrl = TextEditingController(text: (existing?.fadeSec ?? 1.5).toStringAsFixed(1));
    Color top = existing?.colorTop ?? const Color(0xFF4A00E0);
    Color bottom = existing?.colorBottom ?? const Color(0xFF0A0F2C);

    const colorSwatches = [
      Color(0xFF1A0B2E),
      Color(0xFF4A00E0),
      Color(0xFF8E2DE2),
      Color(0xFFB5179E),
      Color(0xFFFF006E),
      Color(0xFFFF4D8D),
      Color(0xFFFB5607),
      Color(0xFF00B4D8),
      Color(0xFF0A2A43),
      Color(0xFF090D24),
      Color(0xFF003566),
      Color(0xFF16213E),
    ];

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: const Color(0xFF18182B),
          title: Text(existing == null ? 'Yeni Renk Geçişi' : 'Renk Geçişini Düzenle'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  height: 44,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    gradient: LinearGradient(colors: [top, bottom]),
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: startCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Başlangıç (sn)', border: OutlineInputBorder()),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: endCtrl,
                        keyboardType: const TextInputType.numberWithOptions(decimal: true),
                        decoration: const InputDecoration(labelText: 'Bitiş (sn)', border: OutlineInputBorder()),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: fadeCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Geçiş Süresi / Fade (sn)', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                const Text('Üst Renk', style: TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: colorSwatches.map((c) {
                    return GestureDetector(
                      onTap: () => setD(() => top = c),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(color: c == top ? Colors.white : Colors.white24, width: c == top ? 2.5 : 1),
                        ),
                      ),
                    );
                  }).toList(),
                ),
                const SizedBox(height: 10),
                const Text('Alt Renk', style: TextStyle(fontSize: 12, color: Colors.white70)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: colorSwatches.map((c) {
                    return GestureDetector(
                      onTap: () => setD(() => bottom = c),
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: c,
                          shape: BoxShape.circle,
                          border: Border.all(color: c == bottom ? Colors.white : Colors.white24, width: c == bottom ? 2.5 : 1),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
            ),
          ),
          actions: [
            if (existing != null && _keyframes.length > 1)
              TextButton(
                onPressed: () {
                  setState(() => _keyframes.removeWhere((k) => k.id == existing.id));
                  Navigator.pop(ctx);
                },
                child: const Text('Sil', style: TextStyle(color: Colors.redAccent)),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('İptal')),
            FilledButton(
              onPressed: () {
                final s = double.tryParse(startCtrl.text.replaceAll(',', '.')) ?? 0;
                final e = double.tryParse(endCtrl.text.replaceAll(',', '.')) ?? (s + 5);
                final f = double.tryParse(fadeCtrl.text.replaceAll(',', '.')) ?? 1.5;
                setState(() {
                  if (existing != null) {
                    existing.startSec = s;
                    existing.endSec = e > s ? e : s + 1;
                    existing.fadeSec = f.clamp(0.0, 10.0);
                    existing.colorTop = top;
                    existing.colorBottom = bottom;
                  } else {
                    _keyframes.add(BgColorKeyframe(
                      id: 'kf_${DateTime.now().millisecondsSinceEpoch}',
                      startSec: s,
                      endSec: e > s ? e : s + 1,
                      fadeSec: f.clamp(0.0, 10.0),
                      colorTop: top,
                      colorBottom: bottom,
                    ));
                  }
                  _keyframes.sort((a, b) => a.startSec.compareTo(b.startSec));
                });
                Navigator.pop(ctx);
              },
              child: const Text('Kaydet'),
            ),
          ],
        ),
      ),
    );
  }

  void _editLyricDialog(LyricLine line) {
    final textCtrl = TextEditingController(text: line.text);
    final startCtrl = TextEditingController(text: line.startSec.toStringAsFixed(2));
    final endCtrl = TextEditingController(text: line.endSec.toStringAsFixed(2));

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF18182B),
        title: const Text('Altyazıyı Düzenle'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: textCtrl,
              maxLines: 2,
              decoration: const InputDecoration(labelText: 'Metin', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: startCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Başlangıç (sn)', border: OutlineInputBorder()),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: endCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Bitiş (sn)', border: OutlineInputBorder()),
                  ),
                ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              setState(() => _lyrics.removeWhere((e) => e.id == line.id));
              Navigator.pop(ctx);
            },
            child: const Text('Sil', style: TextStyle(color: Colors.redAccent)),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('İptal')),
          FilledButton(
            onPressed: () {
              final s = double.tryParse(startCtrl.text.replaceAll(',', '.')) ?? line.startSec;
              final e = double.tryParse(endCtrl.text.replaceAll(',', '.')) ?? line.endSec;
              setState(() {
                line.text = textCtrl.text.trim();
                line.startSec = s;
                line.endSec = e > s ? e : s + 1.0;
                _lyrics.sort((a, b) => a.startSec.compareTo(b.startSec));
              });
              Navigator.pop(ctx);
            },
            child: const Text('Kaydet'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 12,
        title: Row(
          children: [
            Container(
              width: 28,
              height: 28,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(colors: [_accentColor, const Color(0xFF00E5FF)]),
              ),
              child: const Icon(Icons.music_note_rounded, size: 16, color: Colors.white),
            ),
            const SizedBox(width: 8),
            const Expanded(
              child: Text('LyricBeat Studio', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800), overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        actions: [
          IconButton(tooltip: 'Şarkı Yükle', onPressed: _pickAudio, icon: const Icon(Icons.library_music_rounded)),
          IconButton(tooltip: 'Otomatik Altyazı', onPressed: _openAutoSubtitleSheet, icon: const Icon(Icons.subtitles_rounded, color: Color(0xFF00E5FF))),
          IconButton(tooltip: 'MP4 Video Kaydet', onPressed: _openExportVideoSheet, icon: const Icon(Icons.movie_creation_rounded, color: Color(0xFFFF4D8D))),
          IconButton(tooltip: 'API & Modeller', onPressed: _openSettingsSheet, icon: const Icon(Icons.settings_rounded)),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              // Mode toggle bar
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: SegmentedButton<bool>(
                        style: SegmentedButton.styleFrom(visualDensity: VisualDensity.compact),
                        segments: const [
                          ButtonSegment(value: false, icon: Icon(Icons.auto_awesome_rounded, size: 16), label: Text('Sahne Modu')),
                          ButtonSegment(value: true, icon: Icon(Icons.tune_rounded, size: 16), label: Text('Saf Editör')),
                        ],
                        selected: {_pureEditorMode},
                        onSelectionChanged: (s) => setState(() => _pureEditorMode = s.first),
                      ),
                    ),
                  ],
                ),
              ),

              // Isolated RepaintBoundary Canvas: ONLY this repaints at 30/60fps — ZERO widget tree rebuilds!
              Expanded(
                flex: _pureEditorMode ? 3 : 6,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: RepaintBoundary(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: CustomPaint(
                        isComplex: true,
                        willChange: _isPlaying,
                        painter: StudioCanvasPainter(
                          timeNotifier: _timeNotifier,
                          isPlayingGetter: () => _isPlaying,
                          keyframes: _keyframes,
                          visualizer: _visualizer,
                          showVisualizer: !_pureEditorMode,
                          lyrics: _lyrics,
                          template: _template,
                          animation: _animation,
                          fontOption: _fontOption,
                          lyricFontSize: _lyricFontSize,
                          accentColor: _accentColor,
                          ecoMode: _ecoMode,
                          songTitle: _songTitle,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ),

              // Throttled Transport bar (4 Hz updates only!)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Row(
                  children: [
                    IconButton.filled(
                      onPressed: _togglePlay,
                      style: IconButton.styleFrom(backgroundColor: _accentColor),
                      icon: Icon(_isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ValueListenableBuilder<double>(
                        valueListenable: _uiTimeNotifier,
                        builder: (ctx, sec, _) => Row(
                          children: [
                            Text(formatTime(sec), style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])),
                            Expanded(
                              child: Slider(
                                value: sec.clamp(0.0, _durationSec > 0 ? _durationSec : 1.0),
                                max: _durationSec > 0 ? _durationSec : 1.0,
                                onChanged: _seekTo,
                              ),
                            ),
                            Text(formatTime(_durationSec), style: const TextStyle(fontSize: 12, color: Colors.white60)),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),

              // Bottom Studio Controls
              Expanded(
                flex: _pureEditorMode ? 7 : 4,
                child: Container(
                  decoration: const BoxDecoration(
                    color: Color(0xFF121220),
                    borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
                  ),
                  child: Column(
                    children: [
                      const SizedBox(height: 6),
                      _buildTabBar(),
                      const Divider(height: 1, color: Colors.white10),
                      Expanded(child: _buildTabContent()),
                    ],
                  ),
                ),
              ),
            ],
          ),

          if (_busy)
            Container(
              color: Colors.black54,
              child: Center(
                child: Card(
                  color: const Color(0xFF1B1B30),
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const CircularProgressIndicator(),
                        const SizedBox(height: 14),
                        Text(_busyText, textAlign: TextAlign.center),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTabBar() {
    final tabs = [
      (0, 'Obje', Icons.blur_on_rounded),
      (1, 'Şablon', Icons.text_fields_rounded),
      (2, 'Arka Plan', Icons.palette_rounded),
      (3, 'Sözler', Icons.subtitles_rounded),
    ];
    return Row(
      children: tabs.map((t) {
        final active = _studioTab == t.$1;
        return Expanded(
          child: InkWell(
            onTap: () => setState(() => _studioTab = t.$1),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(t.$3, size: 19, color: active ? const Color(0xFF00E5FF) : Colors.white54),
                  const SizedBox(height: 2),
                  Text(
                    t.$2,
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: active ? FontWeight.bold : FontWeight.normal,
                      color: active ? const Color(0xFF00E5FF) : Colors.white54,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }

  Widget _buildTabContent() {
    switch (_studioTab) {
      case 0:
        return _buildVisualizerTab();
      case 1:
        return _buildTemplateTab();
      case 2:
        return _buildBackgroundTimelineTab();
      case 3:
      default:
        return _buildLyricsEditorTab();
    }
  }

  Widget _buildVisualizerTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Text('Ritimle Canlanan Orta Obje', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: VisualizerType.values.map((v) {
            final sel = _visualizer == v;
            return ChoiceChip(
              avatar: Icon(v.icon, size: 16, color: sel ? Colors.white : Colors.white70),
              label: Text(v.label),
              selected: sel,
              selectedColor: _accentColor,
              onSelected: (_) => setState(() {
                _visualizer = v;
                _pureEditorMode = false;
              }),
            );
          }).toList(),
        ),
        const SizedBox(height: 14),
        const Text('Vurgu Rengi', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
        const SizedBox(height: 8),
        Row(
          children: _accentPalette.map((c) {
            final sel = c == _accentColor;
            return GestureDetector(
              onTap: () => setState(() => _accentColor = c),
              child: Container(
                margin: const EdgeInsets.only(right: 10),
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: c,
                  shape: BoxShape.circle,
                  border: Border.all(color: sel ? Colors.white : Colors.transparent, width: 2.5),
                ),
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          title: const Text('Ultra Hafif Mod (30 FPS / Redmi 14C Eko)', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          subtitle: const Text('Pil tüketimini ve ısınmayı minimuma indirir', style: TextStyle(fontSize: 11, color: Colors.white54)),
          value: _ecoMode,
          onChanged: (v) {
            setState(() => _ecoMode = v);
            _savePrefs();
          },
        ),
      ],
    );
  }

  Widget _buildTemplateTab() {
    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        const Text('Metin Şablonu', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: LyricTemplate.values.map((t) {
            final sel = _template == t;
            return ChoiceChip(
              avatar: Icon(t.icon, size: 16, color: sel ? Colors.white : Colors.white70),
              label: Text(t.label),
              selected: sel,
              selectedColor: t == LyricTemplate.love ? const Color(0xFFFF4D8D) : _accentColor,
              onSelected: (_) => setState(() {
                _template = t;
                if (t == LyricTemplate.love) {
                  _fontOption = kFontOptions[1];
                }
              }),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        const Text('Font & Animasyon', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: kFontOptions.map((f) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text(f.label),
                  selected: _fontOption.id == f.id,
                  onSelected: (_) => setState(() => _fontOption = f),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: LyricAnimation.values.map((a) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  avatar: Icon(a.icon, size: 15),
                  label: Text(a.label),
                  selected: _animation == a,
                  onSelected: (_) => setState(() => _animation = a),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            const Text('Boyut', style: TextStyle(fontSize: 12, color: Colors.white70)),
            Expanded(
              child: Slider(
                value: _lyricFontSize,
                min: 18,
                max: 48,
                onChanged: (v) => setState(() => _lyricFontSize = v),
              ),
            ),
            Text('${_lyricFontSize.round()}', style: const TextStyle(fontSize: 12)),
          ],
        ),
      ],
    );
  }

  void _applyBgPreset(String name, List<(Color, Color)> stops) {
    final seg = (_durationSec > 1 ? _durationSec : 30.0) / stops.length;
    setState(() {
      _keyframes = [
        for (var i = 0; i < stops.length; i++)
          BgColorKeyframe(
            id: 'preset_${name}_$i',
            startSec: double.parse((i * seg).toStringAsFixed(1)),
            endSec: double.parse(((i + 1) * seg).toStringAsFixed(1)),
            colorTop: stops[i].$1,
            colorBottom: stops[i].$2,
            fadeSec: 1.8,
          ),
      ];
    });
    _snack('Tema uygulandı: $name');
  }

  Widget _buildBackgroundTimelineTab() {
    final presets = <(String, List<(Color, Color)>)>[
      ('Cyberpunk', [(const Color(0xFF1A0B2E), const Color(0xFF0A192F)), (const Color(0xFF4A006E), const Color(0xFF003566)), (const Color(0xFF140826), const Color(0xFF005F73))]),
      ('Love Sunset', [(const Color(0xFF3C093C), const Color(0xFF160B29)), (const Color(0xFF800F2F), const Color(0xFF3C096C)), (const Color(0xFF590D22), const Color(0xFF240046))]),
      ('Ocean Deep', [(const Color(0xFF03045E), const Color(0xFF023E8A)), (const Color(0xFF0077B6), const Color(0xFF0A2A43)), (const Color(0xFF023047), const Color(0xFF001219))]),
      ('Midnight Gold', [(const Color(0xFF1A140B), const Color(0xFF0A0908)), (const Color(0xFF3D2B1F), const Color(0xFF1B150E)), (const Color(0xFF2A1E0F), const Color(0xFF090912))]),
      ('Emerald', [(const Color(0xFF062C22), const Color(0xFF090D16)), (const Color(0xFF0B4F3E), const Color(0xFF061E29)), (const Color(0xFF08201E), const Color(0xFF0D1B2A))]),
    ];

    return ListView(
      padding: const EdgeInsets.all(14),
      children: [
        // Live horizontal color timeline strip with playhead
        ValueListenableBuilder<double>(
          valueListenable: _uiTimeNotifier,
          builder: (ctx, sec, _) {
            final ratio = (_durationSec > 0 ? sec / _durationSec : 0.0).clamp(0.0, 1.0);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Zaman Çizelgesi Önizleme', style: TextStyle(fontSize: 12, color: Colors.white60)),
                const SizedBox(height: 6),
                LayoutBuilder(
                  builder: (ctx, c) => Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: Row(
                          children: _keyframes.map((kf) {
                            final flex = ((kf.endSec - kf.startSec).clamp(0.5, 600.0) * 10).round();
                            return Expanded(
                              flex: flex,
                              child: GestureDetector(
                                onTap: () => _seekTo(kf.startSec),
                                child: Container(
                                  height: 26,
                                  decoration: BoxDecoration(
                                    gradient: LinearGradient(colors: [kf.colorTop, kf.colorBottom]),
                                  ),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ),
                      Positioned(
                        left: (c.maxWidth * ratio - 1.5).clamp(0.0, c.maxWidth - 3),
                        top: 0,
                        bottom: 0,
                        child: Container(width: 3, color: Colors.white),
                      ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: 12),

        // 1-tap ready-made theme presets
        const Text('Hazır Temalar', style: TextStyle(fontSize: 12, color: Colors.white70, fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: presets.map((p) {
              return Padding(
                padding: const EdgeInsets.only(right: 8),
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => _applyBgPreset(p.$1, p.$2),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      gradient: LinearGradient(colors: [p.$2.first.$1, p.$2[1].$1]),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Text(p.$1, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: Colors.white)),
                  ),
                ),
              );
            }).toList(),
          ),
        ),
        const SizedBox(height: 14),

        Row(
          children: [
            const Expanded(
              child: Text('Saniye Bazlı Arka Plan Renkleri', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: Colors.white70)),
            ),
            FilledButton.tonalIcon(
              onPressed: () => _editKeyframeDialog(null),
              icon: const Icon(Icons.add_rounded, size: 16),
              label: const Text('Ekle'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        ..._keyframes.map((kf) {
          return Card(
            color: const Color(0xFF1A1A2E),
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              onTap: () => _seekTo(kf.startSec),
              leading: Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(10),
                  gradient: LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [kf.colorTop, kf.colorBottom]),
                  border: Border.all(color: Colors.white24),
                ),
              ),
              title: Text('${formatTime(kf.startSec)} – ${formatTime(kf.endSec)}', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
              subtitle: Text('Geçiş (fade): ${kf.fadeSec.toStringAsFixed(1)} sn', style: const TextStyle(fontSize: 12, color: Colors.white60)),
              trailing: IconButton(
                icon: const Icon(Icons.edit_rounded, size: 18),
                onPressed: () => _editKeyframeDialog(kf),
              ),
            ),
          );
        }),
      ],
    );
  }

  void _shiftAllLyrics(double deltaSec) {
    setState(() {
      for (final l in _lyrics) {
        l.startSec = (l.startSec + deltaSec).clamp(0.0, _durationSec > 0 ? _durationSec : 999.0);
        l.endSec = (l.endSec + deltaSec).clamp(l.startSec + 0.4, _durationSec > l.startSec ? _durationSec : l.startSec + 1.0);
      }
    });
    _snack('Tüm altyazılar ${deltaSec > 0 ? '+' : ''}${deltaSec.toStringAsFixed(1)} sn kaydırıldı.');
  }

  Widget _buildLyricsEditorTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
          child: Row(
            children: [
              Expanded(
                child: FilledButton.icon(
                  onPressed: _tapSyncCurrentLine,
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF4D8D)),
                  icon: const Icon(Icons.touch_app_rounded, size: 18),
                  label: Text('Tap-to-Sync (#${(_tapSyncIndex + 1).clamp(1, _lyrics.isEmpty ? 1 : _lyrics.length)})'),
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: () {
                  setState(() {
                    _lyrics.add(LyricLine(
                      id: 'new_${DateTime.now().millisecondsSinceEpoch}',
                      startSec: _currentSec,
                      endSec: (_currentSec + 3).clamp(0, _durationSec > _currentSec ? _durationSec : _currentSec + 3),
                      text: 'Yeni söz satırı',
                    ));
                    _lyrics.sort((a, b) => a.startSec.compareTo(b.startSec));
                  });
                },
                icon: const Icon(Icons.add_rounded, size: 18),
                label: const Text('Satır'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 2),
          child: Row(
            children: [
              ActionChip(
                avatar: const Icon(Icons.fast_rewind_rounded, size: 14),
                label: const Text('-0.5 sn', style: TextStyle(fontSize: 11)),
                onPressed: () => _shiftAllLyrics(-0.5),
              ),
              const SizedBox(width: 6),
              ActionChip(
                avatar: const Icon(Icons.fast_forward_rounded, size: 14),
                label: const Text('+0.5 sn', style: TextStyle(fontSize: 11)),
                onPressed: () => _shiftAllLyrics(0.5),
              ),
              const SizedBox(width: 6),
              ActionChip(
                avatar: const Icon(Icons.auto_fix_high_rounded, size: 14),
                label: const Text('Eşit Dağıt', style: TextStyle(fontSize: 11)),
                onPressed: () {
                  final text = _lyrics.map((e) => e.text).join('\n');
                  final dist = SubtitleCodec.autoDistribute(text, _durationSec);
                  if (dist.isNotEmpty) {
                    setState(() {
                      _lyrics = dist;
                      _tapSyncIndex = 0;
                    });
                    _snack('Satırlar şarkı süresine eşit dağıtıldı.');
                  }
                },
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
            itemCount: _lyrics.length,
            itemBuilder: (ctx, i) {
              final line = _lyrics[i];
              final isNextTap = i == _tapSyncIndex;
              return Card(
                color: isNextTap ? const Color(0xFF1F223A) : const Color(0xFF181828),
                margin: const EdgeInsets.only(bottom: 6),
                child: ListTile(
                  dense: true,
                  onTap: () => _seekTo(line.startSec),
                  leading: Text(
                    formatTime(line.startSec),
                    style: TextStyle(
                      fontSize: 12,
                      color: isNextTap ? const Color(0xFF00E5FF) : Colors.white60,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  title: Text(line.text, maxLines: 2, overflow: TextOverflow.ellipsis),
                  trailing: IconButton(
                    icon: const Icon(Icons.edit_rounded, size: 18),
                    onPressed: () => _editLyricDialog(line),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

class _SheetActionTile extends StatelessWidget {
  const _SheetActionTile({
    required this.icon,
    required this.color,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF1E1E33),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: color.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(10)),
                child: Icon(icon, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                    const SizedBox(height: 2),
                    Text(subtitle, style: const TextStyle(color: Colors.white60, fontSize: 12)),
                  ],
                ),
              ),
              const Icon(Icons.chevron_right_rounded, color: Colors.white38),
            ],
          ),
        ),
      ),
    );
  }
}
