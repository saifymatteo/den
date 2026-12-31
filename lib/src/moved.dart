import 'dart:io';

import 'core/extensions.dart';
import 'core/settings.dart';
import 'release_notes.dart' show News;

/// The moved extensions that were on in v0.3.0 until the user turned them off.
const _onInRelease = {'redact'};

/// The same for the builds after v0.3.0. No release had these.
const _onSinceRelease = {'agent-messages', 'changes', 'meter'};

/// The moved extensions that were on, and that the user has neither installed nor turned off. [home], [disabled] and
/// [extraDirs] are as in [findExtensions]. See ADR 0022.
///
/// The first call saves which ones were on by default. Call it before the core starts: from the first session on, a
/// new data dir looks like that of an older den.
List<String> findMoved(
  String dataDir, {
  String? home,
  Set<String> disabled = const {},
  List<String> extraDirs = const [],
}) {
  final settings = Settings.read(dataDir);
  final installed = {
    for (final e in findExtensions(dataDir, settings, home: home))
      if (e.entry != null) e.name,
  };
  if (!settings.movedNoted) {
    final before = _onByDefault(dataDir);
    void note(Settings settings) => settings
      ..enabled.addAll(before.where((name) => !installed.contains(name)))
      ..movedNoted = true;
    note(settings);
    try {
      Settings.change(dataDir, note);
    } on FileSystemException {
      // The user can keep the file read-only. Then each start finds them again.
    }
  }
  return [
    for (final e in findExtensions(dataDir, settings, home: home, disabled: disabled, extraDirs: extraDirs))
      if (e.moved && e.enabled) e.name,
  ];
}

/// The moved extensions that the older den of [dataDir] had on by default; none when no den ran there.
Set<String> _onByDefault(String dataDir) {
  final sessions = Directory('$dataDir${Platform.pathSeparator}sessions');
  if (!sessions.existsSync() || sessions.listSync().isEmpty) return const {};
  // The release notes came after v0.3.0.
  final afterRelease = File('$dataDir${Platform.pathSeparator}changelog.json').existsSync();
  return {..._onInRelease, if (afterRelease) ..._onSinceRelease};
}

/// The command that installs [names]. [dataDir] is null for the default one.
String _install(List<String> names, String? dataDir) => [
  'den',
  if (dataDir != null) '--data-dir "${Directory(dataDir).absolute.path}"',
  'install $movedTo ${names.join(' ')}',
].join(' ');

String _title(List<String> names) => 'den no longer has ${names.join(', ')} built in';

/// What `den -p` prints about [names], those of [findMoved]: one line, because a script can show or log it.
String movedLine(List<String> names, {String? dataDir}) => [
  '${_title(names)}.',
  if (names.contains('redact')) 'Without redact, den masks no secrets in tool output.',
  'To install: ${_install(names, dataDir)}. To go without, turn off in /extensions what you do not want.',
].join(' ');

/// What the TUI shows about [names], those of [findMoved].
News movedNews(List<String> names, {String? dataDir}) => (
  title: _title(names),
  text: [
    'You had ${names.length == 1 ? 'it' : 'them'} on. To install:',
    '```\n${_install(names, dataDir)}\n```',
    'Then use `/reload`. Your options and keys stay. If you do not want one, turn it off in `/extensions`.',
    if (names.contains('redact')) '⚠ Until you install `redact`, den masks no secrets in tool output.',
  ].join('\n\n'),
);
