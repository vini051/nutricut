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

  const NutritionQueryResult({
    required this.query,
    this.isBrandedProduct = false,
    this.brand,
    required this.candidates,
    this.localCandidates = const [],
    this.cascadeTrace = '',
  });

  Map<String, dynamic> toToolJson() => {
        'query': query,
        if (isBrandedProduct) 'is_branded_product': true,
        if (brand != null && brand!.isNotEmpty) 'brand': brand,
        'candidates': candidates.map((c) => c.toToolJson()).toList(),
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
/// - **Stage 2 (`OPEN_FOOD_FACTS` Brasil, timeout <= 3s):** consulted whenever
///   local retrieval misses OR a branded/packaged product is absent from `CUSTOM`;
///   every payload passes `OffNutritionValidator` (Atwater + category adherence).
/// - **Stage 3 (`WEB_SEARCH`):** isolated Google Search Grounding verified by
///   `groundingMetadata`, mandatorily escalated whenever Stage 2 misses, times
///   out, fails HTTP, or is rejected for a branded/unmatched query.
/// - **Stage 4 (`AI_ESTIMATE`):** last explicit fallback when Stages 1–3 miss.
class NutritionLookupService {
  static const int maxCustomCandidates = 3;
  static const int maxTacoCandidates = 5;
  static const double strongLocalMatchThreshold = 0.72;

  final FoodRepository _foodRepo;
  final OpenFoodFactsService _openFoodFacts;
  final WebNutritionSearchService? _webSearch;
  final Duration _openFoodFactsTimeout;
  final Duration _webSearchTimeout;

  NutritionLookupService({
    required this._foodRepo,
    required this._openFoodFacts,
    this._webSearch,
    this._openFoodFactsTimeout = OpenFoodFactsService.defaultTextSearchTimeout,
    this._webSearchTimeout = const Duration(seconds: 10),
  });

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

    final results = await Future.wait(
      normalizedRequests.map(
        (req) => lookupSingle(
          req.query,
          model: model,
          isBrandedProduct: req.isBrandedProduct,
          brand: req.brand,
        ),
      ),
    );

    final payload = {
      'selection_strategy':
          'Compare CUSTOM and TACO candidates semantically by match_score and user intent (exact CUSTOM for user items, exact TACO for generic foods). When is_branded_product=true or a commercial brand/packaged product is absent from CUSTOM, prioritize matching OPEN_FOOD_FACTS or WEB_SEARCH candidates over generic TACO fallbacks; never attach source=TACO to a commercial brand name absent from TACO.',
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

    // Stage 2: Open Food Facts Brasil (<= 3s timeout + Atwater + category filter)
    final offCandidates = <NutritionLookupCandidate>[];
    final externalShouldOutrankLocal =
        needsExternalBrandLookup || (!hasStrongCustomMatch && !hasStrongTacoMatch);
    if (shouldRunExternalCascade) {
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
        traceSteps.add('off_timeout');
      } else if (offResult.status == 'http_error') {
        traceSteps.add(
          'off_http_error(${offResult.rejectionReason ?? 'http'})',
        );
      } else if (offResult.status == 'network_error') {
        traceSteps.add('off_network_error');
      } else {
        traceSteps.add('off_empty');
      }
    }

    // Stage 3: Mandatory escalation to Verified Web Search Grounding when
    // Stages 1 & 2 failed to deliver a reliable match OR when a branded/packaged
    // product absent from CUSTOM failed OFF (empty, timeout, HTTP, Atwater, or category mismatch).
    final webCandidates = <NutritionLookupCandidate>[];
    final webSearch = _webSearch;
    if (shouldRunExternalCascade && offCandidates.isEmpty) {
      if (webSearch != null) {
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
          final src = webResult.primarySource ?? webCandidates.first.brand ?? 'web';
          traceSteps.add('web_search_ok($src)');
        } else {
          traceSteps.add(
            'web_search_miss(${webResult.reason ?? webResult.status})',
          );
          traceSteps.add('ai_estimate');
        }
      } else {
        traceSteps.add('web_search_unavailable');
        traceSteps.add('ai_estimate');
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
