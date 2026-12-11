import 'package:den/den.dart';
import 'package:test/test.dart';

void main() {
  group('derived history with compact entries', historyTable);
}

Entry _e(String id, String? parent, String type, Map<String, Object?> data) => {
  'id': id,
  'parent': parent,
  'type': type,
  'data': data,
};

Map<String, Object?> _text(String role, String text) => {
  'role': role,
  'content': [
    {'type': 'text', 'text': text},
  ],
};

Map<String, Object?> _summary(String text) => _text('user', '$summaryPrefix$text');

void historyTable() {
  final turn1 = [
    _e('s', null, EntryType.sessionStart, {}),
    _e('u1', 's', EntryType.user, {'text': 'one'}),
    _e('a1', 'u1', EntryType.assistant, {'text': 'One.'}),
  ];
  final turn2 = [
    _e('u2', 'a1', EntryType.user, {'text': 'two'}),
    _e('a2', 'u2', EntryType.assistant, {'text': 'Two.'}),
  ];
  final compact1 = _e('c1', 'a2', EntryType.compact, {'from': 's', 'to': 'a1', 'summary': 'S1'});
  final turn3 = [
    _e('u3', 'c1', EntryType.user, {'text': 'three'}),
    _e('a3', 'u3', EntryType.assistant, {'text': 'Three.'}),
  ];

  final cases = <String, (List<Entry>, List<Object?>)>{
    'the summary takes the place of the range; the kept turns follow': (
      [...turn1, ...turn2, compact1],
      [_summary('S1'), _text('user', 'two'), _text('assistant', 'Two.')],
    ),
    'entries after the compact entry follow the kept turns': (
      [...turn1, ...turn2, compact1, ...turn3],
      [
        _summary('S1'),
        _text('user', 'two'),
        _text('assistant', 'Two.'),
        _text('user', 'three'),
        _text('assistant', 'Three.'),
      ],
    ),
    'a nested compaction replaces the earlier summary and more': (
      [
        ...turn1,
        ...turn2,
        compact1,
        ...turn3,
        _e('c2', 'a3', EntryType.compact, {'from': 'c1', 'to': 'a2', 'summary': 'S2'}),
      ],
      [_summary('S2'), _text('user', 'three'), _text('assistant', 'Three.')],
    ),
    'a compact entry with an unknown range changes nothing': (
      [
        ...turn1,
        _e('c9', 'a1', EntryType.compact, {'from': 'x', 'to': 'a1', 'summary': 'S'}),
      ],
      [_text('user', 'one'), _text('assistant', 'One.')],
    ),
  };
  for (final MapEntry(key: name, value: (entries, messages)) in cases.entries) {
    test(name, () => expect(deriveHistory(entries), messages));
  }
}
