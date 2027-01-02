import 'package:den/src/acp/chat_options.dart';
import 'package:test/test.dart';

/// ACP cannot start a reload yet, so this plays the core.
void main() {
  test('a choice goes when a reload takes its provider away, also while another one still loads', () {
    final options = ChatOptions((_) {});
    const model = {'provider': 'gone', 'model': 'g'};
    options
      ..received({
        'type': 'session',
        'provider': 'keep',
        'model': 'k',
        'level': 'low',
        'levels': ['low'],
      })
      ..received({
        'type': 'models',
        'models': [model],
      })
      ..set('model', 'gone/g');
    String shown() => (options.toJson().first! as Map)['currentValue'] as String;
    expect(shown(), 'gone/g');

    options.received({
      'type': 'models',
      'models': <Object?>[],
      'loading': ['keep', 'slow'],
    });

    expect(shown(), 'keep/k');
  });
}
