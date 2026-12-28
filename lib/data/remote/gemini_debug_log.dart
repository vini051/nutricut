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

  /// Formats an outgoing request payload for safe UI inspection:
  /// - Replaces large base64 `inline_data.data` blobs with size summaries.
  /// - Truncates/redacts opaque `thoughtSignature` strings only in the display copy.
  static String formatSanitizedPayload(Map<String, dynamic> body) {
    final sanitized = _redactNode(body);
    return const JsonEncoder.withIndent('  ').convert(sanitized);
  }

  /// Formats a raw Gemini API JSON response string for UI inspection, replacing
  /// giant `thoughtSignature` / `thought_signature` blobs with a compact placeholder
  /// without ever mutating the live runtime object sent back to Gemini.
  static String formatSanitizedRawResponse(String rawBody) {
    if (rawBody.trim().isEmpty) return rawBody;
    try {
      final decoded = jsonDecode(rawBody);
      final sanitized = _redactNode(decoded);
      return const JsonEncoder.withIndent('  ').convert(sanitized);
    } catch (_) {
      return rawBody;
    }
  }

  static dynamic _redactNode(dynamic node) {
    if (node is Map) {
      final copy = <String, dynamic>{};
      for (final entry in node.entries) {
        final key = entry.key.toString();
        final value = entry.value;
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
            copy[key] = _redactNode(value);
          }
        } else if ((key == 'thoughtSignature' || key == 'thought_signature') &&
            value is String) {
          copy[key] = '[thoughtSignature omitida na UI - ${value.length} chars]';
        } else {
          copy[key] = _redactNode(value);
        }
      }
      return copy;
    }
    if (node is List) {
      return node.map(_redactNode).toList();
    }
    return node;
  }
}
