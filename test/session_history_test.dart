import 'dart:convert';

import 'package:den/den.dart';
import 'package:test/test.dart';

import 'resume_command_test.dart' show prompt;
import 'support/harness.dart';

/// Runs `/history` and returns the conversation that it gives.
Future<List<Object?>> _history(Core core) async {
  final end = core.messages.firstWhere((m) => m['type'] == 'command_end' && m['name'] == 'history');
  core.send({'type': 'command', 'name': 'history'});
  return jsonDecode((await end)['text'] as String) as List<Object?>;
}

Map<String, Object?> _message(String role, String text) => {
  'role': role,
  'content': [
    {'type': 'text', 'text': text},
  ],
};

void main() {
  test('den.session.history gives the conversation of the open session, as before_compact gets it', () async {
    final h = Harness.create(context: false)
      ..script([
        {
          'text': 'I look.',
          'tool_calls': [
            {
              'id': '1',
              'name': 'weather',
              'input': {'city': 'Oslo'},
            },
          ],
        },
        {'text': 'It snows.'},
        {'text': 'No.'},
      ]);
    final ext = h.extension('history', '''
      den.tool({ name = "weather", run = function(input) return "Snow in " .. input.city end })
      den.command("history", function()
        local history = den.session.history()
        return #history == 0 and "[]" or den.json.encode(history)
      end)
      den.on("before_compact", function(event)
        den.ui.status("compact", den.json.encode(event.messages))
        return { summary = "It snows in Oslo.", keep = #event.messages + 1 }
      end)
    ''');
    final core = await h.core(extensions: [ext]);
    expect(await _history(core), isEmpty);

    await prompt(core, 'How is Oslo?');
    await prompt(core, 'Is it warm?');
    final history = await _history(core);

    expect(
      [for (final m in history.cast<Map>()) m['role']],
      ['user', 'assistant', 'tool', 'assistant', 'user', 'assistant'],
    );
    expect((history[2] as Map)['content'], [
      {'type': 'tool_result', 'id': '1', 'content': 'Snow in Oslo', 'is_error': false},
    ]);
    expect(history.last, _message('assistant', 'No.'));

    final compact = core.messages.firstWhere((m) => m['type'] == 'status');
    core.send({'type': 'command', 'name': 'compact'});
    expect(jsonDecode((await compact)['text'] as String), history);
    expect(await _history(core), [_message('user', 'Summary of the earlier conversation:\n\nIt snows in Oslo.')]);

    core.send({'type': 'command', 'name': 'new'});
    expect(await _history(core), isEmpty);
  });
}
