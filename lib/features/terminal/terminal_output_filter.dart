/// Removes the control sequences that xterm 4.0.0 would misread from remote
/// terminal output, before it reaches the xterm terminal.
///
/// xterm's parser ignores the private prefix of a CSI sequence (`<`, `=`, `>`
/// or `?`) and applies every sequence that ends in `m` as Select Graphic
/// Rendition. Claude Code sends `ESC[>4;2m` and `ESC[>4m` to switch xterm's
/// modifyOtherKeys keyboard mode, so xterm turned on underline (4) and faint
/// (2) and left every later character underlined. No standard SGR sequence
/// has a private prefix, so dropping these loses nothing: the program keeps
/// receiving the ordinary keys that xterm sends.
///
/// Output arrives in chunks and a sequence can be split between two of them,
/// so a trailing unfinished escape sequence is held back and joined to the
/// next chunk. xterm itself waits for a complete sequence before acting, so
/// holding it back does not delay anything on screen.
class TerminalOutputFilter {
  static final _privateSgr = RegExp(r'\x1b\[[<=>?][0-9;:]*m');
  static final _unfinishedTail = RegExp(r'\x1b(\[[<=>?]?[0-9;:]*)?$');

  String _pending = '';

  /// Returns [chunk] without the misread sequences, keeping any unfinished
  /// escape sequence at its end for the next call.
  String filter(String chunk) {
    var data = _pending + chunk;
    _pending = '';
    final tail = _unfinishedTail.firstMatch(data);
    if (tail != null) {
      _pending = tail[0]!;
      data = data.substring(0, tail.start);
    }
    return data.replaceAll(_privateSgr, '');
  }
}
