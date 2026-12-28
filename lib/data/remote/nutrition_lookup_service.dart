import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/data/remote/open_food_facts_service.dart';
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

/// Hybrid Agentic RAG lookup engine backing Gemini's `lookup_nutrition_data` tool.
///
/// Runs all queries in parallel across 2 layers:
/// 1. Local SQLite (instant, accent-insensitive): separates user `CUSTOM` foods
///    and local `TACO` table entries (top 3 each).
/// 2. Open Food Facts Brasil (short 4s timeout): consulted in parallel whenever
///    the query lacks a strong local match or looks like a branded/packaged item.
class NutritionLookupService {
  final FoodRepository _foodRepo;
  final OpenFoodFactsService _openFoodFacts;
  final Duration _openFoodFactsTimeout;

  static const Set<String> _ptStopWords = {
    'de',
    'da',
    'do',
    'das',
    'dos',
    'com',
    'sem',
    'em',
    'no',
    'na',
    'nos',
    'nas',
    'e',
    'ou',
    'ao',
    'a',
    'o',
    'um',
    'uma',
    'tipo',
  };

  NutritionLookupService({
    required this._foodRepo,
    required this._openFoodFacts,
    this._openFoodFactsTimeout = const Duration(seconds: 4),
  });

  Future<Map<String, dynamic>> lookupBatch(List<String> rawQueries) async {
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
      cleanQueries.map(lookupSingle),
    );

    return {
      'precedence': 'CUSTOM > TACO > OPEN_FOOD_FACTS > AI_ESTIMATE',
      'results': results.map((r) => r.toToolJson()).toList(),
    };
  }

  Future<NutritionQueryResult> lookupSingle(String query) async {
    // Layer 1: Instant local SQLite lookup (CUSTOM + TACO)
    var localMatches = await _foodRepo.searchFoods(query, limit: 18);

    // Token-relaxed retry if exact multi-word phrasing missed a TACO/CUSTOM item
    final normalizedQuery = TextNormalizer.normalize(query);
    final coreTokens = normalizedQuery
        .split(' ')
        .where((t) => t.length > 1 && !_ptStopWords.contains(t))
        .toList();

    if (localMatches.isEmpty && coreTokens.length > 1) {
      localMatches = await _foodRepo.searchFoods(
        coreTokens.join(' '),
        limit: 18,
      );
      if (localMatches.isEmpty && coreTokens.length >= 2) {
        // Try first two core tokens (e.g., "cafe preto coado natural" -> "cafe preto")
        localMatches = await _foodRepo.searchFoods(
          '${coreTokens[0]} ${coreTokens[1]}',
          limit: 12,
        );
      }
    }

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
      coreTokens: coreTokens,
      localItems: localMatches,
    );

    // Layer 2: Open Food Facts Brasil when no strong local match exists or
    // query appears to reference a branded/packaged product (2+ distinctive words
    // not fully covered by TACO/CUSTOM).
    final offCandidates = <NutritionLookupCandidate>[];
    if (!hasStrongLocalMatch || _looksLikeBrandedProduct(query, localMatches)) {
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

    // Return ordered strictly by precedence: CUSTOM > TACO > OPEN_FOOD_FACTS
    return NutritionQueryResult(
      query: query,
      candidates: [
        ...customCandidates,
        ...tacoCandidates,
        ...offCandidates,
      ],
    );
  }

  bool _hasStrongLocalMatch({
    required List<String> coreTokens,
    required List<FoodItem> localItems,
  }) {
    if (localItems.isEmpty || coreTokens.isEmpty) return false;
    final top = localItems.first;
    final haystack = top.normalizedSearchIndex;
    final matched = coreTokens.where((t) => haystack.contains(t)).length;
    return matched == coreTokens.length;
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
