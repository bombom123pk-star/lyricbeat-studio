import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../models.dart';

/// Deterministic synthetic beat energy curve (0.0 .. 1.0) synced to time + BPM.
double computeBeatEnergy(double timeSec, {double bpm = 122, bool active = true}) {
  if (!active) return 0.12 + 0.04 * math.sin(timeSec * 2.0);
  final beatPos = (timeSec * bpm / 60.0) % 1.0;
  final kick = math.exp(-beatPos * 6.5);
  final sub = 0.5 + 0.5 * math.sin(timeSec * 3.1);
  final shimmer = 0.5 + 0.5 * math.sin(timeSec * 8.7 + 1.2);
  return (kick * 0.72 + sub * 0.18 + shimmer * 0.10).clamp(0.0, 1.0);
}

/// Reusable Paint objects to avoid GC pressure at 60fps on budget Android GPUs (e.g., Redmi 14C / Mali-G52).
final Paint _reusablePaint = Paint()..isAntiAlias = true;
final Paint _strokePaint = Paint()
  ..isAntiAlias = true
  ..style = PaintingStyle.stroke;

/// Cached TextPainters so we NEVER run 6-8 expensive TextPainter.layout() calls every frame.
class _LyricLayoutCache {
  String key = '';
  TextPainter? front;
  TextPainter? measure;
  List<TextPainter> extrudeLayers = const [];
  int lastWordIdx = -1;
}

final _LyricLayoutCache _lyricCache = _LyricLayoutCache();
final Map<String, TextPainter> _watermarkCache = {};

/// Shared canvas renderer used by BOTH the live preview and the offscreen MP4 exporter.
/// Tuned for silky-smooth rendering on budget GPUs (no MaskFilter.blur, cached layouts, low overdraw).
void paintStudioFrame({
  required Canvas canvas,
  required Size size,
  required double timeSec,
  required double beat,
  required List<BgColorKeyframe> keyframes,
  required VisualizerType visualizer,
  required bool showVisualizer,
  required List<LyricLine> lyrics,
  required LyricTemplate template,
  required LyricAnimation animation,
  required FontOption fontOption,
  required double lyricFontSize,
  required Color accentColor,
  String? songTitle,
  bool ecoMode = false,
}) {
  final rect = Offset.zero & size;
  final (topColor, bottomColor) = sampleBackground(keyframes, timeSec);

  // 1. Background gradient (single pass)
  _reusablePaint
    ..style = PaintingStyle.fill
    ..shader = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [topColor, bottomColor],
    ).createShader(rect);
  canvas.drawRect(rect, _reusablePaint);
  _reusablePaint.shader = null;

  // 2. Subtle beat-reactive ambient radial glow (no blur filter — fast radial gradient)
  final glowCenter = Offset(size.width * 0.5, size.height * (showVisualizer ? 0.41 : 0.5));
  final glowRadius = size.shortestSide * (0.52 + beat * 0.14);
  _reusablePaint.shader = RadialGradient(
    colors: [
      accentColor.withValues(alpha: 0.24 + beat * 0.16),
      Colors.transparent,
    ],
  ).createShader(Rect.fromCircle(center: glowCenter, radius: glowRadius));
  canvas.drawCircle(glowCenter, glowRadius, _reusablePaint);
  _reusablePaint.shader = null;

  // 3. Lightweight floating particles (reduced count on eco mode / low-end GPUs)
  final isLove = template == LyricTemplate.love || visualizer == VisualizerType.heartBeat;
  _drawParticles(canvas, size, timeSec, beat, isLove, accentColor, ecoMode ? 10 : 14);

  // 4. Center beat-reactive visualizer
  if (showVisualizer) {
    final center = Offset(size.width * 0.5, size.height * 0.40);
    final radius = size.shortestSide * 0.21;
    switch (visualizer) {
      case VisualizerType.pulseOrb:
        _drawPulseOrb(canvas, center, radius, timeSec, beat, accentColor, topColor);
        break;
      case VisualizerType.cyberRing:
        _drawCyberRing(canvas, center, radius, timeSec, beat, accentColor, ecoMode ? 32 : 40);
        break;
      case VisualizerType.heartBeat:
        _drawHeartBeat(canvas, center, radius, beat);
        break;
      case VisualizerType.waveBars:
        _drawWaveBars(canvas, center, size.width * 0.78, radius * 1.1, timeSec, beat, accentColor, ecoMode ? 18 : 24);
        break;
    }
  }

  // 5. Cached song watermark at top-left
  if (songTitle != null && songTitle.isNotEmpty) {
    final wmKey = '${songTitle}_${size.width.toInt()}';
    var tp = _watermarkCache[wmKey];
    if (tp == null) {
      if (_watermarkCache.length > 6) _watermarkCache.clear();
      tp = TextPainter(
        text: TextSpan(
          text: songTitle,
          style: TextStyle(
            color: Colors.white.withValues(alpha: 0.55),
            fontSize: (size.shortestSide * 0.032).clamp(11.0, 26.0),
            fontWeight: FontWeight.w600,
            letterSpacing: 0.5,
          ),
        ),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '...',
      )..layout(maxWidth: size.width * 0.75);
      _watermarkCache[wmKey] = tp;
    }
    tp.paint(canvas, Offset(size.width * 0.05, size.height * 0.035));
  }

  // 6. Active lyric line at bottom
  LyricLine? activeLine;
  for (final l in lyrics) {
    if (timeSec >= l.startSec && timeSec <= l.endSec) {
      activeLine = l;
      break;
    }
  }
  if (activeLine != null) {
    final duration = (activeLine.endSec - activeLine.startSec).clamp(0.1, 60.0);
    final progress = ((timeSec - activeLine.startSec) / duration).clamp(0.0, 1.0);
    final entry = ((timeSec - activeLine.startSec) / 0.30).clamp(0.0, 1.0);
    final exit = ((activeLine.endSec - timeSec) / 0.22).clamp(0.0, 1.0);
    final scaleFactor = size.shortestSide / 380.0;
    final centerY = showVisualizer ? size.height * 0.78 : size.height * 0.52;

    _drawLyricLine(
      canvas: canvas,
      size: size,
      centerY: centerY,
      text: activeLine.text,
      progress: progress,
      entry: entry,
      exit: exit,
      beat: beat,
      template: template,
      animation: animation,
      fontOption: fontOption,
      fontSize: lyricFontSize * scaleFactor,
      accentColor: accentColor,
      timeSec: timeSec,
      ecoMode: ecoMode,
    );
  }
}

void _drawParticles(Canvas canvas, Size size, double t, double beat, bool hearts, Color accent, int count) {
  final scale = size.shortestSide / 380.0;
  for (var i = 0; i < count; i++) {
    final seed = i * 13.73;
    final x = ((math.sin(seed * 2.1) * 0.5 + 0.5) * size.width + math.sin(t * 0.6 + seed) * 14) % size.width;
    final y = (size.height - ((t * (16 + (i % 5) * 7) + seed * 45) % (size.height + 36))) + 18;
    final r = (1.6 + (i % 3) * 1.1) * (1 + beat * 0.25) * scale;
    final alpha = (0.16 + 0.14 * math.sin(t * 1.4 + seed)).clamp(0.06, 0.36);
    if (hearts && i % 3 == 0) {
      _drawMiniHeart(
        canvas,
        Offset(x, y),
        r * 2.0,
        (i.isEven ? const Color(0xFFFF4D8D) : const Color(0xFFFFB3C6)).withValues(alpha: alpha),
      );
    } else {
      _reusablePaint.color = (i.isEven ? Colors.white : accent).withValues(alpha: alpha);
      canvas.drawCircle(Offset(x, y), r, _reusablePaint);
    }
  }
}

void _drawMiniHeart(Canvas canvas, Offset center, double size, Color color) {
  _reusablePaint.color = color;
  canvas.drawPath(_heartPath(center, size), _reusablePaint);
}

Path _heartPath(Offset c, double s) {
  final path = Path();
  path.moveTo(c.dx, c.dy + s * 0.45);
  path.cubicTo(c.dx - s * 1.2, c.dy - s * 0.35, c.dx - s * 0.55, c.dy - s * 1.25, c.dx, c.dy - s * 0.45);
  path.cubicTo(c.dx + s * 0.55, c.dy - s * 1.25, c.dx + s * 1.2, c.dy - s * 0.35, c.dx, c.dy + s * 0.45);
  path.close();
  return path;
}

void _drawPulseOrb(Canvas canvas, Offset c, double r, double t, double beat, Color accent, Color topColor) {
  final pulseR = r * (0.9 + beat * 0.20);

  // Outer orbit rings (no blur)
  for (var i = 0; i < 2; i++) {
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(t * (i == 0 ? 0.55 : -0.42) + i * 1.1);
    final oval = Rect.fromCenter(center: Offset.zero, width: pulseR * (2.5 + i * 0.45), height: pulseR * (0.88 + i * 0.14));
    _strokePaint
      ..strokeWidth = 2.0 + beat * 1.2
      ..color = (i == 0 ? accent : const Color(0xFF00E5FF)).withValues(alpha: 0.48);
    canvas.drawOval(oval, _strokePaint);
    canvas.restore();
  }

  // Halo glow (radial gradient — zero blur cost)
  _reusablePaint.shader = RadialGradient(
    colors: [accent.withValues(alpha: 0.48), topColor.withValues(alpha: 0.0)],
  ).createShader(Rect.fromCircle(center: c, radius: pulseR * 1.5));
  canvas.drawCircle(c, pulseR * 1.5, _reusablePaint);

  // Core 3D-like sphere
  _reusablePaint.shader = RadialGradient(
    center: const Alignment(-0.35, -0.35),
    radius: 0.95,
    colors: [
      Colors.white.withValues(alpha: 0.95),
      accent,
      const Color(0xFF00D4FF),
      const Color(0xFF140B29),
    ],
    stops: const [0.0, 0.28, 0.68, 1.0],
  ).createShader(Rect.fromCircle(center: c, radius: pulseR));
  canvas.drawCircle(c, pulseR, _reusablePaint);

  // Specular highlight (soft radial gradient instead of MaskFilter.blur!)
  final specCenter = c + Offset(-pulseR * 0.30, -pulseR * 0.32);
  _reusablePaint.shader = RadialGradient(
    colors: [Colors.white.withValues(alpha: 0.65), Colors.white.withValues(alpha: 0.0)],
  ).createShader(Rect.fromCircle(center: specCenter, radius: pulseR * 0.28));
  canvas.drawCircle(specCenter, pulseR * 0.28, _reusablePaint);
  _reusablePaint.shader = null;
}

void _drawCyberRing(Canvas canvas, Offset c, double r, double t, double beat, Color accent, int bars) {
  final ringR = r * (0.92 + beat * 0.12);
  final step = (math.pi * 2) / bars;
  final strokeW = (r * 0.06).clamp(2.5, 7.0);
  _strokePaint
    ..strokeWidth = strokeW
    ..strokeCap = StrokeCap.round;

  for (var i = 0; i < bars; i++) {
    final angle = i * step + t * 0.45;
    final cosA = math.cos(angle);
    final sinA = math.sin(angle);
    final wave = 0.5 + 0.5 * math.sin(t * 7.0 + i * 0.72);
    final wave2 = 0.5 + 0.5 * math.cos(t * 4.2 - i * 0.42);
    final len = r * (0.14 + (wave * 0.55 + wave2 * 0.45) * (0.28 + beat * 0.64));
    _strokePaint.color = Color.lerp(const Color(0xFF00E5FF), accent, i / bars)!;
    canvas.drawLine(
      Offset(c.dx + cosA * ringR, c.dy + sinA * ringR),
      Offset(c.dx + cosA * (ringR + len), c.dy + sinA * (ringR + len)),
      _strokePaint,
    );
  }
  _strokePaint
    ..strokeWidth = 2.6
    ..color = Colors.white.withValues(alpha: 0.62);
  canvas.drawCircle(c, ringR * 0.94, _strokePaint);
}

void _drawHeartBeat(Canvas canvas, Offset c, double r, double beat) {
  final scale = r * (0.98 + beat * 0.22);
  _reusablePaint.shader = RadialGradient(
    colors: [const Color(0xFFFF3D81).withValues(alpha: 0.48), Colors.transparent],
  ).createShader(Rect.fromCircle(center: c, radius: scale * 1.45));
  canvas.drawCircle(c, scale * 1.45, _reusablePaint);

  final path = _heartPath(c + Offset(0, scale * 0.1), scale * 1.05);
  _reusablePaint.shader = const LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFFF9EC4), Color(0xFFFF3377), Color(0xFF9C1258)],
  ).createShader(Rect.fromCircle(center: c, radius: scale));
  canvas.drawPath(path, _reusablePaint);
  _reusablePaint.shader = null;

  _strokePaint
    ..strokeWidth = 2.4
    ..color = Colors.white.withValues(alpha: 0.65);
  canvas.drawPath(path, _strokePaint);
}

void _drawWaveBars(Canvas canvas, Offset c, double width, double maxH, double t, double beat, Color accent, int count) {
  final gap = width / count;
  final barW = gap * 0.58;
  final startX = c.dx - width / 2;
  final radius = Radius.circular(barW / 2);
  for (var i = 0; i < count; i++) {
    final norm = (i - count / 2).abs() / (count / 2);
    final envelope = 1.0 - norm * 0.55;
    final osc = 0.45 + 0.55 * math.sin(t * 6.5 + i * 0.58).abs();
    final h = (maxH * (0.22 + osc * (0.45 + beat * 0.62)) * envelope).clamp(10.0, maxH * 1.32);
    final x = startX + i * gap + (gap - barW) / 2;
    _reusablePaint.color = Color.lerp(const Color(0xFF00E5FF), accent, i / count)!.withValues(alpha: 0.92);
    canvas.drawRRect(
      RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x + barW / 2, c.dy), width: barW, height: h), radius),
      _reusablePaint,
    );
  }
}

void _drawLyricLine({
  required Canvas canvas,
  required Size size,
  required double centerY,
  required String text,
  required double progress,
  required double entry,
  required double exit,
  required double beat,
  required LyricTemplate template,
  required LyricAnimation animation,
  required FontOption fontOption,
  required double fontSize,
  required Color accentColor,
  required double timeSec,
  required bool ecoMode,
}) {
  final alpha = (entry * exit).clamp(0.0, 1.0);
  if (alpha <= 0.01) return;

  double scale = 1.0;
  double offsetY = 0.0;
  String displayText = text;

  switch (animation) {
    case LyricAnimation.pop:
      scale = (0.76 + 0.24 * Curves.easeOutBack.transform(entry)) * (1.0 + beat * 0.03);
      break;
    case LyricAnimation.fade:
      scale = 1.0 + beat * 0.015;
      break;
    case LyricAnimation.slideUp:
      offsetY = (1.0 - Curves.easeOutCubic.transform(entry)) * 24.0;
      break;
    case LyricAnimation.typewriter:
      final chars = (text.length * (progress * 1.35).clamp(0.0, 1.0)).ceil();
      displayText = text.substring(0, chars.clamp(0, text.length));
      break;
  }

  final maxTextWidth = size.width * 0.86;
  final effectiveSize = fontSize.clamp(16.0, 96.0);
  final baseStyle = TextStyle(
    fontFamily: fontOption.family,
    fontStyle: fontOption.italic || template == LyricTemplate.love ? FontStyle.italic : FontStyle.normal,
    fontWeight: fontOption.weight,
    fontSize: effectiveSize,
    height: 1.24,
    letterSpacing: template == LyricTemplate.blender ? 1.2 : 0.35,
  );

  canvas.save();
  canvas.translate(size.width * 0.5, centerY + offsetY);
  if (scale != 1.0) canvas.scale(scale);
  if (template == LyricTemplate.blender && !ecoMode) {
    canvas.skew(math.sin(timeSec * 1.5) * 0.022, 0);
  }

  // Soft fade opacity via saveLayer only when transitioning in/out (zero cost during steady display!)
  final needAlphaLayer = alpha < 0.98;
  if (needAlphaLayer) {
    canvas.saveLayer(
      Rect.fromCenter(center: Offset.zero, width: maxTextWidth + 80, height: effectiveSize * 4.5),
      Paint()..color = Color.fromARGB((alpha * 255).round(), 255, 255, 255),
    );
  }

  switch (template) {
    case LyricTemplate.blender:
      _paintBlenderLyricCached(canvas, displayText, baseStyle, maxTextWidth, accentColor, ecoMode);
      break;
    case LyricTemplate.love:
      _paintLoveLyricCached(canvas, displayText, baseStyle, maxTextWidth, timeSec);
      break;
    case LyricTemplate.karaoke:
      _paintKaraokeLyricCached(canvas, displayText, baseStyle, maxTextWidth, progress, accentColor);
      break;
    case LyricTemplate.minimal:
      _paintMinimalLyricCached(canvas, displayText, baseStyle, maxTextWidth);
      break;
  }

  if (needAlphaLayer) canvas.restore();
  canvas.restore();
}

void _paintBlenderLyricCached(Canvas canvas, String text, TextStyle base, double maxW, Color accent, bool ecoMode) {
  final layers = ecoMode ? 2 : 3;
  final key = 'b|${text}|${base.fontFamily}|${base.fontSize?.round()}|${maxW.round()}|${accent.toARGB32()}|$layers';
  if (_lyricCache.key != key || _lyricCache.front == null) {
    final measure = TextPainter(
      text: TextSpan(text: text, style: base),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxW);

    final rect = Rect.fromLTWH(-measure.width / 2, -measure.height / 2, measure.width, measure.height);
    final shader = ui.Gradient.linear(
      rect.topLeft,
      rect.bottomRight,
      [Colors.white, const Color(0xFFD9F7FF), accent, Colors.white],
      [0.0, 0.35, 0.72, 1.0],
    );

    final extrudes = <TextPainter>[];
    for (var i = layers; i >= 1; i--) {
      extrudes.add(
        TextPainter(
          text: TextSpan(
            text: text,
            style: base.copyWith(color: Color.lerp(const Color(0xFF1A0033), accent, (layers - i) / layers)),
          ),
          textAlign: TextAlign.center,
          textDirection: TextDirection.ltr,
        )..layout(maxWidth: maxW),
      );
    }

    final front = TextPainter(
      text: TextSpan(
        text: text,
        style: base.copyWith(
          foreground: Paint()..shader = shader,
          shadows: [
            Shadow(color: accent.withValues(alpha: 0.75), blurRadius: 10),
          ],
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxW);

    _lyricCache
      ..key = key
      ..measure = measure
      ..extrudeLayers = extrudes
      ..front = front;
  }

  final ex = _lyricCache.extrudeLayers;
  for (var i = 0; i < ex.length; i++) {
    final offset = (ex.length - i) * 2.1;
    final tp = ex[i];
    tp.paint(canvas, Offset(-tp.width / 2 + offset, -tp.height / 2 + offset));
  }
  final f = _lyricCache.front!;
  f.paint(canvas, Offset(-f.width / 2, -f.height / 2));
}

void _paintLoveLyricCached(Canvas canvas, String text, TextStyle base, double maxW, double t) {
  final key = 'l|$text|${base.fontFamily}|${base.fontSize?.round()}|${maxW.round()}';
  if (_lyricCache.key != key || _lyricCache.front == null) {
    final measure = TextPainter(
      text: TextSpan(text: text, style: base),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxW);

    final rect = Rect.fromLTWH(-measure.width / 2, -measure.height / 2, measure.width, measure.height);
    final shader = ui.Gradient.linear(
      rect.topLeft,
      rect.bottomRight,
      [const Color(0xFFFFE0EB), const Color(0xFFFF6BA6), const Color(0xFFFF2E7A)],
      [0.0, 0.5, 1.0],
    );

    final front = TextPainter(
      text: TextSpan(
        text: text,
        style: base.copyWith(
          foreground: Paint()..shader = shader,
          shadows: const [
            Shadow(color: Color(0xAAFF2E7A), blurRadius: 10),
          ],
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxW);

    _lyricCache
      ..key = key
      ..measure = measure
      ..front = front;
  }

  final f = _lyricCache.front!;
  final heartOffsetX = f.width / 2 + 16;
  _drawMiniHeart(canvas, Offset(-heartOffsetX, math.sin(t * 3.0) * 5), 7, const Color(0xEEFF5C97));
  _drawMiniHeart(canvas, Offset(heartOffsetX, math.cos(t * 3.0) * 5), 7, const Color(0xEEFF8FB8));
  f.paint(canvas, Offset(-f.width / 2, -f.height / 2));
}

void _paintKaraokeLyricCached(Canvas canvas, String text, TextStyle base, double maxW, double progress, Color accent) {
  final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return;
  final activeIdx = (progress * words.length).floor().clamp(0, words.length - 1);
  final key = 'k|$text|${base.fontFamily}|${base.fontSize?.round()}|${maxW.round()}|${accent.toARGB32()}|$activeIdx';

  if (_lyricCache.key != key || _lyricCache.front == null) {
    final spans = <InlineSpan>[];
    for (var i = 0; i < words.length; i++) {
      final isDone = i < activeIdx;
      final isCurrent = i == activeIdx;
      spans.add(
        TextSpan(
          text: i == words.length - 1 ? words[i] : '${words[i]} ',
          style: base.copyWith(
            fontSize: isCurrent ? base.fontSize! * 1.09 : base.fontSize,
            color: isCurrent
                ? const Color(0xFFFFEA00)
                : isDone
                    ? Colors.white
                    : const Color(0x73FFFFFF),
            shadows: isCurrent ? [Shadow(color: accent, blurRadius: 8)] : const [Shadow(color: Color(0x88000000), blurRadius: 4)],
          ),
        ),
      );
    }
    final tp = TextPainter(
      text: TextSpan(children: spans),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxW);

    _lyricCache
      ..key = key
      ..front = tp
      ..lastWordIdx = activeIdx;
  }

  final f = _lyricCache.front!;
  f.paint(canvas, Offset(-f.width / 2, -f.height / 2));
}

void _paintMinimalLyricCached(Canvas canvas, String text, TextStyle base, double maxW) {
  final key = 'm|$text|${base.fontFamily}|${base.fontSize?.round()}|${maxW.round()}';
  if (_lyricCache.key != key || _lyricCache.front == null) {
    final tp = TextPainter(
      text: TextSpan(
        text: text,
        style: base.copyWith(color: Colors.white),
      ),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: maxW);
    _lyricCache
      ..key = key
      ..front = tp;
  }
  final f = _lyricCache.front!;
  _reusablePaint.color = const Color(0x8A000000);
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromCenter(center: Offset.zero, width: f.width + 36, height: f.height + 18),
      const Radius.circular(14),
    ),
    _reusablePaint,
  );
  f.paint(canvas, Offset(-f.width / 2, -f.height / 2));
}

/// High-performance painter driven directly by [timeNotifier] so playback NEVER rebuilds the Flutter widget tree!
class StudioCanvasPainter extends CustomPainter {
  StudioCanvasPainter({
    required this.timeNotifier,
    required this.isPlayingGetter,
    required this.keyframes,
    required this.visualizer,
    required this.showVisualizer,
    required this.lyrics,
    required this.template,
    required this.animation,
    required this.fontOption,
    required this.lyricFontSize,
    required this.accentColor,
    required this.ecoMode,
    this.songTitle,
  }) : super(repaint: timeNotifier);

  final ValueListenable<double> timeNotifier;
  final bool Function() isPlayingGetter;
  final List<BgColorKeyframe> keyframes;
  final VisualizerType visualizer;
  final bool showVisualizer;
  final List<LyricLine> lyrics;
  final LyricTemplate template;
  final LyricAnimation animation;
  final FontOption fontOption;
  final double lyricFontSize;
  final Color accentColor;
  final bool ecoMode;
  final String? songTitle;

  @override
  void paint(Canvas canvas, Size size) {
    final timeSec = timeNotifier.value;
    final beat = computeBeatEnergy(timeSec, active: isPlayingGetter());
    paintStudioFrame(
      canvas: canvas,
      size: size,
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
      ecoMode: ecoMode,
    );
  }

  @override
  bool shouldRepaint(covariant StudioCanvasPainter old) {
    return old.visualizer != visualizer ||
        old.showVisualizer != showVisualizer ||
        old.template != template ||
        old.animation != animation ||
        old.fontOption.id != fontOption.id ||
        old.lyricFontSize != lyricFontSize ||
        old.accentColor != accentColor ||
        old.ecoMode != ecoMode ||
        old.songTitle != songTitle ||
        old.lyrics != lyrics ||
        old.keyframes != keyframes;
  }
}
