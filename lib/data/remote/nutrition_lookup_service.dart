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
  final NutritionDataSource source;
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
    required this.source,
    required this.kcalPer100g,
    required this.proteinPer100g,
    required this.carbsPer100g,
    required this.fatPer100g,
    required this.fiberPer100g,
    required this.defaultServingG,
    this.defaultServingLabel,
  });

  Map<String, dynamic> toToolJson() => {
        'id': id,
        'name': name,
        if (brand != null && brand!.isNotEmpty) 'brand': brand,
        'source': source.apiValue,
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

  const NutritionQueryResult({
    required this.query,
    required this.candidates,
  });

  Map<String, dynamic> toToolJson() => {
        'query': query,
        'candidates': candidates.map((c) => c.toToolJson()).toList(),
      };
}

/// Hybrid 4-layer Agentic RAG lookup engine backing Gemini's `lookup_nutrition_data` tool.
///
/// Runs all queries in parallel through a strict cost- and latency-aware cascade:
/// 1. Local SQLite `CUSTOM` (instant, user-saved foods & scanned labels).
/// 2. Local SQLite `TACO` (instant, complete 597+ UNICAMP TACO catalog + cutting staples).
/// 3. `OPEN_FOOD_FACTS` Brasil (short 4s timeout): consulted ONLY when local search
///    lacks a strong match or query looks like a branded/packaged item.
/// 4. `WEB_SEARCH` (verified Google Search Grounding, 8s timeout): consulted ONLY when
///    Layers 1–3 returned no strong local match AND Open Food Facts returned no product.
/// 5. If all 4 layers yield nothing, Gemini falls back honestly to `AI_ESTIMATE`.
class NutritionLookupService {
  final FoodRepository _foodRepo;
  final OpenFoodFactsService _openFoodFacts;
  final WebNutritionSearchService? _webSearch;
  final Duration _openFoodFactsTimeout;
  final Duration _webSearchTimeout;

  NutritionLookupService({
    required this._foodRepo,
    required this._openFoodFacts,
    this._webSearch,
    this._openFoodFactsTimeout = const Duration(seconds: 4),
    this._webSearchTimeout = const Duration(seconds: 8),
  });

  Future<Map<String, dynamic>> lookupBatch(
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
      return {'results': const <Map<String, dynamic>>[]};
    }

    final results = await Future.wait(
      cleanQueries.map((q) => lookupSingle(q, model: model)),
    );

    return {
      'precedence': 'CUSTOM > TACO > OPEN_FOOD_FACTS > WEB_SEARCH > AI_ESTIMATE',
      'results': results.map((r) => r.toToolJson()).toList(),
    };
  }

  Future<NutritionQueryResult> lookupSingle(
    String query, {
    String? model,
  }) async {
    final profile = TextNormalizer.extractSearchTokens(query);

    // Layer 1 & 2: Instant local SQLite lookup (CUSTOM + TACO) with smart token scoring
    final localMatches = await _foodRepo.searchFoods(query, limit: 18);

    final customCandidates = <NutritionLookupCandidate>[];
    final tacoCandidates = <NutritionLookupCandidate>[];

    for (final item in localMatches) {
      if (item.source == FoodSource.taco) {
        if (tacoCandidates.length < 3) {
          tacoCandidates.add(_toCandidate(item, NutritionDataSource.taco));
        }
      } else {
        if (customCandidates.length < 3) {
          customCandidates.add(_toCandidate(item, NutritionDataSource.custom));
        }
      }
    }

    final hasStrongLocalMatch = _hasStrongLocalMatch(
      profile: profile,
      localItems: localMatches,
    );
    final looksBranded = _looksLikeBrandedProduct(query, localMatches);

    // Layer 3: Open Food Facts Brasil when no strong local match exists or
    // query appears to reference a branded/packaged product.
    final offCandidates = <NutritionLookupCandidate>[];
    if (!hasStrongLocalMatch || looksBranded) {
      final offItems = await _openFoodFacts.searchProductsBrazil(
        query,
        pageSize: 3,
        timeout: _openFoodFactsTimeout,
      );
      for (final item in offItems.take(3)) {
        offCandidates.add(
          _toCandidate(item, NutritionDataSource.openFoodFacts),
        );
      }
    }

    // Layer 4: Verified Web Search Grounding (TBCA/USDA/official sources) ONLY
    // when Layers 1-3 missed (no strong local match AND no Open Food Facts hit).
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

    // Return ordered strictly by precedence:
    // CUSTOM > TACO > OPEN_FOOD_FACTS > WEB_SEARCH
    return NutritionQueryResult(
      query: query,
      candidates: [
        ...customCandidates,
        ...tacoCandidates,
        ...offCandidates,
        ...webCandidates,
      ],
    );
  }

  /// Checks whether the top local candidate covers ALL primary food tokens
  /// without a nutritional polarity contradiction (e.g., `sem acucar` vs `com acucar`).
  ///
  /// Discard/serving words (like `casca` in `"jabuticaba com casca"` when TACO
  /// stores `"Jabuticaba, crua"`) do NOT break strong local matches.
  bool _hasStrongLocalMatch({
    required SearchTokenProfile profile,
    required List<FoodItem> localItems,
  }) {
    if (localItems.isEmpty || profile.isEmpty) return false;
    final top = localItems.first;
    final topNorm = top.normalizedSearchIndex;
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

    // Reject strong match if top local item contradicts explicit polarity
    for (final negated in profile.negatedModifiers) {
      if (topNorm.contains('com $negated') &&
          !topNorm.contains('sem $negated')) {
        return false;
      }
    }
    return true;
  }

  bool _looksLikeBrandedProduct(String query, List<FoodItem> localItems) {
    final norm = TextNormalizer.normalize(query);
    if (norm.contains('zero') ||
        norm.contains('light') ||
        norm.contains('fit') ||
        norm.contains('whey') ||
        norm.contains('protein') ||
        norm.contains('proteico') ||
        norm.contains('yopro') ||
        norm.contains('barra') ||
        norm.contains('biscoito') ||
        norm.contains('bolacha') ||
        norm.contains('iogurte')) {
      return localItems.every((i) => i.source == FoodSource.taco);
    }
    return false;
  }

  NutritionLookupCandidate _toCandidate(
    FoodItem item,
    NutritionDataSource source,
  ) {
    return NutritionLookupCandidate(
      id: item.id,
      name: item.displayName,
      brand: item.brand,
      source: source,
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
