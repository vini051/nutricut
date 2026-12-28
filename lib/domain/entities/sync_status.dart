enum SyncStatusType {
  unconfigured,
  synced,
  syncing,
  pendingOffline,
  error,
}

class SyncStatusState {
  final SyncStatusType status;
  final DateTime? lastSyncedAt;
  final int pendingCount;
  final String? message;

  const SyncStatusState({
    this.status = SyncStatusType.unconfigured,
    this.lastSyncedAt,
    this.pendingCount = 0,
    this.message,
  });

  SyncStatusState copyWith({
    SyncStatusType? status,
    DateTime? lastSyncedAt,
    int? pendingCount,
    String? message,
    bool clearMessage = false,
  }) {
    return SyncStatusState(
      status: status ?? this.status,
      lastSyncedAt: lastSyncedAt ?? this.lastSyncedAt,
      pendingCount: pendingCount ?? this.pendingCount,
      message: clearMessage ? null : (message ?? this.message),
    );
  }
}
