import 'dart:async';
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

  /// Compact EN -> PT-BR category tag synonyms so English Open Food Facts
  /// `categories_tags` (e.g. `en:biscuits`, `en:protein-bars`, `en:mayonnaises`)
  /// align cleanly with Portuguese food queries without weakening real category
  /// mismatch rejection (e.g. `en:mustards` never maps to `maionese`).
  static const Map<String, List<String>> _offCategoryTagSynonyms = {
    'mayonnaise': ['maionese'],
    'mustard': ['mostarda'],
    'ketchup': ['ketchup', 'catchup'],
    'biscuit': ['biscoito', 'bolacha'],
    'cookie': ['biscoito', 'bolacha', 'cookie'],
    'cracker': ['biscoito', 'bolacha', 'cracker'],
    'wafer': ['biscoito', 'wafer'],
    'yogurt': ['iogurte', 'bebida', 'lactea'],
    'yoghurt': ['iogurte', 'bebida', 'lactea'],
    'dairy': ['lacteo', 'lactea', 'leite', 'iogurte'],
    'cheese': ['queijo', 'requeijao'],
    'bread': ['pao', 'bisnaguinha'],
    'toast': ['torrada', 'pao'],
    'milk': ['leite'],
    'juice': ['suco'],
    'soda': ['refrigerante'],
    'cola': ['refrigerante'],
    'snack': ['salgadinho', 'snack'],
    'chip': ['salgadinho', 'batata'],
    'crisp': ['salgadinho'],
    'popcorn': ['pipoca'],
    'chocolate': ['chocolate', 'bombom', 'achocolatado'],
    'cocoa': ['cacau', 'chocolate', 'achocolatado'],
    'bonbon': ['bombom', 'chocolate'],
    'candy': ['bala', 'doce'],
    'confectionery': ['doce', 'bala', 'bombom'],
    'sweet': ['doce'],
    'bar': ['barra', 'barrinha'],
    'protein': ['proteina', 'proteico', 'whey'],
    'spread': ['creme', 'pasta', 'doce'],
    'jam': ['geleia', 'doce'],
    'honey': ['mel'],
    'ice': ['sorvete'],
    'sauce': ['molho'],
    'pasta': ['macarrao', 'massa'],
    'noodle': ['macarrao', 'miojo'],
    'cake': ['bolo', 'bolinho'],
    'cereal': ['cereal', 'granola'],
    'oat': ['aveia'],
    'butter': ['manteiga'],
    'margarine': ['margarina'],
    'ham': ['presunto'],
    'sausage': ['salsicha', 'linguica'],
    'burger': ['hamburguer'],
    'tuna': ['atum'],
    'sardine': ['sardinha'],
    'oil': ['oleo', 'azeite'],
    'coffee': ['cafe'],
    'tea': ['cha'],
    'water': ['agua'],
    'beer': ['cerveja'],
    'wine': ['vinho'],
    'peanut': ['amendoim', 'pacoca'],
    'hazelnut': ['avela'],
    'dessert': ['sobremesa', 'pudim', 'doce'],
    'energy': ['energetico', 'energetica'],
    'drink': ['bebida', 'energetico', 'refrigerante', 'suco'],
    'beverage': ['bebida', 'energetico', 'refrigerante', 'suco'],
    'isotonic': ['isotonico', 'bebida'],
    'sport': ['isotonico', 'energetico', 'proteico'],
    'licorice': ['regaliz', 'bala', 'doce'],
    'liquorice': ['regaliz', 'bala', 'doce'],
    'gummy': ['bala', 'gelatina', 'doce'],
    'gummies': ['bala', 'gelatina', 'doce'],
    'jelly': ['gelatina', 'geleia', 'bala'],
  };

  /// Commercial/style adjectives that must NOT count alone as category proof
  /// (prevents e.g. "maionese tradicional" matching "mostarda tradicional").
  static const Set<String> _commercialStyleWords = {
    'tradicional',
    'original',
    'classico',
    'classica',
    'especial',
    'premium',
    'extra',
    'suave',
    'forte',
    'intenso',
    'intensa',
    'cremoso',
    'cremosa',
    'crocante',
    'sabor',
    'zero',
    'light',
    'diet',
    'fit',
    'amarela',
    'amarelo',
    'branca',
    'branco',
    'vermelha',
    'vermelho',
    'preta',
    'preto',
    'verde',
    'amargo',
    'amarga',
    'meio',
    'natural',
    'puro',
    'pura',
    'caseiro',
    'caseira',
    'artesanal',
    'integral',
    'desnatado',
    'desnatada',
    'semidesnatado',
    'recheado',
    'recheada',
    'sortido',
    'sortida',
    'mini',
    'plus',
    'max',
    'pro',
    'gold',
    'black',
    'white',
  };

  /// Collects normalized stemmed words AND apostrophe/hyphen-collapsed variants
  /// (e.g., `"Hellmann's"` -> `{"hellmann", "hellmanns"}`, `"Kit-Kat"` -> `{"kit", "kat", "kitkat"}`).
  static Set<String> _tokenizeWithCollapsedForms(String raw) {
    final norm = TextNormalizer.normalize(raw);
    if (norm.isEmpty) return const {};
    final out = <String>{...TextNormalizer.tokenizeStemmedWords(norm)};

    // Collapse apostrophes/hyphens without adding spaces (e.g. "Hellmann's" -> "hellmanns")
    final collapsed = raw
        .toLowerCase()
        .replaceAll(RegExp(r"['’`\-]"), '')
        .trim();
    final normCollapsed = TextNormalizer.normalize(collapsed);
    if (normCollapsed.isNotEmpty) {
      out.addAll(TextNormalizer.tokenizeStemmedWords(normCollapsed));
    }
    return out;
  }

  /// Validates semantic/category adherence between a text search [query] and an
  /// Open Food Facts candidate so brand-only collisions (same brand, divergent
  /// food type/category) are rejected and escalate cleanly to `WEB_SEARCH`,
  /// while avoiding false negatives on compound products, plural/singular forms,
  /// accents, and English OFF `categories_tags`.
  static bool matchesQueryCategory({
    required String query,
    required String productName,
    String? brands,
    String? queryBrand,
    List<String> categoriesTags = const [],
  }) {
    final queryProfile = TextNormalizer.extractSearchTokens(query);
    if (queryProfile.isEmpty) return true;

    final brandWords = <String>{
      ..._tokenizeWithCollapsedForms(brands ?? ''),
      ..._tokenizeWithCollapsedForms(queryBrand ?? ''),
    }..removeWhere((w) => w.length <= 1 || TextNormalizer.pureStopwords.contains(w));

    final productNameWords = _tokenizeWithCollapsedForms(productName)
      ..removeWhere(
        (w) => w.length <= 1 || TextNormalizer.pureStopwords.contains(w),
      );
    final productCoreWords = productNameWords.difference(brandWords);

    final categoryWords = <String>{};
    for (final rawTag in categoriesTags) {
      final cleanedTag = rawTag.contains(':')
          ? rawTag.substring(rawTag.indexOf(':') + 1)
          : rawTag;
      final tagTokens = TextNormalizer.tokenizeStemmedWords(
        TextNormalizer.normalize(cleanedTag.replaceAll('-', ' ')),
      );
      for (final token in tagTokens) {
        if (token.length <= 1 || TextNormalizer.pureStopwords.contains(token)) {
          continue;
        }
        categoryWords.add(token);
        final synonyms = _offCategoryTagSynonyms[token];
        if (synonyms != null) {
          for (final syn in synonyms) {
            categoryWords.add(syn);
            categoryWords.add(TextNormalizer.stemToken(syn));
          }
        }
      }
    }

    final candidateSemanticWords = <String>{
      ...productCoreWords,
      ...categoryWords,
    };

    bool matchesToken(String token, Set<String> pool) {
      if (pool.contains(token)) return true;
      final stemmed = TextNormalizer.stemToken(token);
      if (pool.contains(stemmed)) return true;
      if (stemmed.length >= 4) {
        for (final w in pool) {
          if (w.startsWith(stemmed) ||
              (w.length >= 4 && stemmed.startsWith(w))) {
            return true;
          }
        }
      }
      return false;
    }

    // Separate non-brand food-type tokens from brand tokens and generic style words.
    final nonBrandPrimaryTokens = queryProfile.primaryTokens
        .where((t) => !matchesToken(t, brandWords))
        .toList();
    final foodTypeTokens = nonBrandPrimaryTokens
        .where((t) => !_commercialStyleWords.contains(t))
        .toList();
    final coreQueryTokens =
        foodTypeTokens.isNotEmpty ? foodTypeTokens : nonBrandPrimaryTokens;

    if (coreQueryTokens.isEmpty) {
      // Query contained only brand/product-line words (e.g. mono-product brand)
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

    // In Portuguese noun phrases, the first non-brand food-type token represents
    // the food category head (e.g., "<tipo> <marca>").
    final headMatched = matchesToken(
      coreQueryTokens.first,
      candidateSemanticWords,
    );
    if (headMatched) {
      return true;
    }

    // Compound industrial product fallback: when the head wrapper word is omitted
    // from the product title/tags, accept if >= 2 distinct food-type tokens match
    // and cover >= 50% of the core tokens.
    if (matchedCoreCount >= 2 &&
        (matchedCoreCount / coreQueryTokens.length) >= 0.5) {
      return true;
    }

    // Mono-line product fallback when OFF omitted categories_tags completely:
    // accept if a distinctive multi-char non-brand, non-style product-line token
    // matches inside productCoreWords (e.g. query "<tipo> <linha>" matching "<linha>").
    if (categoriesTags.isEmpty &&
        coreQueryTokens.length >= 2 &&
        coreQueryTokens
            .skip(1)
            .any((t) => t.length >= 4 && matchesToken(t, productCoreWords))) {
      return true;
    }

    return false;
  }

  /// Compact machine-readable rejection tag for cascade tracing in debug logs.
  static String compactValidationTag(String? reason) {
    if (reason == null || reason.isEmpty) return 'invalid_nutriments';
    final lower = reason.toLowerCase();
    if (lower.contains('ausente')) return 'missing_kcal';
    if (lower.contains('zerados')) return 'zeroed_macros';
    if (lower.contains('atwater')) return 'atwater_mismatch';
    if (lower.contains('negativo')) return 'negative_value';
    if (lower.contains('limites')) return 'invalid_bounds';
    return 'invalid_nutriments';
  }
}

/// Diagnostic result returned by [OpenFoodFactsService.searchProductsBrazilDetailed]
/// so [NutritionLookupService] can trace exact rejection/timeout reasons in FIFO logs.
class OffSearchResult {
  final List<FoodItem> items;
  final String status;
  final String? rejectionReason;
  final int rawProductCount;

  const OffSearchResult({
    required this.items,
    required this.status,
    this.rejectionReason,
    this.rawProductCount = 0,
  });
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
    if (parsed.item == null) {
      throw AppException(
        'Dados nutricionais incompletos ou inconsistentes para o produto $barcode.',
        details: 'Use o Scanner de Rótulo (Câmera) para cadastrar os valores corretos.',
        type: AppErrorType.notFound,
      );
    }
    return parsed.item!;
  }

  /// Queries Open Food Facts Brasil for branded/packaged products using a short
  /// timeout (`<= 3s`), strict Atwater nutritional integrity validation, and
  /// semantic/category adherence filtering so corrupt records or brand-only
  /// category collisions fall through cleanly to Stage 3 (`WEB_SEARCH`).
  Future<List<FoodItem>> searchProductsBrazil(
    String query, {
    String? brand,
    int pageSize = 3,
    Duration timeout = defaultTextSearchTimeout,
  }) async {
    final detailed = await searchProductsBrazilDetailed(
      query,
      brand: brand,
      pageSize: pageSize,
      timeout: timeout,
    );
    return detailed.items;
  }

  /// Builds a concise 2-token fallback subquery (`main token + brand`) when a
  /// multi-token (3+ meaningful tokens) Open Food Facts query returns empty or
  /// all candidates are rejected, avoiding false misses from extra descriptive
  /// nouns or modifiers in voice/text transcriptions.
  static String? buildReducedSubquery(String query, {String? brand}) {
    final normQuery = TextNormalizer.normalize(query);
    if (normQuery.isEmpty) return null;

    final meaningfulWords = normQuery
        .split(' ')
        .where(
          (w) =>
              w.isNotEmpty &&
              !TextNormalizer.pureStopwords.contains(w) &&
              !TextNormalizer.discardNoiseTokens.contains(w),
        )
        .toList();
    if (meaningfulWords.length < 3) return null;

    final profile = TextNormalizer.extractSearchTokens(query);
    final nonStylePrimary = profile.primaryTokens
        .where((t) => !OffNutritionValidator._commercialStyleWords.contains(t))
        .toList();
    final primaryPool =
        nonStylePrimary.isNotEmpty ? nonStylePrimary : profile.primaryTokens;

    final cleanBrand = brand?.trim();
    final brandTokens = (cleanBrand != null && cleanBrand.isNotEmpty)
        ? TextNormalizer.normalize(cleanBrand)
            .split(' ')
            .where(
              (w) => w.isNotEmpty && !TextNormalizer.pureStopwords.contains(w),
            )
            .toList()
        : const <String>[];

    String? reduced;
    if (brandTokens.isNotEmpty) {
      final brandToken = brandTokens.first;
      final brandStemSet = TextNormalizer.tokenizeStemmedWords(
        brandTokens.join(' '),
      );
      final mainToken = primaryPool.firstWhere(
        (t) =>
            !brandStemSet.contains(t) &&
            !brandStemSet.contains(TextNormalizer.stemToken(t)),
        orElse: () => meaningfulWords.firstWhere(
          (w) => !brandStemSet.contains(TextNormalizer.stemToken(w)),
          orElse: () => '',
        ),
      );
      if (mainToken.isNotEmpty) {
        reduced = '$mainToken $brandToken';
      }
    } else if (primaryPool.length >= 2) {
      // Portuguese noun phrases typically place the food category head first
      // and the brand/line qualifier last (e.g., "<tipo> <descritor> <marca>").
      final mainToken = primaryPool.first;
      final brandLikeToken = primaryPool.last;
      if (mainToken != brandLikeToken) {
        reduced = '$mainToken $brandLikeToken';
      }
    } else if (primaryPool.length == 1) {
      final qualifier = profile.modifierTokens.firstWhere(
        (m) => m != 'com' && m != 'sem',
        orElse: () => '',
      );
      if (qualifier.isNotEmpty) {
        reduced = '${primaryPool.first} $qualifier';
      }
    }

    if (reduced == null) return null;
    final normReduced = TextNormalizer.normalize(reduced);
    if (normReduced.isEmpty || normReduced == normQuery) return null;
    return reduced;
  }

  /// Sanitizes Lucene special syntax characters (`+ - && || ! ( ) { } [ ] ^ " ~ * ? : \ /`)
  /// before sending `q` to Search-a-licious (`search.openfoodfacts.org/search`)
  /// to prevent HTTP 400/422 syntax parse errors while preserving Portuguese letters.
  static String sanitizeLuceneQuery(String raw) {
    return raw
        .replaceAll('&&', ' ')
        .replaceAll('||', ' ')
        .replaceAll(RegExp(r'[+\-!(){}\[\]^"~*?:\\/]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  /// Detailed variant of [searchProductsBrazil] returning exact outcome status
  /// and rejection reason for deterministic cascade tracing.
  ///
  /// Uses Search-a-licious (`https://search.openfoodfacts.org/search`) as the
  /// primary Elasticsearch-backed full-text endpoint within a strict global
  /// timeout (`<= 3s`).
  /// - Runs at most ONE reduced 2-token subquery (`main token + brand`) ONLY
  ///   when the primary Search-a-licious request returned HTTP `200` with zero
  ///   valid hits (never on `503`/`429`/timeout/HTTP errors).
  /// - Falls back defensively to legacy `br.openfoodfacts.org/cgi/search.pl`
  ///   ONLY if Search-a-licious fails with schema error (`invalid_json`), `404`,
  ///   or `5xx` unavailability while sufficient global timeout budget remains.
  Future<OffSearchResult> searchProductsBrazilDetailed(
    String query, {
    String? brand,
    int pageSize = 3,
    Duration timeout = defaultTextSearchTimeout,
  }) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return const OffSearchResult(
        items: [],
        status: 'empty',
        rejectionReason: 'empty_query',
      );
    }

    final sanitizedQuery = sanitizeLuceneQuery(trimmed);
    if (sanitizedQuery.isEmpty) {
      return const OffSearchResult(
        items: [],
        status: 'empty',
        rejectionReason: 'empty_query',
      );
    }

    final effectiveTimeout = timeout > defaultTextSearchTimeout
        ? defaultTextSearchTimeout
        : timeout;
    final stopwatch = Stopwatch()..start();

    final primaryResult = await _executeSearchALicious(
      sanitizedQuery,
      originalQuery: trimmed,
      brand: brand,
      pageSize: pageSize,
      timeout: effectiveTimeout,
    );

    if (primaryResult.status == 'ok') {
      return primaryResult;
    }

    // Never retry or fall back on explicit rate limit (429), timeout, or offline network
    if (primaryResult.status == 'timeout' ||
        primaryResult.status == 'network_error' ||
        primaryResult.rejectionReason == 'http_429') {
      return primaryResult;
    }

    // Defensive fallback to legacy /cgi/search.pl ONLY on 404, schema error,
    // or 5xx unavailability if sufficient budget remains within <= 3s.
    final canTryLegacyFallback =
        primaryResult.rejectionReason == 'invalid_json' ||
        primaryResult.rejectionReason == 'http_404' ||
        primaryResult.rejectionReason == 'http_500' ||
        primaryResult.rejectionReason == 'http_502' ||
        primaryResult.rejectionReason == 'http_503' ||
        primaryResult.rejectionReason == 'http_504';
    if (canTryLegacyFallback) {
      final remainingForLegacy = effectiveTimeout - stopwatch.elapsed;
      if (remainingForLegacy > const Duration(milliseconds: 500)) {
        final legacyResult = await _executeLegacyBrazilSearch(
          sanitizedQuery,
          originalQuery: trimmed,
          brand: brand,
          pageSize: pageSize,
          timeout: remainingForLegacy,
        );
        if (legacyResult.status == 'ok') {
          return legacyResult;
        }
        return primaryResult;
      }
      return primaryResult;
    }

    // HTTP error (non-200): never trigger reduced subquery
    if (primaryResult.status == 'http_error') {
      return primaryResult;
    }

    // Primary Search-a-licious returned HTTP 200 with 0 valid hits (empty/rejected):
    // execute at most ONE reduced 2-token subquery within remaining <= 3s budget.
    final reducedQuery = buildReducedSubquery(sanitizedQuery, brand: brand);
    if (reducedQuery == null) {
      return primaryResult;
    }

    final sanitizedReduced = sanitizeLuceneQuery(reducedQuery);
    if (sanitizedReduced.isEmpty || sanitizedReduced == sanitizedQuery) {
      return primaryResult;
    }

    final remaining = effectiveTimeout - stopwatch.elapsed;
    if (remaining <= const Duration(milliseconds: 250)) {
      return primaryResult;
    }

    final subResult = await _executeSearchALicious(
      sanitizedReduced,
      originalQuery: reducedQuery,
      brand: brand,
      pageSize: pageSize,
      timeout: remaining,
    );

    if (subResult.status == 'ok') {
      return subResult;
    }
    return primaryResult.status == 'rejected' ? primaryResult : subResult;
  }

  Future<OffSearchResult> _executeSearchALicious(
    String sanitizedQuery, {
    required String originalQuery,
    String? brand,
    required int pageSize,
    required Duration timeout,
  }) async {
    final fetchPageSize = math.max(pageSize * 2, 6);

    final uri = Uri.https(
      AppConstants.openFoodFactsSearchHost,
      '/search',
      {
        'q': sanitizedQuery,
        'page_size': '$fetchPageSize',
        'fields':
            'code,product_name,product_name_pt,brands,categories_tags,countries_tags,serving_quantity,serving_size,nutriments',
      },
    );

    return _fetchAndParseSearchResponse(
      uri: uri,
      queryForCategoryCheck: originalQuery,
      brand: brand,
      pageSize: pageSize,
      timeout: timeout,
      preferHitsKey: true,
    );
  }

  Future<OffSearchResult> _executeLegacyBrazilSearch(
    String sanitizedQuery, {
    required String originalQuery,
    String? brand,
    required int pageSize,
    required Duration timeout,
  }) async {
    final fetchPageSize = math.max(pageSize * 2, 6);

    final uri = Uri.https(
      AppConstants.openFoodFactsBrHost,
      '/cgi/search.pl',
      {
        'search_terms': sanitizedQuery,
        'search_simple': '1',
        'action': 'process',
        'json': '1',
        'page_size': '$fetchPageSize',
        'fields':
            'code,product_name,product_name_pt,brands,categories_tags,countries_tags,serving_quantity,serving_size,nutriments',
      },
    );

    return _fetchAndParseSearchResponse(
      uri: uri,
      queryForCategoryCheck: originalQuery,
      brand: brand,
      pageSize: pageSize,
      timeout: timeout,
      preferHitsKey: false,
    );
  }

  Future<OffSearchResult> _fetchAndParseSearchResponse({
    required Uri uri,
    required String queryForCategoryCheck,
    String? brand,
    required int pageSize,
    required Duration timeout,
    required bool preferHitsKey,
  }) async {
    try {
      final response = await _client
          .get(
            uri,
            headers: {
              'User-Agent': AppConstants.userAgent,
              'Accept': 'application/json',
            },
          )
          .timeout(timeout);

      if (response.statusCode < 200 || response.statusCode >= 300) {
        return OffSearchResult(
          items: const [],
          status: 'http_error',
          rejectionReason: 'http_${response.statusCode}',
        );
      }

      final dynamic decoded = jsonDecode(response.body);
      if (decoded is! Map<String, dynamic>) {
        return const OffSearchResult(
          items: [],
          status: 'empty',
          rejectionReason: 'invalid_json',
        );
      }

      final dynamic primaryList =
          preferHitsKey ? decoded['hits'] : decoded['products'];
      final dynamic fallbackList =
          preferHitsKey ? decoded['products'] : decoded['hits'];
      final rawProducts = primaryList is List
          ? primaryList
          : (fallbackList is List ? fallbackList : null);

      if (rawProducts == null) {
        return const OffSearchResult(
          items: [],
          status: 'empty',
          rejectionReason: 'invalid_json',
        );
      }

      if (rawProducts.isEmpty) {
        return const OffSearchResult(
          items: [],
          status: 'empty',
          rejectionReason: 'no_results',
        );
      }

      final brazilCandidates = <FoodItem>[];
      final globalCandidates = <FoodItem>[];
      String? firstRejectionReason;
      for (final raw in rawProducts) {
        if (raw is! Map<String, dynamic>) continue;
        final parsed = _parseProductMap(raw);
        if (parsed.item == null) {
          firstRejectionReason ??= parsed.rejectionTag ?? 'invalid_nutriments';
          continue;
        }
        final item = parsed.item!;

        final rawTags = raw['categories_tags'];
        final categoriesTags = rawTags is List
            ? rawTags.whereType<String>().toList()
            : const <String>[];
        if (!OffNutritionValidator.matchesQueryCategory(
          query: queryForCategoryCheck,
          productName: item.name,
          brands: item.brand,
          queryBrand: brand,
          categoriesTags: categoriesTags,
        )) {
          firstRejectionReason ??= 'category_mismatch';
          continue;
        }

        final rawCountries = raw['countries_tags'];
        final isBrazil = rawCountries is List &&
            rawCountries.whereType<String>().any((c) {
              final lc = c.toLowerCase();
              return lc == 'en:brazil' ||
                  lc == 'pt:brasil' ||
                  lc.endsWith(':brazil') ||
                  lc.endsWith(':brasil');
            });
        if (isBrazil) {
          brazilCandidates.add(item);
        } else {
          globalCandidates.add(item);
        }
      }

      // Prioritize Brazil-tagged products locally without discarding global
      // multinational products sold in Brazil.
      final results = <FoodItem>[
        ...brazilCandidates,
        ...globalCandidates,
      ].take(pageSize).toList();

      if (results.isEmpty) {
        return OffSearchResult(
          items: const [],
          status: 'rejected',
          rejectionReason: firstRejectionReason ?? 'rejected',
          rawProductCount: rawProducts.length,
        );
      }

      return OffSearchResult(
        items: results,
        status: 'ok',
        rawProductCount: rawProducts.length,
      );
    } on TimeoutException {
      return const OffSearchResult(
        items: [],
        status: 'timeout',
        rejectionReason: 'timeout',
      );
    } catch (_) {
      // Graceful fallback on DNS or offline network
      return const OffSearchResult(
        items: [],
        status: 'network_error',
        rejectionReason: 'network_error',
      );
    }
  }

  ({FoodItem? item, String? rejectionTag}) _parseProductMap(
    Map<String, dynamic> product, {
    String? fallbackBarcode,
  }) {
    final rawNutriments = product['nutriments'];
    final nutriments = rawNutriments is Map<String, dynamic>
        ? rawNutriments
        : const <String, dynamic>{};

    final rawCode = product['code'];
    final barcode = (rawCode != null && rawCode.toString().trim().isNotEmpty)
        ? rawCode.toString().trim()
        : (fallbackBarcode ?? '').trim();
    final ptName = product['product_name_pt'] is String
        ? (product['product_name_pt'] as String).trim()
        : null;
    final genericName = product['product_name'] is String
        ? (product['product_name'] as String).trim()
        : null;
    final name = (ptName != null && ptName.isNotEmpty)
        ? ptName
        : ((genericName != null && genericName.isNotEmpty)
            ? genericName
            : (barcode.isNotEmpty ? 'Produto $barcode' : ''));

    if (name.isEmpty) return (item: null, rejectionTag: 'missing_name');

    final validation = OffNutritionValidator.validateNutriments(nutriments);
    if (!validation.isValid) {
      return (
        item: null,
        rejectionTag: OffNutritionValidator.compactValidationTag(
          validation.rejectionReason,
        ),
      );
    }

    final rawBrands = product['brands'];
    String? brands;
    if (rawBrands is String) {
      final t = rawBrands.trim();
      if (t.isNotEmpty) brands = t;
    } else if (rawBrands is List) {
      final joined = rawBrands
          .map((e) => e?.toString().trim() ?? '')
          .where((e) => e.isNotEmpty)
          .join(', ');
      if (joined.isNotEmpty) brands = joined;
    }

    final rawServingSize = product['serving_size'];
    final servingLabel = rawServingSize is String && rawServingSize.trim().isNotEmpty
        ? rawServingSize.trim()
        : null;
    final servingQty = _parseServingQuantity(
      product['serving_quantity'],
      servingLabel,
    );

    return (
      item: FoodItem(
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
      ),
      rejectionTag: null,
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
