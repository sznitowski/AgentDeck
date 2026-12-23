import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import '../../../core/domain/profiles.dart';
import '../../../core/domain/remote_contracts.dart';
import '../../connections/application/ssh_connection_service.dart';
import '../../connections/domain/ssh_models.dart';
import '../../projects/domain/project_profile_repository.dart';
import '../../servers/domain/server_profile_repository.dart';
import '../domain/transfer_models.dart';
import 'transfer_crypto.dart';

/// A sealed package ready to hand to another device, and the code that
/// opens it. The code is shown only on this device.
class TransferPackage {
  const TransferPackage(
      {required this.code, required this.text, required this.bundle});
  final String code;
  final String text;
  final TransferBundle bundle;
}

enum TransferChange { add, update }

enum HostTrustChange {
  /// The source had no verified host key for this server.
  none,

  /// This device does not know the host yet: its key becomes trusted.
  add,

  /// This device already trusts the same key.
  same,

  /// This device trusts a different (or revoked) key: nothing changes and
  /// connecting still reports the mismatch.
  conflict,
}

class ServerImport {
  const ServerImport(
      {required this.incoming, this.existing, required this.host});
  final TransferServer incoming;

  /// Local server with the same host, port and user, updated in place.
  final ServerProfile? existing;
  final HostTrustChange host;
  TransferChange get change =>
      existing == null ? TransferChange.add : TransferChange.update;
}

class ProjectImport {
  const ProjectImport({required this.incoming, this.existing});
  final TransferProject incoming;

  /// Local project of the same server and folder, updated in place.
  final ProjectProfile? existing;
  TransferChange get change =>
      existing == null ? TransferChange.add : TransferChange.update;
}

/// What an import will change, shown to the owner before anything is saved.
class TransferPlan {
  const TransferPlan(
      {required this.bundle, required this.servers, required this.projects});
  final TransferBundle bundle;
  final List<ServerImport> servers;
  final List<ProjectImport> projects;
}

class TransferResult {
  const TransferResult({
    required this.serversAdded,
    required this.serversUpdated,
    required this.projectsAdded,
    required this.projectsUpdated,
    required this.hostsTrusted,
    required this.hostConflicts,
  });
  final int serversAdded;
  final int serversUpdated;
  final int projectsAdded;
  final int projectsUpdated;
  final int hostsTrusted;
  final int hostConflicts;
}

/// File name of a package left on a server.
final transferMailboxName =
    RegExp(r'^agentdeck-[0-9]{8}T[0-9]{6}Z-[a-f0-9]{8}\.txt$');

/// Passes servers (with their passwords or private keys), the host keys this
/// device verified, and projects to another device, encrypted with a
/// one-time code (ADR-027).
class TransferService {
  TransferService({
    required this.servers,
    required this.projects,
    required this.credentials,
    required this.knownHosts,
    this.connection,
    this.kdf = const TransferKdf(),
    DateTime Function()? clock,
    String Function()? newId,
  })  : _clock = clock ?? DateTime.now,
        _newId = newId ?? _randomId;

  final ServerProfileRepository servers;
  final ProjectProfileRepository projects;
  final SecureCredentialStore credentials;
  final KnownHostRepository knownHosts;
  final SshConnectionService? connection;
  final TransferKdf kdf;
  final DateTime Function() _clock;
  final String Function() _newId;

  /// Reads every server, its secrets and trusted host key, and every project
  /// of those servers. Local ids stay on this device: the bundle numbers its
  /// own.
  Future<TransferBundle> collect({required String device}) async {
    final now = _clock().toUtc();
    final out = <TransferServer>[];
    final bundleIds = <String, String>{};
    try {
      for (final server in await servers.all()) {
        final secret = server.credentialId.isEmpty
            ? null
            : await credentials.get(server.credentialId);
        final passphrase = server.passphraseCredentialId == null ||
                server.authenticationMethod !=
                    SshAuthenticationMethod.privateKey
            ? null
            : await credentials.get(server.passphraseCredentialId!);
        final known = await knownHosts.find(server.host, server.port);
        final id = 's${out.length + 1}';
        bundleIds[server.id] = id;
        out.add(TransferServer(
          id: id,
          name: _clip(server.name, 80),
          host: server.host,
          port: server.port,
          username: server.username,
          environment: server.environment,
          method: server.authenticationMethod,
          secret: secret == null || secret.isEmpty ? null : utf8.decode(secret),
          passphrase: passphrase == null || passphrase.isEmpty
              ? null
              : utf8.decode(passphrase),
          hostIdentity: known == null || known.revoked ? null : known.identity,
        ));
      }
    } on TransferFailure {
      rethrow;
    } catch (_) {
      throw const TransferFailure(TransferFailureKind.storage);
    }
    if (out.isEmpty) throw const TransferFailure(TransferFailureKind.empty);
    final list = <TransferProject>[];
    for (final project in await projects.all()) {
      final serverId = bundleIds[project.serverId];
      if (serverId == null) continue;
      list.add(TransferProject(
        id: 'p${list.length + 1}',
        name: _clip(project.name, 80),
        serverId: serverId,
        workingDirectory: project.workingDirectory,
        environment: project.environment,
        repository: project.repository,
        branch: project.branch,
        runtime: project.runtime,
        preferredAgentId: project.preferredAgentId,
        capabilities: project.capabilities,
      ));
    }
    return TransferBundle(
      createdAt: now,
      expiresAt: now.add(transferLifetime),
      device: _clip(device, 60),
      servers: out,
      projects: list,
    );
  }

  /// Collects and seals a new package with a fresh code. The key derivation
  /// runs on a background isolate.
  Future<TransferPackage> prepare({required String device}) async {
    final bundle = await collect(device: device);
    final code = newTransferCode();
    final text = await _seal(jsonEncode(bundle.toJson()), code, kdf);
    return TransferPackage(code: code, text: text, bundle: bundle);
  }

  /// Decrypts and validates a package. Nothing is saved yet.
  Future<TransferBundle> open(String package, String code) async {
    final json = await _open(package, code);
    final Object? decoded;
    try {
      decoded = jsonDecode(json);
    } on FormatException {
      throw const TransferFailure(TransferFailureKind.malformed);
    }
    final bundle = TransferBundle.fromJson(decoded);
    if (bundle.expiredAt(_clock().toUtc())) {
      throw const TransferFailure(TransferFailureKind.expired);
    }
    return bundle;
  }

  Future<TransferPlan> plan(TransferBundle bundle) async {
    if (bundle.expiredAt(_clock().toUtc())) {
      throw const TransferFailure(TransferFailureKind.expired);
    }
    final localServers = await servers.all();
    final localProjects = await projects.all();
    final serverPlans = <ServerImport>[];
    for (final incoming in bundle.servers) {
      final existing = localServers
          .where((server) =>
              server.host.toLowerCase() == incoming.host.toLowerCase() &&
              server.port == incoming.port &&
              server.username == incoming.username)
          .firstOrNull;
      final identity = incoming.hostIdentity;
      final known = await knownHosts.find(incoming.host, incoming.port);
      final host = identity == null
          ? HostTrustChange.none
          : known == null
              ? HostTrustChange.add
              : !known.revoked && known.identity.sameAs(identity)
                  ? HostTrustChange.same
                  : HostTrustChange.conflict;
      serverPlans.add(
          ServerImport(incoming: incoming, existing: existing, host: host));
    }
    final projectPlans = <ProjectImport>[];
    for (final incoming in bundle.projects) {
      final server = serverPlans
          .firstWhere((plan) => plan.incoming.id == incoming.serverId)
          .existing;
      final existing = server == null
          ? null
          : localProjects
              .where((project) =>
                  project.serverId == server.id &&
                  _samePath(
                      project.workingDirectory, incoming.workingDirectory))
              .firstOrNull;
      projectPlans.add(ProjectImport(incoming: incoming, existing: existing));
    }
    return TransferPlan(
        bundle: bundle, servers: serverPlans, projects: projectPlans);
  }

  /// Saves the plan: each secret goes to this device's secure storage before
  /// the profile that points to it, and replaced secrets are deleted after.
  Future<TransferResult> apply(TransferPlan plan) async {
    final now = _clock().toUtc();
    if (plan.bundle.expiredAt(now)) {
      throw const TransferFailure(TransferFailureKind.expired);
    }
    final ids = <String, String>{};
    var serversAdded = 0, serversUpdated = 0, projectsAdded = 0;
    var projectsUpdated = 0, hostsTrusted = 0, hostConflicts = 0;
    try {
      for (final item in plan.servers) {
        final incoming = item.incoming;
        final old = item.existing;
        var credentialId = old?.credentialId ?? '';
        var passphraseId = old?.passphraseCredentialId;
        final replaced = <String>[];
        final secret = incoming.secret;
        if (secret != null) {
          final id = _newId();
          await credentials.put(id, utf8.encode(secret));
          if (credentialId.isNotEmpty) replaced.add(credentialId);
          if (passphraseId != null) replaced.add(passphraseId);
          credentialId = id;
          passphraseId = null;
          final passphrase = incoming.passphrase;
          if (passphrase != null) {
            passphraseId = _newId();
            await credentials.put(passphraseId, utf8.encode(passphrase));
          }
        }
        final profile = ServerProfile(
          id: old?.id ?? _newId(),
          name: incoming.name,
          host: incoming.host,
          port: incoming.port,
          username: incoming.username,
          authenticationMethod: incoming.method,
          environment: incoming.environment,
          credentialId: credentialId,
          passphraseCredentialId: passphraseId,
        );
        await servers.save(profile);
        for (final id in replaced) {
          await credentials.delete(id);
        }
        ids[incoming.id] = profile.id;
        old == null ? serversAdded++ : serversUpdated++;
        switch (item.host) {
          case HostTrustChange.add:
            await knownHosts.trust(KnownHost(
              hostname: incoming.host,
              port: incoming.port,
              identity: incoming.hostIdentity!,
              firstSeenAt: now,
              lastSeenAt: now,
            ));
            hostsTrusted++;
          case HostTrustChange.conflict:
            hostConflicts++;
          case HostTrustChange.none:
          case HostTrustChange.same:
            break;
        }
      }
      for (final item in plan.projects) {
        final incoming = item.incoming;
        await projects.save(ProjectProfile(
          id: item.existing?.id ?? _newId(),
          name: incoming.name,
          serverId: ids[incoming.serverId]!,
          workingDirectory: incoming.workingDirectory,
          environment: incoming.environment,
          executionPolicy: ExecutionPolicy(environment: incoming.environment),
          repository: incoming.repository,
          branch: incoming.branch,
          runtime: incoming.runtime,
          preferredAgentId: incoming.preferredAgentId,
          capabilities: incoming.capabilities,
        ));
        item.existing == null ? projectsAdded++ : projectsUpdated++;
      }
    } on TransferFailure {
      rethrow;
    } catch (_) {
      throw const TransferFailure(TransferFailureKind.storage);
    }
    return TransferResult(
      serversAdded: serversAdded,
      serversUpdated: serversUpdated,
      projectsAdded: projectsAdded,
      projectsUpdated: projectsUpdated,
      hostsTrusted: hostsTrusted,
      hostConflicts: hostConflicts,
    );
  }

  /// Leaves [package] in `~/.agentdeck/transfer` on the connected server
  /// (directory 0700, file 0600), replacing earlier packages. The code never
  /// goes to the server.
  Future<String> leaveOnServer(String package) async {
    final stamp = _clock()
        .toUtc()
        .toIso8601String()
        .replaceAll(RegExp(r'[-:]'), '')
        .split('.')
        .first;
    final name = 'agentdeck-${stamp}Z-${_randomId().substring(0, 8)}.txt';
    final result =
        await _remote((connection) => connection.runRemoteCommandWithInput([
              'sh',
              '-c',
              r'umask 077 && mkdir -p "$HOME/.agentdeck/transfer" && '
                  r'rm -f "$HOME/.agentdeck/transfer"/agentdeck-*.txt && '
                  r'cat > "$HOME/.agentdeck/transfer/$1"',
              'agentdeck-transfer',
              name,
            ], utf8.encode(package), timeout: const Duration(seconds: 20)));
    if (result.exitCode != 0) {
      throw const TransferFailure(TransferFailureKind.serverFailed);
    }
    return name;
  }

  /// Newest package waiting on the connected server, or null.
  Future<String?> newestOnServer() async {
    final result = await _remote((connection) => connection.runRemoteCommand([
          'sh',
          '-c',
          r'ls -1 "$HOME/.agentdeck/transfer" 2>/dev/null || true',
        ]));
    if (result.exitCode != 0) {
      throw const TransferFailure(TransferFailureKind.serverFailed);
    }
    final names = result.stdout
        .split('\n')
        .map((line) => line.trim())
        .where(transferMailboxName.hasMatch)
        .toList()
      ..sort();
    return names.isEmpty ? null : names.last;
  }

  Future<String> readFromServer(String name) async {
    if (!transferMailboxName.hasMatch(name)) {
      throw const TransferFailure(TransferFailureKind.notFound);
    }
    final result = await _remote((connection) => connection.runRemoteCommand([
          'sh',
          '-c',
          r'cat "$HOME/.agentdeck/transfer/$1"',
          'agentdeck-transfer',
          name,
        ]));
    if (result.exitCode != 0 || result.stdout.trim().isEmpty) {
      throw const TransferFailure(TransferFailureKind.notFound);
    }
    return result.stdout.trim();
  }

  /// Deletes an imported package from the server.
  Future<void> removeFromServer(String name) async {
    if (!transferMailboxName.hasMatch(name)) return;
    await _remote((connection) => connection.runRemoteCommand([
          'sh',
          '-c',
          r'rm -f "$HOME/.agentdeck/transfer/$1"',
          'agentdeck-transfer',
          name,
        ]));
  }

  Future<RemoteCommandResult> _remote(
      Future<RemoteCommandResult> Function(SshConnectionService) run) async {
    final active = connection;
    if (active == null || active.connectedProfileId == null) {
      throw const TransferFailure(TransferFailureKind.noServer);
    }
    try {
      return await run(active);
    } on SshFailure {
      throw const TransferFailure(TransferFailureKind.noServer);
    }
  }
}

// Top-level so the isolate closures capture only their arguments.
Future<String> _seal(String json, String code, TransferKdf kdf) =>
    Isolate.run(() => sealTransfer(json, code, kdf: kdf));

Future<String> _open(String package, String code) =>
    Isolate.run(() => openTransfer(package, code));

bool _samePath(String a, String b) =>
    a.replaceFirst(RegExp(r'/+$'), '') == b.replaceFirst(RegExp(r'/+$'), '');

String _clip(String text, int max) {
  final trimmed = text.trim();
  return trimmed.length <= max ? trimmed : trimmed.substring(0, max);
}

String _randomId() {
  final random = Random.secure();
  return List.generate(
      16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}
