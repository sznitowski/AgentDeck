import 'panel_models.dart';

enum PanelRecordKind { server, project }

/// Ties a panel record id to the local profile it was imported into.
///
/// Links are what make repeated imports idempotent and let a panel record be
/// associated with an existing local profile (keeping its Keychain credential).
class PanelLink {
  const PanelLink({
    required this.origin,
    required this.kind,
    required this.panelId,
    required this.localId,
  });

  final String origin;
  final PanelRecordKind kind;
  final String panelId;
  final String localId;
}

abstract interface class PanelLinkRepository {
  Future<List<PanelLink>> all(String origin);
  Future<void> save(PanelLink link);
  Future<void> delete(String origin, PanelRecordKind kind, String panelId);
}

/// Non-secret pairing metadata. The device token itself lives only in the
/// Keychain (see `PanelSyncService.tokenReference`).
class PanelConnection {
  const PanelConnection({
    required this.origin,
    required this.deviceId,
    required this.pairedAt,
    this.lastSyncAt,
    this.lastRevision,
  });

  final String origin;
  final String deviceId;
  final DateTime pairedAt;
  final DateTime? lastSyncAt;
  final int? lastRevision;

  PanelConnection synced(DateTime at, int revision) => PanelConnection(
        origin: origin,
        deviceId: deviceId,
        pairedAt: pairedAt,
        lastSyncAt: at,
        lastRevision: revision,
      );
}

abstract interface class PanelConnectionRepository {
  Future<PanelConnection?> get();
  Future<void> save(PanelConnection connection);
  Future<void> clear();
}

enum PanelCallStatus {
  ok,
  insecureUrl,
  unreachable,
  invalidCode,
  unauthorized,
  rateLimited,
  rejected,
  invalidResponse,
}

class PanelPairResult {
  const PanelPairResult(this.status, {this.deviceId, this.deviceToken});
  final PanelCallStatus status;
  final String? deviceId;
  final String? deviceToken;
}

class PanelSnapshotResult {
  const PanelSnapshotResult(this.status, {this.snapshot});
  final PanelCallStatus status;
  final PanelSnapshot? snapshot;
}

abstract interface class PanelClient {
  Future<PanelPairResult> pair({
    required String origin,
    required String code,
    required String deviceName,
    required String platform,
  });

  Future<PanelSnapshotResult> snapshot({
    required String origin,
    required String deviceToken,
  });
}
