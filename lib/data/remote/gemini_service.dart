import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';
import 'package:nutricut/core/constants/app_constants.dart';
import 'package:nutricut/core/errors/app_exception.dart';
import 'package:nutricut/core/utils/date_utils.dart';
import 'package:nutricut/data/local/secure_storage_service.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';
import 'package:nutricut/data/remote/nutrition_lookup_service.dart';
import 'package:nutricut/domain/entities/ai_parse_result.dart';
import 'package:nutricut/domain/entities/meal_type.dart';

/// Direct REST integration with Google Gemini (default `gemini-3.5-flash-lite`)
/// using Agentic RAG via Function Calling (`lookup_nutrition_data`) and strict
/// Structured Outputs (`responseMimeType: application/json` + `responseSchema`).
///
/// Preserves raw model parts verbatim across tool turns (including Gemini 3.5
/// `thoughtSignature` fields) to prevent HTTP 400 validation errors, and records
/// the last 10 sanitized API executions in a FIFO [GeminiDebugLogStore].
class GeminiService {
  static const String nutritionLookupToolName = 'lookup_nutrition_data';
  static const int _maxToolTurns = 3;

  final SecureStorageService _secureStorage;
  final NutritionLookupService? _nutritionLookup;
  final http.Client _client;
  final Uuid _uuid;
  final GeminiDebugLogStore _debugLogStore;

  GeminiService({
    required this._secureStorage,
    this._nutritionLookup,
    http.Client? client,
    Uuid? uuid,
    GeminiDebugLogStore? debugLogStore,
  }) : _client = client ?? http.Client(),
       _uuid = uuid ?? const Uuid(),
       _debugLogStore = debugLogStore ?? GeminiDebugLogStore();

  GeminiDebugLogStore get debugLogStore => _debugLogStore;

  static const List<Map<String, dynamic>> _nutritionToolsDeclaration = [
    {
      'functionDeclarations': [
        {
          'name': nutritionLookupToolName,
          'description':
              'Consulta valores nutricionais reais (por 100g/100ml) em cascata: base pessoal (CUSTOM) > Tabela TACO completa (TACO) > Open Food Facts Brasil (OPEN_FOOD_FACTS) > pesquisa web verificada TBCA/USDA (WEB_SEARCH). Envie sempre nomes canônicos limpos do alimento base em português (ex: "jabuticaba", "peito de frango grelhado", "arroz branco cozido"), mantendo adjetivos de preparo/descarte como "sem caroço" ou "com casca" apenas para o cálculo da porção consumida.',
          'parameters': {
            'type': 'OBJECT',
            'properties': {
              'queries': {
                'type': 'ARRAY',
                'items': {'type': 'STRING'},
                'description':
                    'Lista de nomes canônicos limpos em português para cada alimento, bebida ou ingrediente base identificado (ex: ["jabuticaba", "arroz branco cozido", "peito de frango grelhado"]).',
              },
            },
            'required': ['queries'],
          },
        },
      ],
    },
  ];

  static const Map<String, dynamic> _mealExtractionSchema = {
    'type': 'OBJECT',
    'properties': {
      'verbatim_transcript': {
        'type': 'STRING',
        'description':
            'Para áudio, transcreva literalmente palavra por palavra o que o usuário disse; para foto/texto, descreva em 1 frase curta.',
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
            'Breve observação opcional sobre estimativa de porções, receitas proporcionais ou preparo.',
      },
      'items': {
        'type': 'ARRAY',
        'items': {
          'type': 'OBJECT',
          'properties': {
            'name': {
              'type': 'STRING',
              'description': 'Nome claro do alimento ou bebida em português.',
            },
            'estimated_grams': {
              'type': 'NUMBER',
              'description':
                  'Peso ou volume efetivamente consumido em gramas ou ml (sempre > 0).',
            },
            'household_measure': {
              'type': 'STRING',
              'description':
                  'Medida caseira ou fração proporcional interpretada.',
            },
            'source': {
              'type': 'STRING',
              'enum': [
                'CUSTOM',
                'TACO',
                'OPEN_FOOD_FACTS',
                'WEB_SEARCH',
                'AI_ESTIMATE',
              ],
              'description':
                  'Fonte exata dos valores nutricionais escolhidos (precedência: CUSTOM > TACO > OPEN_FOOD_FACTS > WEB_SEARCH > AI_ESTIMATE).',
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
            'source',
            'kcal_per_100g',
            'protein_per_100g',
            'carbs_per_100g',
            'fat_per_100g',
            'fiber_per_100g',
          ],
        },
      },
    },
    'propertyOrdering': [
      'verbatim_transcript',
      'suggested_meal_type',
      'confidence_note',
      'items',
    ],
    'required': ['verbatim_transcript', 'suggested_meal_type', 'items'],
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
        'description': 'Categoria do alimento em português.',
      },
      'serving_g': {
        'type': 'NUMBER',
        'description': 'Tamanho da porção indicada na tabela em gramas ou ml.',
      },
      'serving_label': {
        'type': 'STRING',
        'description': 'Descrição da porção informada na embalagem.',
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

  /// Architectural, food-agnostic Agentic RAG system instruction shared across
  /// audio, dish vision, and free-text nutrition extraction.
  String _buildAgenticMealSystemPrompt({
    required String inputModeInstruction,
    required String suggestedDefaultMealType,
    required String hhmm,
  }) {
    return '''
Você é o motor nutricional estruturado do aplicativo NutriCut.
$inputModeInstruction

Diretrizes arquiteturais obrigatórias:
1. Ferramenta obrigatória: Antes de gerar o JSON final, chame obrigatoriamente a ferramenta `$nutritionLookupToolName` enviando em `queries` nomes canônicos limpos dos alimentos, bebidas e ingredientes base identificados (separe detalhes de descarte ou porção apenas para o cálculo de gramatura).
2. Precedência estrita de fonte: Utilize os valores nutricionais por 100g/100ml retornados por `$nutritionLookupToolName` seguindo rigorosamente a prioridade `CUSTOM` > `TACO` > `OPEN_FOOD_FACTS` > `WEB_SEARCH`, marcando o campo `source` exatamente com a fonte retornada pela ferramenta. Utilize conhecimento paramétrico próprio (`AI_ESTIMATE`) somente como 5º e último fallback quando nenhum candidato compatível for retornado.
3. Porções e receitas proporcionais: Converta medidas caseiras para gramas ou ml realistas. Quando o usuário narrar uma receita completa (lista total de ingredientes) e informar a fração, percentual ou número de fatias consumidas (ex: 1/4, 30%, 1 fatia de 6), calcule e retorne a gramatura proporcional exata efetivamente consumida de cada ingrediente.
4. Transcrição: Para áudio, transcreva literalmente palavra por palavra o que o usuário disse em `verbatim_transcript`; para foto/texto, descreva em 1 frase curta.
5. Período da refeição: Defina `suggested_meal_type` (breakfast, lunch, snack, dinner, supper) pelo contexto; se não for informado, use "$suggestedDefaultMealType" (horário atual: $hhmm).
6. Nunca invente itens ausentes na entrada. Retorne estritamente o JSON conforme o schema.
''';
  }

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
    final data = await _executeStructuredConversation(
      operation: 'test_connection',
      apiKey: apiKey,
      model: model,
      systemInstruction: 'Responda apenas com JSON válido indicando ok=true.',
      userParts: const [
        {'text': 'Ping de conexão do aplicativo NutriCut. Retorne ok: true.'},
      ],
      responseSchema: _pingSchema,
      enableNutritionTool: false,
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

  /// Mode 1: Audio Base64 -> Agentic RAG (`lookup_nutrition_data`) -> Structured JSON.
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

    final verifiedToolSources = <NutritionDataSource>{};
    final data = await _executeStructuredConversation(
      operation: 'audio_meal',
      apiKey: apiKey,
      model: model,
      systemInstruction: _buildAgenticMealSystemPrompt(
        inputModeInstruction:
            'Analise o áudio em português gravado pelo usuário descrevendo sua refeição, bebida ou receita consumida.',
        suggestedDefaultMealType: suggestedDefault,
        hhmm: hhmm,
      ),
      userParts: [
        {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(audioBytes),
          },
        },
        {
          'text':
              'Consulte os dados nutricionais pela ferramenta e retorne a transcrição literal e os itens estruturados desta gravação.',
        },
      ],
      responseSchema: _mealExtractionSchema,
      enableNutritionTool: _nutritionLookup != null,
      verifiedToolSourcesOut: verifiedToolSources,
    );

    return _mapMealParseResult(
      data,
      inputSource: 'audio_ai',
      fallbackTime: refTime,
      verifiedToolSources: verifiedToolSources,
    );
  }

  /// Mode 2A: Computer Vision (Dish photo) -> Agentic RAG -> Structured JSON.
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

    final verifiedToolSources = <NutritionDataSource>{};
    final data = await _executeStructuredConversation(
      operation: 'dish_photo',
      apiKey: apiKey,
      model: model,
      systemInstruction: _buildAgenticMealSystemPrompt(
        inputModeInstruction:
            'Analise a foto da refeição enviada, identifique cada item visível e estime visualmente o peso em gramas/ml usando utensílios e recipientes como referência de escala.',
        suggestedDefaultMealType: suggestedDefault,
        hhmm: hhmm,
      ),
      userParts: [
        {
          'inline_data': {
            'mime_type': mimeType,
            'data': base64Encode(imageBytes),
          },
        },
        {
          'text':
              'Identifique os itens visíveis na foto, consulte os macros pela ferramenta e retorne o JSON estruturado.',
        },
      ],
      responseSchema: _mealExtractionSchema,
      enableNutritionTool: _nutritionLookup != null,
      verifiedToolSourcesOut: verifiedToolSources,
    );

    return _mapMealParseResult(
      data,
      inputSource: 'vision_ai',
      fallbackTime: refTime,
      verifiedToolSources: verifiedToolSources,
    );
  }

  /// Mode 2B: Computer Vision (Nutrition Facts Label OCR) -> normalizes to 100g/100ml.
  Future<NutritionLabelOcrResult> parseNutritionLabelPhoto({
    required Uint8List imageBytes,
    String mimeType = 'image/jpeg',
    required String model,
  }) async {
    final apiKey = await _requireApiKey();

    final data = await _executeStructuredConversation(
      operation: 'label_ocr',
      apiKey: apiKey,
      model: model,
      systemInstruction: '''
Você é um especialista em OCR de tabelas nutricionais brasileiras (padrão ANVISA RDC 429).
Leia a tabela nutricional e o nome/marca do produto na imagem.
Regras obrigatórias:
1. Extraia os valores EXATAMENTE POR 100g (ou 100ml). Se a tabela mostrar a coluna "Por 100g" ou "Por 100ml", use-a diretamente.
2. Se a tabela mostrar apenas valores por porção, normalize proporcionalmente para 100g (valor_100g = valor_porcao * 100 / porcao_g).
3. Converta kJ para kcal (kcal = kJ / 4.184) caso kcal não esteja explícito.
4. Informe também serving_g e serving_label. Retorne JSON estrito conforme o schema.
''',
      userParts: [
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
      enableNutritionTool: false,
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

  /// Layer 3 Fallback: Free-text meal or recipe description -> Agentic RAG -> Structured JSON.
  Future<AiMealParseResult> parseTextMealFallback({
    required String description,
    required String model,
    DateTime? now,
  }) async {
    final apiKey = await _requireApiKey();
    final refTime = now ?? DateTime.now();
    final suggestedDefault = AppDateUtils.suggestMealTypeForTime(refTime).key;
    final hhmm =
        '${refTime.hour.toString().padLeft(2, '0')}:${refTime.minute.toString().padLeft(2, '0')}';

    final verifiedToolSources = <NutritionDataSource>{};
    final data = await _executeStructuredConversation(
      operation: 'text_fallback',
      apiKey: apiKey,
      model: model,
      systemInstruction: _buildAgenticMealSystemPrompt(
        inputModeInstruction:
            'Analise a descrição textual da refeição, alimento ou receita enviada pelo usuário.',
        suggestedDefaultMealType: suggestedDefault,
        hhmm: hhmm,
      ),
      userParts: [
        {'text': 'Descrição informada pelo usuário: $description'},
      ],
      responseSchema: _mealExtractionSchema,
      enableNutritionTool: _nutritionLookup != null,
      verifiedToolSourcesOut: verifiedToolSources,
    );

    return _mapMealParseResult(
      data,
      inputSource: 'text_ai',
      fallbackTime: refTime,
      verifiedToolSources: verifiedToolSources,
    );
  }

  /// Multi-turn Gemini REST execution loop supporting Function Calling +
  /// Structured Outputs while preserving exact raw model parts (including
  /// Gemini 3.5 `thoughtSignature`) verbatim across turns.
  Future<Map<String, dynamic>> _executeStructuredConversation({
    required String operation,
    required String apiKey,
    required String model,
    required String systemInstruction,
    required List<Map<String, dynamic>> userParts,
    required Map<String, dynamic> responseSchema,
    required bool enableNutritionTool,
    Set<NutritionDataSource>? verifiedToolSourcesOut,
    Duration timeout = const Duration(seconds: 60),
  }) async {
    final cleanModel = model.trim().isEmpty
        ? AppConstants.defaultGeminiModel
        : model.trim();
    final uri = Uri.parse(
      '${AppConstants.geminiApiBaseUrl}/$cleanModel:generateContent',
    );

    final contents = <Map<String, dynamic>>[
      {
        'role': 'user',
        'parts': userParts,
      },
    ];

    final toolTraces = <GeminiToolCallTrace>[];
    final stopwatch = Stopwatch()..start();
    var useSchemaWithTools = true;
    Map<String, dynamic> lastRequestBody = const {};
    int? lastStatusCode;
    String? lastRawBody;

    try {
      for (var turn = 0; turn <= _maxToolTurns; turn++) {
        final allowToolsThisTurn =
            enableNutritionTool &&
            _nutritionLookup != null &&
            turn < _maxToolTurns;

        final includeStructuredSchema =
            !allowToolsThisTurn || useSchemaWithTools;

        final generationConfig = <String, dynamic>{
          'temperature': 0.1,
          if (includeStructuredSchema) 'responseMimeType': 'application/json',
          if (includeStructuredSchema) 'responseSchema': responseSchema,
        };

        final body = <String, dynamic>{
          'system_instruction': {
            'parts': [
              {'text': systemInstruction},
            ],
          },
          'contents': contents,
          if (allowToolsThisTurn) 'tools': _nutritionToolsDeclaration,
          'generationConfig': generationConfig,
        };
        lastRequestBody = body;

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
          throw AppException(
            'Não foi possível conectar à API do Google Gemini.',
            details: e.toString(),
            type: AppErrorType.network,
          );
        }

        lastStatusCode = response.statusCode;
        lastRawBody = response.body;

        // Compatibility fallback: if an older model rejects tools + responseMimeType
        // together on Turn 1, retry once without responseMimeType during tool turns
        // and apply strict responseSchema on the final answer turn.
        if (response.statusCode == 400 &&
            allowToolsThisTurn &&
            useSchemaWithTools &&
            response.body.toLowerCase().contains('mime type')) {
          useSchemaWithTools = false;
          turn--;
          continue;
        }

        _throwIfHttpError(response);

        final decoded = jsonDecode(response.body) as Map<String, dynamic>;
        final candidates = decoded['candidates'] as List<dynamic>?;
        if (candidates == null || candidates.isEmpty) {
          throw const AppException(
            'O Gemini não retornou resultados para esta entrada.',
            type: AppErrorType.aiParsing,
          );
        }

        final candidate = candidates.first as Map<String, dynamic>;
        final content = candidate['content'] as Map<String, dynamic>?;
        final responseParts = content?['parts'] as List<dynamic>? ?? const [];

        final functionCallParts = responseParts
            .whereType<Map<String, dynamic>>()
            .where((part) => part['functionCall'] is Map<String, dynamic>)
            .toList();

        // Tool turn: execute requested functionCall(s) while preserving the
        // EXACT raw model content (including thoughtSignature) in history!
        final lookup = _nutritionLookup;
        if (functionCallParts.isNotEmpty &&
            allowToolsThisTurn &&
            lookup != null) {
          final preservedModelContent = Map<String, dynamic>.from(content!);
          preservedModelContent['role'] =
              preservedModelContent['role'] ?? 'model';
          contents.add(preservedModelContent);

          final fnResponseParts = <Map<String, dynamic>>[];

          for (final part in functionCallParts) {
            final fnCall = part['functionCall'] as Map<String, dynamic>;
            final fnName = (fnCall['name'] as String?) ?? '';
            final fnId = fnCall['id'];
            final args =
                (fnCall['args'] as Map<String, dynamic>?) ?? const {};

            final toolTimer = Stopwatch()..start();
            Map<String, dynamic> toolOutput;

            if (fnName == nutritionLookupToolName) {
              final rawQueries = (args['queries'] as List<dynamic>? ?? const [])
                  .map((e) => e.toString())
                  .toList();
              toolOutput = await lookup.lookupBatch(
                rawQueries,
                model: cleanModel,
              );
              if (verifiedToolSourcesOut != null) {
                final results = toolOutput['results'] as List<dynamic>? ?? const [];
                for (final res in results.whereType<Map<String, dynamic>>()) {
                  final cands = res['candidates'] as List<dynamic>? ?? const [];
                  for (final cand in cands.whereType<Map<String, dynamic>>()) {
                    verifiedToolSourcesOut.add(
                      NutritionDataSource.fromApiValue(
                        cand['source'] as String?,
                      ),
                    );
                  }
                }
              }
            } else {
              toolOutput = {
                'error': 'Ferramenta desconhecida: $fnName',
              };
            }
            toolTimer.stop();

            toolTraces.add(
              GeminiToolCallTrace(
                toolName: fnName,
                argumentsJson: const JsonEncoder.withIndent('  ').convert(args),
                responseJson:
                    const JsonEncoder.withIndent('  ').convert(toolOutput),
                durationMs: toolTimer.elapsedMilliseconds,
              ),
            );

            final fnRespPayload = <String, dynamic>{
              'name': fnName,
              'id': ?fnId,
              'response': toolOutput,
            };
            fnResponseParts.add({'functionResponse': fnRespPayload});
          }

          contents.add({
            'role': 'user',
            'parts': fnResponseParts,
          });
          continue;
        }

        // Final structured JSON turn: pick non-thought text part
        final text = _extractFinalText(responseParts);
        if (text == null || text.trim().isEmpty) {
          throw const AppException(
            'Resposta vazia do modelo Gemini.',
            type: AppErrorType.aiParsing,
          );
        }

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
          verbatimTranscript: (parsed['verbatim_transcript'] as String?)?.trim(),
          toolTraces: toolTraces,
          requestPayloadJson:
              GeminiDebugLogStore.formatSanitizedPayload(lastRequestBody),
          statusCode: lastStatusCode,
          rawResponseBody:
              GeminiDebugLogStore.formatSanitizedRawResponse(lastRawBody),
          parsedOutputJson: const JsonEncoder.withIndent('  ').convert(parsed),
          durationMs: stopwatch.elapsedMilliseconds,
        );
        return parsed;
      }

      throw const AppException(
        'O Gemini excedeu o número máximo de chamadas de ferramenta.',
        type: AppErrorType.aiParsing,
      );
    } on AppException catch (e) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        toolTraces: toolTraces,
        requestPayloadJson:
            GeminiDebugLogStore.formatSanitizedPayload(lastRequestBody),
        statusCode: lastStatusCode,
        rawResponseBody: lastRawBody != null
            ? GeminiDebugLogStore.formatSanitizedRawResponse(lastRawBody)
            : null,
        errorMessage: e.details != null ? '${e.message} (${e.details})' : e.message,
        durationMs: stopwatch.elapsedMilliseconds,
      );
      rethrow;
    } catch (e) {
      stopwatch.stop();
      _recordDebugLog(
        operation: operation,
        model: cleanModel,
        endpoint: uri.toString(),
        toolTraces: toolTraces,
        requestPayloadJson:
            GeminiDebugLogStore.formatSanitizedPayload(lastRequestBody),
        statusCode: lastStatusCode,
        rawResponseBody: lastRawBody != null
            ? GeminiDebugLogStore.formatSanitizedRawResponse(lastRawBody)
            : null,
        errorMessage: 'Falha ao interpretar JSON do Gemini: $e',
        durationMs: stopwatch.elapsedMilliseconds,
      );
      throw AppException(
        'Falha ao interpretar o JSON estruturado do Gemini.',
        details: e.toString(),
        type: AppErrorType.aiParsing,
      );
    }
  }

  /// Extracts the final text output, ignoring internal thinking parts (`thought: true`).
  String? _extractFinalText(List<dynamic> parts) {
    final mapParts = parts.whereType<Map<String, dynamic>>().toList();
    for (final part in mapParts.reversed) {
      if (part['thought'] == true) continue;
      final text = part['text'] as String?;
      if (text != null && text.trim().isNotEmpty) return text;
    }
    for (final part in mapParts) {
      final text = part['text'] as String?;
      if (text != null && text.trim().isNotEmpty) return text;
    }
    return null;
  }

  void _throwIfHttpError(http.Response response) {
    if (response.statusCode == 401 || response.statusCode == 403) {
      throw const AppException(
        'Chave da API Gemini inválida ou sem permissão.',
        details: 'Verifique sua GEMINI_API_KEY nas Configurações.',
        type: AppErrorType.missingApiKey,
      );
    }
    if (response.statusCode == 429) {
      throw const AppException(
        'Limite de requisições do Gemini atingido.',
        details: 'Aguarde alguns segundos e tente novamente.',
        type: AppErrorType.rateLimit,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      String? apiErr;
      try {
        final errJson = jsonDecode(response.body) as Map<String, dynamic>;
        apiErr = (errJson['error'] as Map<String, dynamic>?)?['message']
            as String?;
      } catch (_) {}
      throw AppException(
        'Erro na API Gemini (HTTP ${response.statusCode}).',
        details: apiErr ?? response.body,
        type: AppErrorType.aiParsing,
      );
    }
  }

  void _recordDebugLog({
    required String operation,
    required String model,
    required String endpoint,
    String? verbatimTranscript,
    List<GeminiToolCallTrace> toolTraces = const [],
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
        verbatimTranscript: verbatimTranscript,
        toolTraces: List.unmodifiable(toolTraces),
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
    required String inputSource,
    required DateTime fallbackTime,
    Set<NutritionDataSource>? verifiedToolSources,
  }) {
    final rawItems = (data['items'] as List<dynamic>? ?? []);
    final items = <DraftMealItem>[];

    for (final raw in rawItems) {
      final map = raw as Map<String, dynamic>;
      final name = ((map['name'] as String?) ?? '').trim();
      if (name.isEmpty) continue;
      final grams = _safeDouble(map['estimated_grams'], fallback: 100)
          .clamp(1.0, 5000.0);
      var nutritionSource = NutritionDataSource.fromApiValue(
        map['source'] as String?,
      );
      // Anti-hallucination guard: never display a verified Pesquisa Web badge
      // unless lookup_nutrition_data genuinely returned a grounded WEB_SEARCH candidate.
      if (nutritionSource == NutritionDataSource.webSearch &&
          verifiedToolSources != null &&
          !verifiedToolSources.contains(NutritionDataSource.webSearch)) {
        nutritionSource = NutritionDataSource.aiEstimate;
      }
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
          source: inputSource,
          nutritionSource: nutritionSource,
          canSaveAsCustomFood:
              nutritionSource == NutritionDataSource.aiEstimate ||
              nutritionSource == NutritionDataSource.openFoodFacts ||
              nutritionSource == NutritionDataSource.webSearch,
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

    final transcript =
        ((data['verbatim_transcript'] ?? data['transcript_or_summary'])
                as String?)
            ?.trim();

    return AiMealParseResult(
      verbatimTranscript: transcript,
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
