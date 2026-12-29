import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'core_test.dart' show prompt;
import 'support/harness.dart';

void main() {
  test('den.ui.widget sends a widget, replaces it and removes it; ids of two extensions do not clash', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final one = h.extension('one', '''
      den.on("session_start", function()
        den.ui.widget("jobs", { title = "Jobs", rows = {} })
      end)
      den.on("before_turn", function()
        den.ui.widget("jobs", { title = "Jobs", count = 1, summary = "1 job", color = "#ff9f43", replaces = "bash",
          rows = { { mark = "●", color = "#ff9f43", label = "dart test", since = 5, values = { "a", { text = "b", color = "#ffffff" } } },
            { bar = 0.5, values = { "half" } } } })
        den.ui.widget("jobs", nil)
      end)
    ''');
    final two = h.extension('two', '''
      den.on("session_start", function() den.ui.widget("jobs", { title = "Other", rows = { { label = "x" } } }) end)
    ''');
    final core = await h.core(extensions: [one, two]);

    expect(core.info['widgets'], {
      'one/jobs': {'title': 'Jobs', 'rows': <Object?>[]},
      'two/jobs': {
        'title': 'Other',
        'rows': [
          {'label': 'x'},
        ],
      },
    });

    final seen = await prompt(core, 'hello');

    expect(seen.where((m) => m['type'] == 'widget'), [
      {
        'type': 'widget',
        'id': 'one/jobs',
        'widget': {
          'title': 'Jobs',
          'count': '1',
          'summary': '1 job',
          'color': '#ff9f43',
          'replaces': 'bash',
          'rows': [
            {
              'mark': '●',
              'label': 'dart test',
              'color': '#ff9f43',
              'since': 5,
              'values': [
                {'text': 'a'},
                {'text': 'b', 'color': '#ffffff'},
              ],
            },
            {
              'bar': 0.5,
              'values': [
                {'text': 'half'},
              ],
            },
          ],
        },
      },
      {'type': 'widget', 'id': 'one/jobs', 'widget': null},
    ]);
    expect((core.info['widgets'] as Map).keys, ['two/jobs']);
  });

  test('a widget keeps no control characters, and a wrong one is a clear error', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    final ext = h.extension('odd', r'''
      den.on("session_start", function()
        den.ui.widget("a", { title = "A", rows = { { label = "x\27[2Jy\nz" } } })
      end)
      local function try(widget)
        local ok, err = pcall(den.ui.widget, "a", widget)
        den.ui.status("e" .. #tostring(err), tostring(err))
      end
      den.on("before_turn", function()
        try({ rows = {} })
        try({ title = "A", rows = { { bar = 2 } } })
        try({ title = "A", rows = { { lable = "typo" } } })
      end)
    ''');
    final core = await h.core(extensions: [ext]);

    expect((core.info['widgets'] as Map)['odd/a'], {
      'title': 'A',
      'rows': [
        {'label': 'x [2Jy z'},
      ],
    });

    final seen = await prompt(core, 'hello');
    final errors = [
      for (final m in seen)
        if (m['type'] == 'status') m['text'],
    ];
    expect(errors[0], contains('title is required'));
    expect(errors[1], contains('bar must be 0 to 1'));
    expect(errors[2], contains('unknown field lable'));
    expect(seen.where((m) => m['type'] == 'widget'), isEmpty);
  });

  test('/reload removes the widgets of the old extensions', () async {
    final h = Harness.create();
    final ext = h.extension('one', '''
      den.on("session_start", function(e) if not e.resumed then den.ui.widget("a", { title = "A", rows = {} }) end end)
    ''');
    final core = await h.core(extensions: [ext]);
    expect(core.info['widgets'], isNotEmpty);

    final done = core.messages.firstWhere((m) => m['type'] == 'command_end');
    core.send({'type': 'command', 'name': 'reload'});
    await done;

    expect(core.info['widgets'], isEmpty);
  });

  test('the meter event comes at the session start and after a reply', () async {
    final h = Harness.create()
      ..script([
        {
          'text': 'Hi.',
          'usage': {'input': 1000, 'output': 24},
        },
      ]);
    final ext = h.extension('m', '''
      den.on("meter", function(e) den.ui.status("m", e.used .. " of " .. e.limit) end)
    ''');
    final core = await h.core(extensions: [ext]);
    expect(core.info['status'], {'m': '0 of 200000'});

    await prompt(core, 'hello');

    expect(core.info['status'], {'m': '1024 of 200000'});
  });

  test('the places of the widgets are saved for every den and keep the other settings', () async {
    final h = Harness.create();
    final core = await h.core();
    expect(core.info['widget_places'], isEmpty);
    const places = [
      {'id': 'two/b', 'visible': true},
      {'id': 'one/a', 'visible': false},
    ];

    final answer = core.messages.firstWhere((m) => m['type'] == 'widget_places');
    core.send({'type': 'widgets', 'set': places});

    expect((await answer)['places'], places);
    expect(core.info['widget_places'], places);
    final saved = jsonDecode(File('${h.dataDir}/settings.json').readAsStringSync()) as Map;
    expect(saved['widgets'], places);
    expect(saved['enabled'], contains('hindsight'));
    final other = await h.core();
    expect(other.info['widget_places'], places);
  });
}
