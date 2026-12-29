import 'dart:convert';
import 'dart:math' as math;
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/utils/text_normalizer.dart';
import 'package:nutricut/domain/entities/food_item.dart';

/// Strict nutritional integrity gate for crowdsourced Open Food Facts payloads.
///
/// Rejects records with:
/// - Missing or unparseable explicit energy (`energy-kcal_100g` / `energy-kj_100g`).
/// - Negative values on energy or any macronutrient.
/// - Impossible per-100g upper bounds (`kcal > 950`, macro `> 100`, `P+C+G > 105`).
/// - `kcal > 0` with all energy-bearing macros (`P`, `C`, `G`, `fiber`, `alcohol`) zeroed.
/// - Gross divergence (`> 30%`) between declared `kcal` and the Atwater equation
///   (`4P + 4C + 9G`, allowing for dietary fiber `~2 kcal/g` and alcohol `~7 kcal/g`)
///   for foods above `20 kcal/100g`.
class OffNutritionValidator {
  OffNutritionValidator._();

  static ({
    bool isValid,
    String? rejectionReason,
    double kcal,
    double protein,
    double carbs,
    double fat,
    double fiber,
  }) validateNutriments(Map<String, dynamic> nutriments) {
    final rawKcal = _parseNullableDouble(nutriments['energy-kcal_100g']);
    final rawKj = _parseNullableDouble(nutriments['energy-kj_100g']);
    final rawProtein = _parseNullableDouble(nutriments['proteins_100g']);
    final rawCarbs = _parseNullableDouble(nutriments['carbohydrates_100g']);
    final rawFat = _parseNullableDouble(nutriments['fat_100g']);
    final rawFiber = _parseNullableDouble(nutriments['fiber_100g']);
    final rawAlcohol = _parseNullableDouble(nutriments['alcohol_100g']);

    // 1. Reject explicitly negative or non-finite raw values immediately
    for (final entry in {
      'energy-kcal_100g': rawKcal,
      'energy-kj_100g': rawKj,
      'proteins_100g': rawProtein,
      'carbohydrates_100g': rawCarbs,
      'fat_100g': rawFat,
      'fiber_100g': rawFiber,
      'alcohol_100g': rawAlcohol,
    }.entries) {
      final v = entry.value;
      if (v != null && (!v.isFinite || v < 0)) {
        return _reject('Valor negativo ou inválido em ${entry.key}');
      }
    }

    // 2. Require explicit valid energy declaration (never fabricate kcal)
    final double? energyKcal;
    if (rawKcal != null) {
      energyKcal = rawKcal;
    } else if (rawKj != null) {
      energyKcal = rawKj / 4.184;
    } else {
      return _reject('energy-kcal_100g ausente');
    }

    // 3. Require at least one macro field declared when energy > 0
    final hasAnyMacroField =
        rawProtein != null || rawCarbs != null || rawFat != null;
    if (energyKcal > 0 && !hasAnyMacroField) {
      return _reject('Macros ausentes para alimento calórico');
    }

    final protein = rawProtein ?? 0.0;
    final carbs = rawCarbs ?? 0.0;
    final fat = rawFat ?? 0.0;
    final fiber = rawFiber ?? 0.0;
    final alcohol = rawAlcohol ?? 0.0;

    // 4. Physical per-100g upper bounds
    if (energyKcal > 950.0 ||
        protein > 100.0 ||
        carbs > 100.0 ||
        fat > 100.0 ||
        fiber > 100.0 ||
        alcohol > 100.0 ||
        (protein + carbs + fat) > 105.0) {
      return _reject('Macros excedem limites físicos por 100g');
    }

    // 5. Reject kcal > 0 when all energy-yielding macros are zeroed
    final totalMacroMass = protein + carbs + fat + fiber + alcohol;
    if (energyKcal > 0 && totalMacroMass <= 0.0) {
      return _reject('Calorias > 0 com todos os macros zerados');
    }

    // 6. Atwater consistency check for foods with > 20 kcal/100g
    final eCalcBase = (4.0 * protein) + (4.0 * carbs) + (9.0 * fat);
    if (energyKcal > 20.0 || eCalcBase > 20.0) {
      // Account for ANVISA vs US labeling of dietary fiber (2 kcal/g) and alcohol (7 kcal/g)
      final netCarbs = math.max(0.0, carbs - fiber);
      final eMin = (4.0 * protein) +
          (4.0 * netCarbs) +
          (9.0 * fat) +
          (7.0 * alcohol);
      final eMax = (4.0 * protein) +
          (4.0 * carbs) +
          (2.0 * fiber) +
          (9.0 * fat) +
          (7.0 * alcohol);

      if (energyKcal < eMin || energyKcal > eMax) {
        final nearestRef = energyKcal < eMin ? eMin : eMax;
        if (nearestRef <= 0) {
          return _reject('Divergência grosseira da equação de Atwater');
        }
        final relativeDiff = (energyKcal - nearestRef).abs() / nearestRef;
        if (relativeDiff > 0.30) {
          return _reject(
            'Divergência Atwater de ${(relativeDiff * 100).round()}% (>30%)',
          );
        }
      }
    }

    return (
      isValid: true,
      rejectionReason: null,
      kcal: double.parse(energyKcal.toStringAsFixed(1)),
      protein: double.parse(protein.toStringAsFixed(1)),
      carbs: double.parse(carbs.toStringAsFixed(1)),
      fat: double.parse(fat.toStringAsFixed(1)),
      fiber: double.parse(fiber.toStringAsFixed(1)),
    );
  }

  static ({
    bool isValid,
    String? rejectionReason,
    double kcal,
    double protein,
    double carbs,
    double fat,
    double fiber,
  }) _reject(String reason) => (
        isValid: false,
        rejectionReason: reason,
        kcal: 0,
        protein: 0,
        carbs: 0,
        fat: 0,
        fiber: 0,
      );

  static double? _parseNullableDouble(dynamic val) {
    if (val == null) return null;
    if (val is num) return val.toDouble();
    if (val is String) {
      final trimmed = val.trim();
      if (trimmed.isEmpty) return null;
      return double.tryParse(trimmed.replaceAll(',', '.'));
    }
    return null;
  }

  /// Validates semantic/category adherence between a text search [query] and an
  /// Open Food Facts candidate so brand-only collisions (same brand, divergent
  /// food type/category) are rejected and escalate cleanly to `WEB_SEARCH`.
  static bool matchesQueryCategory({
    required String query,
    required String productName,
    String? brands,
    List<String> categoriesTags = const [],
  }) {
    final queryProfile = TextNormalizer.extractSearchTokens(query);
    if (queryProfile.isEmpty) return true;

    final brandWords = TextNormalizer.tokenizeStemmedWords(
      TextNormalizer.normalize(brands ?? ''),
    );
    final productNameWords = TextNormalizer.tokenizeStemmedWords(
      TextNormalizer.normalize(productName),
    );
    final productCoreWords = productNameWords.difference(brandWords);

    final categoryWords = <String>{};
    for (final rawTag in categoriesTags) {
      final cleanedTag = rawTag.contains(':')
          ? rawTag.substring(rawTag.indexOf(':') + 1)
          : rawTag;
      categoryWords.addAll(
        TextNormalizer.tokenizeStemmedWords(
          TextNormalizer.normalize(cleanedTag.replaceAll('-', ' ')),
        ),
      );
    }

    final candidateSemanticWords = <String>{
      ...productCoreWords,
      ...categoryWords,
    };

    bool matchesToken(String token, Set<String> pool) {
      if (pool.contains(token)) return true;
      if (token.length >= 4) {
        for (final w in pool) {
          if (w.startsWith(token) || (w.length >= 4 && token.startsWith(w))) {
            return true;
          }
        }
      }
      return false;
    }

    // Separate non-brand core food tokens from brand tokens automatically
    final coreQueryTokens = queryProfile.primaryTokens
        .where((t) => !matchesToken(t, brandWords))
        .toList();

    if (coreQueryTokens.isEmpty) {
      // Query contained only brand words -> require match in name or brands
      final allCandidateWords = <String>{...productNameWords, ...brandWords};
      return queryProfile.primaryTokens.any(
        (t) => matchesToken(t, allCandidateWords),
      );
    }

    final matchedCoreCount = coreQueryTokens
        .where((t) => matchesToken(t, candidateSemanticWords))
        .length;
    if (matchedCoreCount == 0) {
      return false;
    }

    // In Portuguese noun phrases, the first non-brand primary token represents
    // the food type/category head (e.g., "<tipo> <marca>").
    final headMatched = matchesToken(
      coreQueryTokens.first,
      candidateSemanticWords,
    );
    if (headMatched) {
      return true;
    }

    // If the head food word is absent (e.g., generic container noun omitted in
    // product title), accept ONLY when at least 2 distinct non-brand tokens
    // match and cover >= 60% of the core tokens.
    return matchedCoreCount >= 2 &&
        (matchedCoreCount / coreQueryTokens.length) >= 0.6;
  }
}

/// Layer 2 nutritional data source: Open Food Facts v2 API for barcode lookup
/// and Open Food Facts Brasil text search for branded/packaged products.
class OpenFoodFactsService {
  static const Duration defaultTextSearchTimeout = Duration(seconds: 3);

  final http.Client _client;
  final Uuid _uuid;

  OpenFoodFactsService({http.Client? client, Uuid? uuid})
      : _client = client ?? http.Client(),
        _uuid = uuid ?? const Uuid();

  Future<FoodItem> fetchProductByBarcode(String rawBarcode) async {
    final barcode = rawBarcode.replaceAll(RegExp(r'[^0-9]'), '');
    if (barcode.isEmpty) {
      throw const AppException(
        'Código de barras inválido.',
        type: AppErrorType.validation,
      );
    }

    final uri = Uri.parse(
      '${AppConstants.openFoodFactsBaseUrl}/$barcode.json'
      '?fields=product_name,product_name_pt,brands,categories_tags,serving_quantity,serving_size,nutriments',
    );

    http.Response response;
    try {
      response = await _client
          .get(
            uri,
            headers: {
              'User-Agent': AppConstants.userAgent,
              'Accept': 'application/json',
            },
          )
          .timeout(const Duration(seconds: 12));
    } catch (e) {
      throw AppException(
        'Sem conexão para consultar o Open Food Facts.',
        details: e.toString(),
        type: AppErrorType.network,
      );
    }

    if (response.statusCode == 404) {
      throw AppException(
        'Produto $barcode não encontrado no Open Food Facts.',
        details: 'Você pode fotografar o rótulo nutricional com a IA para cadastrá-lo.',
        type: AppErrorType.notFound,
      );
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw AppException(
        'Erro ao consultar Open Food Facts (HTTP ${response.statusCode}).',
        type: AppErrorType.network,
      );
    }

    final dynamic rawDecoded = jsonDecode(response.body);
    if (rawDecoded is! Map<String, dynamic>) {
      throw AppException(
        'Resposta inválida do Open Food Facts para $barcode.',
        type: AppErrorType.notFound,
      );
    }
    final status = rawDecoded['status'];
    if (status != 1 || rawDecoded['product'] is! Map<String, dynamic>) {
      throw AppException(
        'Produto $barcode não cadastrado no Open Food Facts.',
        details: 'Use o Scanner de Rótulo (Câmera) para importar automaticamente pela tabela nutricional.',
        type: AppErrorType.notFound,
      );
    }

    final product = rawDecoded['product'] as Map<String, dynamic>;
    final parsed = _parseProductMap(product, fallbackBarcode: barcode);
    if (parsed == null) {
      throw AppException(
        'Dados nutricionais incompletos ou inconsistentes para o produto $barcode.',
        details: 'Use o Scanner de Rótulo (Câmera) para cadastrar os valores corretos.',
        type: AppErrorType.notFound,
      );
    }
    return parsed;
  }

  /// Queries Open Food Facts Brasil for branded/packaged products using a short
  /// timeout (`<= 3s`), strict Atwater nutritional integrity validation, and
  /// semantic/category adherence filtering so corrupt records or brand-only
  /// category collisions fall through cleanly to Stage 3 (`WEB_SEARCH`).
  Future<List<FoodItem>> searchProductsBrazil(
    String query, {
    int pageSize = 3,
    Duration timeout = defaultTextSearchTimeout,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return const [];

    final effectiveTimeout = timeout > defaultTextSearchTimeout
        ? defaultTextSearchTimeout
        : timeout;
    final fetchPageSize = math.max(pageSize * 2, 6);

    final uri = Uri.https(
      AppConstants.openFoodFactsBrHost,
      '/cgi/search.pl',
      {
        'search_terms': trimmed,
        'search_simple': '1',
        'action': 'process',
        'json': '1',
        'page_size': '$fetchPageSize',
        'fields':
            'code,product_name,product_name_pt,brands,categories_tags,serving_quantity,serving_size,nutriments',
      },
    );

    try {
      final response = await _client
          .get(
            uri,
            headers: {
              'User-Agent': AppConstants.userAgent,
              'Accept': 'application/json',
            },
          )
          .timeout(effectiveTimeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return const [];
      }

      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) return const [];
      final rawProducts = decoded['products'] as List<dynamic>? ?? const [];

      final results = <FoodItem>[];
      for (final raw in rawProducts) {
        if (raw is! Map<String, dynamic>) continue;
        final item = _parseProductMap(raw);
        if (item == null) continue;

        final rawTags = raw['categories_tags'];
        final categoriesTags = rawTags is List
            ? rawTags.whereType<String>().toList()
            : const <String>[];
        if (!OffNutritionValidator.matchesQueryCategory(
          query: trimmed,
          productName: item.name,
          brands: item.brand,
          categoriesTags: categoriesTags,
        )) {
          continue;
        }

        results.add(item);
        if (results.length >= pageSize) break;
      }
      return results;
    } catch (_) {
      // Graceful fallback on timeout, DNS, or offline network
      return const [];
    }
  }

  FoodItem? _parseProductMap(
    Map<String, dynamic> product, {
    String? fallbackBarcode,
  }) {
    final rawNutriments = product['nutriments'];
    final nutriments = rawNutriments is Map<String, dynamic>
        ? rawNutriments
        : const <String, dynamic>{};

    final barcode =
        ((product['code'] as String?) ?? fallbackBarcode ?? '').trim();
    final ptName = (product['product_name_pt'] as String?)?.trim();
    final genericName = (product['product_name'] as String?)?.trim();
    final name = (ptName != null && ptName.isNotEmpty)
        ? ptName
        : ((genericName != null && genericName.isNotEmpty)
            ? genericName
            : (barcode.isNotEmpty ? 'Produto $barcode' : ''));

    if (name.isEmpty) return null;

    final validation = OffNutritionValidator.validateNutriments(nutriments);
    if (!validation.isValid) {
      return null;
    }

    final brands = (product['brands'] as String?)?.trim();
    final servingQty = _parseServingQuantity(
      product['serving_quantity'],
      product['serving_size'] as String?,
    );
    final servingLabel = (product['serving_size'] as String?)?.trim();

    return FoodItem(
      id: barcode.isNotEmpty
          ? 'off_${barcode}_${_uuid.v4().substring(0, 8)}'
          : 'off_${_uuid.v4().substring(0, 12)}',
      name: name,
      brand: (brands != null && brands.isNotEmpty) ? brands : null,
      category: 'Embalados',
      barcode: barcode.isNotEmpty ? barcode : null,
      source: FoodSource.openFoodFacts,
      kcalPer100g: validation.kcal,
      proteinPer100g: validation.protein,
      carbsPer100g: validation.carbs,
      fatPer100g: validation.fat,
      fiberPer100g: validation.fiber,
      defaultServingG: servingQty,
      defaultServingLabel: servingLabel?.isNotEmpty == true
          ? servingLabel
          : '1 porção (${servingQty.round()}g)',
      aliases: '$barcode ${brands ?? ''}'.trim(),
      updatedAt: DateTime.now().toUtc(),
    );
  }

  double _parseServingQuantity(dynamic rawQty, String? servingLabel) {
    if (rawQty is num && rawQty.isFinite && rawQty > 0 && rawQty <= 2000) {
      return rawQty.toDouble();
    }
    if (rawQty is String) {
      final parsed = double.tryParse(rawQty.replaceAll(',', '.'));
      if (parsed != null && parsed.isFinite && parsed > 0 && parsed <= 2000) {
        return parsed;
      }
    }
    if (servingLabel != null) {
      final match = RegExp(r'(\d+(?:[.,]\d+)?)\s*(?:g|ml)', caseSensitive: false)
          .firstMatch(servingLabel);
      if (match != null) {
        final parsed = double.tryParse(match.group(1)!.replaceAll(',', '.'));
        if (parsed != null && parsed.isFinite && parsed > 0 && parsed <= 2000) {
          return parsed;
        }
      }
    }
    return 100.0;
  }
}
