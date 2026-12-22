import '../../../core/infrastructure/json_file_store.dart';
import '../domain/panel_sync_repositories.dart';

class FilePanelLinkRepository implements PanelLinkRepository {
  FilePanelLinkRepository(this.store);
  final JsonFileStore store;

  @override
  Future<List<PanelLink>> all(String origin) async => [
        for (final row in await store.readAll())
          if (row['origin'] == origin)
            PanelLink(
              origin: row['origin'] as String,
              kind: PanelRecordKind.values.byName(row['kind'] as String),
              panelId: row['panelId'] as String,
              localId: row['localId'] as String,
            )
      ];

  @override
  Future<void> save(PanelLink link) => store.update((items) {
        items.removeWhere((row) =>
            row['origin'] == link.origin &&
            row['kind'] == link.kind.name &&
            row['panelId'] == link.panelId);
        items.add({
          'origin': link.origin,
          'kind': link.kind.name,
          'panelId': link.panelId,
          'localId': link.localId,
        });
      });

  @override
  Future<void> delete(String origin, PanelRecordKind kind, String panelId) =>
      store.update((items) => items.removeWhere((row) =>
          row['origin'] == origin &&
          row['kind'] == kind.name &&
          row['panelId'] == panelId));

  Future<void> readCheck() async => store.readAll();
}

class FilePanelConnectionRepository implements PanelConnectionRepository {
  FilePanelConnectionRepository(this.store);
  final JsonFileStore store;

  @override
  Future<PanelConnection?> get() async {
    final rows = await store.readAll();
    if (rows.isEmpty) return null;
    final row = rows.first;
    return PanelConnection(
      origin: row['origin'] as String,
      deviceId: row['deviceId'] as String,
      pairedAt: DateTime.parse(row['pairedAt'] as String),
      lastSyncAt: row['lastSyncAt'] == null
          ? null
          : DateTime.parse(row['lastSyncAt'] as String),
      lastRevision: row['lastRevision'] as int?,
    );
  }

  @override
  Future<void> save(PanelConnection connection) => store.update((items) {
        items
          ..clear()
          ..add({
            'origin': connection.origin,
            'deviceId': connection.deviceId,
            'pairedAt': connection.pairedAt.toUtc().toIso8601String(),
            'lastSyncAt': connection.lastSyncAt?.toUtc().toIso8601String(),
            'lastRevision': connection.lastRevision,
          });
      });

  @override
  Future<void> clear() => store.update((items) => items.clear());

  Future<void> readCheck() async => store.readAll();
}
