import 'dart:async';

import 'package:den/den.dart';
import 'package:den/src/tui/long_column.dart';
import 'package:nocterm/nocterm.dart' show BuildContext, Offset, RenderObject, SingleChildRenderObjectComponent, Size;
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
// ignore: implementation_imports
import 'package:nocterm/src/framework/terminal_canvas.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

/// The messages of a call to [tool] with its result.
List<Map<String, Object?>> call(String path, String content, {String tool = 'read', bool isError = false}) => [
  {
    'type': 'tool_call',
    'id': path,
    'name': tool,
    'input': {'path': path},
  },
  {'type': 'tool_result', 'id': path, 'content': content, 'is_error': isError},
];

/// Shows [messages] with all blocks open, then runs [check]. `send` shows one more message.
Future<void> show(
  List<Map<String, Object?>> messages,
  FutureOr<void> Function(NoctermTester tester, Future<void> Function(Map<String, Object?>) send) check, {
  Size size = const Size(80, 50),
}) async {
  final core = await Harness.create().core();
  final stream = StreamController<Map<String, Object?>>.broadcast(sync: true);
  await testNocterm('blocks', size: size, (tester) async {
    await tester.pumpComponent(DenTui(messages: stream.stream, send: (_) {}, info: core.info));
    Future<void> send(Map<String, Object?> message) async {
      stream.add(message);
      await tester.pump();
    }

    for (final message in messages) {
      await send(message);
    }
    await tester.sendKeyEvent(const KeyboardEvent(logicalKey: LogicalKey.keyO, modifiers: ModifierKeys(ctrl: true)));
    await tester.pump();
    await check(tester, send);
  });
}

void main() {
  group('the output of a tool', () {
    test('a long line wraps under its start', () async {
      await show(call('a.md', '${'word ' * 14}end'), (tester, _) {
        expect(tester.terminalState.findText('end').single.x, 6);
      });
    });
  });

  test('a long column draws only the rows on the screen', () async {
    await testNocterm('long', size: const Size(20, 5), (tester) async {
      final drawn = <int>[];
      await tester.pumpComponent(LongColumn(children: [for (var i = 0; i < 50; i++) _Row(() => drawn.add(i))]));
      expect(drawn, [0, 1, 2, 3, 4]);
    });
  });
}

/// A row that tells when it is drawn.
class _Row extends SingleChildRenderObjectComponent {
  const _Row(this.onPaint);
  final void Function() onPaint;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderRow(onPaint);
}

class _RenderRow extends RenderObject {
  _RenderRow(this.onPaint);
  final void Function() onPaint;

  @override
  void performLayout() => size = constraints.constrain(const Size(1, 1));

  @override
  void paint(TerminalCanvas canvas, Offset offset) {
    super.paint(canvas, offset);
    onPaint();
  }
}
