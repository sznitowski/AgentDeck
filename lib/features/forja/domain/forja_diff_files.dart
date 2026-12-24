import '../../../core/domain/git.dart';
import '../../git/domain/git_parsers.dart';

/// The files of a diff that covers a whole task.
List<GitDiff> parseForjaDiff(String diff) {
  final files = <GitDiff>[];
  // Content lines start with a space, + or -, so this only matches headers.
  for (final part in diff.split(RegExp('^(?=diff --git )', multiLine: true))) {
    if (!part.startsWith('diff --git ')) continue;
    files.add(GitDiffParser.parse(part, filePath: _path(part), maxLines: 2000));
  }
  return files;
}

String _path(String part) {
  final header = part.split(RegExp('^@@ ', multiLine: true)).first;
  String? after(String prefix) {
    for (final line in header.split('\n')) {
      if (line.startsWith(prefix)) {
        return line.substring(prefix.length).replaceAll('"', '').trim();
      }
    }
    return null;
  }

  return after('+++ b/') ??
      after('+++ "b/') ??
      after('rename to ') ??
      after('--- a/') ??
      after('--- "a/') ??
      header
          .split('\n')
          .first
          .replaceFirst(RegExp(r'^diff --git .* "?b/'), '')
          .replaceAll('"', '');
}
