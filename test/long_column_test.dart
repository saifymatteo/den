import 'package:den/src/tui/long_column.dart';
import 'package:nocterm/nocterm.dart';
import 'package:test/test.dart';

void main() {
  test('text that the mouse marks in a LongColumn asks for a frame each time', () async {
    await testNocterm('long column', (tester) async {
      await tester.pumpComponent(
        const Padding(
          padding: EdgeInsets.all(1),
          child: LongColumn(
            children: [
              LongColumn(children: [Text('alpha beta')]),
            ],
          ),
        ),
      );
      late RenderObject root;
      void findRoot(Element element) =>
          element is RenderObjectElement ? root = element.renderObject : element.visitChildren(findRoot);
      findRoot(NoctermBinding.instance.rootElement!);
      late Selectable text;
      void findText(RenderObject node) => node is Selectable ? text = node : node.visitChildren(findText);
      findText(root);

      // `pump` always draws. In a terminal, Nocterm skips the frame while the root needs no paint.
      for (var end = 1; end <= 3; end++) {
        await tester.pump();
        expect(root.needsPaint, isFalse);
        text.setSelectionRange(0, end);
        expect(root.needsPaint, isTrue, reason: 'mark $end');
      }
    });
  });
}
