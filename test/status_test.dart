import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

void main() {
  test('den.ui.status sends status messages; the same id replaces the item', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('memory', '''
      den.on("session_start", function() den.ui.status("memory", "starting") end)
      den.on("before_turn", function()
        den.ui.status("memory", "recalling")
        den.ui.status("memory", "3 memories")
        den.ui.status("bank", "den")
        den.ui.status("bank", nil)
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    // A client that connects after session_start still sees the item.
    expect(core.info['status'], {'memory': 'starting'});

    final seen = await prompt(core, 'hello');

    expect(seen.where((m) => m['type'] == 'status'), [
      {'type': 'status', 'id': 'memory', 'text': 'recalling'},
      {'type': 'status', 'id': 'memory', 'text': '3 memories'},
      {'type': 'status', 'id': 'bank', 'text': 'den'},
      {'type': 'status', 'id': 'bank', 'text': null},
    ]);
    expect(core.info['status'], {'memory': '3 memories'});
  });

  test('turn_end arrives while a slow stop handler is still running', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('slow', '''
      den.on("stop", function() den.sleep(1500); den.ui.status("slow", "done") end)
    ''');
    final core = await h.core(extensions: [ext]);
    final watch = Stopwatch()..start();

    final seen = await prompt(core, 'hello');

    expect(watch.elapsedMilliseconds, lessThan(1000));
    expect(seen.where((m) => m['type'] == 'status'), isEmpty);
  });
}
