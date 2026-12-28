import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/domain/entities/food_item.dart';

/// Layer 2 nutritional data source: Open Food Facts v2 API for packaged
/// Brazilian and international barcode lookups.
class OpenFoodFactsService {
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
          .timeout(const Duration(seconds: 15));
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

    final decoded = jsonDecode(response.body) as Map<String, dynamic>;
    final status = decoded['status'];
    if (status != 1 || decoded['product'] == null) {
      throw AppException(
        'Produto $barcode não cadastrado no Open Food Facts.',
        details: 'Use o Scanner de Rótulo (Câmera) para importar automaticamente pela tabela nutricional.',
        type: AppErrorType.notFound,
      );
    }

    final product = decoded['product'] as Map<String, dynamic>;
    final nutriments =
        (product['nutriments'] as Map<String, dynamic>?) ?? const {};

    final ptName = (product['product_name_pt'] as String?)?.trim();
    final genericName = (product['product_name'] as String?)?.trim();
    final name = (ptName != null && ptName.isNotEmpty)
        ? ptName
        : ((genericName != null && genericName.isNotEmpty)
            ? genericName
            : 'Produto $barcode');

    final brands = (product['brands'] as String?)?.trim();
    final protein = _readNum(nutriments, 'proteins_100g');
    final carbs = _readNum(nutriments, 'carbohydrates_100g');
    final fat = _readNum(nutriments, 'fat_100g');
    final fiber = _readNum(nutriments, 'fiber_100g');

    double kcal = _readNum(nutriments, 'energy-kcal_100g');
    if (kcal <= 0) {
      final kj = _readNum(nutriments, 'energy-kj_100g');
      if (kj > 0) {
        kcal = kj / 4.184;
      } else {
        kcal = (protein * 4) + (carbs * 4) + (fat * 9);
      }
    }

    final servingQty = _parseServingQuantity(
      product['serving_quantity'],
      product['serving_size'] as String?,
    );
    final servingLabel = (product['serving_size'] as String?)?.trim();

    return FoodItem(
      id: 'off_${barcode}_${_uuid.v4().substring(0, 8)}',
      name: name,
      brand: (brands != null && brands.isNotEmpty) ? brands : null,
      category: 'Embalados',
      barcode: barcode,
      source: FoodSource.openFoodFacts,
      kcalPer100g: double.parse(kcal.toStringAsFixed(1)),
      proteinPer100g: double.parse(protein.toStringAsFixed(1)),
      carbsPer100g: double.parse(carbs.toStringAsFixed(1)),
      fatPer100g: double.parse(fat.toStringAsFixed(1)),
      fiberPer100g: double.parse(fiber.toStringAsFixed(1)),
      defaultServingG: servingQty,
      defaultServingLabel: servingLabel?.isNotEmpty == true
          ? servingLabel
          : '1 porção (${servingQty.round()}g)',
      aliases: '$barcode ${brands ?? ''}'.trim(),
      updatedAt: DateTime.now().toUtc(),
    );
  }

  double _readNum(Map<String, dynamic> map, String key) {
    final val = map[key];
    if (val is num && val.isFinite && val >= 0) return val.toDouble();
    if (val is String) {
      final parsed = double.tryParse(val.replaceAll(',', '.'));
      if (parsed != null && parsed.isFinite && parsed >= 0) return parsed;
    }
    return 0;
  }

  double _parseServingQuantity(dynamic rawQty, String? servingLabel) {
    if (rawQty is num && rawQty > 0 && rawQty <= 2000) {
      return rawQty.toDouble();
    }
    if (rawQty is String) {
      final parsed = double.tryParse(rawQty.replaceAll(',', '.'));
      if (parsed != null && parsed > 0 && parsed <= 2000) return parsed;
    }
    if (servingLabel != null) {
      final match = RegExp(r'(\d+(?:[.,]\d+)?)\s*(?:g|ml)', caseSensitive: false)
          .firstMatch(servingLabel);
      if (match != null) {
        final parsed = double.tryParse(match.group(1)!.replaceAll(',', '.'));
        if (parsed != null && parsed > 0 && parsed <= 2000) return parsed;
      }
    }
    return 100.0;
  }
}
