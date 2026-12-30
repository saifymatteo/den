import 'dart:io';

import 'package:den/den.dart';
import 'package:den/src/tui/prompt_draft.dart';
import 'package:nocterm/nocterm_test.dart' hide isEmpty, isNotEmpty;
import 'package:test/test.dart';

import 'support/harness.dart';
import 'tui_test.dart' show inputLine, submit;

void main() {
  List<File> files(Harness h) {
    final dir = Directory('${h.dataDir}/drafts');
    return dir.existsSync() ? dir.listSync().whereType<File>().toList() : [];
  }

  /// Runs [body] on a TUI that keeps its draft in the data dir. The end of it is like a kill: nothing more is saved.
  Future<void> den(Harness h, Future<void> Function(NoctermTester tester, Core core) body, {String? cwd}) async {
    final core = await h.core();
    await testNocterm('draft', (tester) async {
      await tester.pumpComponent(
        DenTui(
          messages: core.messages,
          send: core.send,
          info: core.info,
          draft: PromptDraft.open(h.dataDir, cwd ?? h.workDir),
        ),
      );
      await body(tester, core);
    });
  }

  Future<void> pause(NoctermTester tester) async {
    await Future<void>.delayed(PromptDraft.pause * 2);
    await tester.pump();
  }

  const altS = KeyboardEvent(logicalKey: LogicalKey.keyS, modifiers: ModifierKeys(alt: true));

  test('the unsent prompt is saved after a pause, and the next den in the directory puts it back', () async {
    final h = Harness.create();
    await den(h, (tester, _) async {
      expect(tester.terminalState, isNot(containsText('✎')));
      await tester.enterText('half a thought');
      expect(files(h), isEmpty);
      await pause(tester);
      expect(files(h).single.readAsStringSync(), 'half a thought');
      expect(tester.terminalState, containsText('✎ draft saved'));
      if (!Platform.isWindows) {
        expect(Directory('${h.dataDir}/drafts').statSync().modeString(), 'rwx------');
      }
    });
    await den(h, cwd: h.root.path, (tester, _) async => expect(inputLine(tester), ''));
    await den(h, (tester, _) async {
      expect(inputLine(tester), 'half a thought');
      expect(tester.terminalState, containsText('Restored the unsent prompt.'));
      expect(tester.terminalState, containsText('✎ draft saved'));
    });
  });

  test('a drafts directory that others can read becomes private', () async {
    final h = Harness.create();
    final dir = Directory('${h.dataDir}/drafts')..createSync(recursive: true);
    Process.runSync('chmod', ['755', dir.path]);
    await den(h, (tester, _) async {
      await tester.enterText('secret plan');
      await pause(tester);
      expect(dir.statSync().modeString(), 'rwx------');
    });
  }, skip: Platform.isWindows ? 'no chmod' : null);

  test('a sent prompt and an empty input leave no draft', () async {
    final h = Harness.create()
      ..script([
        {'text': 'Hi.'},
      ]);
    await den(h, (tester, core) async {
      await tester.enterText('hello');
      await tester.sendKeyEvent(altS);
      expect(files(h), hasLength(1), reason: 'Alt+S does not wait');
      expect(tester.terminalState, containsText('Saved the draft.'));
      await submit(tester, core, ' there');
      expect(files(h), isEmpty);
      expect(tester.terminalState, isNot(containsText('✎')));
      await tester.sendKeyEvent(altS);
      expect(tester.terminalState, containsText('no draft to save'));
    });
  });

  test('a draft that cannot be saved says so, and the next save clears it', () async {
    final h = Harness.create();
    final blocker = File('${h.dataDir}/drafts')..writeAsStringSync('no directory');
    await den(h, (tester, _) async {
      await tester.enterText('text');
      await pause(tester);
      expect(tester.terminalState, containsText('✎ draft not saved'));
      blocker.deleteSync();
      await tester.sendKeyEvent(altS);
      expect(tester.terminalState, containsText('✎ draft saved'));
    });
  });

  test('an idle den does not remove the draft of another one in the directory', () async {
    final h = Harness.create();
    final idle = PromptDraft.open(h.dataDir, h.workDir)..load();
    PromptDraft.open(h.dataDir, h.workDir)
      ..typed('of the other')
      ..save();
    idle.save();
    expect(files(h).single.readAsStringSync(), 'of the other');
  });

  group('two dens in one directory:', () {
    (PromptDraft, PromptDraft) two(Harness h) =>
        (PromptDraft.open(h.dataDir, h.workDir)..load(), PromptDraft.open(h.dataDir, h.workDir)..load());
    String onDisk(Harness h) => files(h).single.readAsStringSync();

    test('a save that waits does not replace a later text', () async {
      final h = Harness.create();
      final (a, b) = two(h);
      a.typed('older');
      b
        ..typed('newer')
        ..save();
      // Some file systems keep only whole seconds.
      files(h).single.setLastModifiedSync(DateTime.now().add(const Duration(seconds: 2)));
      await Future<void>.delayed(PromptDraft.pause * 2);
      expect(onDisk(h), 'newer');
      expect(a.saved, isFalse);
      a.save();
      expect(onDisk(h), 'newer', reason: 'a quit does not bring the older one back');
    });

    test('a text typed back to what it was is saved again, and Alt+S always saves', () {
      final h = Harness.create();
      PromptDraft.open(h.dataDir, h.workDir)
        ..typed('X')
        ..save();
      final (a, b) = two(h);
      b
        ..typed('Y')
        ..save();
      a
        ..typed('X!')
        ..typed('X')
        ..save();
      expect(onDisk(h), 'X');
      b.save(force: true);
      expect(onDisk(h), 'Y');
    });

    test('a sent prompt does not remove the unsent text of the other one', () {
      final h = Harness.create();
      final (a, b) = two(h);
      b
        ..typed('of b')
        ..save();
      a
        ..typed('of a')
        ..save();
      b.typed('');
      expect(onDisk(h), 'of a');
      a.typed('');
      expect(files(h), isEmpty);
    });
  });
}
