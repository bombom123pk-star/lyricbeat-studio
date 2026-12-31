import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import '../models.dart';
import '../widgets/studio_canvas.dart';

class VideoExportService {
  static const _channel = MethodChannel('com.lyricbeat/video_export');

  /// Renders the studio animation frame-by-frame offscreen and encodes an H.264 MP4
  /// (with the original audio track muxed in) via Android native MediaCodec + MediaMuxer.
  static Future<String> exportMp4({
    required String? audioPath,
    required double durationSec,
    required ExportAspect aspect,
    required ExportResolution resolution,
    required List<BgColorKeyframe> keyframes,
    required VisualizerType visualizer,
    required bool showVisualizer,
    required List<LyricLine> lyrics,
    required LyricTemplate template,
    required LyricAnimation animation,
    required FontOption fontOption,
    required double lyricFontSize,
    required Color accentColor,
    required String? songTitle,
    required void Function(double progress, String status) onProgress,
    bool Function()? isCancelled,
    int fps = 24,
  }) async {
    final size = aspect.sizeFor(resolution);
    final width = size.width.toInt() & ~1;
    final height = size.height.toInt() & ~1;
    final totalDur = durationSec.clamp(2.0, 600.0);
    final totalFrames = (totalDur * fps).ceil();

    final tempDir = await getTemporaryDirectory();
    final fileName = 'lyricbeat_${DateTime.now().millisecondsSinceEpoch}.mp4';
    final outPath = '${tempDir.path}/$fileName';

    onProgress(0.02, 'Video kodlayıcı hazırlanıyor...');
    await _channel.invokeMethod('startExport', {
      'outputPath': outPath,
      'audioPath': audioPath ?? '',
      'width': width,
      'height': height,
      'fps': fps,
      'durationSec': totalDur,
    });

    try {
      for (var i = 0; i < totalFrames; i++) {
        if (isCancelled != null && isCancelled()) {
          await _channel.invokeMethod('cancelExport');
          throw Exception('Dışa aktarma iptal edildi.');
        }

        final timeSec = i / fps;
        final beat = computeBeatEnergy(timeSec, active: true);
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        paintStudioFrame(
          canvas: canvas,
          size: Size(width.toDouble(), height.toDouble()),
          timeSec: timeSec,
          beat: beat,
          keyframes: keyframes,
          visualizer: visualizer,
          showVisualizer: showVisualizer,
          lyrics: lyrics,
          template: template,
          animation: animation,
          fontOption: fontOption,
          lyricFontSize: lyricFontSize,
          accentColor: accentColor,
          songTitle: songTitle,
        );
        final pic = recorder.endRecording();
        final img = await pic.toImage(width, height);
        final byteData = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
        pic.dispose();
        img.dispose();

        if (byteData != null) {
          await _channel.invokeMethod('pushFrame', {
            'rgba': byteData.buffer.asUint8List(),
            'frameIndex': i,
          });
        }

        if (i % 4 == 0 || i == totalFrames - 1) {
          final p = (i + 1) / totalFrames;
          onProgress(0.05 + p * 0.85, 'Kare işleniyor: ${i + 1}/$totalFrames');
        }
      }

      onProgress(0.94, 'Ses ve video birleştiriliyor...');
      final savedPath = await _channel.invokeMethod<String>('finishExport') ?? outPath;

      // Ensure file exists before returning
      if (!savedPath.startsWith('content://') && !await File(savedPath).exists()) {
        throw Exception('MP4 dosyası oluşturulamadı.');
      }
      onProgress(1.0, 'Tamamlandı!');
      return savedPath;
    } catch (e) {
      try {
        await _channel.invokeMethod('cancelExport');
      } catch (_) {}
      rethrow;
    }
  }
}
