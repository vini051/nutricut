import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

/// Direct REST integration with Google Gemini (default `gemini-3.5-flash-lite`)
/// enforcing strict Structured Outputs (`responseMimeType: application/json` +
/// `responseSchema`) for deterministic, hallucination-free nutrition parsing.
/// Also records the last 10 sanitized API calls in [GeminiDebugLogStore].
class GeminiService {
  final SecureStorageService _secureStorage;
  final http.Client _client;
  final Uuid _uuid;
  final GeminiDebugLogStore _debugLogStore;

  GeminiService({
    required this._secureStorage,
    http.Client? client,
    Uuid? uuid,
    GeminiDebugLogStore? debugLogStore,
  }) : _client = client ?? http.Client(),
       _uuid = uuid ?? const Uuid(),
       _debugLogStore = debugLogStore ?? GeminiDebugLogStore();

  GeminiDebugLogStore get debugLogStore => _debugLogStore;

  static const String coffeeAndInfusionGuidance = '''
Regra crítica para café preto puro e infusões sem açúcar:
- Café preto puro, café coado sem açúcar e espresso puro DEVEM usar valores biodisponíveis reais de dieta: 2 kcal, 0.1g proteína, 0.0g carboidrato e 0.0g gordura por 100ml.
- Chás e infusões puros sem açúcar (chá verde, camomila, mate, preto, hibisco) DEVEM ter 0.0g de carboidrato, 0.0g de proteína e 0.0g de gordura (1 kcal por 100ml).
- NUNCA use os valores da infusão laboratorial 10% da TACO (que contabilizam 1.5g-1.9g de polissacarídeos não digeríveis como carboidrato). Só adicione carboidratos/gorduras se o usuário mencionar açúcar, mel, leite, creme ou adoçante calórico.
''';

  static const Map<String, dynamic> _mealExtractionSchema = {
    'type': 'OBJECT',
    'properties': {
      'transcript_or_summary': {
        'type': 'STRING',
        'description':
            'Transcrição breve do áudio ou descrição concisa do prato analisado em português.',
      },
      'suggested_meal_type': {
        'type': 'STRING',
        'enum': ['breakfast', 'lunch', 'snack', 'dinner', 'supper'],
        'description':
            'Período da refeição sugerido com base no contexto ou horário atual.',
      },
      'confidence_note': {
        'type': 'STRING',
        'description':
            'Breve observação opcional sobre estimativa de porções ou preparo.',
      },
      'items': {
        'type': 'ARRAY',
        'items': {
          'type': 'OBJECT',
          'properties': {
            'name': {
              'type': 'STRING',
              'description':
                  'Nome claro do alimento em português brasileiro (ex: Peito de frango grelhado).',
            },
            'estimated_grams': {
              'type': 'NUMBER',
              'description':
                  'Peso ou volume estimado da porção consumida em gramas ou ml (sempre > 0).',
            },
            'household_measure': {
              'type': 'STRING',
              'description':
                  'Medida caseira interpretada (ex: "2 colheres de sopa", "1 filé médio").',
            },
            'kcal_per_100g': {'type': 'NUMBER'},
            'protein_per_100g': {'type': 'NUMBER'},
            'carbs_per_100g': {'type': 'NUMBER'},
            'fat_per_100g': {'type': 'NUMBER'},
            'fiber_per_100g': {'type': 'NUMBER'},
          },
          'required': [
            'name',
            'estimated_grams',
            'kcal_per_100g',
            'protein_per_100g',
            'carbs_per_100g',
            'fat_per_100g',
            'fiber_per_100g',
          ],
        },
      },
    },
    'required': ['transcript_or_summary', 'suggested_meal_type', 'items'],
  };

  static const Map<String, dynamic> _labelOcrSchema = {
    'type': 'OBJECT',
    'properties': {
      'name': {
        'type': 'STRING',
        'description': 'Nome do produto identificado na embalagem.',
      },
      'brand': {
        'type': 'STRING',
        'description': 'Marca do produto, se visível na imagem (ou string vazia).',
      },
      'category': {
        'type': 'STRING',
        'description':
            'Categoria do alimento em português (ex: Laticínios, Suplementos, Massas e Pães, Embalados).',
      },
      'serving_g': {
        'type': 'NUMBER',
        'description': 'Tamanho da porção indicada na tabela em gramas ou ml.',
      },
      'serving_label': {
        'type': 'STRING',
        'description': 'Descrição da porção (ex: "1 pote (160g)", "1 scoop (30g)").',
      },
      'kcal_per_100g': {'type': 'NUMBER'},
      'protein_per_100g': {'type': 'NUMBER'},
      'carbs_per_100g': {'type': 'NUMBER'},
      'fat_per_100g': {'type': 'NUMBER'},
      'fiber_per_100g': {'type': 'NUMBER'},
    },
    'required': [
      'name',
      'category',
      'serving_g',
      'kcal_per_100g',
      'protein_per_100g',
      'carbs_per_100g',
      'fat_per_100g',
      'fiber_per_100g',
    ],
  };

  static const Map<String, dynamic> _pingSchema = {
    'type': 'OBJECT',
    'properties': {
      'ok': {'type': 'BOOLEAN'},
      'model_ready': {'type': 'STRING'},
    },
    'required': ['ok'],
  };

  Future<String> _requireApiKey({String? override}) async {
    final key = (override != null && override.trim().isNotEmpty)
        ? override.trim()
        : await _secureStorage.getGeminiApiKey();
    if (key == null || key.isEmpty) {
      throw const AppException(
        'Chave da API Gemini não configurada.',
        details: 'Configure sua GEMINI_API_KEY em Configurações para usar IA multimodal.',
        type: AppErrorType.missingApiKey,
      );
    }
    return key;
  }

  /// Minimal deterministic validation request for Settings -> "Testar Conexão".
  Future<String> testConnection({
    String? apiKeyOverride,
    required String model,
  }) async {
    final apiKey = await _requireApiKey(override: apiKeyOverride);
    final data = await _generateStructuredJson(
      operation: 'test_connection',
      apiKey: apiKey,
      model: model,
      systemInstruction: 'Responda apenas com JSON válido indicando ok=true.',
      parts: const [
        {'text': 'Ping de conexão do aplicativo NutriCut. Retorne ok: true.'},
      ],
      responseSchema: _pingSchema,
      timeout: const Duration(seconds: 20),
    );
    final ok = data['ok'] == true;
    if (!ok) {
      throw const AppException(
        'Resposta inesperada do Gemini ao testar conexão.',
        type: AppErrorType.aiParsing,
      );
    }
    return 'Conexão validada com sucesso usando $model!';
  }

  /// Mode 1: Audio Base64 -> extracts spoken foods, converts household measures
  /// to grams/ml, suggests meal period, and calculates TACO/USDA per-100g macros.
  Future<AiMealParseResult> parseAudioMeal({
    required Uint8List audioBytes,
    String mimeType = 'audio/mp4',
    required String model,
    DateTime? now,
  }) async {
    final apiKey = await _requireApiKey();
    final refTime = now ?? DateTime.now();
    final suggestedDefault = AppDateUtils.suggestMealTypeForTime(refTime).key;
    final hhmm =
        '${refTime.hour.toString().padLeft(2, '0')}:${refTime.minute.toString().padLeft(2, '0')}';

    final data = await _generateStructuredJson(
      operation: 'audio_meal',
      apiKey: apiKey,
      model: model,
      systemInstruction: '''
Você é um nutricionista esportivo brasileiro especialista em dietas cutting e na Tabela TACO (UNICAMP) e USDA.
Ouça atentamente o áudio em português do usuário descrevendo o que comeu ou bebeu.
Regras obrigatórias:
1. Extraia TODOS os alimentos e bebidas mencionados (inclusive azeite, manteiga, molhos, açúcar ou suplementos se citados).
2. Converta medidas caseiras brasileiras para gramas ou ml realistas (ex: 1 colher de sopa de arroz cozido = 25g, 1 concha média de feijão = 140g, 1 filé médio de frango grelhado = 150g, 1 ovo médio = 50g, 1 scoop de whey = 30g, 1 pão francês = 50g, 1 copo americano = 200ml).
3. Calcule os macronutrientes EXATOS POR 100g (kcal, proteínas, carboidratos, gorduras e fibras) usando prioritariamente valores da Tabela TACO brasileira (e USDA quando ausente).
4. Determine suggested_meal_type (breakfast, lunch, snack, dinner, supper) pelo contexto falado; se o usuário não mencionar o período, use "$suggestedDefault" (horário atual: $hhmm).
5. Nunca invente alimentos não citados. Retorne sempre JSON estrito conforme o schema.
$coffeeAndInfusionGuidance
''',
      parts: [
        {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(audioBytes),
          },
        },
        {
          'text':
              'Transcreva e extraia todos os alimentos, pesos estimados em gramas e macros por 100g desta gravação.',
        },
      ],
      responseSchema: _mealExtractionSchema,
    );

    return _mapMealParseResult(data, source: 'audio_ai', fallbackTime: refTime);
  }

  /// Mode 2A: Computer Vision (Dish photo) -> identifies foods on plate,
  /// visually estimates weights in grams, and returns per-100g macros.
  Future<AiMealParseResult> parseDishPhoto({
    required Uint8List imageBytes,
    String mimeType = 'image/jpeg',
    required String model,
    DateTime? now,
  }) async {
    final apiKey = await _requireApiKey();
    final refTime = now ?? DateTime.now();
    final suggestedDefault = AppDateUtils.suggestMealTypeForTime(refTime).key;
    final hhmm =
        '${refTime.hour.toString().padLeft(2, '0')}:${refTime.minute.toString().padLeft(2, '0')}';

    final data = await _generateStructuredJson(
      operation: 'dish_photo',
      apiKey: apiKey,
      model: model,
      systemInstruction: '''
Você é um nutricionista esportivo brasileiro especialista em análise visual de refeições e na Tabela TACO (UNICAMP).
Analise a foto do prato/refeição enviada pelo usuário.
Regras obrigatórias:
1. Identifique cada alimento visível no prato ou embalagem separadamente (ex: arroz branco cozido, feijão carioca, peito de frango grelhado, salada de alface e tomate, azeite visível).
2. Estime visualmente o peso em gramas de cada porção usando o tamanho do prato, talheres ou recipientes como referência de escala.
3. Forneça os macronutrientes por 100g conforme a Tabela TACO/USDA.
4. Sugira suggested_meal_type adequado (padrão para $hhmm: "$suggestedDefault").
5. Seja realista e conservador (sem subestimar gorduras de preparo evidentes). Retorne JSON estrito.
$coffeeAndInfusionGuidance
''',
      parts: [
        {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(imageBytes),
          },
        },
        {
          'text':
              'Identifique todos os alimentos visíveis nesta foto, estime o peso de cada item em gramas e forneça os macros por 100g.',
        },
      ],
      responseSchema: _mealExtractionSchema,
    );

    return _mapMealParseResult(data, source: 'vision_ai', fallbackTime: refTime);
  }

  /// Mode 2B: Computer Vision (Nutrition Facts Label OCR) -> reads Brazilian
  /// "Informação Nutricional" tables and normalizes all macros to 100g/100ml.
  Future<NutritionLabelOcrResult> parseNutritionLabelPhoto({
    required Uint8List imageBytes,
    String mimeType = 'image/jpeg',
    required String model,
  }) async {
    final apiKey = await _requireApiKey();

    final data = await _generateStructuredJson(
      operation: 'label_ocr',
      apiKey: apiKey,
      model: model,
      systemInstruction: '''
Você é um especialista em OCR de tabelas nutricionais brasileiras (padrão ANVISA RDC 429).
Leia a tabela nutricional e o nome/marca do produto na imagem.
Regras obrigatórias:
1. Extraia os valores EXATAMENTE POR 100g (ou 100ml). Se a tabela mostrar a coluna "Por 100g" ou "Por 100ml", use-a diretamente.
2. Se a tabela mostrar apenas valores por porção (ex: porção de 30g), faça a regra de três exata para normalizar para 100g (valor_100g = valor_porcao * 100 / porcao_g).
3. Converta kJ para kcal (kcal = kJ / 4.184) caso kcal não esteja explícito.
4. Informe também serving_g (tamanho da porção da embalagem) e serving_label (ex: "1 pote (160g)").
5. Retorne JSON estrito conforme o schema.
''',
      parts: [
        {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(imageBytes),
          },
        },
        {
          'text':
              'Extraia o nome do produto, porção e valores nutricionais normalizados por 100g deste rótulo.',
        },
      ],
      responseSchema: _labelOcrSchema,
    );

    return NutritionLabelOcrResult(
      name: ((data['name'] as String?) ?? 'Alimento escaneado').trim(),
      brand: (data['brand'] as String?)?.trim().isNotEmpty == true
          ? (data['brand'] as String).trim()
          : null,
      category: ((data['category'] as String?) ?? 'Embalados').trim(),
      kcalPer100g: _safeDouble(data['kcal_per_100g']),
      proteinPer100g: _safeDouble(data['protein_per_100g']),
      carbsPer100g: _safeDouble(data['carbs_per_100g']),
      fatPer100g: _safeDouble(data['fat_per_100g']),
      fiberPer100g: _safeDouble(data['fiber_per_100g']),
      servingG: _safeDouble(data['serving_g'], fallback: 100).clamp(1, 2000),
      servingLabel: (data['serving_label'] as String?)?.trim(),
    );
  }

  /// Layer 3 Fallback: Free-text food or full meal description estimation using TACO/USDA.
  Future<AiMealParseResult> parseTextMealFallback({
    required String description,
    required String model,
    DateTime? now,
  }) async {
    final apiKey = await _requireApiKey();
    final refTime = now ?? DateTime.now();
    final suggestedDefault = AppDateUtils.suggestMealTypeForTime(refTime).key;

    final data = await _generateStructuredJson(
      operation: 'text_fallback',
      apiKey: apiKey,
      model: model,
      systemInstruction: '''
Você é um nutricionista brasileiro especialista na Tabela TACO (UNICAMP) e USDA.
O usuário digitou livremente um alimento ou refeição que não estava na busca local.
Converta medidas caseiras para gramas, quebre pratos compostos em itens claros quando apropriado e calcule os macros por 100g com alta precisão.
Use "$suggestedDefault" como suggested_meal_type caso o texto não indique o período.
$coffeeAndInfusionGuidance
''',
      parts: [
        {'text': 'Alimento ou refeição informada pelo usuário: $description'},
      ],
      responseSchema: _mealExtractionSchema,
    );

    return _mapMealParseResult(data, source: 'text_ai', fallbackTime: refTime);
  }

  Future<Map<String, dynamic>> _generateStructuredJson({
    required String operation,
    required String apiKey,
    required String model,
    required String systemInstruction,
    required List<Map<String, dynamic>> parts,
    required Map<String, dynamic> responseSchema,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final cleanModel = model.trim().isEmpty
        ? AppConstants.defaultGeminiModel
        : model.trim();
    final uri = Uri.parse(
      '${AppConstants.geminiApiBaseUrl}/$cleanModel:generateContent',
    );

    final body = <String, dynamic>{
      'system_instruction': {
        'parts': [
          {'text': systemInstruction},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': parts,
        },
      ],
      'generationConfig': {
        'temperature': 0.1,
        'responseMimeType': 'application/json',
        'responseSchema': responseSchema,
      },
    };

    final sanitizedPayload = GeminiDebugLogStore.formatSanitizedPayload(body);
    final stopwatch = Stopwatch()..start();

    http.Response response;
    try {
      response = await _client
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } catch (e) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        errorMessage: 'Erro de rede: $e',
        durationMs: stopwatch.elapsedMilliseconds,
      );
      throw AppException(
        'Não foi possível conectar à API do Google Gemini.',
        details: e.toString(),
        type: AppErrorType.network,
      );
    }

    if (response.statusCode == 401 || response.statusCode == 403) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        statusCode: response.statusCode,
        rawResponseBody: response.body,
        errorMessage: 'HTTP ${response.statusCode}: API key inválida ou sem permissão',
        durationMs: stopwatch.elapsedMilliseconds,
      );
      throw const AppException(
        'Chave da API Gemini inválida ou sem permissão.',
        details: 'Verifique sua GEMINI_API_KEY nas Configurações.',
        type: AppErrorType.missingApiKey,
      );
    }
    if (response.statusCode == 429) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        statusCode: response.statusCode,
        rawResponseBody: response.body,
        errorMessage: 'HTTP 429: Rate limit atingido',
        durationMs: stopwatch.elapsedMilliseconds,
      );
      throw const AppException(
        'Limite de requisições do Gemini atingido.',
        details: 'Aguarde alguns segundos e tente novamente.',
        type: AppErrorType.rateLimit,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      stopwatch.stop();
      String? apiErr;
      try {
        final errJson = jsonDecode(response.body) as Map<String, dynamic>;
        apiErr = (errJson['error'] as Map<String, dynamic>?)?['message']
            as String?;
      } catch (_) {}
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        statusCode: response.statusCode,
        rawResponseBody: response.body,
        errorMessage: apiErr ?? 'HTTP ${response.statusCode}',
        durationMs: stopwatch.elapsedMilliseconds,
      );
      throw AppException(
        'Erro na API Gemini (HTTP ${response.statusCode}).',
        details: apiErr ?? response.body,
        type: AppErrorType.aiParsing,
      );
    }

    try {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      final candidates = decoded['candidates'] as List<dynamic>?;
      if (candidates == null || candidates.isEmpty) {
        throw const AppException(
          'O Gemini não retornou resultados para esta entrada.',
          type: AppErrorType.aiParsing,
        );
      }
      final content =
          (candidates.first as Map<String, dynamic>)['content']
              as Map<String, dynamic>?;
      final responseParts = content?['parts'] as List<dynamic>?;
      final text =
          (responseParts?.first as Map<String, dynamic>?)?['text'] as String?;
      if (text == null || text.trim().isEmpty) {
        throw const AppException(
          'Resposta vazia do modelo Gemini.',
          type: AppErrorType.aiParsing,
        );
      }

      // Defensive cleanup in case a custom model wraps JSON in markdown fences
      final cleaned = text
          .trim()
          .replaceAll(RegExp(r'^```json\s*'), '')
          .replaceAll(RegExp(r'^```\s*'), '')
          .replaceAll(RegExp(r'\s*```$'), '');
      final parsed = jsonDecode(cleaned) as Map<String, dynamic>;

      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        statusCode: response.statusCode,
        rawResponseBody: response.body,
        parsedOutputJson: const JsonEncoder.withIndent('  ').convert(parsed),
        durationMs: stopwatch.elapsedMilliseconds,
      );
      return parsed;
    } on AppException catch (e) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        statusCode: response.statusCode,
        rawResponseBody: response.body,
        errorMessage: e.message,
        durationMs: stopwatch.elapsedMilliseconds,
      );
      rethrow;
    } catch (e) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        requestPayloadJson: sanitizedPayload,
        statusCode: response.statusCode,
        rawResponseBody: response.body,
        errorMessage: 'Falha ao decodificar JSON: $e',
        durationMs: stopwatch.elapsedMilliseconds,
      );
      throw AppException(
        'Falha ao interpretar o JSON estruturado do Gemini.',
        details: e.toString(),
        type: AppErrorType.aiParsing,
      );
    }
  }

  void _recordDebugLog({
    required String operation,
    required String model,
    required String endpoint,
    required String requestPayloadJson,
    int? statusCode,
    String? rawResponseBody,
    String? parsedOutputJson,
    String? errorMessage,
    required int durationMs,
  }) {
    _debugLogStore.add(
      GeminiDebugLogEntry(
        id: _uuid.v4(),
        timestamp: DateTime.now(),
        operation: operation,
        model: model,
        endpoint: endpoint,
        requestPayloadJson: requestPayloadJson,
        statusCode: statusCode,
        rawResponseBody: rawResponseBody,
        parsedOutputJson: parsedOutputJson,
        errorMessage: errorMessage,
        durationMs: durationMs,
      ),
    );
  }

  AiMealParseResult _mapMealParseResult(
    Map<String, dynamic> data, {
    required String source,
    required DateTime fallbackTime,
  }) {
    final rawItems = (data['items'] as List<dynamic>? ?? []);
    final items = <DraftMealItem>[];

    for (final raw in rawItems) {
      final map = raw as Map<String, dynamic>;
      final name = ((map['name'] as String?) ?? '').trim();
      if (name.isEmpty) continue;
      final grams = _safeDouble(map['estimated_grams'], fallback: 100)
          .clamp(1.0, 5000.0);
      items.add(
        DraftMealItem(
          tempId: _uuid.v4(),
          name: name,
          grams: grams,
          kcalPer100g: _safeDouble(map['kcal_per_100g']),
          proteinPer100g: _safeDouble(map['protein_per_100g']),
          carbsPer100g: _safeDouble(map['carbs_per_100g']),
          fatPer100g: _safeDouble(map['fat_per_100g']),
          fiberPer100g: _safeDouble(map['fiber_per_100g']),
          householdMeasureNote: (map['household_measure'] as String?)?.trim(),
          source: source,
          canSaveAsCustomFood: true,
        ),
      );
    }

    if (items.isEmpty) {
      throw const AppException(
        'Nenhum alimento foi identificado.',
        details: 'Tente descrever ou fotografar com mais clareza.',
        type: AppErrorType.aiParsing,
      );
    }

    final suggestedRaw = data['suggested_meal_type'] as String?;
    final mealType = suggestedRaw != null && suggestedRaw.isNotEmpty
        ? MealType.fromKey(suggestedRaw)
        : AppDateUtils.suggestMealTypeForTime(fallbackTime);

    return AiMealParseResult(
      transcriptOrSummary: (data['transcript_or_summary'] as String?)?.trim(),
      suggestedMealType: mealType,
      items: items,
      confidenceNote: (data['confidence_note'] as String?)?.trim(),
    );
  }

  double _safeDouble(dynamic value, {double fallback = 0}) {
    if (value is num && value.isFinite && value >= 0) {
      return value.toDouble();
    }
    if (value is String) {
      final parsed = double.tryParse(value.replaceAll(',', '.'));
      if (parsed != null && parsed.isFinite && parsed >= 0) return parsed;
    }
    return fallback;
  }
}
