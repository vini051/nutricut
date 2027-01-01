import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
import 'package:nutricut/data/remote/web_nutrition_search_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/food_item.dart';
import 'package:nutricut/domain/repositories/food_repository.dart';

/// Candidate nutritional record returned to Gemini via `lookup_nutrition_data`.
class NutritionLookupCandidate {
  final String id;
  final String name;
  final String? brand;
  final String? barcode;
  final NutritionDataSource source;
  final double matchScore;
  final double kcalPer100g;
  final double proteinPer100g;
  final double carbsPer100g;
  final double fatPer100g;
  final double fiberPer100g;
  final double defaultServingG;
  final String? defaultServingLabel;

  const NutritionLookupCandidate({
    required this.id,
    required this.name,
    this.brand,
    this.barcode,
    required this.source,
    this.matchScore = 0.0,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    required this.fiberPer100g,
    required this.defaultServingG,
    this.defaultServingLabel,
  });

  NutritionAlternative toAlternative() => NutritionAlternative(
        id: id,
        name: name,
        brand: brand,
        barcode: barcode,
        source: source,
        matchScore: matchScore,
        kcalPer100g: kcalPer100g,
        proteinPer100g: proteinPer100g,
        carbsPer100g: carbsPer100g,
        fatPer100g: fatPer100g,
        fiberPer100g: fiberPer100g,
        defaultServingG: defaultServingG,
        defaultServingLabel: defaultServingLabel,
      );

  Map<String, dynamic> toToolJson() => {
        'id': id,
        'name': name,
        if (brand != null && brand!.isNotEmpty) 'brand': brand,
        'source': source.apiValue,
        'match_score': matchScore,
        'kcal_per_100g': kcalPer100g,
        'protein_per_100g': proteinPer100g,
        'carbs_per_100g': carbsPer100g,
        'fat_per_100g': fatPer100g,
        'fiber_per_100g': fiberPer100g,
        'default_serving_g': defaultServingG,
        if (defaultServingLabel != null && defaultServingLabel!.isNotEmpty)
          'default_serving_label': defaultServingLabel,
      };
}

/// Structured query input for [NutritionLookupService] supporting explicit
/// commercial brand hints emitted by Gemini's `lookup_nutrition_data` tool.
class NutritionLookupQuery {
  final String query;
  final bool isBrandedProduct;
  final String? brand;

  const NutritionLookupQuery({
    required this.query,
    this.isBrandedProduct = false,
    this.brand,
  });
}

class NutritionQueryResult {
  final String query;
  final bool isBrandedProduct;
  final String? brand;
  final List<NutritionLookupCandidate> candidates;
  final List<NutritionLookupCandidate> localCandidates;
  final String cascadeTrace;
  final String? externalLookupStatus;
  final String? externalLookupReason;

  const NutritionQueryResult({
    required this.query,
    this.isBrandedProduct = false,
    this.brand,
    required this.candidates,
    this.localCandidates = const [],
    this.cascadeTrace = '',
    this.externalLookupStatus,
    this.externalLookupReason,
  });

  Map<String, dynamic> toToolJson() => {
        'query': query,
        if (isBrandedProduct) 'is_branded_product': true,
        if (brand != null && brand!.isNotEmpty) 'brand': brand,
        'candidates': candidates.map((c) => c.toToolJson()).toList(),
        if (externalLookupStatus != null && externalLookupStatus!.isNotEmpty)
          'external_lookup_status': externalLookupStatus,
        if (externalLookupReason != null && externalLookupReason!.isNotEmpty)
          'external_lookup_reason': externalLookupReason,
      };
}

class NutritionBatchLookupResult {
  final Map<String, dynamic> toolPayload;
  final List<NutritionQueryResult> queryResults;

  const NutritionBatchLookupResult({
    required this.toolPayload,
    required this.queryResults,
  });

  List<String> get cascadeTraces => queryResults
      .map((r) => r.cascadeTrace)
      .where((t) => t.isNotEmpty)
      .toList(growable: false);

  /// True when at least one query required external lookup and failed due to
  /// infrastructure/quota unavailability (circuit open, 503, 429, timeout), AND
  /// every other query in the batch either is also unavailable or already has
  /// candidates, signaling the Gemini tool loop to stop issuing synonym retries.
  bool get hasAllExternalsUnavailable =>
      queryResults.isNotEmpty &&
      queryResults.any((r) => r.externalLookupStatus == 'unavailable') &&
      queryResults.every(
        (r) =>
            r.externalLookupStatus == 'unavailable' || r.candidates.isNotEmpty,
      );
}

/// Unified Local Retrieval + Hardened External Cascade engine backing Gemini's
/// `lookup_nutrition_data` tool:
///
/// - **Stage 1 (Unified Local SQLite Retrieval, < 5ms):** simultaneously queries
///   `custom_foods` (up to 3) AND `taco` + `taco_ext_*` (up to 5) with pure
///   lexical relevance scoring (`match_score`), returning BOTH pools in a single
///   payload without blind `CUSTOM > TACO` short-circuiting so the LLM selects
///   the candidate semantically most faithful to the user's speech/photo.
///   When `is_branded_product == true` and no strong brand match exists in
///   `CUSTOM`, generic `TACO` matches NEVER short-circuit the external cascade.
/// - **Stage 2 (`OPEN_FOOD_FACTS` Search-a-licious, timeout <= 3s):** consulted
///   whenever local retrieval misses OR a branded/packaged product is absent from
///   `CUSTOM`; protected by `OffNutritionValidator` and an intra-session circuit
///   breaker that opens on `503`/`429`/`timeout`.
/// - **Stage 3 (`WEB_SEARCH`):** isolated Google Search Grounding verified by
///   `groundingMetadata`, protected by fail-fast `429` handling and an
///   intra-session circuit breaker that opens on `429`.
/// - **Stage 4 (`AI_ESTIMATE`):** last explicit fallback when Stages 1–3 miss.
class NutritionLookupService {
  static const int maxCustomCandidates = 3;
  static const int maxTacoCandidates = 5;
  static const double strongLocalMatchThreshold = 0.72;
  static const Duration defaultCircuitBreakerCooldown = Duration(seconds: 60);

  final FoodRepository _foodRepo;
  final OpenFoodFactsService _openFoodFacts;
  final WebNutritionSearchService? _webSearch;
  final Duration _openFoodFactsTimeout;
  final Duration _webSearchTimeout;
  final Duration _circuitBreakerCooldown;
  final DateTime Function() _nowFn;

  DateTime? _offCircuitOpenUntil;
  DateTime? _webSearchCircuitOpenUntil;

  NutritionLookupService({
    required this._foodRepo,
    required this._openFoodFacts,
    this._webSearch,
    this._openFoodFactsTimeout = OpenFoodFactsService.defaultTextSearchTimeout,
    this._webSearchTimeout = const Duration(seconds: 10),
    this._circuitBreakerCooldown = defaultCircuitBreakerCooldown,
    DateTime Function()? nowFn,
  }) : _nowFn = nowFn ?? DateTime.now;

  bool get isOffCircuitOpen {
    final until = _offCircuitOpenUntil;
    if (until == null) return false;
    if (_nowFn().isBefore(until)) return true;
    _offCircuitOpenUntil = null;
    return false;
  }

  bool get isWebSearchCircuitOpen {
    final until = _webSearchCircuitOpenUntil;
    if (until == null) return false;
    if (_nowFn().isBefore(until)) return true;
    _webSearchCircuitOpenUntil = null;
    return false;
  }

  /// Resets in-memory OFF and WEB_SEARCH circuit breakers (used in tests or
  /// explicit user recovery).
  void resetCircuitBreakers() {
    _offCircuitOpenUntil = null;
    _webSearchCircuitOpenUntil = null;
  }

  void _openOffCircuit() {
    _offCircuitOpenUntil = _nowFn().add(_circuitBreakerCooldown);
  }

  void _openWebSearchCircuit() {
    _webSearchCircuitOpenUntil = _nowFn().add(_circuitBreakerCooldown);
  }

  Future<NutritionBatchLookupResult> lookupBatchDetailed(
    List<String> rawQueries, {
    String? model,
    bool isBrandedProduct = false,
    String? brand,
    List<NutritionLookupQuery>? structuredQueries,
  }) async {
    final normalizedRequests = <NutritionLookupQuery>[];
    final seen = <String>{};

    final sourceItems = structuredQueries ??
        rawQueries
            .map(
              (q) => NutritionLookupQuery(
                query: q,
                isBrandedProduct: isBrandedProduct,
                brand: brand,
              ),
            )
            .toList();

    for (final item in sourceItems) {
      final sanitized = TextNormalizer.sanitizeLookupQuery(item.query);
      final cleanBrand = item.brand?.trim();
      final norm = TextNormalizer.normalize(sanitized);
      final dedupeKey =
          '$norm|${item.isBrandedProduct}|${TextNormalizer.normalize(cleanBrand ?? '')}';
      if (norm.isNotEmpty && seen.add(dedupeKey)) {
        normalizedRequests.add(
          NutritionLookupQuery(
            query: sanitized,
            isBrandedProduct: item.isBrandedProduct,
            brand: (cleanBrand != null && cleanBrand.isNotEmpty)
                ? cleanBrand
                : null,
          ),
        );
      }
    }

    if (normalizedRequests.isEmpty) {
      return const NutritionBatchLookupResult(
        toolPayload: {'results': <Map<String, dynamic>>[]},
        queryResults: [],
      );
    }

    // Execute sequentially across batch items so local SQLite stays instant
    // (< 5ms) while any OFF 503/429/timeout or WEB_SEARCH 429 on item #1
    // immediately opens the circuit breaker and skips redundant external calls
    // for items #2..N in the same request.
    final results = <NutritionQueryResult>[];
    for (final req in normalizedRequests) {
      results.add(
        await lookupSingle(
          req.query,
          model: model,
          isBrandedProduct: req.isBrandedProduct,
          brand: req.brand,
        ),
      );
    }

    final payload = {
      'selection_strategy':
          'Compare CUSTOM and TACO candidates semantically by match_score and user intent (exact CUSTOM for user items, exact TACO for generic foods). When is_branded_product=true or a commercial brand/packaged product is absent from CUSTOM, prioritize matching OPEN_FOOD_FACTS or WEB_SEARCH candidates over generic TACO fallbacks; never attach source=TACO to a commercial brand name absent from TACO. CRITICAL: If an item has external_lookup_status="unavailable", external nutrition providers are temporarily unavailable or rate-limited — DO NOT call lookup_nutrition_data again with synonyms or reformulations for that item; immediately produce the final JSON using source="AI_ESTIMATE".',
      'results': results.map((r) => r.toToolJson()).toList(),
    };

    return NutritionBatchLookupResult(
      toolPayload: payload,
      queryResults: results,
    );
  }

  Future<Map<String, dynamic>> lookupBatch(
    List<String> rawQueries, {
    String? model,
    bool isBrandedProduct = false,
    String? brand,
    List<NutritionLookupQuery>? structuredQueries,
  }) async {
    final detailed = await lookupBatchDetailed(
      rawQueries,
      model: model,
      isBrandedProduct: isBrandedProduct,
      brand: brand,
      structuredQueries: structuredQueries,
    );
    return detailed.toolPayload;
  }

  Future<NutritionQueryResult> lookupSingle(
    String query, {
    String? model,
    bool isBrandedProduct = false,
    String? brand,
  }) async {
    final cleanQuery = TextNormalizer.sanitizeLookupQuery(query);
    final cleanBrand = brand?.trim();
    final hasExplicitBrandText = cleanBrand != null && cleanBrand.isNotEmpty;
    final explicitBrandFlag = isBrandedProduct || hasExplicitBrandText;

    // Combine query + explicit brand when the brand is not already in the query
    final normQuery = TextNormalizer.normalize(cleanQuery);
    final normBrand = TextNormalizer.normalize(cleanBrand ?? '');
    final effectiveQuery = (hasExplicitBrandText &&
            normBrand.isNotEmpty &&
            !normQuery.contains(normBrand))
        ? '$cleanQuery $cleanBrand'
        : cleanQuery;

    final queryProfile = TextNormalizer.extractSearchTokens(cleanQuery);
    final effectiveProfile = TextNormalizer.extractSearchTokens(effectiveQuery);
    final traceSteps = <String>[];

    // Stage 1: Simultaneous unified local retrieval (CUSTOM up to 3 + TACO up to 5)
    final localPools = await Future.wait([
      _foodRepo.searchFoodsScored(
        effectiveQuery,
        limit: maxCustomCandidates,
        filter: FoodSourceFilter.custom,
      ),
      _foodRepo.searchFoodsScored(
        cleanQuery,
        limit: maxTacoCandidates,
        filter: FoodSourceFilter.taco,
      ),
    ]);

    final customScored = localPools[0];
    final tacoScored = localPools[1];

    final allLocalScored = <ScoredFoodItem>[
      ...customScored,
      ...tacoScored,
    ]..sort((a, b) {
        final byMatch = b.matchScore.compareTo(a.matchScore);
        if (byMatch != 0) return byMatch;
        final byRaw = b.rawScore.compareTo(a.rawScore);
        if (byRaw != 0) return byRaw;
        return a.item.name.length.compareTo(b.item.name.length);
      });

    final localCandidates = allLocalScored
        .map(
          (s) => _toCandidate(
            s.item,
            s.item.source == FoodSource.taco
                ? NutritionDataSource.taco
                : NutritionDataSource.custom,
            matchScore: s.matchScore,
          ),
        )
        .toList();

    final hasStrongCustomMatch = explicitBrandFlag
        ? _hasStrongCustomBrandMatch(
            effectiveProfile: effectiveProfile,
            scoredCustom: customScored,
            brand: cleanBrand,
          )
        : _hasStrongLocalMatch(
            profile: effectiveProfile,
            scoredLocal: customScored,
          );
    final hasStrongTacoMatch = _hasStrongLocalMatch(
      profile: queryProfile,
      scoredLocal: tacoScored,
    );

    if (hasStrongCustomMatch) {
      traceSteps.add(
        'local_custom_hit(${customScored.first.matchScore.toStringAsFixed(2)})',
      );
    } else if (explicitBrandFlag && customScored.isNotEmpty) {
      traceSteps.add('local_custom_brand_miss');
    } else {
      traceSteps.add('local_custom_miss');
    }

    final needsExternalBrandLookup = !hasStrongCustomMatch &&
        (explicitBrandFlag ||
            _needsExternalBrandCascade(
              query: effectiveQuery,
              profile: effectiveProfile,
              tacoScored: tacoScored,
              hasStrongTacoMatch: hasStrongTacoMatch,
            ));

    if (hasStrongTacoMatch) {
      if (needsExternalBrandLookup) {
        traceSteps.add(
          'local_taco_generic_nonblocking(${tacoScored.first.matchScore.toStringAsFixed(2)})',
        );
      } else {
        traceSteps.add(
          'local_taco_hit(${tacoScored.first.matchScore.toStringAsFixed(2)})',
        );
      }
    } else if (tacoScored.isNotEmpty) {
      traceSteps.add(
        'local_taco_partial(${tacoScored.first.matchScore.toStringAsFixed(2)})',
      );
    } else {
      traceSteps.add('local_taco_miss');
    }

    // Non-blocking TACO rule: when a commercial brand is flagged and CUSTOM has
    // no strong brand match, ALWAYS run the external cascade (OFF -> WEB_SEARCH).
    final shouldRunExternalCascade = !hasStrongCustomMatch &&
        (needsExternalBrandLookup || !hasStrongTacoMatch);

    // Track infrastructure/quota failure reasons for explicit LLM anti-retry-storm signaling
    String? offInfraFailure;
    String? webInfraFailure;

    // Stage 2: Open Food Facts Search-a-licious (<= 3s timeout + circuit breaker)
    final offCandidates = <NutritionLookupCandidate>[];
    final externalShouldOutrankLocal =
        needsExternalBrandLookup || (!hasStrongCustomMatch && !hasStrongTacoMatch);
    if (shouldRunExternalCascade) {
      if (isOffCircuitOpen) {
        traceSteps.add('off_circuit_open');
        offInfraFailure = 'off=circuit_open';
      } else {
        final offResult = await _openFoodFacts.searchProductsBrazilDetailed(
          effectiveQuery,
          brand: cleanBrand,
          pageSize: 3,
          timeout: _openFoodFactsTimeout,
        );
        for (final item in offResult.items.take(3)) {
          offCandidates.add(
            _toCandidate(
              item,
              NutritionDataSource.openFoodFacts,
              matchScore: externalShouldOutrankLocal ? 0.85 : 0.75,
            ),
          );
        }

        if (offCandidates.isNotEmpty) {
          traceSteps.add('off_ok(n=${offCandidates.length})');
        } else if (offResult.status == 'rejected') {
          traceSteps.add(
            'off_rejected(${offResult.rejectionReason ?? 'rejected'})',
          );
        } else if (offResult.status == 'timeout') {
          _openOffCircuit();
          traceSteps.add('off_timeout');
          offInfraFailure = 'off=timeout';
        } else if (offResult.status == 'http_error') {
          final reason = offResult.rejectionReason ?? 'http';
          if (reason == 'http_503' || reason == 'http_429') {
            _openOffCircuit();
          }
          traceSteps.add('off_http_error($reason)');
          offInfraFailure = 'off=$reason';
        } else if (offResult.status == 'network_error') {
          traceSteps.add('off_network_error');
          offInfraFailure = 'off=network_error';
        } else {
          traceSteps.add('off_empty');
        }
      }
    }

    // Stage 3: Mandatory escalation to Verified Web Search Grounding when
    // Stages 1 & 2 failed to deliver a reliable match OR when a branded/packaged
    // product absent from CUSTOM failed OFF.
    final webCandidates = <NutritionLookupCandidate>[];
    final webSearch = _webSearch;
    if (shouldRunExternalCascade && offCandidates.isEmpty) {
      if (webSearch != null) {
        if (isWebSearchCircuitOpen) {
          traceSteps.add('web_search_circuit_open');
          traceSteps.add('ai_estimate');
          webInfraFailure = 'web_search=circuit_open';
        } else {
          final webResult = await webSearch.searchNutritionDetailed(
            effectiveQuery,
            model: model,
            timeout: _webSearchTimeout,
          );
          for (final hit in webResult.candidates.take(2)) {
            webCandidates.add(
              NutritionLookupCandidate(
                id: hit.id,
                name: hit.name,
                brand: hit.brand,
                barcode: hit.barcode,
                source: hit.source,
                matchScore: externalShouldOutrankLocal
                    ? (hit.matchScore < 0.82 ? 0.82 : hit.matchScore)
                    : hit.matchScore,
                kcalPer100g: hit.kcalPer100g,
                proteinPer100g: hit.proteinPer100g,
                carbsPer100g: hit.carbsPer100g,
                fatPer100g: hit.fatPer100g,
                fiberPer100g: hit.fiberPer100g,
                defaultServingG: hit.defaultServingG,
                defaultServingLabel: hit.defaultServingLabel,
              ),
            );
          }
          if (webCandidates.isNotEmpty) {
            final src =
                webResult.primarySource ?? webCandidates.first.brand ?? 'web';
            traceSteps.add('web_search_ok($src)');
          } else {
            final reason = webResult.reason ?? webResult.status;
            final isRateLimited = webResult.status == 'rate_limited' ||
                reason.startsWith('http_429');
            if (isRateLimited) {
              _openWebSearchCircuit();
              webInfraFailure = 'web_search=$reason';
            } else if (webResult.status == 'http_error' ||
                webResult.status == 'timeout' ||
                webResult.status == 'network_error') {
              webInfraFailure = 'web_search=$reason';
            }
            traceSteps.add('web_search_miss($reason)');
            traceSteps.add('ai_estimate');
          }
        }
      } else {
        traceSteps.add('web_search_unavailable');
        traceSteps.add('ai_estimate');
        webInfraFailure = 'web_search=unavailable';
      }
    }

    // Whenever external cascade succeeded and local retrieval had no strong match
    // (or a commercial brand was absent from CUSTOM), rank verified external hits
    // ahead of weak partial local candidates so the LLM does not fall back to AI_ESTIMATE.
    final combinedCandidates = (externalShouldOutrankLocal &&
            (offCandidates.isNotEmpty || webCandidates.isNotEmpty))
        ? <NutritionLookupCandidate>[
            ...offCandidates,
            ...webCandidates,
            ...localCandidates,
          ]
        : <NutritionLookupCandidate>[
            ...localCandidates,
            ...offCandidates,
            ...webCandidates,
          ];

    // Signal explicit infrastructure unavailability when external cascade was
    // needed, produced 0 external hits, and failed due to infra/quota errors
    // (503, 429, timeout, circuit_open) so Gemini stops synonym retry storms.
    String? externalLookupStatus;
    String? externalLookupReason;
    if (shouldRunExternalCascade &&
        offCandidates.isEmpty &&
        webCandidates.isEmpty &&
        (offInfraFailure != null || webInfraFailure != null)) {
      externalLookupStatus = 'unavailable';
      externalLookupReason = [
        ?offInfraFailure,
        ?webInfraFailure,
      ].join(', ');
    }

    final brandLabel = explicitBrandFlag
        ? (hasExplicitBrandText ? ' [branded:$cleanBrand]' : ' [branded]')
        : '';
    final cascadeTrace = '$cleanQuery$brandLabel: ${traceSteps.join(' -> ')}';

    return NutritionQueryResult(
      query: cleanQuery,
      isBrandedProduct: explicitBrandFlag,
      brand: hasExplicitBrandText ? cleanBrand : null,
      localCandidates: localCandidates,
      candidates: combinedCandidates,
      cascadeTrace: cascadeTrace,
      externalLookupStatus: externalLookupStatus,
      externalLookupReason: externalLookupReason,
    );
  }

  /// Checks whether a `CUSTOM` candidate strongly covers a branded product query,
  /// including explicit brand tokens when provided, so generic unbranded user
  /// items never falsely suppress OFF -> WEB_SEARCH escalation.
  bool _hasStrongCustomBrandMatch({
    required SearchTokenProfile effectiveProfile,
    required List<ScoredFoodItem> scoredCustom,
    String? brand,
  }) {
    if (!_hasStrongLocalMatch(
      profile: effectiveProfile,
      scoredLocal: scoredCustom,
    )) {
      return false;
    }
    final cleanBrand = brand?.trim();
    if (cleanBrand == null || cleanBrand.isEmpty) {
      return true;
    }
    final top = scoredCustom.first.item;
    final itemWords = TextNormalizer.tokenizeStemmedWordsWithCollapsed(
      '${top.name} ${top.brand ?? ''} ${top.aliases ?? ''}',
    );
    final brandTokens = TextNormalizer.tokenizeStemmedWordsWithCollapsed(
      cleanBrand,
    ).where((w) => w.length >= 2 && !TextNormalizer.pureStopwords.contains(w));

    if (brandTokens.isEmpty) return true;
    for (final bt in brandTokens) {
      final matched = itemWords.contains(bt) ||
          (bt.length >= 4 && itemWords.any((w) => w.startsWith(bt)));
      if (!matched) return false;
    }
    return true;
  }

  /// Checks whether at least one local candidate (`CUSTOM` or `TACO`) reaches
  /// high lexical adherence (`matchScore >= 0.72`), covers ALL primary food
  /// tokens, and does not contradict explicit nutritional polarity.
  bool _hasStrongLocalMatch({
    required SearchTokenProfile profile,
    required List<ScoredFoodItem> scoredLocal,
  }) {
    if (scoredLocal.isEmpty || profile.isEmpty) return false;
    final top = scoredLocal.first;
    if (top.matchScore < strongLocalMatchThreshold) return false;

    final topNorm = top.item.normalizedSearchIndex;
    final topWords = TextNormalizer.tokenizeStemmedWordsWithCollapsed(
      '${top.item.name} ${top.item.brand ?? ''} ${top.item.aliases ?? ''} $topNorm',
    );

    final requiredTokens = profile.primaryTokens.isNotEmpty
        ? profile.primaryTokens
        : profile.modifierTokens;
    if (requiredTokens.isEmpty) return false;

    for (final token in requiredTokens) {
      final matched = topWords.contains(token) ||
          (token.length >= 4 && topWords.any((w) => w.startsWith(token)));
      if (!matched) return false;
    }

    for (final negated in profile.negatedModifiers) {
      if (topNorm.contains('com $negated') &&
          !topNorm.contains('sem $negated')) {
        return false;
      }
    }
    return true;
  }

  /// Brand-agnostic heuristic detecting when a query references a commercial
  /// brand or packaged product absent from `CUSTOM` and not fully covered by
  /// `TACO` (e.g., extra unmatched brand/product token or packaged category).
  bool _needsExternalBrandCascade({
    required String query,
    required SearchTokenProfile profile,
    required List<ScoredFoodItem> tacoScored,
    required bool hasStrongTacoMatch,
  }) {
    // 1. Structural brand detector (universal, zero hardcoded brand names):
    //    If the query has >= 2 primary tokens and TACO does not cover every
    //    primary token (e.g., "<alimento> <marca>"), treat as branded lookup.
    if (profile.primaryTokens.length >= 2 && !hasStrongTacoMatch) {
      return true;
    }

    // 2. Generic packaged/industrialized product signals (no brand names)
    final norm = TextNormalizer.normalize(query);
    const genericPackagedSignals = [
      'zero',
      'light',
      'diet',
      'fit',
      'whey',
      'protein',
      'proteico',
      'barra',
      'biscoito',
      'bolacha',
      'iogurte',
      'achocolatado',
      'refrigerante',
      'bebida lactea',
    ];
    final hasPackagedSignal = genericPackagedSignals.any(
      (s) => norm.contains(s),
    );
    if (!hasPackagedSignal) return false;

    // If TACO already covers every token with >= 0.85 score, skip external call.
    if (hasStrongTacoMatch &&
        tacoScored.isNotEmpty &&
        tacoScored.first.matchScore >= 0.85) {
      return false;
    }
    return true;
  }

  NutritionLookupCandidate _toCandidate(
    FoodItem item,
    NutritionDataSource source, {
    required double matchScore,
  }) {
    return NutritionLookupCandidate(
      id: item.id,
      name: item.displayName,
      brand: item.brand,
      barcode: item.barcode,
      source: source,
      matchScore: matchScore,
      kcalPer100g: item.kcalPer100g,
      proteinPer100g: item.proteinPer100g,
      carbsPer100g: item.carbsPer100g,
      fatPer100g: item.fatPer100g,
      fiberPer100g: item.fiberPer100g,
      defaultServingG: item.defaultServingG,
      defaultServingLabel: item.defaultServingLabel,
    );
  }
}
