import 'package:agentdeck/features/terminal/terminal_output_filter.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:xterm/core.dart';

const _underlineOrFaint = CellFlags.underline | CellFlags.faint;

void main() {
  test(
      'xterm 4.0.0 reads ESC[>4;2m as underline and faint, the reason for the '
      'filter', () {
    final terminal = Terminal()..write('\x1b[>4;2mhi');
    final attributes = terminal.buffer.lines[0].getAttributes(0);
    expect(attributes & CellFlags.underline, isNot(0));
    expect(attributes & CellFlags.faint, isNot(0));
  });

  test('filtered Claude Code output leaves later text plain', () {
    final terminal = Terminal();
    final filter = TerminalOutputFilter();
    terminal.write(filter.filter('\x1b[>4;2mhi\x1b[>4m there'));
    final line = terminal.buffer.lines[0];
    expect(line.getText().trimRight(), 'hi there');
    for (var x = 0; x < 'hi there'.length; x++) {
      expect(line.getAttributes(x) & _underlineOrFaint, 0, reason: 'cell $x');
    }
  });

  test('drops private-prefix sequences ending in m and keeps the rest', () {
    final filter = TerminalOutputFilter();
    expect(filter.filter('a\x1b[>4;2mb\x1b[>4mc\x1b[?4md\x1b[<1me\x1b[=1mf'),
        'abcdef');
    const kept = '\x1b[4mu\x1b[24m\x1b[1;31mr\x1b[0m\x1b[?25h\x1b[>0q\x1b[?u'
        '\x1b]8;id=1;https://example.com\x07link\x1b]8;;\x07';
    expect(filter.filter(kept), kept);
  });

  test('joins a sequence split between chunks', () {
    final filter = TerminalOutputFilter();
    expect(filter.filter('abc\x1b[>4'), 'abc');
    expect(filter.filter(';2mdef'), 'def');
    expect(filter.filter('x\x1b'), 'x');
    expect(filter.filter('[31mred'), '\x1b[31mred');
    expect(filter.filter('y\x1b[3'), 'y');
    expect(filter.filter('1mz'), '\x1b[31mz');
  });
}
