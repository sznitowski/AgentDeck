import '../../connections/application/ssh_connection_service.dart';
import '../../connections/domain/ssh_models.dart';
import '../../tmux/domain/tmux_models.dart';

/// A folder in the server's `~/repos`.
class RemoteRepository {
  const RemoteRepository({required this.path, this.remoteUrl});

  final String path;

  /// `origin` URL without credentials, if the folder is a Git checkout.
  final String? remoteUrl;

  String get name => path.split('/').where((part) => part.isNotEmpty).last;
}

/// Lists each folder in `~/repos` with its `origin` URL, one per line,
/// separated by a tab.
const repoScanScript = r'for d in "$HOME"/repos/*/; do '
    r'[ -d "$d" ] || continue; d=${d%/}; '
    r'u=$(git -C "$d" remote get-url origin 2>/dev/null); '
    r'printf "%s\t%s\n" "$d" "$u"; done';

/// Removes user names and passwords from HTTP(S) URLs, and turns per-key SSH
/// host aliases such as `github.com-forja-back` back into `github.com`.
String? cleanRepositoryUrl(String raw) {
  final url = raw.trim();
  if (url.isEmpty || url.contains(RegExp(r'[\x00-\x1f\x7f\s]'))) return null;
  final http = RegExp(r'^(https?://)[^/@]*@(.*)$').firstMatch(url);
  if (http != null) return '${http[1]}${http[2]}';
  final alias =
      RegExp(r'^git@(github\.com|gitlab\.com|bitbucket\.org)-[^:]+:(.+)$')
          .firstMatch(url);
  if (alias != null) return 'git@${alias[1]}:${alias[2]}';
  return url;
}

/// Parses [repoScanScript]'s output; paths that are not plain absolute paths
/// are skipped.
List<RemoteRepository> parseRepoScan(String output) {
  final found = <RemoteRepository>[];
  for (final line in output.split('\n')) {
    if (line.trim().isEmpty) continue;
    final tab = line.indexOf('\t');
    final path = (tab < 0 ? line : line.substring(0, tab)).trim();
    if (!validWorkingDirectory(path)) continue;
    final url = tab < 0 ? null : cleanRepositoryUrl(line.substring(tab + 1));
    found.add(RemoteRepository(path: path, remoteUrl: url));
  }
  found.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return found;
}

/// Reads `~/repos` on the connected server [serverId].
Future<List<RemoteRepository>> scanRemoteRepositories(
    SshConnectionService connection, String serverId) async {
  if (connection.connectedProfileId != serverId) {
    throw const SshFailure(SshFailureKind.closed);
  }
  final result = await connection.runRemoteCommand(['sh', '-c', repoScanScript],
      timeout: const Duration(seconds: 15));
  if (result.exitCode != 0) throw const SshFailure(SshFailureKind.protocol);
  return parseRepoScan(result.stdout);
}
