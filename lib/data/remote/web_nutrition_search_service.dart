import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';

/// Diagnostic result returned by [WebNutritionSearchService.searchNutritionDetailed]
/// so [NutritionLookupService] can log exact outcomes in the FIFO debug inspector.
class WebNutritionSearchResult {
  final List<NutritionLookupCandidate> candidates;
  final String status;
  final String? reason;
  final String? primarySource;
  final List<String> webSearchQueries;

  const WebNutritionSearchResult({
    required this.candidates,
    required this.status,
    this.reason,
    this.primarySource,
    this.webSearchQueries = const [],
  });

  bool get isHit => candidates.isNotEmpty;
}

/// 4th-tier verified web nutrition search abstraction invoked ONLY when
/// local `CUSTOM`, `TACO`, and `OPEN_FOOD_FACTS` return no strong match
/// (or when a branded/packaged product fails local `CUSTOM` + `OPEN_FOOD_FACTS`).
abstract class WebNutritionSearchService {
  Future<List<NutritionLookupCandidate>> searchNutrition(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 10),
  });

  Future<WebNutritionSearchResult> searchNutritionDetailed(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final hits = await searchNutrition(query, model: model, timeout: timeout);
    if (hits.isNotEmpty) {
      return WebNutritionSearchResult(
        candidates: hits,
        status: 'ok',
        primarySource: hits.first.brand,
      );
    }
    return const WebNutritionSearchResult(
      candidates: [],
      status: 'miss',
      reason: 'empty',
    );
  }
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
/// 3. Defensive programmatic `groundingMetadata` verification (`groundingChunks`,
///    `groundingSupports`, `webSearchQueries`) — discards ungrounded/empty replies
///    so parametric guesses are NEVER falsely badged as `WEB_SEARCH`, while
///    preserving legitimately grounded responses across Gemini REST variations.
/// 4. Graceful degradation — any timeout, offline state, HTTP 400/403/429 quota
///    limit, or parse error returns an empty diagnostic result so the 5th tier
///    (`AI_ESTIMATE`) takes over seamlessly with exact reason logged in FIFO trace.
class GeminiWebNutritionSearchService extends WebNutritionSearchService {
  /// Strictly 5xx transient server errors. HTTP 429 (rate limit / quota) MUST
  /// fail fast on the 1st attempt to avoid burning Free Tier RPM or multiplying
  /// latency.
  static const Set<int> _retryableStatuses = {500, 502, 503, 504};

  final SecureStorageService _secureStorage;
  final http.Client _client;
  final Future<void> Function(Duration delay) _delayFn;

  GeminiWebNutritionSearchService({
    required this._secureStorage,
    http.Client? client,
    Future<void> Function(Duration delay)? delayFn,
  })  : _client = client ?? http.Client(),
        _delayFn = delayFn ?? Future<void>.delayed;

  @override
  Future<List<NutritionLookupCandidate>> searchNutrition(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final detailed = await searchNutritionDetailed(
      query,
      model: model,
      timeout: timeout,
    );
    return detailed.candidates;
  }

  @override
  Future<WebNutritionSearchResult> searchNutritionDetailed(
    String query, {
    String? model,
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const WebNutritionSearchResult(
        candidates: [],
        status: 'miss',
        reason: 'empty_query',
      );
    }

    final apiKey = await _secureStorage.getGeminiApiKey();
    if (apiKey == null || apiKey.trim().isEmpty) {
      return const WebNutritionSearchResult(
        candidates: [],
        status: 'no_api_key',
        reason: 'missing_api_key',
      );
    }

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

    final encodedBody = jsonEncode(body);

    try {
      http.Response? response;
      for (var attempt = 0; attempt <= 1; attempt++) {
        response = await _client
            .post(
              uri,
              headers: {
                'Content-Type': 'application/json',
                'x-goog-api-key': apiKey.trim(),
              },
              body: encodedBody,
            )
            .timeout(timeout);

        if (!_retryableStatuses.contains(response.statusCode) || attempt == 1) {
          break;
        }
        await _delayFn(const Duration(milliseconds: 500));
      }

      if (response == null ||
          response.statusCode < 200 ||
          response.statusCode >= 300) {
        final statusCode = response?.statusCode ?? 0;
        final errorSummary = _extractSafeGoogleErrorSummary(
          response?.body,
          knownSecrets: [apiKey.trim()],
        );
        final reason = errorSummary != null && errorSummary.isNotEmpty
            ? 'http_$statusCode:$errorSummary'
            : 'http_$statusCode';
        return WebNutritionSearchResult(
          candidates: const [],
          status: statusCode == 429 ? 'rate_limited' : 'http_error',
          reason: reason,
        );
      }

      final dynamic rawDecoded = jsonDecode(response.body);
      if (rawDecoded is! Map<String, dynamic>) {
        return const WebNutritionSearchResult(
          candidates: [],
          status: 'parse_error',
          reason: 'invalid_response_json',
        );
      }
      final candidates = rawDecoded['candidates'] as List<dynamic>?;
      if (candidates == null ||
          candidates.isEmpty ||
          candidates.first is! Map<String, dynamic>) {
        return const WebNutritionSearchResult(
          candidates: [],
          status: 'miss',
          reason: 'empty_candidates',
        );
      }

      final firstCandidate = candidates.first as Map<String, dynamic>;

      // Strict anti-hallucination verification: must contain genuine web grounding metadata.
      final grounding = _extractVerifiedGrounding(firstCandidate);
      if (!grounding.isGrounded) {
        return const WebNutritionSearchResult(
          candidates: [],
          status: 'no_grounding',
          reason: 'no_grounding',
        );
      }

      final content = firstCandidate['content'] as Map<String, dynamic>?;
      final parts = content?['parts'] as List<dynamic>? ?? const [];
      final text = _extractText(parts);
      if (text == null || text.trim().isEmpty) {
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'parse_error',
          reason: 'empty_text',
          webSearchQueries: grounding.queries,
        );
      }

      final parsed = _extractJsonObject(text);
      if (parsed == null) {
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'parse_error',
          reason: 'json_parse_failed',
          webSearchQueries: grounding.queries,
        );
      }

      final rawFound = parsed['found'];
      final explicitlyNotFound = rawFound == false ||
          (rawFound is String && rawFound.trim().toLowerCase() == 'false');
      if (explicitlyNotFound) {
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'not_found',
          reason: 'not_found',
          webSearchQueries: grounding.queries,
        );
      }

      final explicitlyFound = rawFound == true ||
          (rawFound is String && rawFound.trim().toLowerCase() == 'true');
      final hasExplicitKcal = parsed.containsKey('kcal_per_100g') &&
          _toNullableNum(parsed['kcal_per_100g']) != null;
      if (!explicitlyFound && !hasExplicitKcal) {
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'not_found',
          reason: 'missing_found_flag',
          webSearchQueries: grounding.queries,
        );
      }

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
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'invalid_macros',
          reason: 'macro_bounds',
          webSearchQueries: grounding.queries,
        );
      }
      if (kcal == 0 && (protein + carbs + fat) > 0.5) {
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'invalid_macros',
          reason: 'zero_kcal_with_macros',
          webSearchQueries: grounding.queries,
        );
      }
      if (kcal > 0 && (protein + carbs + fat + fiber) <= 0) {
        return WebNutritionSearchResult(
          candidates: const [],
          status: 'invalid_macros',
          reason: 'kcal_without_macros',
          webSearchQueries: grounding.queries,
        );
      }

      final rawRef = (parsed['source_reference'] as String?)?.trim();
      final verifiedDomain = grounding.primarySource;
      final referenceLabel = verifiedDomain != null && verifiedDomain.isNotEmpty
          ? verifiedDomain
          : (rawRef != null && rawRef.isNotEmpty ? rawRef : 'Web');

      final candidate = NutritionLookupCandidate(
        id: 'web_${trimmed.toLowerCase().hashCode.abs()}',
        name: name,
        brand: referenceLabel,
        source: NutritionDataSource.webSearch,
        matchScore: 0.78,
        kcalPer100g: double.parse(kcal.toStringAsFixed(1)),
        proteinPer100g: double.parse(protein.toStringAsFixed(1)),
        carbsPer100g: double.parse(carbs.toStringAsFixed(1)),
        fatPer100g: double.parse(fat.toStringAsFixed(1)),
        fiberPer100g: double.parse(fiber.toStringAsFixed(1)),
        defaultServingG: servingG,
      );

      return WebNutritionSearchResult(
        candidates: [candidate],
        status: 'ok',
        primarySource: referenceLabel,
        webSearchQueries: grounding.queries,
      );
    } on TimeoutException {
      return const WebNutritionSearchResult(
        candidates: [],
        status: 'timeout',
        reason: 'timeout',
      );
    } catch (_) {
      return const WebNutritionSearchResult(
        candidates: [],
        status: 'network_error',
        reason: 'network_error',
      );
    }
  }

  ({bool isGrounded, String? primarySource, List<String> queries})
      _extractVerifiedGrounding(Map<String, dynamic> candidate) {
    final rawMetadata =
        candidate['groundingMetadata'] ?? candidate['grounding_metadata'];
    if (rawMetadata is! Map<String, dynamic> || rawMetadata.isEmpty) {
      return (isGrounded: false, primarySource: null, queries: const []);
    }

    final rawQueries =
        (rawMetadata['webSearchQueries'] ?? rawMetadata['web_search_queries']);
    final queries = rawQueries is List
        ? rawQueries
            .map((e) => e.toString().trim())
            .where((q) => q.isNotEmpty)
            .toList()
        : const <String>[];

    final rawChunks =
        (rawMetadata['groundingChunks'] ?? rawMetadata['grounding_chunks']);
    final chunks = rawChunks is List ? rawChunks : const <dynamic>[];
    final webSources = <String>[];
    for (final chunk in chunks) {
      if (chunk is! Map<String, dynamic>) continue;
      final web = (chunk['web'] ?? chunk['retrievedContext']);
      if (web is! Map<String, dynamic>) continue;
      final title = (web['title'] as String?)?.trim();
      final domain = (web['domain'] as String?)?.trim();
      final uriRaw = (web['uri'] as String?)?.trim();
      if (title != null && title.isNotEmpty) {
        webSources.add(title);
      } else if (domain != null && domain.isNotEmpty) {
        webSources.add(domain);
      } else if (uriRaw != null && uriRaw.isNotEmpty) {
        final host = Uri.tryParse(uriRaw)?.host;
        if (host != null && host.isNotEmpty) {
          webSources.add(host);
        }
      }
    }

    if (webSources.isNotEmpty) {
      return (
        isGrounded: true,
        primarySource: webSources.first,
        queries: queries,
      );
    }

    final rawSupports =
        (rawMetadata['groundingSupports'] ?? rawMetadata['grounding_supports']);
    final supports = rawSupports is List
        ? rawSupports.whereType<Map<String, dynamic>>().toList()
        : const <Map<String, dynamic>>[];

    final searchEntryPoint =
        rawMetadata['searchEntryPoint'] ?? rawMetadata['search_entry_point'];
    final hasSearchEntryPoint =
        searchEntryPoint is Map && searchEntryPoint.isNotEmpty;

    // Grounded if Google returned groundingSupports (anchored text segments)
    // OR executed non-empty webSearchQueries backed by supports/chunks/entryPoint.
    if (supports.isNotEmpty ||
        (queries.isNotEmpty && (chunks.isNotEmpty || hasSearchEntryPoint))) {
      return (
        isGrounded: true,
        primarySource: 'Google Search',
        queries: queries,
      );
    }

    return (isGrounded: false, primarySource: null, queries: queries);
  }

  /// Concatenates all non-thought text parts in order so trailing citation or
  /// footnote parts emitted alongside `google_search` never hide the JSON block.
  String? _extractText(List<dynamic> parts) {
    final buffer = StringBuffer();
    for (final raw in parts) {
      if (raw is! Map<String, dynamic>) continue;
      if (raw['thought'] == true) continue;
      final text = raw['text'] as String?;
      if (text != null && text.trim().isNotEmpty) {
        if (buffer.isNotEmpty) buffer.writeln();
        buffer.write(text);
      }
    }
    final combined = buffer.toString().trim();
    return combined.isEmpty ? null : combined;
  }

  Map<String, dynamic>? _extractJsonObject(String rawText) {
    final trimmed = rawText.trim();

    // 1. Prefer fenced ```json ... ``` blocks
    final fencedMatches = RegExp(
      r'```(?:json)?\s*([\s\S]*?)\s*```',
      multiLine: true,
      caseSensitive: false,
    ).allMatches(trimmed);
    for (final match in fencedMatches) {
      final candidate = _tryDecodeMap(match.group(1) ?? '');
      if (candidate != null) return candidate;
    }

    // 2. Balanced-brace scan across prose (preferring objects with nutrition keys)
    final objects = _extractBalancedJsonObjects(trimmed);
    Map<String, dynamic>? fallback;
    for (final obj in objects) {
      if (obj.containsKey('kcal_per_100g') || obj.containsKey('found')) {
        return obj;
      }
      fallback ??= obj;
    }
    return fallback;
  }

  List<Map<String, dynamic>> _extractBalancedJsonObjects(String text) {
    final results = <Map<String, dynamic>>[];
    var depth = 0;
    var start = -1;
    var inString = false;
    var escaped = false;

    for (var i = 0; i < text.length; i++) {
      final ch = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (ch == r'\') {
          escaped = true;
        } else if (ch == '"') {
          inString = false;
        }
        continue;
      }

      if (ch == '"') {
        inString = true;
      } else if (ch == '{') {
        if (depth == 0) start = i;
        depth++;
      } else if (ch == '}') {
        if (depth > 0) {
          depth--;
          if (depth == 0 && start != -1) {
            final slice = text.substring(start, i + 1);
            final decoded = _tryDecodeMap(slice);
            if (decoded != null) results.add(decoded);
            start = -1;
          }
        }
      }
    }
    return results;
  }

  Map<String, dynamic>? _tryDecodeMap(String raw) {
    final cleaned = raw
        .trim()
        .replaceAllMapped(RegExp(r',\s*([}\]])'), (m) => m.group(1)!);
    if (cleaned.isEmpty) return null;
    try {
      final decoded = jsonDecode(cleaned);
      if (decoded is Map<String, dynamic>) return decoded;
    } catch (_) {}
    return null;
  }

  double? _toNullableNum(dynamic value) {
    if (value == null) return null;
    if (value is num) return value.toDouble();
    if (value is String) {
      final trimmed = value.trim();
      if (trimmed.isEmpty) return null;
      final direct = double.tryParse(trimmed.replaceAll(',', '.'));
      if (direct != null) return direct;
      final match = RegExp(r'-?\d+(?:[.,]\d+)?').firstMatch(trimmed);
      if (match != null) {
        return double.tryParse(match.group(0)!.replaceAll(',', '.'));
      }
    }
    return null;
  }

  double _toNum(dynamic value, {double fallback = 0.0}) {
    return _toNullableNum(value) ?? fallback;
  }

  /// Extracts a concise, secret-redacted error summary from Google API JSON
  /// error payloads (`status`, `quotaMetric`, or truncated `message`) for FIFO
  /// cascade tracing (e.g. `RESOURCE_EXHAUSTED` or `RESOURCE_EXHAUSTED/generate_content_free_tier_requests`).
  static String? _extractSafeGoogleErrorSummary(
    String? rawBody, {
    Iterable<String> knownSecrets = const [],
  }) {
    if (rawBody == null || rawBody.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) return null;
      final error = decoded['error'];
      if (error is! Map<String, dynamic>) return null;

      final status = (error['status'] as String?)?.trim();
      String? quotaMetric;
      final details = error['details'];
      if (details is List) {
        for (final entry in details) {
          if (entry is! Map<String, dynamic>) continue;
          final violations = entry['violations'];
          if (violations is List) {
            for (final v in violations) {
              if (v is! Map<String, dynamic>) continue;
              final metric = (v['quotaMetric'] as String?)?.trim() ??
                  (v['quotaId'] as String?)?.trim();
              if (metric != null && metric.isNotEmpty) {
                quotaMetric = metric.split('/').last;
                break;
              }
            }
          }
          if (quotaMetric != null) break;
          final metadata = entry['metadata'];
          if (metadata is Map<String, dynamic>) {
            final metric = (metadata['quota_metric'] as String?)?.trim() ??
                (metadata['quota_limit'] as String?)?.trim();
            if (metric != null && metric.isNotEmpty) {
              quotaMetric = metric.split('/').last;
              break;
            }
          }
        }
      }

      String? rawSummary;
      if (status != null && status.isNotEmpty && quotaMetric != null) {
        rawSummary = '$status/$quotaMetric';
      } else if (status != null && status.isNotEmpty) {
        rawSummary = status;
      } else if (quotaMetric != null) {
        rawSummary = quotaMetric;
      } else {
        final msg = (error['message'] as String?)
            ?.replaceAll(RegExp(r'\s+'), ' ')
            .trim();
        if (msg != null && msg.isNotEmpty) {
          rawSummary = msg;
        }
      }

      if (rawSummary == null || rawSummary.isEmpty) return null;
      final sanitized = GeminiDebugLogStore.sanitizeSecretText(
        rawSummary,
        knownSecrets: knownSecrets,
      ).replaceAll(RegExp(r'[\r\n)]+'), ' ').trim();
      if (sanitized.length <= 64) return sanitized;
      return '${sanitized.substring(0, 61)}...';
    } catch (_) {
      return null;
    }
  }
}
