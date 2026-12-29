import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';

/// 4th-tier verified web nutrition search abstraction invoked ONLY when
/// local `CUSTOM`, `TACO`, and `OPEN_FOOD_FACTS` return no strong match.
abstract class WebNutritionSearchService {
  Future<List<NutritionLookupCandidate>> searchNutrition(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 8),
  });
}

/// Verified Google Search Grounding fallback backed by Gemini REST `generateContent`.
///
/// Architectural safeguards (avoiding Gemini 3.5 REST API pitfalls):
/// 1. Isolated call using ONLY `tools: [{"google_search": {}}]` — never combined
///    with `functionDeclarations` in the main conversation (prevents HTTP 400 /
///    tool-combination regressions on Gemini 3.5 models and avoids wasting quota
///    on foods already present in TACO or Open Food Facts).
/// 2. Pure prose/text generation (NO `responseMimeType: "application/json"` /
///    `responseSchema`) — avoids confirmed Gemini 3.5 silent de-grounding on
///    `generateContent` when JSON mode is combined with `google_search`.
/// 3. Strict programmatic `groundingMetadata` verification — discards any reply
///    that lacks real web `groundingChunks` / `webSearchQueries`, guaranteeing
///    that parametric guesses are NEVER falsely badged as `WEB_SEARCH`.
/// 4. Graceful degradation — any timeout, offline state, HTTP 400/403/429 quota
///    limit, or parse error returns an empty list so the 5th tier (`AI_ESTIMATE`)
///    takes over seamlessly without failing the meal log.
class GeminiWebNutritionSearchService implements WebNutritionSearchService {
  final SecureStorageService _secureStorage;
  final http.Client _client;

  GeminiWebNutritionSearchService({
    required this._secureStorage,
    http.Client? client,
  }) : _client = client ?? http.Client();

  @override
  Future<List<NutritionLookupCandidate>> searchNutrition(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final apiKey = await _secureStorage.getGeminiApiKey();
    if (apiKey == null || apiKey.trim().isEmpty) return const [];

    final cleanModel = (model != null && model.trim().isNotEmpty)
        ? model.trim()
        : AppConstants.defaultGeminiModel;

    final uri = Uri.parse(
      '${AppConstants.geminiApiBaseUrl}/$cleanModel:generateContent',
    );

    final body = <String, dynamic>{
      'system_instruction': {
        'parts': [
          {
            'text': '''
Você é um pesquisador de tabelas nutricionais oficiais (TBCA/USP, USDA FoodData Central ou rótulo oficial do fabricante).
Use obrigatoriamente a pesquisa do Google para encontrar os valores nutricionais por 100g ou 100ml do alimento solicitado.
Responda APENAS com um único bloco JSON válido entre crases (```json ... ```) no formato exato:
{"found": true, "name": "Nome do alimento", "source_reference": "TBCA/USP ou domínio", "kcal_per_100g": 0, "protein_per_100g": 0, "carbs_per_100g": 0, "fat_per_100g": 0, "fiber_per_100g": 0, "default_serving_g": 100}
Se não encontrar uma referência nutricional confiável na pesquisa web, responda {"found": false}.
''',
          },
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            {
              'text':
                  'Pesquise na web (priorizando TBCA USP, USDA ou tabela nutricional oficial brasileira) os macronutrientes por 100g/100ml de: "$trimmed".',
            },
          ],
        },
      ],
      // Dedicated google_search-only request WITHOUT responseMimeType/responseSchema
      // to guarantee real web grounding on Gemini 3.5 generateContent.
      'tools': const [
        {'google_search': <String, dynamic>{}},
      ],
      'generationConfig': const {'temperature': 0.1},
    };

    try {
      final response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey.trim(),
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return const [];
      }

      final dynamic rawDecoded = jsonDecode(response.body);
      if (rawDecoded is! Map<String, dynamic>) return const [];
      final candidates = rawDecoded['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) return const [];
      if (candidates.first is! Map<String, dynamic>) return const [];

      final firstCandidate = candidates.first as Map<String, dynamic>;

      // Strict anti-hallucination verification: must contain genuine web grounding metadata.
      final grounding = _extractVerifiedGrounding(firstCandidate);
      if (!grounding.isGrounded) {
        return const [];
      }

      final content = firstCandidate['content'] as Map<String, dynamic>?;
      final parts = content?['parts'] as List<dynamic>? ?? const [];
      final text = _extractText(parts);
      if (text == null || text.trim().isEmpty) return const [];

      final parsed = _extractJsonObject(text);
      if (parsed == null || parsed['found'] != true) return const [];

      final name = ((parsed['name'] as String?) ?? trimmed).trim();
      final kcal = _toNum(parsed['kcal_per_100g']);
      final protein = _toNum(parsed['protein_per_100g']);
      final carbs = _toNum(parsed['carbs_per_100g']);
      final fat = _toNum(parsed['fat_per_100g']);
      final fiber = _toNum(parsed['fiber_per_100g']);
      final servingG = _toNum(parsed['default_serving_g'], fallback: 100.0)
          .clamp(1.0, 2000.0);

      // Numeric macro sanity guard
      if (name.isEmpty ||
          !kcal.isFinite ||
          !protein.isFinite ||
          !carbs.isFinite ||
          !fat.isFinite ||
          !fiber.isFinite ||
          kcal < 0 ||
          kcal > 950 ||
          protein < 0 ||
          protein > 100 ||
          carbs < 0 ||
          carbs > 100 ||
          fat < 0 ||
          fat > 100 ||
          fiber < 0 ||
          fiber > 100 ||
          (protein + carbs + fat) > 105) {
        return const [];
      }
      if (kcal == 0 && (protein + carbs + fat) > 0.5) {
        return const [];
      }
      if (kcal > 0 && (protein + carbs + fat + fiber) <= 0) {
        return const [];
      }

      final rawRef = (parsed['source_reference'] as String?)?.trim();
      final verifiedDomain = grounding.primarySource;
      final referenceLabel = verifiedDomain != null && verifiedDomain.isNotEmpty
          ? verifiedDomain
          : (rawRef != null && rawRef.isNotEmpty ? rawRef : 'Web');

      return [
        NutritionLookupCandidate(
          id: 'web_${trimmed.toLowerCase().hashCode.abs()}',
          name: name,
          brand: referenceLabel,
          source: NutritionDataSource.webSearch,
          matchScore: 0.70,
          kcalPer100g: double.parse(kcal.toStringAsFixed(1)),
          proteinPer100g: double.parse(protein.toStringAsFixed(1)),
          carbsPer100g: double.parse(carbs.toStringAsFixed(1)),
          fatPer100g: double.parse(fat.toStringAsFixed(1)),
          fiberPer100g: double.parse(fiber.toStringAsFixed(1)),
          defaultServingG: servingG,
        ),
      ];
    } catch (_) {
      return const [];
    }
  }

  ({bool isGrounded, String? primarySource}) _extractVerifiedGrounding(
    Map<String, dynamic> candidate,
  ) {
    final metadata = candidate['groundingMetadata'] as Map<String, dynamic>?;
    if (metadata == null || metadata.isEmpty) {
      return (isGrounded: false, primarySource: null);
    }

    final chunks = metadata['groundingChunks'] as List<dynamic>? ?? const [];
    final webSources = <String>[];
    for (final chunk in chunks) {
      if (chunk is! Map<String, dynamic>) continue;
      final web = chunk['web'] as Map<String, dynamic>?;
      if (web == null) continue;
      final title = (web['title'] as String?)?.trim();
      final uriRaw = (web['uri'] as String?)?.trim();
      if (title != null && title.isNotEmpty) {
        webSources.add(title);
      } else if (uriRaw != null && uriRaw.isNotEmpty) {
        final host = Uri.tryParse(uriRaw)?.host;
        if (host != null && host.isNotEmpty) {
          webSources.add(host);
        }
      }
    }

    if (webSources.isNotEmpty) {
      return (isGrounded: true, primarySource: webSources.first);
    }

    // Secondary check: non-empty webSearchQueries paired with groundingSupports
    final queries = metadata['webSearchQueries'] as List<dynamic>? ?? const [];
    final supports =
        metadata['groundingSupports'] as List<dynamic>? ?? const [];
    if (queries.isNotEmpty && supports.isNotEmpty) {
      return (isGrounded: true, primarySource: 'Google Search');
    }

    return (isGrounded: false, primarySource: null);
  }

  String? _extractText(List<dynamic> parts) {
    final mapParts = parts.whereType<Map<String, dynamic>>().toList();
    for (final part in mapParts.reversed) {
      if (part['thought'] == true) continue;
      final text = part['text'] as String?;
      if (text != null && text.trim().isNotEmpty) return text;
    }
    return null;
  }

  Map<String, dynamic>? _extractJsonObject(String rawText) {
    final trimmed = rawText.trim();
    // 1. Prefer fenced ```json ... ``` block
    final fenced = RegExp(
      r'```(?:json)?\s*(\{[\s\S]*?\})\s*```',
      multiLine: true,
    ).firstMatch(trimmed);
    if (fenced != null) {
      try {
        return jsonDecode(fenced.group(1)!) as Map<String, dynamic>;
      } catch (_) {}
    }

    // 2. Fallback to outermost JSON object
    final firstBrace = trimmed.indexOf('{');
    final lastBrace = trimmed.lastIndexOf('}');
    if (firstBrace != -1 && lastBrace > firstBrace) {
      try {
        return jsonDecode(trimmed.substring(firstBrace, lastBrace + 1))
            as Map<String, dynamic>;
      } catch (_) {}
    }
    return null;
  }

  double _toNum(dynamic value, {double fallback = 0.0}) {
    if (value is num) return value.toDouble();
    if (value is String) {
      return double.tryParse(value.replaceAll(',', '.').trim()) ?? fallback;
    }
    return fallback;
  }
}
