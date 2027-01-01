import 'dart:collection';
import 'dart:convert';
import 'package:flutter/foundation.dart';

/// Captures a single `functionCall` + `functionResponse` tool execution turn
/// inside an Agentic RAG Gemini request for local debugging.
class GeminiToolCallTrace {
  final String toolName;
  final String argumentsJson;
  final String responseJson;
  final int durationMs;

  const GeminiToolCallTrace({
    required this.toolName,
    required this.argumentsJson,
    required this.responseJson,
    required this.durationMs,
  });
}

/// Immutable record of a Gemini API flow kept in memory for local debugging
/// without requiring Cloud Billing or Google AI Studio logs.
/// Never stores API keys or raw binary media payloads.
class GeminiDebugLogEntry {
  final String id;
  final DateTime timestamp;
  final String operation;
  final String model;
  final String endpoint;
  final String? verbatimTranscript;
  final List<GeminiToolCallTrace> toolTraces;
  final List<String> cascadeTraces;
  final bool hasTextContext;
  final bool hasAudioContext;
  final String requestPayloadJson;
  final int? statusCode;
  final String? rawResponseBody;
  final String? parsedOutputJson;
  final String? errorMessage;
  final int durationMs;

  const GeminiDebugLogEntry({
    required this.id,
    required this.timestamp,
    required this.operation,
    required this.model,
    required this.endpoint,
    this.verbatimTranscript,
    this.toolTraces = const [],
    this.cascadeTraces = const [],
    this.hasTextContext = false,
    this.hasAudioContext = false,
    required this.requestPayloadJson,
    this.statusCode,
    this.rawResponseBody,
    this.parsedOutputJson,
    this.errorMessage,
    required this.durationMs,
  });

  bool get isSuccess =>
      errorMessage == null &&
      statusCode != null &&
      statusCode! >= 200 &&
      statusCode! < 300;
}

/// Strict FIFO ring buffer storing the last [maxEntries] (10) Gemini API calls.
/// When the 11th log enters, the oldest log is evicted from the front of the queue.
/// [entries] exposes them ordered from newest to oldest for immediate UI inspection.
class GeminiDebugLogStore extends ChangeNotifier {
  static const int maxEntries = 10;

  final ListQueue<GeminiDebugLogEntry> _fifoQueue =
      ListQueue<GeminiDebugLogEntry>();

  /// Returns logs ordered from newest (index 0) to oldest.
  List<GeminiDebugLogEntry> get entries =>
      List.unmodifiable(_fifoQueue.toList().reversed);

  int get length => _fifoQueue.length;

  /// Enqueues [entry] at the tail (FIFO); if size exceeds [maxEntries],
  /// discards the oldest entry from the head.
  void add(GeminiDebugLogEntry entry) {
    _fifoQueue.addLast(entry);
    while (_fifoQueue.length > maxEntries) {
      _fifoQueue.removeFirst();
    }
    notifyListeners();
  }

  void clear() {
    if (_fifoQueue.isEmpty) return;
    _fifoQueue.clear();
    notifyListeners();
  }

  static final RegExp _geminiKeyRegex = RegExp(r'AIza[0-9A-Za-z\-_]{20,}');
  static final RegExp _githubPatRegex = RegExp(
    r'(?:github_pat_[A-Za-z0-9_]{10,}|gh[pousr]_[A-Za-z0-9]{20,})',
  );
  static final RegExp _bearerRegex = RegExp(
    r'Bearer\s+[A-Za-z0-9\-._~+/]+=*',
    caseSensitive: false,
  );
  static final RegExp _apiKeyHeaderRegex = RegExp(
    r'(x-goog-api-key|api[_-]?key|authorization)["\x27]?\s*[:=]\s*["\x27]?([^"\x27\s,}]+)',
    caseSensitive: false,
  );
  static final RegExp _rawThoughtSignatureRegex = RegExp(
    r'"(thoughtSignature|thought_signature)"\s*:\s*"([^"]*)"',
  );

  /// Redacts sensitive tokens (`GEMINI_API_KEY`, `GITHUB_PAT`, Bearer headers,
  /// `x-goog-api-key`, and raw `thoughtSignature` JSON fields) from any string
  /// destined for UI logs, debug inspector, or error snackbars.
  static String sanitizeSecretText(
    String input, {
    Iterable<String> knownSecrets = const [],
  }) {
    if (input.isEmpty) return input;
    var out = input;
    for (final secret in knownSecrets) {
      final trimmed = secret.trim();
      if (trimmed.length >= 6) {
        out = out.replaceAll(trimmed, '[SECRET_REDACTED]');
      }
    }
    out = out.replaceAll(_geminiKeyRegex, '[GEMINI_API_KEY_REDACTED]');
    out = out.replaceAll(_githubPatRegex, '[GITHUB_PAT_REDACTED]');
    out = out.replaceAll(_bearerRegex, 'Bearer [REDACTED]');
    out = out.replaceAllMapped(
      _apiKeyHeaderRegex,
      (m) => '${m.group(1)}: [REDACTED]',
    );
    out = out.replaceAllMapped(_rawThoughtSignatureRegex, (m) {
      final rawVal = m.group(2) ?? '';
      if (rawVal.startsWith('[thoughtSignature omitida na UI')) {
        return m.group(0)!;
      }
      return '"${m.group(1)}": "[thoughtSignature omitida na UI - ${rawVal.length} chars]"';
    });
    return out;
  }

  /// Formats an outgoing request payload for safe UI inspection:
  /// - Replaces large base64 `inline_data.data` blobs with size summaries.
  /// - Truncates/redacts opaque `thoughtSignature` strings only in the display copy.
  /// - Redacts any accidentally embedded API keys or PATs.
  static String formatSanitizedPayload(
    Map<String, dynamic> body, {
    Iterable<String> knownSecrets = const [],
  }) {
    final sanitized = _redactNode(body, knownSecrets: knownSecrets);
    return sanitizeSecretText(
      const JsonEncoder.withIndent('  ').convert(sanitized),
      knownSecrets: knownSecrets,
    );
  }

  /// Formats a raw Gemini API JSON response string for UI inspection, replacing
  /// giant `thoughtSignature` / `thought_signature` blobs and secrets with
  /// compact placeholders without ever mutating the live runtime object sent
  /// back to Gemini.
  static String formatSanitizedRawResponse(
    String rawBody, {
    Iterable<String> knownSecrets = const [],
  }) {
    if (rawBody.trim().isEmpty) return rawBody;
    try {
      final decoded = jsonDecode(rawBody);
      final sanitized = _redactNode(decoded, knownSecrets: knownSecrets);
      return sanitizeSecretText(
        const JsonEncoder.withIndent('  ').convert(sanitized),
        knownSecrets: knownSecrets,
      );
    } catch (_) {
      return sanitizeSecretText(rawBody, knownSecrets: knownSecrets);
    }
  }

  static dynamic _redactNode(
    dynamic node, {
    Iterable<String> knownSecrets = const [],
  }) {
    if (node is Map) {
      final copy = <String, dynamic>{};
      for (final entry in node.entries) {
        final key = entry.key.toString();
        final value = entry.value;
        final lowerKey = key.toLowerCase();
        if (key == 'inline_data' || key == 'inlineData') {
          if (value is Map) {
            final mime = value['mime_type'] ?? value['mimeType'] ?? 'application/octet-stream';
            final dataStr = (value['data'] as String?) ?? '';
            final approxKb = ((dataStr.length * 3) / 4 / 1024).toStringAsFixed(1);
            copy[key] = {
              'mime_type': mime,
              'data': '<base64 omitted • ~$approxKb KB>',
            };
          } else {
            copy[key] = _redactNode(value, knownSecrets: knownSecrets);
          }
        } else if ((key == 'thoughtSignature' || key == 'thought_signature') &&
            value is String) {
          copy[key] = '[thoughtSignature omitida na UI - ${value.length} chars]';
        } else if (lowerKey.contains('api_key') ||
            lowerKey.contains('apikey') ||
            lowerKey == 'authorization' ||
            lowerKey == 'x-goog-api-key' ||
            lowerKey.contains('token') ||
            lowerKey.contains('pat')) {
          copy[key] = '[REDACTED]';
        } else {
          copy[key] = _redactNode(value, knownSecrets: knownSecrets);
        }
      }
      return copy;
    }
    if (node is List) {
      return node
          .map((item) => _redactNode(item, knownSecrets: knownSecrets))
          .toList();
    }
    if (node is String) {
      return sanitizeSecretText(node, knownSecrets: knownSecrets);
    }
    return node;
  }
}
