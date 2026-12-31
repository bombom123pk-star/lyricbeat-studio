import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import '../models.dart';

class ModelInfo {
  const ModelInfo({required this.id, required this.displayName, this.description = ''});
  final String id;
  final String displayName;
  final String description;
}

class ApiProviderPreset {
  const ApiProviderPreset({
    required this.id,
    required this.label,
    required this.endpoint,
    required this.defaultModel,
    required this.fallbackModels,
  });

  final String id;
  final String label;
  final String endpoint;
  final String defaultModel;
  final List<ModelInfo> fallbackModels;
}

const List<ModelInfo> kDefaultGeminiModels = [
  ModelInfo(id: 'gemini-2.5-flash', displayName: 'Gemini 2.5 Flash', description: 'Hızlı & yüksek doğruluk'),
  ModelInfo(id: 'gemini-2.5-pro', displayName: 'Gemini 2.5 Pro', description: 'En yüksek kalite'),
  ModelInfo(id: 'gemini-2.5-flash-lite', displayName: 'Gemini 2.5 Flash-Lite', description: 'En hızlı & düşük kota'),
  ModelInfo(id: 'gemini-2.0-flash', displayName: 'Gemini 2.0 Flash', description: 'Dengeli ses analizi'),
  ModelInfo(id: 'gemini-2.0-flash-lite', displayName: 'Gemini 2.0 Flash-Lite', description: 'Hızlı & ekonomik'),
  ModelInfo(id: 'gemini-1.5-flash', displayName: 'Gemini 1.5 Flash', description: 'Klasik hızlı model'),
  ModelInfo(id: 'gemini-1.5-pro', displayName: 'Gemini 1.5 Pro', description: 'Uzun ses dosyaları için'),
];

const List<ApiProviderPreset> kWhisperPresets = [
  ApiProviderPreset(
    id: 'openai',
    label: 'OpenAI',
    endpoint: 'https://api.openai.com/v1/audio/transcriptions',
    defaultModel: 'whisper-1',
    fallbackModels: [
      ModelInfo(id: 'whisper-1', displayName: 'whisper-1', description: 'Klasik zaman damgalı model'),
      ModelInfo(id: 'gpt-4o-transcribe', displayName: 'gpt-4o-transcribe', description: 'Yüksek doğruluk'),
      ModelInfo(id: 'gpt-4o-mini-transcribe', displayName: 'gpt-4o-mini-transcribe', description: 'Hızlı & uygun fiyat'),
    ],
  ),
  ApiProviderPreset(
    id: 'groq',
    label: 'Groq (Ultra Hızlı)',
    endpoint: 'https://api.groq.com/openai/v1/audio/transcriptions',
    defaultModel: 'whisper-large-v3-turbo',
    fallbackModels: [
      ModelInfo(id: 'whisper-large-v3-turbo', displayName: 'whisper-large-v3-turbo', description: 'Ultra hızlı & Türkçe uyumlu'),
      ModelInfo(id: 'whisper-large-v3', displayName: 'whisper-large-v3', description: 'En yüksek doğruluk'),
      ModelInfo(id: 'distil-whisper-large-v3-en', displayName: 'distil-whisper-large-v3-en', description: 'İngilizce odaklı hızlı model'),
    ],
  ),
];

class AutoSubtitleService {
  /// Fetches ALL generateContent-capable models directly from Gemini API (with pagination).
  static Future<List<ModelInfo>> fetchGeminiModels(String apiKey) async {
    final key = apiKey.trim();
    if (key.isEmpty) return kDefaultGeminiModels;

    final models = <ModelInfo>[];
    String? pageToken;
    var guard = 0;

    while (guard < 5) {
      guard++;
      final params = <String, String>{
        'key': key,
        'pageSize': '100',
        if (pageToken != null && pageToken.isNotEmpty) 'pageToken': pageToken,
      };
      final uri = Uri.https('generativelanguage.googleapis.com', '/v1beta/models', params);
      final resp = await http.get(uri).timeout(const Duration(seconds: 20));
      if (resp.statusCode != 200) {
        throw Exception('Model listesi alınamadı (${resp.statusCode}): ${_extractError(resp.body)}');
      }
      final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
      final rawList = decoded['models'] as List? ?? [];
      for (final item in rawList) {
        if (item is! Map) continue;
        final methods = (item['supportedGenerationMethods'] as List?)?.map((e) => e.toString()).toList() ?? [];
        if (!methods.contains('generateContent')) continue;
        final fullName = (item['name'] ?? '').toString();
        final id = fullName.replaceFirst('models/', '').trim();
        if (id.isEmpty) continue;
        // Skip embedding/imagen/aqa helper models that don't transcribe audio
        if (id.contains('embedding') || id.contains('imagen') || id.contains('aqa')) continue;
        models.add(ModelInfo(
          id: id,
          displayName: (item['displayName'] ?? id).toString(),
          description: (item['description'] ?? '').toString(),
        ));
      }
      pageToken = decoded['nextPageToken']?.toString();
      if (pageToken == null || pageToken.isEmpty) break;
    }

    if (models.isEmpty) return kDefaultGeminiModels;
    models.sort((a, b) => a.id.compareTo(b.id));
    return models;
  }

  /// Fetches ALL models from an OpenAI / Groq / compatible endpoint (`<base>/models`).
  static Future<List<ModelInfo>> fetchOpenAiCompatibleModels({
    required String transcriptionEndpoint,
    required String apiKey,
  }) async {
    final key = apiKey.trim();
    if (key.isEmpty) {
      return _fallbackForEndpoint(transcriptionEndpoint);
    }

    final modelsUri = _deriveModelsUri(transcriptionEndpoint);
    final resp = await http
        .get(modelsUri, headers: {'Authorization': 'Bearer $key'})
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      throw Exception('Model listesi alınamadı (${resp.statusCode}): ${_extractError(resp.body)}');
    }

    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final rawList = decoded['data'] as List? ?? [];
    final models = <ModelInfo>[];
    for (final item in rawList) {
      if (item is! Map) continue;
      final id = (item['id'] ?? '').toString().trim();
      if (id.isEmpty) continue;
      final ownedBy = (item['owned_by'] ?? '').toString();
      models.add(ModelInfo(id: id, displayName: id, description: ownedBy));
    }
    if (models.isEmpty) return _fallbackForEndpoint(transcriptionEndpoint);

    // Put audio/whisper/transcribe models first so they're easy to find
    models.sort((a, b) {
      final aAudio = _isAudioModelId(a.id) ? 0 : 1;
      final bAudio = _isAudioModelId(b.id) ? 0 : 1;
      if (aAudio != bAudio) return aAudio.compareTo(bAudio);
      return a.id.compareTo(b.id);
    });
    return models;
  }

  static bool _isAudioModelId(String id) {
    final l = id.toLowerCase();
    return l.contains('whisper') || l.contains('transcribe') || l.contains('audio') || l.contains('asr');
  }

  static List<ModelInfo> _fallbackForEndpoint(String endpoint) {
    if (endpoint.contains('groq.com')) return kWhisperPresets[1].fallbackModels;
    return kWhisperPresets[0].fallbackModels;
  }

  static Uri _deriveModelsUri(String transcriptionEndpoint) {
    final clean = transcriptionEndpoint.trim();
    final idx = clean.indexOf('/audio/transcriptions');
    if (idx != -1) {
      return Uri.parse('${clean.substring(0, idx)}/models');
    }
    final parsed = Uri.parse(clean);
    final segments = parsed.pathSegments;
    if (segments.isNotEmpty && segments.first == 'v1') {
      return parsed.replace(path: '/v1/models', query: null);
    }
    return parsed.replace(path: '/models', query: null);
  }

  /// CapCut-style Audio -> Timestamped Lyrics using Gemini API.
  static Future<List<LyricLine>> transcribeWithGemini({
    required String audioPath,
    required String apiKey,
    String model = 'gemini-2.5-flash',
    String languageHint = 'tr',
  }) async {
    final file = File(audioPath);
    if (!await file.exists()) {
      throw Exception('Ses dosyası bulunamadı.');
    }
    final bytes = await file.readAsBytes();
    if (bytes.length > 18 * 1024 * 1024) {
      throw Exception('Ses dosyası inline gönderim için çok büyük (maks ~18 MB). Daha kısa bir parça veya Whisper API kullan.');
    }

    final mime = _guessAudioMime(audioPath);
    final b64 = base64Encode(bytes);
    final cleanModel = model.trim().replaceFirst('models/', '');
    final uri = Uri.parse(
      'https://generativelanguage.googleapis.com/v1beta/models/$cleanModel:generateContent?key=${Uri.encodeComponent(apiKey.trim())}',
    );

    final prompt = '''
Bu ses/şarkı dosyasını dinle ve söylenen tüm sözleri zaman damgalı altyazı olarak çıkar.
Dil ipucu: $languageHint (farklı dilse duyduğun dilde yaz).
Her satır kısa ve ekranda okunaklı olsun (maks 6-8 kelime).
Sadece aşağıdaki JSON formatında geçerli bir JSON dizisi döndür, başka hiçbir açıklama veya markdown ekleme:
[{"startSec": 0.5, "endSec": 3.8, "text": "ilk satır"}, ...]
''';

    final body = jsonEncode({
      'contents': [
        {
          'parts': [
            {'text': prompt},
            {
              'inline_data': {
                'mime_type': mime,
                'data': b64,
              }
            }
          ]
        }
      ],
      'generationConfig': {
        'temperature': 0.1,
        'responseMimeType': 'application/json',
      }
    });

    final resp = await http
        .post(uri, headers: {'Content-Type': 'application/json'}, body: body)
        .timeout(const Duration(seconds: 90));

    if (resp.statusCode != 200) {
      throw Exception('Gemini API hatası (${resp.statusCode}): ${_extractError(resp.body)}');
    }

    final decoded = jsonDecode(resp.body) as Map<String, dynamic>;
    final candidates = decoded['candidates'] as List?;
    if (candidates == null || candidates.isEmpty) {
      throw Exception('Gemini yanıt döndürmedi.');
    }
    final text = candidates.first['content']?['parts']?.first?['text']?.toString() ?? '';
    return _parseJsonLines(text);
  }

  /// Whisper-compatible API (OpenAI, Groq, or custom OpenAI-compatible server).
  static Future<List<LyricLine>> transcribeWithWhisper({
    required String audioPath,
    required String apiKey,
    String endpoint = 'https://api.openai.com/v1/audio/transcriptions',
    String model = 'whisper-1',
    String language = 'tr',
  }) async {
    final req = http.MultipartRequest('POST', Uri.parse(endpoint.trim()));
    req.headers['Authorization'] = 'Bearer ${apiKey.trim()}';
    req.fields['model'] = model.trim();
    req.fields['response_format'] = 'verbose_json';
    if (language.isNotEmpty) req.fields['language'] = language;
    req.files.add(await http.MultipartFile.fromPath('file', audioPath));

    final streamed = await req.send().timeout(const Duration(seconds: 90));
    final body = await streamed.stream.bytesToString();
    if (streamed.statusCode != 200) {
      throw Exception('Whisper API hatası (${streamed.statusCode}): ${_extractError(body)}');
    }

    final decoded = jsonDecode(body) as Map<String, dynamic>;
    final segments = decoded['segments'] as List?;
    if (segments == null || segments.isEmpty) {
      final plain = decoded['text']?.toString() ?? '';
      if (plain.isEmpty) throw Exception('Söz algılanamadı.');
      return SubtitleCodec.autoDistribute(plain, 60);
    }

    final result = <LyricLine>[];
    for (var i = 0; i < segments.length; i++) {
      final seg = segments[i] as Map<String, dynamic>;
      final start = (seg['start'] as num?)?.toDouble() ?? 0;
      final end = (seg['end'] as num?)?.toDouble() ?? (start + 2.5);
      final text = (seg['text'] ?? '').toString().trim();
      if (text.isEmpty) continue;
      result.add(LyricLine(id: 'wh_$i', startSec: start, endSec: end, text: text));
    }
    return result;
  }

  static List<LyricLine> _parseJsonLines(String rawText) {
    var cleaned = rawText.trim();
    if (cleaned.startsWith('```')) {
      cleaned = cleaned.replaceAll(RegExp(r'^```(?:json)?\s*'), '').replaceAll(RegExp(r'\s*```$'), '').trim();
    }
    final parsed = jsonDecode(cleaned);
    if (parsed is! List) {
      throw Exception('Beklenmeyen JSON formatı.');
    }
    final lines = <LyricLine>[];
    for (var i = 0; i < parsed.length; i++) {
      final item = parsed[i];
      if (item is! Map) continue;
      final text = (item['text'] ?? '').toString().trim();
      if (text.isEmpty) continue;
      final start = (item['startSec'] as num?)?.toDouble() ?? (i * 3.0);
      final end = (item['endSec'] as num?)?.toDouble() ?? (start + 3.0);
      lines.add(LyricLine(
        id: 'gem_$i',
        startSec: start,
        endSec: end > start ? end : start + 2.0,
        text: text,
      ));
    }
    return lines;
  }

  static String _guessAudioMime(String path) {
    final lower = path.toLowerCase();
    if (lower.endsWith('.wav')) return 'audio/wav';
    if (lower.endsWith('.m4a') || lower.endsWith('.mp4')) return 'audio/mp4';
    if (lower.endsWith('.ogg')) return 'audio/ogg';
    if (lower.endsWith('.flac')) return 'audio/flac';
    if (lower.endsWith('.aac')) return 'audio/aac';
    return 'audio/mp3';
  }

  static String _extractError(String body) {
    try {
      final m = jsonDecode(body);
      if (m is Map && m['error'] is Map && m['error']['message'] != null) {
        return m['error']['message'].toString();
      }
      if (m is Map && m['error'] != null) return m['error'].toString();
    } catch (_) {}
    return body.length > 180 ? '${body.substring(0, 180)}...' : body;
  }
}
