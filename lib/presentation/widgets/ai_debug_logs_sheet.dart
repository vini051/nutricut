import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/app_snackbar.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';

/// Discreet local debug inspector showing the last 10 Gemini REST API calls
/// (FIFO ring buffer, newest first), highlighting `verbatim_transcript`,
/// Agentic RAG `functionCall`/`functionResponse` traces, and sanitized JSON.
class AiDebugLogsSheet extends StatelessWidget {
  final GeminiDebugLogStore store;

  const AiDebugLogsSheet({super.key, required this.store});

  static Future<void> show(
    BuildContext context, {
    required GeminiDebugLogStore store,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => AiDebugLogsSheet(store: store),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final entries = store.entries;
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.85,
          minChildSize: 0.45,
          maxChildSize: 0.96,
          builder: (context, scrollController) {
            return Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: scheme.outline,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 14, 12, 10),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.terminal_rounded,
                        size: 20,
                        color: AppTheme.emerald,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Logs Locais da IA (${entries.length}/${GeminiDebugLogStore.maxEntries})',
                              style: TextStyle(
                                fontSize: 16.5,
                                fontWeight: FontWeight.w800,
                                color: scheme.onSurface,
                              ),
                            ),
                            Text(
                              'Fila FIFO em memória (chaves, mídia e thoughtSignature omitidas na UI).',
                              style: TextStyle(
                                fontSize: 11.5,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (entries.isNotEmpty)
                        TextButton(
                          onPressed: store.clear,
                          child: const Text('Limpar'),
                        ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded),
                        onPressed: () => Navigator.of(context).pop(),
                      ),
                    ],
                  ),
                ),
                const Divider(),
                Expanded(
                  child: entries.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(28),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.receipt_long_outlined,
                                  size: 44,
                                  color: scheme.onSurfaceVariant,
                                ),
                                const SizedBox(height: 10),
                                Text(
                                  'Nenhuma chamada Gemini nesta sessão.',
                                  style: TextStyle(
                                    fontSize: 14.5,
                                    fontWeight: FontWeight.w700,
                                    color: scheme.onSurface,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  'Use voz, foto, estimativa por texto ou "Testar Conexão" para inspecionar transcrição, tools RAG e JSON bruto aqui.',
                                  textAlign: TextAlign.center,
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.separated(
                          controller: scrollController,
                          padding: const EdgeInsets.all(14),
                          itemCount: entries.length,
                          separatorBuilder: (_, _) =>
                              const SizedBox(height: 10),
                          itemBuilder: (context, idx) =>
                              _DebugLogTile(entry: entries[idx]),
                        ),
                ),
              ],
            );
          },
        );
      },
    );
  }
}

class _DebugLogTile extends StatelessWidget {
  final GeminiDebugLogEntry entry;

  const _DebugLogTile({required this.entry});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final statusColor = entry.isSuccess ? AppTheme.emerald : AppTheme.coral;
    final statusLabel = entry.statusCode != null
        ? 'HTTP ${entry.statusCode}'
        : 'ERRO';
    final timeStr = DateFormat('HH:mm:ss').format(entry.timestamp.toLocal());
    final hasTranscript =
        entry.verbatimTranscript != null && entry.verbatimTranscript!.isNotEmpty;

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (hasTranscript) ...[
              Container(
                width: double.infinity,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: AppTheme.emerald.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: AppTheme.emerald.withValues(alpha: 0.28),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.format_quote_rounded,
                        size: 15,
                        color: AppTheme.emerald,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        entry.verbatimTranscript!,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: scheme.onSurface,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 7,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: statusColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    statusLabel,
                    style: AppTheme.tabular(
                      TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: statusColor,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '${entry.operation} • ${entry.model}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurface,
                    ),
                  ),
                ),
                if (entry.hasTextContext) ...[
                  const SizedBox(width: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.violetFiber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      '+texto',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.violetFiber,
                      ),
                    ),
                  ),
                ],
                if (entry.hasAudioContext) ...[
                  const SizedBox(width: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.amber.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text(
                      '+áudio',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.amber,
                      ),
                    ),
                  ),
                ],
                if (entry.toolTraces.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: AppTheme.skyCarbs.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${entry.toolTraces.length} tool',
                      style: const TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: AppTheme.skyCarbs,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            '$timeStr • ${entry.durationMs}ms${entry.errorMessage != null ? ' • ${entry.errorMessage}' : ''}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: AppTheme.tabular(
              TextStyle(fontSize: 11.5, color: scheme.onSurfaceVariant),
            ),
          ),
        ),
        children: [
          if (entry.cascadeTraces.isNotEmpty) ...[
            _CodeBlock(
              title: 'Rastro da Cascata Nutricional (${entry.cascadeTraces.length})',
              content: entry.cascadeTraces.join('\n'),
            ),
            const SizedBox(height: 10),
          ],
          if (entry.toolTraces.isNotEmpty) ...[
            ...entry.toolTraces.asMap().entries.map((e) {
              final idx = e.key + 1;
              final trace = e.value;
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _CodeBlock(
                      title:
                          'functionCall #$idx: ${trace.toolName} (${trace.durationMs}ms)',
                      content: trace.argumentsJson,
                    ),
                    const SizedBox(height: 6),
                    _CodeBlock(
                      title: 'functionResponse #$idx: ${trace.toolName}',
                      content: trace.responseJson,
                    ),
                  ],
                ),
              );
            }),
          ],
          if (entry.parsedOutputJson != null) ...[
            _CodeBlock(
              title: 'JSON Estruturado Extraído',
              content: entry.parsedOutputJson!,
            ),
            const SizedBox(height: 10),
          ],
          _CodeBlock(
            title: 'Payload Enviado (Sanitizado)',
            content: entry.requestPayloadJson,
          ),
          if (entry.rawResponseBody != null) ...[
            const SizedBox(height: 10),
            _CodeBlock(
              title: 'Resposta Bruta da API (thoughtSignature omitida)',
              content: entry.rawResponseBody!,
            ),
          ],
        ],
      ),
    );
  }
}

class _CodeBlock extends StatelessWidget {
  final String title;
  final String content;

  const _CodeBlock({required this.title, required this.content});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Copiar',
              icon: const Icon(Icons.copy_rounded, size: 15),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: content));
                if (context.mounted) {
                  AppSnackBar.show(
                    context,
                    'Copiado para a área de transferência',
                  );
                }
              },
            ),
          ],
        ),
        Container(
          constraints: const BoxConstraints(maxHeight: 220),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: scheme.outline),
          ),
          child: SingleChildScrollView(
            child: SelectableText(
              content,
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 11,
                color: scheme.onSurface,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
