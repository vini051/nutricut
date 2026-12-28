import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/data/remote/gemini_debug_log.dart';

/// Discreet local debug inspector showing the last 10 Gemini REST API calls
/// (sanitized request payload/prompt + raw response JSON) kept in memory.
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
          initialChildSize: 0.82,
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
                              'Armazenados apenas em memória (chaves e mídia omitidas).',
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
                                  'Use voz, foto, estimativa por texto ou "Testar Conexão" para inspecionar o payload e o JSON bruto aqui.',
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

    return Card(
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        tilePadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
        childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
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
          _CodeBlock(
            title: 'Payload Enviado (Sanitizado)',
            content: entry.requestPayloadJson,
          ),
          if (entry.parsedOutputJson != null) ...[
            const SizedBox(height: 10),
            _CodeBlock(
              title: 'JSON Estruturado Extraído',
              content: entry.parsedOutputJson!,
            ),
          ],
          if (entry.rawResponseBody != null) ...[
            const SizedBox(height: 10),
            _CodeBlock(
              title: 'Resposta Bruta da API',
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
            Text(
              title,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: scheme.onSurfaceVariant,
              ),
            ),
            const Spacer(),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: 'Copiar',
              icon: const Icon(Icons.copy_rounded, size: 15),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: content));
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Copiado para a área de transferência'),
                      duration: Duration(seconds: 1),
                    ),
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
