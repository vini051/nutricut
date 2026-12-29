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

class NutritionQueryResult {
  final String query;
  final List<NutritionLookupCandidate> candidates;
  final List<NutritionLookupCandidate> localCandidates;

  const NutritionQueryResult({
    required this.query,
    required this.candidates,
    this.localCandidates = const [],
  });

  Map<String, dynamic> toToolJson() => {
        'query': query,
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
}

/// Unified Local Retrieval + Hardened External Cascade engine backing Gemini's
/// `lookup_nutrition_data` tool:
///
/// - **Stage 1 (Unified Local SQLite Retrieval, < 5ms):** simultaneously queries
///   `custom_foods` (up to 3) AND `taco` + `taco_ext_*` (up to 5) with pure
///   lexical relevance scoring (`match_score`), returning BOTH pools in a single
///   payload without blind `CUSTOM > TACO` short-circuiting so the LLM selects
///   the candidate semantically most faithful to the user's speech/photo.
///   Local candidates are retained in memory for instant 1-tap swapping in
///   `ReviewItemsSheet`.
/// - **Stage 2 (`OPEN_FOOD_FACTS` Brasil, timeout <= 3s):** consulted ONLY when
///   no local candidate achieves sufficient adherence or a branded/packaged item
///   is absent locally; every payload passes `OffNutritionValidator` (Atwater).
/// - **Stage 3 (`WEB_SEARCH`):** isolated Google Search Grounding verified by
///   `groundingMetadata`, triggered ONLY when Stages 1 & 2 miss.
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
    this._webSearchTimeout = const Duration(seconds: 8),
  });

  Future<NutritionBatchLookupResult> lookupBatchDetailed(
    List<String> rawQueries, {
    String? model,
  }) async {
    final cleanQueries = <String>[];
    final seen = <String>{};
    for (final q in rawQueries) {
      final trimmed = q.trim();
      final norm = TextNormalizer.normalize(trimmed);
      if (norm.isNotEmpty && seen.add(norm)) {
        cleanQueries.add(trimmed);
      }
    }

    if (cleanQueries.isEmpty) {
      return const NutritionBatchLookupResult(
        toolPayload: {'results': <Map<String, dynamic>>[]},
        queryResults: [],
      );
    }

    final results = await Future.wait(
      cleanQueries.map((q) => lookupSingle(q, model: model)),
    );

    final payload = {
      'selection_strategy':
          'Compare CUSTOM and TACO candidates semantically by match_score and exact user intent (generic food -> TACO, explicit brand/user product -> CUSTOM); use OPEN_FOOD_FACTS -> WEB_SEARCH -> AI_ESTIMATE only when local candidates do not match.',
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
  }) async {
    final detailed = await lookupBatchDetailed(rawQueries, model: model);
    return detailed.toolPayload;
  }

  Future<NutritionQueryResult> lookupSingle(
    String query, {
    String? model,
  }) async {
    final profile = TextNormalizer.extractSearchTokens(query);

    // Stage 1: Simultaneous unified local retrieval (CUSTOM up to 3 + TACO up to 5)
    final localPools = await Future.wait([
      _foodRepo.searchFoodsScored(
        query,
        limit: maxCustomCandidates,
        filter: FoodSourceFilter.custom,
      ),
      _foodRepo.searchFoodsScored(
        query,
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

    final hasStrongLocalMatch = _hasStrongLocalMatch(
      profile: profile,
      scoredLocal: allLocalScored,
    );
    final looksBranded = _looksLikeBrandedProduct(
      query,
      customScored: customScored,
      tacoScored: tacoScored,
    );

    // Stage 2: Open Food Facts Brasil (<= 3s timeout + strict Atwater gate)
    final offCandidates = <NutritionLookupCandidate>[];
    if (!hasStrongLocalMatch || looksBranded) {
      final offItems = await _openFoodFacts.searchProductsBrazil(
        query,
        pageSize: 3,
        timeout: _openFoodFactsTimeout,
      );
      for (final item in offItems.take(3)) {
        offCandidates.add(
          _toCandidate(
            item,
            NutritionDataSource.openFoodFacts,
            matchScore: 0.75,
          ),
        );
      }
    }

    // Stage 3: Verified Web Search Grounding (TBCA/USDA/official) ONLY when
    // Stages 1 & 2 failed to deliver a reliable match (including OFF timeout/rejection).
    final webCandidates = <NutritionLookupCandidate>[];
    final webSearch = _webSearch;
    if (webSearch != null && !hasStrongLocalMatch && offCandidates.isEmpty) {
      final grounded = await webSearch.searchNutrition(
        query,
        model: model,
        timeout: _webSearchTimeout,
      );
      webCandidates.addAll(grounded.take(2));
    }

    return NutritionQueryResult(
      query: query,
      localCandidates: localCandidates,
      candidates: [
        ...localCandidates,
        ...offCandidates,
        ...webCandidates,
      ],
    );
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
    final topWords = TextNormalizer.tokenizeStemmedWords(topNorm);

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

  bool _looksLikeBrandedProduct(
    String query, {
    required List<ScoredFoodItem> customScored,
    required List<ScoredFoodItem> tacoScored,
  }) {
    // If the user already has a strong CUSTOM match for this exact query, don't
    // waste external network latency.
    if (customScored.isNotEmpty &&
        customScored.first.matchScore >= strongLocalMatchThreshold) {
      return false;
    }
    final norm = TextNormalizer.normalize(query);
    const packagedSignals = [
      'zero',
      'light',
      'fit',
      'whey',
      'protein',
      'proteico',
      'yopro',
      'danone',
      'nestle',
      'piracanjuba',
      'italac',
      'barra',
      'biscoito',
      'bolacha',
      'iogurte',
      'achocolatado',
      'refrigerante',
    ];
    final hasSignal = packagedSignals.any((s) => norm.contains(s));
    if (!hasSignal) return false;

    // Even for packaged signals, if TACO has an exact >= 0.85 match (e.g., generic "whey concentrado"),
    // only hit OFF when there are extra unmatched words or brand hints.
    if (tacoScored.isNotEmpty && tacoScored.first.matchScore >= 0.85) {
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
