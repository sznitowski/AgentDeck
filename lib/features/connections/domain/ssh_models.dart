import '../../../core/domain/profiles.dart';
import '../../../core/domain/remote_contracts.dart';
import '../../files/domain/remote_file_models.dart';

enum SshFailureKind {
  invalidProfile,
  missingCredential,
  secureStorageUnavailable,
  hostUnknown,
  hostMismatch,
  hostRevoked,
  authentication,
  dns,
  timeout,
  refused,
  network,
  protocol,
  unsupportedAlgorithm,
  closed,
  cancelled,

  /// The stored private key could not be used; see [SshFailure.keyIssue].
  privateKey,

  /// The peer did not complete the SSH version or algorithm exchange.
  handshake,
}

/// Why a private key was rejected locally, before any authentication attempt.
enum PrivateKeyIssue {
  /// An `ssh-…` / `.pub` public key was pasted instead of the private key.
  publicKey,

  /// The text has no `-----BEGIN … PRIVATE KEY-----` block.
  notPrivateKey,

  /// The block is truncated, mismatched or its content is damaged.
  incomplete,

  /// A real private key in a format the SSH library cannot read.
  unsupported,

  /// The key is encrypted and no passphrase was provided.
  passphraseRequired,

  /// The provided passphrase does not decrypt the key.
  passphraseIncorrect,

  /// A passphrase was entered for a key that is not encrypted.
  passphraseNotNeeded,
}

class SshFailure implements Exception {
  const SshFailure(this.kind, {this.expected, this.received, this.keyIssue});
  final SshFailureKind kind;
  final HostIdentity? expected;
  final HostIdentity? received;
  final PrivateKeyIssue? keyIssue;
}

class HostIdentity {
  HostIdentity(String algorithm, String fingerprint)
      : algorithm = algorithm.trim(),
        fingerprint = fingerprint.trim() {
    if (this.algorithm.isEmpty ||
        !RegExp(r'^SHA256:[A-Za-z0-9+/]{43}$').hasMatch(this.fingerprint)) {
      throw const FormatException('Invalid SSH host fingerprint');
    }
  }

  final String algorithm;
  final String fingerprint;

  bool sameAs(HostIdentity other) =>
      algorithm == other.algorithm && fingerprint == other.fingerprint;
}

class KnownHost {
  const KnownHost({
    required this.hostname,
    required this.port,
    required this.identity,
    required this.firstSeenAt,
    required this.lastSeenAt,
    this.revoked = false,
  });

  final String hostname;
  final int port;
  final HostIdentity identity;
  final DateTime firstSeenAt;
  final DateTime lastSeenAt;
  final bool revoked;
}

abstract interface class KnownHostRepository {
  Future<KnownHost?> find(String hostname, int port);
  Future<void> trust(KnownHost host);
  Future<void> revoke(String hostname, int port);
  Future<void> replace(KnownHost host);
  Future<void> delete(String hostname, int port);
  Future<void> markSeen(String hostname, int port, DateTime at);
}

typedef HostApproval = Future<bool> Function(
    ServerProfile profile, HostIdentity identity);

class HostTrustService {
  HostTrustService(this.repository, {DateTime Function()? clock})
      : _clock = clock ?? DateTime.now;

  final KnownHostRepository repository;
  final DateTime Function() _clock;

  Future<void> verify(ServerProfile profile, HostIdentity candidate,
      {HostApproval? approve}) async {
    final host = profile.host.trim().toLowerCase();
    final known = await repository.find(host, profile.port);
    if (known?.revoked == true) {
      throw SshFailure(SshFailureKind.hostRevoked,
          expected: known!.identity, received: candidate);
    }
    if (known == null) {
      if (approve == null || !await approve(profile, candidate)) {
        throw SshFailure(SshFailureKind.hostUnknown, received: candidate);
      }
      final now = _clock();
      await repository.trust(KnownHost(
        hostname: host,
        port: profile.port,
        identity: candidate,
        firstSeenAt: now,
        lastSeenAt: now,
      ));
      return;
    }
    if (!known.identity.sameAs(candidate)) {
      throw SshFailure(SshFailureKind.hostMismatch,
          expected: known.identity, received: candidate);
    }
    await repository.markSeen(host, profile.port, _clock());
  }
}

class SshCredential {
  const SshCredential.password(this.secret)
      : method = SshAuthenticationMethod.password,
        passphrase = null;
  const SshCredential.privateKey(this.secret, {this.passphrase})
      : method = SshAuthenticationMethod.privateKey;

  final SshAuthenticationMethod method;
  final String secret;
  final String? passphrase;
}

class SshTimeouts {
  const SshTimeouts({
    this.tcp = const Duration(seconds: 10),
    this.handshake = const Duration(seconds: 15),
    this.authentication = const Duration(seconds: 15),
  });

  final Duration tcp;
  final Duration handshake;
  final Duration authentication;

  bool get valid =>
      tcp > Duration.zero &&
      handshake > Duration.zero &&
      authentication > Duration.zero;
}

class ReconnectPolicy {
  const ReconnectPolicy({
    this.enabled = false,
    this.maxAttempts = 2,
    this.delay = const Duration(seconds: 2),
  });

  final bool enabled;
  final int maxAttempts;
  final Duration delay;

  bool get valid =>
      maxAttempts >= (enabled ? 1 : 0) &&
      maxAttempts <= 5 &&
      delay >= Duration.zero;
}

abstract interface class SshTransportHandle {
  Future<void> get done;
  Future<void> close();
}

abstract interface class SshTerminalTransportHandle extends SshTransportHandle {
  Future<TerminalSession> openTerminal(int columns, int rows);
}

class RemoteCommandResult {
  const RemoteCommandResult(this.exitCode, this.stdout, this.stderr);
  final int exitCode;
  final String stdout;
  final String stderr;
}

abstract interface class SshTmuxTransportHandle
    extends SshTerminalTransportHandle {
  Future<RemoteCommandResult> run(List<String> arguments,
      {Duration timeout = const Duration(seconds: 10)});
  Future<TerminalSession> attachTmux(String name, int columns, int rows);
}

/// Fixed assistant request sent over stdin, without text in the SSH command.
abstract interface class SshAssistantTransportHandle
    extends SshTransportHandle {
  Future<RemoteCommandResult> askAssistant(String payload);
}

/// Largest stdin accepted by [SshInputTransportHandle.runWithInput].
const maxRemoteInputBytes = 64000;

/// A command that reads free text from stdin, so the text never travels in
/// the SSH command line. Stdin is closed (EOF) after [input] is written.
abstract interface class SshInputTransportHandle extends SshTransportHandle {
  Future<RemoteCommandResult> runWithInput(
      List<String> arguments, List<int> input,
      {Duration timeout = const Duration(seconds: 10)});
}

abstract interface class SshSftpTransportHandle extends SshTmuxTransportHandle {
  Future<RemoteFileSystem> openSftp();
}

abstract interface class SshTransport {
  Future<SshTransportHandle> open(
    ServerProfile profile,
    SshCredential credential,
    Future<bool> Function(String algorithm, String fingerprint) verifyHostKey,
    SshTimeouts timeouts,
  );
}
