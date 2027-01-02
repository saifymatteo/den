import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/acp_client.dart';
import 'support/harness.dart';

/// The option [id] in [answer], which has the `configOptions` of a chat.
Map<String, Object?> _option(Map<String, Object?> answer, String id) =>
    (answer['configOptions']! as List).cast<Map<String, Object?>>().singleWhere((o) => o['id'] == id);

List<Object?> _values(Map<String, Object?> option) => [for (final o in option['options']! as List) (o as Map)['value']];

void main() {
  late Harness h;
  // With the file `go`, the provider `late` answers at once.
  setUp(() => h = Harness.create()..file('go', ''));

  /// Two providers that reply with what they got. `late` gives its models only when the file `go` is there.
  String providers() => h.extension(
    'providers',
    '''
    local function reply(request, emit)
      while request.messages[#request.messages].content[1].text:find("wait") and not pcall(den.fs.read, den.cwd() .. "/end") do
        den.sleep(20)
      end
      emit({ type = "text", text = tostring(request.model) .. " " .. tostring(request.level or request.thinking) })
      emit({ type = "usage", input = 300, output = 20, cache_read = 0, cache_write = 0 })
    end
    den.provider({ name = "fast", context_window = 1000, stream = reply, models = function()
      return { { id = "one", name = "Number One", context_window = 2000 }, { id = "two" } }
    end })
    den.provider({ name = "late", context_window = 1000, stream = reply, models = function()
      while not pcall(den.fs.read, den.cwd() .. "/go") do den.sleep(20) end
      return { { id = "three" } }
    end })
  ''',
    capabilities: ['fs'],
  );

  List<String> args([List<String> more = const ['--provider', 'fast', '--model', 'one']]) => [
    ...['-e', providers(), '--disable', 'claude-code', '--disable', 'http-providers', '--disable', 'echo'],
    ...more,
  ];

  Future<Map<String, Object?>> open(AcpClient editor) =>
      editor.request('session/new', {'cwd': h.workDir, 'mcpServers': <Object?>[]});

  Future<Map<String, Object?>> set(AcpClient editor, Object? chat, String id, Object? value) =>
      editor.request('session/set_config_option', {'sessionId': chat, 'configId': id, 'value': value});

  /// Waits until the editor has the option [id] in a form that [holds].
  Future<Map<String, Object?>> shown(AcpClient editor, String id, bool Function(Map<String, Object?>) holds) async {
    while (true) {
      for (final (_, update) in editor.updates.reversed) {
        if (update['sessionUpdate'] != 'config_option_update') continue;
        final option = _option(update, id);
        if (holds(option)) return option;
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  List<Map<String, Object?>> logged(Object? chat) => [
    for (final line in File('${h.dataDir}/sessions/$chat.jsonl').readAsLinesSync())
      if (jsonDecode(line) case {'type': 'model', 'data': final Map<String, Object?> data}) data,
  ];

  test('a new chat shows the model and the level that den starts on', () async {
    final settings = File('${h.dataDir}/settings.json')..createSync(recursive: true);
    settings.writeAsStringSync('{"options": {"den": {"model": "fast/two", "level": "high"}}}');
    final editor = await AcpClient.ready(h, args: args([]));

    final answer = await open(editor);

    final model = _option(answer, 'model');
    expect((model['type'], model['category'], model['currentValue']), ('select', 'model', 'fast/two'));
    expect(_values(model), contains('fast/two'));
    final level = _option(answer, 'level');
    expect((level['type'], level['category'], level['currentValue']), ('select', 'thought_level', 'high'));
    expect(_values(level), ['off', 'minimal', 'low', 'medium', 'high', 'xhigh']);
  });

  test('a new chat has the models of all providers, so an editor can set the one it remembers', () async {
    final editor = await AcpClient.ready(h, args: args());

    final answer = await open(editor);

    expect(_option(answer, 'model')['options'], [
      {'value': 'fast/one', 'name': 'Number One', 'description': 'fast · 2k'},
      {'value': 'fast/two', 'name': 'two', 'description': 'fast'},
      {'value': 'late/three', 'name': 'three', 'description': 'late'},
    ]);
  });

  test('a provider that hangs does not hold the chat back, and its models join the list later', () async {
    final go = File('${h.workDir}/go')..deleteSync();
    final editor = await AcpClient.ready(h, args: args());

    final answer = await open(editor).timeout(const Duration(seconds: 10));

    expect(_values(_option(answer, 'model')), ['fast/one', 'fast/two']);
    go.writeAsStringSync('');
    final all = await shown(editor, 'model', (o) => _values(o).contains('late/three'));
    expect(_values(all), ['fast/one', 'fast/two', 'late/three']);
  });

  test('a choice counts from the next turn, and the log has it', () async {
    final editor = await AcpClient.ready(h, args: args());
    final chat = (await open(editor))['sessionId']! as String;

    final model = await set(editor, chat, 'model', 'fast/two');
    final level = await set(editor, chat, 'level', 'low');

    expect(_option(model, 'model')['currentValue'], 'fast/two');
    expect((_option(level, 'model')['currentValue'], _option(level, 'level')['currentValue']), ('fast/two', 'low'));
    await editor.prompt(chat, 'x');
    expect(editor.chunks(chat, 'agent_message_chunk').single, startsWith('two '));
    expect(logged(chat).last, allOf(containsPair('model', 'two'), containsPair('level', 'low')));
  });

  test('a choice during a turn shows at once and never jumps back', () async {
    final editor = await AcpClient.ready(h, args: args());
    final chat = (await open(editor))['sessionId']! as String;
    final running = editor.prompt(chat, 'wait');
    final before = editor.updates.length;

    await set(editor, chat, 'model', 'fast/two');
    final answer = await set(editor, chat, 'level', 'low');

    expect((_option(answer, 'model')['currentValue'], _option(answer, 'level')['currentValue']), ('fast/two', 'low'));
    h.file('end', '');
    await running;
    await editor.prompt(chat, 'x');
    expect(editor.chunks(chat, 'agent_message_chunk'), [startsWith('one '), startsWith('two ')]);
    for (final (_, update) in editor.updates.skip(before)) {
      if (update['sessionUpdate'] != 'config_option_update') continue;
      expect(_option(update, 'model')['currentValue'], 'fast/two');
      expect(_option(update, 'level')['currentValue'], 'low');
    }
  });

  test('of several choices during a turn, the last one shows all the time', () async {
    final editor = await AcpClient.ready(h, args: args());
    final chat = (await open(editor))['sessionId']! as String;
    final running = editor.prompt(chat, 'wait');
    for (final (id, value) in [
      ('model', 'fast/two'),
      ('level', 'low'),
      ('model', 'fast/one'),
      ('level', 'medium'),
      ('model', 'fast/two'),
    ]) {
      await set(editor, chat, id, value);
    }
    final before = editor.updates.length;

    h.file('end', '');
    await running;
    await editor.prompt(chat, 'x');

    for (final (_, update) in editor.updates.skip(before)) {
      if (update['sessionUpdate'] != 'config_option_update') continue;
      expect(_option(update, 'model')['currentValue'], 'fast/two');
      expect(_option(update, 'level')['currentValue'], 'medium');
    }
    expect(logged(chat).last, allOf(containsPair('model', 'two'), containsPair('level', 'medium')));
  });

  test('a model that no provider lists stays in the list after another choice', () async {
    final editor = await AcpClient.ready(h, args: args(['--provider', 'fast', '--model', 'custom']));
    final chat = (await open(editor))['sessionId'];

    await set(editor, chat, 'model', 'fast/two');
    final back = await set(editor, chat, 'model', 'fast/custom');

    expect(_option(back, 'model')['currentValue'], 'fast/custom');
  });

  test('the default of a provider stays in the list after another choice', () async {
    final editor = await AcpClient.ready(h, args: args(['--provider', 'fast']));
    final answer = await open(editor);
    expect(_option(answer, 'model')['currentValue'], 'fast');

    await set(editor, answer['sessionId'], 'model', 'fast/two');
    final back = await set(editor, answer['sessionId'], 'model', 'fast');

    expect(_option(back, 'model')['currentValue'], 'fast');
  });

  test('a provider with an empty list is not gone', () async {
    final empty = h.extension('empty', '''
      den.provider({ name = "empty", context_window = 1000, stream = function() end, models = function() return den.json.decode("[]") end })
    ''');
    final editor = await AcpClient.ready(h, args: args(['-e', empty, '--provider', 'empty', '--model', 'custom']));
    final answer = await open(editor);
    expect(_values(_option(answer, 'model')), containsAll(['empty', 'empty/custom']));

    await set(editor, answer['sessionId'], 'model', 'fast/two');
    final back = await set(editor, answer['sessionId'], 'model', 'empty/custom');

    expect(_option(back, 'model')['currentValue'], 'empty/custom');
  });

  test('a model that den sets itself shows in the editor', () async {
    h.script([
      {
        'text': 'Hi.',
        'usage': {'input': 10, 'model': 'echo-9'},
      },
    ]);
    final editor = await AcpClient.ready(h);
    final answer = await open(editor);
    expect(_option(answer, 'model')['currentValue'], 'echo');

    await editor.prompt(answer['sessionId']! as String, 'x');

    final now = await shown(editor, 'model', (o) => o['currentValue'] == 'echo/echo-9');
    expect(_values(now), contains('echo/echo-9'));
  });

  test('without a provider, the user can choose a model in the editor', () async {
    final editor = await AcpClient.ready(h, args: args([]));
    final answer = await open(editor);
    final chat = answer['sessionId']! as String;
    final none = _option(answer, 'model');
    expect(_values(none), containsAll([none['currentValue'], 'fast/one']));

    await set(editor, chat, 'model', 'fast/one');

    expect(await editor.prompt(chat, 'x'), 'end_turn');
  });

  test('a wrong option or value gives an error and changes nothing', () async {
    final editor = await AcpClient.ready(h, args: args());
    final chat = (await open(editor))['sessionId'];
    Matcher wrong(String text) => throwsA(
      isA<AcpError>().having((e) => e.code, 'code', -32602).having((e) => e.message, 'message', contains(text)),
    );

    await expectLater(set(editor, chat, 'color', 'red'), wrong('color'));
    await expectLater(set(editor, chat, 'model', 'fast/none'), wrong('fast/none'));
    await expectLater(set(editor, chat, 'level', 'huge'), wrong('huge'));
    await expectLater(set(editor, chat, 'level', true), wrong('value'));

    final answer = await set(editor, chat, 'level', 'low');
    expect(_option(answer, 'model')['currentValue'], 'fast/one');
  });

  test('the use of the context shows after each reply', () async {
    final editor = await AcpClient.ready(h, args: args(['--provider', 'fast', '--model', 'two']));
    final chat = await editor.open(h.workDir);
    await set(editor, chat, 'model', 'fast/one');

    await editor.prompt(chat, 'x');

    final usage = editor.updatesOf(chat, 'usage_update').last;
    expect((usage['used'], usage['size']), (320, 2000));
  });

  test('a new chat knows the context size that the list gives', () async {
    final editor = await AcpClient.ready(h, args: args());
    final chat = await editor.open(h.workDir);

    await editor.prompt(chat, 'x');

    // `one` has 2000 in the list; the provider says 1000 for a model that it does not know.
    expect(editor.updatesOf(chat, 'usage_update').last['size'], 2000);
  });

  test('the name of the session becomes the title of the chat', () async {
    final names = h.extension('names', '''
      den.on("stop", function() den.name("A good name") end)
    ''');
    final editor = await AcpClient.ready(h, args: args(['-e', names, '--provider', 'fast', '--model', 'one']));
    final chat = await editor.open(h.workDir);
    final titled = editor.nextUpdate('session_info_update');

    await editor.prompt(chat, 'x');

    expect((await titled)['title'], 'A good name');
  });
}
