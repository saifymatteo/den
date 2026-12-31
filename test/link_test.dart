import 'package:den/src/tui/link.dart';
import 'package:den/src/tui/markdown.dart';
import 'package:nocterm/nocterm.dart' show Color, Size, TextStyle;
import 'package:nocterm/nocterm_test.dart';
import 'package:test/test.dart';

/// Shows [text] in a terminal of 30 columns that [opens] links.
Future<void> show(String text, bool opens, void Function(TerminalState state) check) =>
    testNocterm('link', size: const Size(30, 10), (tester) async {
      await tester.pumpComponent(LinkScope(opens: opens, child: Markdown(text)));
      check(tester.terminalState);
    });

/// What a click on the cell at [x], [y] opens.
String? targetAt(TerminalState state, int x, int y) => switch (state.getCellAt(x, y)!.style.color) {
  LinkColor(:final target) => target,
  _ => null,
};

void main() {
  const url = 'https://github.com/caioax/lyne-dots/pull/36';

  test('a link shows only its text, and each part of it opens the whole URL', () async {
    await show('See [the `PR` that **sends** files to a phone]($url).', true, (state) {
      expect(state, isNot(containsText('https')));
      for (final word in ['the', 'PR', 'sends', 'phone']) {
        final at = state.findText(word).single;
        expect(targetAt(state, at.x, at.y), url, reason: word);
      }
      expect(state.findText('phone').single.y, 1, reason: 'the link wraps');
      expect(targetAt(state, 0, 0), isNull);
    });
  });

  test('where the terminal may not open links the URL shows too, and all of its lines open it', () async {
    await show('[PR]($url)', false, (state) {
      expect(state, containsText('PR (https'));
      final end = state.findText('36)').single;
      expect(end.y, greaterThan(0), reason: 'the URL wraps');
      expect(targetAt(state, end.x, end.y), url);
    });
  });

  test('a bare URL that wraps opens as a whole', () async {
    await show(url, true, (state) {
      final end = state.findText('36').single;
      expect(end.y, 1);
      expect(targetAt(state, end.x, end.y), url);
    });
  });

  test('the target of a link that no terminal can open always shows', () async {
    await show('[file](lib/a.dart)', true, (state) {
      expect(state, containsText('file (lib/a.dart)'));
      expect(targetAt(state, 0, 0), isNull);
    });
  });

  test('a link ends where its text ends, and cannot carry control codes', () {
    final color = LinkColor(const Color(0x7fa8b8), 'https://a.b');
    final frame = '${TextStyle(color: color).toAnsi()}text${TextStyle.reset} after';
    expect(closeLinks(frame), contains(RegExp('\x1b]8;id=[0-9a-f]+;https://a.b\x1b\\\\text\x1b]8;;\x1b\\\\')));
    expect(closeLinks('plain${TextStyle.reset}'), 'plain${TextStyle.reset}');
    expect(linkTarget('https://a.b/\x1b]0;x\x07é'), 'https://a.b/%1B]0;x%07%C3%A9');
    expect(linkTarget('javascript:x'), isNull);
  });

  test('only a terminal that is known to open links hides the URL', () {
    expect(opensLinks({'TERM_PROGRAM': 'ghostty', 'TERM': 'xterm-256color'}), isTrue);
    expect(opensLinks({'TERM_PROGRAM': 'iTerm.app'}), isTrue);
    expect(opensLinks({'TERM_PROGRAM': 'ghostty', 'TMUX': '/tmp/tmux'}), isFalse);
    expect(opensLinks({'TERM': 'xterm-256color'}), isFalse);
  });
}
