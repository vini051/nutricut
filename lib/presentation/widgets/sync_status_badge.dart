import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:nutricut/core/theme/app_theme.dart';
import 'package:nutricut/core/utils/haptics.dart';
import 'package:nutricut/domain/entities/sync_status.dart';
import 'package:nutricut/presentation/providers/app_providers.dart';

/// Subtle executive GitHub Sync status icon in the Dashboard top bar.
/// Tap triggers manual sync immediately (or navigates to Settings if unconfigured).
class SyncStatusBadge extends ConsumerWidget {
  final VoidCallback onOpenSettings;

  const SyncStatusBadge({super.key, required this.onOpenSettings});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final syncState = ref.watch(syncControllerProvider);
    final scheme = Theme.of(context).colorScheme;

    late final IconData icon;
    late final Color color;
    late final String tooltip;

    switch (syncState.status) {
      case SyncStatusType.synced:
        icon = Icons.cloud_done_rounded;
        color = AppTheme.emerald;
        tooltip = 'Sincronizado com GitHub — toque para sincronizar agora';
      case SyncStatusType.syncing:
        icon = Icons.sync_rounded;
        color = scheme.secondary;
        tooltip = 'Sincronizando com GitHub...';
      case SyncStatusType.pendingOffline:
        icon = Icons.cloud_upload_outlined;
        color = AppTheme.amber;
        tooltip = syncState.pendingCount > 0
            ? '${syncState.pendingCount} arquivo(s) pendente(s) (Offline) — toque para tentar'
            : 'Offline — toque para sincronizar';
      case SyncStatusType.error:
        icon = Icons.cloud_off_rounded;
        color = AppTheme.coral;
        tooltip = syncState.message ?? 'Erro na sincronização — toque para tentar novamente';
      case SyncStatusType.unconfigured:
        icon = Icons.cloud_queue_rounded;
        color = scheme.onSurfaceVariant.withValues(alpha: 0.7);
        tooltip = 'GitHub Sync não configurado — toque para configurar';
    }

    return Tooltip(
      message: tooltip,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () async {
          await AppHaptics.light();
          if (syncState.status == SyncStatusType.unconfigured) {
            onOpenSettings();
            return;
          }
          try {
            final report =
                await ref.read(syncControllerProvider.notifier).syncNow();
            if (context.mounted && report != null) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(report.summary),
                  duration: const Duration(seconds: 2),
                ),
              );
            }
          } catch (e) {
            if (context.mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(e.toString()),
                  backgroundColor: AppTheme.coral,
                ),
              );
            }
          }
        },
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: color.withValues(alpha: 0.3)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (syncState.status == SyncStatusType.syncing)
                SizedBox(
                  width: 15,
                  height: 15,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: color,
                  ),
                )
              else
                Icon(icon, size: 16, color: color),
              if (syncState.pendingCount > 0 &&
                  syncState.status != SyncStatusType.syncing) ...[
                const SizedBox(width: 4),
                Text(
                  '${syncState.pendingCount}',
                  style: AppTheme.tabular(
                    TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      color: color,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
