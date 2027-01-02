import 'dart:io';

import 'package:test/test.dart';

import 'commands_test.dart' show commands;
import 'core_test.dart' show prompt;
import 'support/harness.dart';

const _systemMirror = r"""
  den.provider({ name = "system", context_window = 100000, stream = function(request, emit)
    emit({ type = "text", text = request.system })
  end })
""";

/// Writes `<dir>/<name>/SKILL.md` under the test root.
void _skill(Harness h, String dir, String name, String text) {
  Directory('${h.root.path}/$dir/$name').createSync(recursive: true);
  File('${h.root.path}/$dir/$name/SKILL.md').writeAsStringSync(text);
}

Future<String> _system(Harness h) async {
  final core = await h.core(extensions: [h.extension('system', _systemMirror)], provider: 'system');
  return (await prompt(core, 'hi')).last['text'] as String;
}

Harness _harness() {
  final h = Harness.create();
  h.vars['HOME'] = '${h.root.path}/home';
  return h;
}

void main() {
  test('the system prompt lists each skill with its description and location', () async {
    final h = _harness();
    _skill(
      h,
      'home/.agents/skills',
      'tdd',
      '---\nname: tdd\ndescription: "Test first: \\"red\\" & green."\n---\nBody.',
    );
    _skill(
      h,
      'work/.agents/skills',
      'pdf',
      '---\nname: pdf\ntags: x\ndescription: >\n  Read PDF files.\n  Use for PDFs.\nmetadata:\n  a: b\n---\nBody.',
    );

    final system = await _system(h);

    expect(system, contains('<description>Test first: "red" &amp; green.</description>'));
    expect(system, contains('<description>Read PDF files. Use for PDFs.</description>'));
    expect(system, matches(RegExp(r'<location>.*tdd.SKILL\.md</location>')));
    expect(system, isNot(contains('Body.')));
  });

  test('without skills the system prompt says nothing of them', () async {
    expect(await _system(_harness()), isNot(contains('available_skills')));
  });

  test('a skill of the project wins over a global one of the same name', () async {
    final h = _harness();
    _skill(h, 'home/.agents/skills', 'tdd', '---\nname: tdd\ndescription: Global.\n---\n');
    _skill(h, 'work/.agents/skills', 'tdd', '---\nname: tdd\ndescription: Project.\n---\n');

    final system = await _system(h);

    expect(system, contains('Project.'));
    expect(system, isNot(contains('Global.')));
  });

  test('the option `off` turns off global skills by name, not one of the project', () async {
    final h = _harness();
    for (final name in ['tdd', 'grill', 'pdf']) {
      _skill(h, 'home/.agents/skills', name, '---\nname: $name\ndescription: Global $name.\n---\n');
    }
    _skill(h, 'work/.agents/skills', 'tdd', '---\nname: tdd\ndescription: Project tdd.\n---\n');
    File('${h.dataDir}/settings.json').writeAsStringSync('{"options": {"skills": {"off": ["tdd", "grill"]}}}');

    final system = await _system(h);
    expect(system, allOf(contains('Project tdd.'), contains('Global pdf.')));
    expect(system, isNot(contains('Global grill.')));
    expect((await commands(await h.core())).keys, isNot(contains('skill:grill')));

    Directory('${h.workDir}/.agents').deleteSync(recursive: true);
    expect(await _system(h), isNot(contains('Global tdd.')));
  });

  test('/settings has a row for each global skill, also one that is off, and none for the project alone', () async {
    final h = _harness();
    for (final name in ['tdd', 'grill']) {
      _skill(h, 'home/.agents/skills', name, '---\nname: $name\ndescription: Global $name.\n---\n');
    }
    for (final name in ['tdd', 'local']) {
      _skill(h, 'work/.agents/skills', name, '---\nname: $name\ndescription: Project $name.\n---\n');
    }
    File('${h.dataDir}/settings.json').writeAsStringSync('{"options": {"skills": {"off": ["grill"]}}}');
    final core = await h.core();
    final listed = core.messages.firstWhere((m) => m['type'] == 'settings');
    core.send({'type': 'settings'});
    final option = ((await listed)['settings'] as List).cast<Map>().singleWhere((s) => s['extension'] == 'skills');
    expect(option['choices'], unorderedEquals(['tdd', 'grill']), reason: 'tdd can be off for other projects');
    expect(option['value'], ['grill']);
  });

  test('the skills and the settings of pi do not count', () async {
    final h = _harness();
    _skill(h, 'home/.agents/skills', 'tdd', '---\nname: tdd\ndescription: Shared.\n---\n');
    _skill(h, 'home/.pi/agent/skills', 'other', '---\nname: other\ndescription: From pi.\n---\n');
    File('${h.root.path}/home/.pi/agent/settings.json').writeAsStringSync('{"skills": ["-skills/tdd"]}');
    h.vars['PI_CODING_AGENT_DIR'] = '${h.root.path}/home/.pi/agent';

    final system = await _system(h);
    expect(system, contains('Shared.'));
    expect(system, isNot(contains('From pi.')));
  });

  test('/skill:name sends the instructions and the request; a hidden skill has only the command', () async {
    final h = _harness();
    _skill(
      h,
      'home/.agents/skills',
      'grill',
      '---\nname: grill\ndescription: Ask hard questions.\ndisable-model-invocation: true\n---\n\nAsk me.\n',
    );
    expect(await _system(h), isNot(contains('Ask hard questions.')));

    final h2 = _harness()
      ..script([
        {'text': 'Why?'},
      ]);
    _skill(h2, 'home/.agents/skills', 'grill', '---\nname: grill\ndescription: Ask.\n---\n\nAsk me.\n');
    final (code, out, err) = await h2.cli(['--provider', 'echo', '-p', '/skill:grill the plan']);

    expect((code, out, err), (0, 'Why?\n', ''));
    final sent = h2.entries.singleWhere((e) => e['type'] == 'user')['data'] as Map;
    expect(sent['text'], allOf(startsWith('<skill name="grill"'), contains('Ask me.'), endsWith('\n\nthe plan')));
    expect(sent['label'], '/skill:grill the plan');
    expect(sent['notes'], ['skill grill']);
    expect(sent['request'], 'the plan');
  });

  test('/skill:name declares an optional request as free text', () async {
    final h = _harness();
    _skill(h, 'home/.agents/skills', 'grill', '---\nname: grill\ndescription: Ask.\n---\n\nAsk me.\n');
    final core = await h.core();
    final reply = core.messages.firstWhere((m) => m['type'] == 'commands');
    core.send({'type': 'commands'});

    expect(((await reply)['commands'] as List).singleWhere((c) => (c as Map)['name'] == 'skill:grill'), {
      'name': 'skill:grill',
      'description': 'Ask.',
      'inline': true,
      'argument': {'name': 'request', 'description': 'What to do with the skill'},
    });
  });

  test('/skill:name inside a prompt adds the instructions once; clients show what was typed', () async {
    Future<Map> sent(String text) async {
      final h = _harness()
        ..script([
          {'text': 'Why?'},
        ]);
      _skill(h, 'home/.agents/skills', 'grill', '---\nname: grill\ndescription: Ask.\n---\n\nAsk me.\n');
      _skill(h, 'home/.agents/skills', 'tdd', '---\nname: tdd\ndescription: Test.\n---\n\nTest me.\n');
      final (code, _, err) = await h.cli(['--provider', 'echo', '-p', text]);
      expect(code, 0, reason: err);
      return h.entries.singleWhere((e) => e['type'] == 'user')['data'] as Map;
    }

    const typed = 'Look at the plan, then /skill:grill and /skill:grill, not a/skill:tdd or /skill:nope';
    final prompt = await sent(typed);
    expect(prompt['text'], startsWith('$typed\n\n<skill name="grill"'));
    expect('Ask me.'.allMatches(prompt['text'] as String), hasLength(1));
    expect(prompt['text'], isNot(contains('Test me.')));
    expect(prompt['label'], typed);
    expect(prompt['notes'], ['skill grill']);

    final both = (await sent('/skill:grill the plan with /skill:tdd'))['text'] as String;
    expect(both, allOf(startsWith('<skill name="grill"'), contains('Ask me.'), contains('Test me.')));
  });

  test('a comment in the frontmatter is no part of a value; without a name the directory names the skill', () async {
    final h = _harness();
    _skill(
      h,
      'home/.agents/skills',
      'quiet',
      '---\ndescription: Quiet one.\ndisable-model-invocation: true # only by hand\n---\n',
    );
    _skill(h, 'home/.agents/skills', 'plain', '---\ndescription: Plain one.\n---\n');

    final system = await _system(h);

    expect(system, contains('<name>plain</name>'));
    expect(system, isNot(contains('Quiet one.')));
  });
}
