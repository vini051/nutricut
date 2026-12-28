import 'dart:convert';
import 'package:flutter/foundation.dart';

/// Immutable record of a single Gemini REST API call kept in memory for local
/// debugging without requiring Cloud Billing or Google AI Studio logs.
/// Never stores API keys or raw binary media payloads.
class GeminiDebugLogEntry {
  final String id;
  final DateTime timestamp;
  final String operation;
  final String model;
  final String endpoint;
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

/// Lightweight in-memory ring buffer storing the last [maxEntries] Gemini API calls.
class GeminiDebugLogStore extends ChangeNotifier {
  static const int maxEntries = 10;

  final List<GeminiDebugLogEntry> _entries = [];

  List<GeminiDebugLogEntry> get entries => List.unmodifiable(_entries);

  int get length => _entries.length;

  void add(GeminiDebugLogEntry entry) {
    _entries.insert(0, entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(maxEntries, _entries.length);
    }
    notifyListeners();
  }

  void clear() {
    if (_entries.isEmpty) return;
    _entries.clear();
    notifyListeners();
  }

  /// Produces a human-readable, redacted JSON string of the outgoing request
  /// body, replacing large base64 `inline_data.data` payloads with byte size summaries.
  static String formatSanitizedPayload(Map<String, dynamic> body) {
    final sanitized = _redactNode(body);
    return const JsonEncoder.withIndent('  ').convert(sanitized);
  }

  static dynamic _redactNode(dynamic node) {
    if (node is Map<String, dynamic>) {
      final copy = <String, dynamic>{};
      for (final entry in node.entries) {
        if (entry.key == 'inline_data' && entry.value is Map<String, dynamic>) {
          final inline = entry.value as Map<String, dynamic>;
          final mime = inline['mime_type'] ?? 'application/octet-stream';
          final dataStr = (inline['data'] as String?) ?? '';
          final approxKb = ((dataStr.length * 3) / 4 / 1024).toStringAsFixed(1);
          copy[entry.key] = {
            'mime_type': mime,
            'data': '<base64 omitted • ~$approxKb KB>',
          };
        } else {
          copy[entry.key] = _redactNode(entry.value);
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
