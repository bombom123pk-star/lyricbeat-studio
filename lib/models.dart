import 'dart:convert';
import 'package:flutter/material.dart';

enum VisualizerType {
  pulseOrb('Pulse Orb', 'Neon Küre', Icons.blur_on_rounded),
  cyberRing('Cyber Ring', 'Dairesel Ekolayzer', Icons.radio_button_checked_rounded),
  heartBeat('Heart Beat', 'Love Kalbi', Icons.favorite_rounded),
  waveBars('Wave Bars', 'Dalga Çubuklar', Icons.graphic_eq_rounded);

  const VisualizerType(this.label, this.subtitle, this.icon);
  final String label;
  final String subtitle;
  final IconData icon;
}

enum LyricTemplate {
  blender('Blender 3D', 'Katmanlı krom + neon derinlik', Icons.view_in_ar_rounded),
  love('Love', 'Romantik gradyan + kalpler', Icons.favorite_border_rounded),
  karaoke('Karaoke', 'Kelime kelime ritmik vurgu', Icons.mic_external_on_rounded),
  minimal('Minimal', 'Modern sinema bandı', Icons.subtitles_rounded);

  const LyricTemplate(this.label, this.subtitle, this.icon);
  final String label;
  final String subtitle;
  final IconData icon;
}

enum LyricAnimation {
  pop('Pop', Icons.zoom_in_rounded),
  fade('Fade', Icons.gradient_rounded),
  slideUp('Kaydır', Icons.arrow_upward_rounded),
  typewriter('Daktilo', Icons.keyboard_rounded);

  const LyricAnimation(this.label, this.icon);
  final String label;
  final IconData icon;
}

enum ExportAspect {
  vertical('9:16', 'Reels / TikTok', 9, 16),
  square('1:1', 'Instagram', 1, 1),
  horizontal('16:9', 'YouTube', 16, 9);

  const ExportAspect(this.label, this.subtitle, this.w, this.h);
  final String label;
  final String subtitle;
  final int w;
  final int h;

  Size sizeFor(ExportResolution res) {
    final base = res == ExportResolution.p1080 ? 1080.0 : 720.0;
    if (w == h) return Size(base, base);
    if (w < h) {
      // 9:16 -> 720x1280 or 1080x1920
      return Size(base, (base * h / w).roundToDouble());
    } else {
      // 16:9 -> 1280x720 or 1920x1080
      return Size((base * w / h).roundToDouble(), base);
    }
  }
}

enum ExportResolution {
  p720('720p', 'Hızlı'),
  p1080('1080p', 'Yüksek Kalite');

  const ExportResolution(this.label, this.subtitle);
  final String label;
  final String subtitle;
}

class LyricLine {
  LyricLine({
    required this.id,
    required this.startSec,
    required this.endSec,
    required this.text,
  });

  final String id;
  double startSec;
  double endSec;
  String text;

  LyricLine copyWith({double? startSec, double? endSec, String? text}) => LyricLine(
        id: id,
        startSec: startSec ?? this.startSec,
        endSec: endSec ?? this.endSec,
        text: text ?? this.text,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'startSec': startSec,
        'endSec': endSec,
        'text': text,
      };

  factory LyricLine.fromJson(Map<String, dynamic> json) => LyricLine(
        id: (json['id'] ?? DateTime.now().microsecondsSinceEpoch.toString()).toString(),
        startSec: (json['startSec'] as num?)?.toDouble() ?? 0,
        endSec: (json['endSec'] as num?)?.toDouble() ?? 3,
        text: (json['text'] ?? '').toString(),
      );
}

class BgColorKeyframe {
  BgColorKeyframe({
    required this.id,
    required this.startSec,
    required this.endSec,
    required this.colorTop,
    required this.colorBottom,
    this.fadeSec = 1.2,
  });

  final String id;
  double startSec;
  double endSec;
  Color colorTop;
  Color colorBottom;
  double fadeSec;

  Map<String, dynamic> toJson() => {
        'id': id,
        'startSec': startSec,
        'endSec': endSec,
        'colorTop': colorTop.toARGB32(),
        'colorBottom': colorBottom.toARGB32(),
        'fadeSec': fadeSec,
      };

  factory BgColorKeyframe.fromJson(Map<String, dynamic> json) => BgColorKeyframe(
        id: (json['id'] ?? DateTime.now().microsecondsSinceEpoch.toString()).toString(),
        startSec: (json['startSec'] as num?)?.toDouble() ?? 0,
        endSec: (json['endSec'] as num?)?.toDouble() ?? 10,
        colorTop: Color((json['colorTop'] as int?) ?? 0xFF1A0B2E),
        colorBottom: Color((json['colorBottom'] as int?) ?? 0xFF0A192F),
        fadeSec: (json['fadeSec'] as num?)?.toDouble() ?? 1.2,
      );
}

class FontOption {
  const FontOption(this.id, this.label, this.family, this.italic, this.weight);
  final String id;
  final String label;
  final String? family;
  final bool italic;
  final FontWeight weight;
}

const List<FontOption> kFontOptions = [
  FontOption('modern', 'Modern', null, false, FontWeight.w800),
  FontOption('serif', 'Love Serif', 'serif', true, FontWeight.w600),
  FontOption('mono', 'Cyber Mono', 'monospace', false, FontWeight.w700),
  FontOption('clean', 'Sinema', 'sans-serif-light', false, FontWeight.w500),
];

class SubtitleCodec {
  /// Parses both `.lrc` and `.srt` files cleanly.
  static List<LyricLine> parse(String raw, {double totalDurationSec = 180}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return [];
    if (trimmed.contains('-->')) {
      return parseSrt(trimmed);
    }
    return parseLrc(trimmed, totalDurationSec: totalDurationSec);
  }

  static List<LyricLine> parseLrc(String raw, {double totalDurationSec = 180}) {
    final regex = RegExp(r'\[(\d{1,2}):(\d{2})(?:[.:](\d{1,3}))?\]');
    final entries = <({double time, String text})>[];
    for (final line in raw.split(RegExp(r'\r?\n'))) {
      final matches = regex.allMatches(line).toList();
      if (matches.isEmpty) continue;
      final text = line.replaceAll(regex, '').trim();
      if (text.isEmpty) continue;
      for (final m in matches) {
        final min = int.tryParse(m.group(1)!) ?? 0;
        final sec = int.tryParse(m.group(2)!) ?? 0;
        final fracStr = m.group(3) ?? '0';
        final frac = fracStr.length == 3
            ? (int.tryParse(fracStr) ?? 0) / 1000.0
            : fracStr.length == 2
                ? (int.tryParse(fracStr) ?? 0) / 100.0
                : (int.tryParse(fracStr) ?? 0) / 10.0;
        entries.add((time: min * 60 + sec + frac, text: text));
      }
    }
    entries.sort((a, b) => a.time.compareTo(b.time));
    final result = <LyricLine>[];
    for (var i = 0; i < entries.length; i++) {
      final start = entries[i].time;
      final nextStart = i + 1 < entries.length ? entries[i + 1].time : (start + 4.0).clamp(0.0, totalDurationSec > start ? totalDurationSec : start + 4.0);
      final end = nextStart > start + 0.3 ? nextStart - 0.05 : start + 2.5;
      result.add(LyricLine(id: 'lrc_${i}_${start.toInt()}', startSec: start, endSec: end, text: entries[i].text));
    }
    return result;
  }

  static List<LyricLine> parseSrt(String raw) {
    final blocks = raw.split(RegExp(r'\r?\n\s*\r?\n'));
    final timeRegex = RegExp(r'(\d{2}):(\d{2}):(\d{2})[,.](\d{3})\s*-->\s*(\d{2}):(\d{2}):(\d{2})[,.](\d{3})');
    final result = <LyricLine>[];
    var idx = 0;
    for (final block in blocks) {
      final lines = block.split(RegExp(r'\r?\n')).map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
      if (lines.isEmpty) continue;
      int timeLineIdx = lines.indexWhere((l) => timeRegex.hasMatch(l));
      if (timeLineIdx == -1) continue;
      final m = timeRegex.firstMatch(lines[timeLineIdx])!;
      double toSec(int h, int min, int s, int ms) => h * 3600 + min * 60 + s + ms / 1000.0;
      final start = toSec(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!), int.parse(m.group(4)!));
      final end = toSec(int.parse(m.group(5)!), int.parse(m.group(6)!), int.parse(m.group(7)!), int.parse(m.group(8)!));
      final text = lines.sublist(timeLineIdx + 1).join(' ').trim();
      if (text.isEmpty) continue;
      result.add(LyricLine(id: 'srt_${idx++}', startSec: start, endSec: end > start ? end : start + 2.5, text: text));
    }
    return result;
  }

  static String toSrt(List<LyricLine> lines) {
    String fmt(double sec) {
      final ms = (sec.clamp(0, 35999) * 1000).round();
      final h = ms ~/ 3600000;
      final m = (ms % 3600000) ~/ 60000;
      final s = (ms % 60000) ~/ 1000;
      final rem = ms % 1000;
      return '${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')},${rem.toString().padLeft(3, '0')}';
    }

    final sorted = [...lines]..sort((a, b) => a.startSec.compareTo(b.startSec));
    final sb = StringBuffer();
    for (var i = 0; i < sorted.length; i++) {
      final l = sorted[i];
      sb.writeln(i + 1);
      sb.writeln('${fmt(l.startSec)} --> ${fmt(l.endSec)}');
      sb.writeln(l.text);
      sb.writeln();
    }
    return sb.toString();
  }

  static String toLrc(List<LyricLine> lines) {
    String fmt(double sec) {
      final cs = (sec.clamp(0, 5999) * 100).round();
      final m = cs ~/ 6000;
      final s = (cs % 6000) ~/ 100;
      final c = cs % 100;
      return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}.${c.toString().padLeft(2, '0')}';
    }

    final sorted = [...lines]..sort((a, b) => a.startSec.compareTo(b.startSec));
    return sorted.map((l) => '[${fmt(l.startSec)}]${l.text}').join('\n');
  }

  /// Auto-distributes plain pasted lyrics evenly across the song duration.
  static List<LyricLine> autoDistribute(String plainText, double totalDurationSec) {
    final rows = plainText
        .split(RegExp(r'\r?\n'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (rows.isEmpty) return [];
    final safeDur = totalDurationSec > 2 ? totalDurationSec : rows.length * 3.5;
    final perLine = safeDur / rows.length;
    return [
      for (var i = 0; i < rows.length; i++)
        LyricLine(
          id: 'auto_${i}_${DateTime.now().millisecondsSinceEpoch}',
          startSec: double.parse((i * perLine).toStringAsFixed(2)),
          endSec: double.parse((((i + 1) * perLine) - 0.1).clamp(i * perLine + 0.5, safeDur).toStringAsFixed(2)),
          text: rows[i],
        ),
    ];
  }
}

/// Evaluates the interpolated background gradient colors at time [sec].
(Color top, Color bottom) sampleBackground(List<BgColorKeyframe> keyframes, double sec) {
  if (keyframes.isEmpty) {
    return (const Color(0xFF140B29), const Color(0xFF070B19));
  }
  final sorted = [...keyframes]..sort((a, b) => a.startSec.compareTo(b.startSec));
  if (sec <= sorted.first.startSec) {
    return (sorted.first.colorTop, sorted.first.colorBottom);
  }
  for (var i = 0; i < sorted.length; i++) {
    final cur = sorted[i];
    if (sec >= cur.startSec && sec <= cur.endSec) {
      if (i > 0 && cur.fadeSec > 0 && (sec - cur.startSec) < cur.fadeSec) {
        final prev = sorted[i - 1];
        final t = ((sec - cur.startSec) / cur.fadeSec).clamp(0.0, 1.0);
        final eased = Curves.easeInOut.transform(t);
        return (
          Color.lerp(prev.colorTop, cur.colorTop, eased) ?? cur.colorTop,
          Color.lerp(prev.colorBottom, cur.colorBottom, eased) ?? cur.colorBottom,
        );
      }
      return (cur.colorTop, cur.colorBottom);
    }
    if (i + 1 < sorted.length && sec > cur.endSec && sec < sorted[i + 1].startSec) {
      final next = sorted[i + 1];
      final span = (next.startSec - cur.endSec).clamp(0.001, 9999.0);
      final t = ((sec - cur.endSec) / span).clamp(0.0, 1.0);
      return (
        Color.lerp(cur.colorTop, next.colorTop, t) ?? next.colorTop,
        Color.lerp(cur.colorBottom, next.colorBottom, t) ?? next.colorBottom,
      );
    }
  }
  return (sorted.last.colorTop, sorted.last.colorBottom);
}

String formatTime(double seconds) {
  final s = seconds.isFinite ? seconds.clamp(0, 35999).floor() : 0;
  final m = s ~/ 60;
  final rem = s % 60;
  return '${m.toString().padLeft(2, '0')}:${rem.toString().padLeft(2, '0')}';
}

String encodeJsonPretty(Object obj) => const JsonEncoder.withIndent('  ').convert(obj);
