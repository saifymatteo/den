import 'package:den/src/tui/prompt_history.dart';
import 'package:test/test.dart';

void main() {
  test('a Windows path keys the same history in any case and with a trailing separator', () {
    expect(historyKey(r'C:\Users\Me\den', windows: true), historyKey(r'c:\users\me\den\', windows: true));
    expect(historyKey('C:/Users/Me/den', windows: true), historyKey(r'C:\Users\Me\den', windows: true));
  });
  test('a Linux or macOS path keys by its exact case; a trailing separator does not count', () {
    expect(historyKey('/home/me/den', windows: false), historyKey('/home/me/den/', windows: false));
    expect(historyKey('/home/me/den', windows: false), isNot(historyKey('/home/me/Den', windows: false)));
    expect(historyKey('/', windows: false), matches(RegExp(r'^[0-9a-f]{16}$')));
  });
}
