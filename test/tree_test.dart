import 'dart:convert';
import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/tui/tree.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty;
import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';
import 'tui_test.dart' show inputLine, pumpTui;

/// Answers with the texts of the messages it got, `a|b`; a summary request gets `SUMMARY of a|b`.
const _mirror = '''
  den.provider({ name = "mirror", context_window = 100000, stream = function(request, emit)
    local texts = {}
    for i, message in ipairs(request.messages) do texts[i] = message.content[1] and message.content[1].text or "-" end
    if request.purpose == "compact" then texts[#texts] = nil end
    emit({ type = "text", text = (request.purpose == "compact" and "SUMMARY of " or "") .. #texts .. ":" .. texts[#texts] })
  end })
  den.on("branch", function(event) den.ui.status("branch", #event.history .. " messages") end)
  den.on("session_start", function(event) den.ui.status("from", event.forked_from or "none") end)
''';

Future<Core> _core(Harness h) => h.core(extensions: [h.extension('mirror', _mirror)], provider: 'mirror');

Future<(Map<String, Object?>?, Object?)> _send(Core core, Map<String, Object?> message) async {
  Map<String, Object?>? session;
  Object? error;
  final done = core.messages.firstWhere((m) {
    if (m['type'] == 'session') session = m;
    if (m['type'] == 'error') error = m['message'];
    return m['type'] == 'command_end';
  });
  core.send(message);
  await done;
  return (session, error);
}

Future<Map<String, Object?>> _tree(Core core) async {
  final reply = core.messages.firstWhere((m) => m['type'] == 'tree');
  core.send({'type': 'tree'});
  return reply;
}

Future<String> _node(Core core, String text) async =>
    ((await _tree(core))['nodes'] as List).cast<Map>().firstWhere((n) => n['text'] == text)['id'] as String;

List<Object?> _texts(Core core) => [
  for (final m in deriveHistory(core.log.path)) ((m['content'] as List).firstOrNull as Map?)?['text'],
];

void main() {
  group('/fork', () {
    test('goes on in a copy of the whole conversation; the old session stays as it was', () async {
      final h = Harness.create();
      final core = await _core(h);
      await prompt(core, 'one');
      await prompt(core, 'two');
      final (old, before) = (core.log.sessionId, core.log.file.readAsStringSync());

      final (session, error) = await _send(core, {'type': 'command', 'name': 'fork'});

      expect(error, isNull);
      expect(core.log.sessionId, isNot(old));
      expect(session!['name'], 'one (fork)');
      expect((session['status'] as Map)['from'], old);
      expect((session['transcript'] as List).where((e) => (e as Map)['type'] == 'user'), hasLength(2));
      expect((await prompt(core, 'three')).last['text'], '5:three');
      expect(File('${h.dataDir}/sessions/$old.jsonl').readAsStringSync(), before);

      // The file stands alone, and it is the session used last.
      final resumed = await h.core(
        extensions: ['${h.root.path}/ext/mirror'],
        provider: 'mirror',
        resume: core.log.sessionId,
      );
      expect(_texts(resumed), ['one', '1:one', 'two', '3:two', 'three', '5:three']);
      expect((resumed.sessions.single)['id'], old);
    });

    test('a session without a prompt has nothing to fork; a fork of a fork keeps one mark', () async {
      final h = Harness.create();
      final core = await _core(h);
      expect((await _send(core, {'type': 'command', 'name': 'fork'})).$2, contains('no prompt yet'));
      await prompt(core, 'one');
      await _send(core, {'type': 'command', 'name': 'fork'});
      await _send(core, {'type': 'command', 'name': 'fork'});
      expect(core.log.name, 'one (fork)');
    });
  });

  group('/tree', () {
    test('a prompt goes back into the input, and the next one starts a branch; nothing is lost', () async {
      final h = Harness.create();
      final core = await _core(h);
      await prompt(core, 'one');
      await prompt(core, 'two');
      final before = h.logFile.readAsStringSync();

      final (session, _) = await _send(core, {'type': 'tree', 'go': await _node(core, 'two')});
      expect(session!['draft'], 'two');
      expect((session['status'] as Map)['branch'], '2 messages');
      expect(_texts(core), ['one', '1:one']);
      expect((session['meter'] as Map)['used'], lessThan(10));

      expect((await prompt(core, 'other')).last['text'], '3:other');
      expect(h.logFile.readAsStringSync(), startsWith(before), reason: 'the log is only appended to');
      final nodes = ((await _tree(core))['nodes'] as List).cast<Map>();
      expect([for (final n in nodes) n['text']], ['one', '1:one', 'two', '3:two', 'other', '3:other']);
      expect(nodes[4]['parent'], nodes[1]['id']);

      // Back to the end of the first branch, and it is where a resume goes on too.
      final (back, _) = await _send(core, {'type': 'tree', 'go': nodes[3]['id']});
      expect(back!.containsKey('draft'), isFalse);
      expect(_texts(core), ['one', '1:one', 'two', '3:two']);
      expect(deriveHistory(core.log.path), deriveHistory(h.entries));
      expect((await _send(core, {'type': 'tree', 'go': 'nope'})).$2, contains('no entry "nope"'));
    });

    test('a summary of what is left goes to the model', () async {
      final h = Harness.create();
      final core = await _core(h);
      await prompt(core, 'one');
      await prompt(core, 'two');
      await _send(core, {'type': 'tree', 'go': await _node(core, '1:one'), 'summarize': true});
      expect(_texts(core).last, endsWith('other branch:\n\nSUMMARY of 2:3:two'));
      final tree = await _tree(core);
      expect((tree['nodes'] as List).last, containsPair('kind', 'branch'));
      expect(tree['leaf'], ((tree['nodes'] as List).last as Map)['id']);
    });

    test('a call and its result are one step, after which the session can go on', () async {
      final h = Harness.create()
        ..file('a.txt', 'alpha')
        ..script([
          {
            'tool_calls': [
              {
                'id': 'r1',
                'name': 'read',
                'input': {'path': 'a.txt'},
              },
            ],
          },
          {'text': 'Done.'},
        ]);
      final core = await h.core();
      await prompt(core, 'go');
      final nodes = ((await _tree(core))['nodes'] as List).cast<Map>();
      expect([for (final n in nodes) n['kind']], ['prompt', 'tool', 'reply']);
      expect(nodes[1]['tool'], 'read');
      await _send(core, {'type': 'tree', 'go': nodes[1]['id']});
      expect(jsonEncode(deriveHistory(core.log.path)), allOf(contains('alpha'), isNot(contains('interrupted'))));
    });

    test('the rows: one branch stays at the left, the active one comes first', () {
      TreeNode n(String id, String? parent, [String kind = 'prompt']) => (id: id, parent: parent, kind: kind, text: id);
      final nodes = [n('a', null), n('t', 'a', 'tool'), n('b', 't'), n('b2', 'b'), n('c', 't'), n('c2', 'c')];
      List<String> rows(TreeFilter filter, String leaf) => [
        for (final (node, prefix) in treeRows(nodes, leaf, filter).rows) '$prefix${node.id}',
      ];
      expect(rows(TreeFilter.noTools, 'c2'), ['• a', '├─• c', '│ • c2', '└─  b', '    b2']);
      expect(rows(TreeFilter.all, 'b'), ['• a', '• t', '├─• b', '│   b2', '└─  c', '    c2']);
      expect(treeRows(nodes, 't', TreeFilter.noTools).here, 'a');
    });

    test('in the TUI: choose a prompt, then edit it', () async {
      final h = Harness.create();
      final core = await _core(h);
      await prompt(core, 'one');
      await prompt(core, 'two');
      await testNocterm('tree', (tester) async {
        await pumpTui(tester, core);
        final listed = core.messages.firstWhere((m) => m['type'] == 'tree');
        await tester.enterText('/tree');
        await tester.sendEnter();
        await listed;
        await tester.pump();
        expect(tester.terminalState.getText(), matches(RegExp('› • 3:two +← here')));
        await tester.sendArrowUp();
        await tester.sendEnter();
        expect(tester.terminalState, containsText('› Go there'));
        final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
        await tester.sendEnter();
        await done;
        await tester.pump();
        expect(inputLine(tester), 'two');
        expect(tester.terminalState, containsText('1:one'));
        expect(tester.terminalState, isNot(containsText('3:two')));
      });
    });
  });
}
