import 'dart:convert';
import 'dart:io';

import 'bundled.g.dart' show denChangelog;
import 'core/extensions.dart';
import 'core/settings.dart';
import 'update.dart' show installedVersion;

typedef Version = (int major, int minor, int patch);

/// One release in a changelog; [text] starts with its heading.
typedef Release = ({Version version, String text});

/// What the TUI shows at its start, such as the release notes of one package. With a null [text], only the [title] shows.
typedef News = ({String title, String? text});

/// The version at the start of [text], such as `v1.2.3` or `1.2.3-4-gabc1234`; null when there is none.
Version? versionOf(String text) {
  // At most 9 digits: int.parse throws on a number that is too large.
  final match = RegExp(r'^v?(\d{1,9})\.(\d{1,9})\.(\d{1,9})(?!\d)').firstMatch(text);
  if (match == null) return null;
  return (int.parse(match[1]!), int.parse(match[2]!), int.parse(match[3]!));
}

bool isNewer(Version a, Version b) {
  if (a.$1 != b.$1) return a.$1 > b.$1;
  if (a.$2 != b.$2) return a.$2 > b.$2;
  return a.$3 > b.$3;
}

/// The releases in [markdown], in its order. A release starts with a heading such as `## [1.2.3] - 2026-01-01`
/// or `## 1.2.3`. Any other `##` section, such as `## [Unreleased]`, is left out.
List<Release> parseChangelog(String markdown) {
  final releases = <Release>[];
  Version? version;
  var lines = <String>[];
  void finish() {
    if (version case final version?) releases.add((version: version, text: lines.join('\n').trim()));
  }

  for (final line in const LineSplitter().convert(markdown)) {
    if (line.startsWith('## ')) {
      finish();
      version = versionOf(line.substring(3).trim().replaceFirst('[', ''));
      lines = [];
    }
    // The file of a third party must not reach the terminal as an escape sequence.
    lines.add(line.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f-\x9f]'), ''));
  }
  finish();
  return releases;
}

/// Something with a version and a changelog: den, or an extension that is not bundled.
class _Package {
  _Package(this.name, this.version, this._read);
  final String name;

  /// Null when it has none: then all [releases] count.
  final Version? version;

  /// Gives the text of the changelog, and throws [FileSystemException] when there is no file.
  final String Function() _read;

  /// The releases up to [version], the newest last: the end of the transcript is what the user sees first.
  List<Release> get releases {
    final String markdown;
    try {
      markdown = _read();
    } on FileSystemException {
      return const [];
    }
    final version = this.version;
    return [
      for (final release in parseChangelog(markdown))
        if (version == null || !isNewer(release.version, version)) release,
    ]..sort((a, b) => a.version == b.version ? 0 : (isNewer(a.version, b.version) ? 1 : -1));
  }
}

/// The changelogs of den and of the extensions that load. See ADR 0020.
class ReleaseNotes {
  ReleaseNotes._(this._den, this._extensions);

  /// Null in [ReleaseNotes.none].
  final _Package? _den;
  final List<_Package> _extensions;

  /// What changed since the last start, for each package with a higher version than then.
  final news = <News>[];

  /// No changelogs.
  factory ReleaseNotes.none() => ReleaseNotes._(null, const []);

  /// Finds the [news] since the last call and saves the versions as seen, in `<data dir>/changelog.json`.
  /// [root] is the directory of the installed den. A den that is not installed, as with `dart run`, has no version, and
  /// so no news. [changelog] is that of den, which the binary has. [home], [disabled] and [extraDirs] are as in [findExtensions].
  factory ReleaseNotes.open(
    String dataDir,
    Directory root, {
    String? home,
    Set<String> disabled = const {},
    List<String> extraDirs = const [],
    String changelog = denChangelog,
  }) {
    final settings = Settings.read(dataDir);
    final den = versionOf(installedVersion(root) ?? '');
    final notes = ReleaseNotes._(_Package('den', den, () => changelog), [
      for (final e in findExtensions(dataDir, settings, home: home, disabled: disabled, extraDirs: extraDirs))
        if (e.source case ExtensionSource(:final dir?, :final manifest) when e.loads)
          _Package(
            e.name,
            versionOf(manifest.version ?? ''),
            () => File('$dir${Platform.pathSeparator}CHANGELOG.md').readAsStringSync(),
          ),
    ]);
    final collapse = settings.valueOf('den', denOptions.firstWhere((o) => o.key == 'collapse_changelog')) == true;
    notes._findNews(File('$dataDir${Platform.pathSeparator}changelog.json'), collapse: collapse);
    return notes;
  }

  void _findNews(File seenFile, {required bool collapse}) {
    final seen = _readSeen(seenFile);
    var changed = false;
    void check(_Package package, String key) {
      final version = package.version;
      if (version == null) return;
      final last = versionOf('${seen[key]}');
      // An older den or extension that runs in between does not bring old notes back.
      if (last != null && !isNewer(version, last)) return;
      final shown = '${version.$1}.${version.$2}.${version.$3}';
      seen[key] = shown;
      changed = true;
      // The first time there is no update to tell about.
      if (last == null) return;
      final releases = package.releases.where((r) => isNewer(r.version, last));
      if (releases.isEmpty) return;
      final title = 'Updated ${package.name} to $shown';
      final command = package == _den ? '/changelog' : '/changelog ${package.name}';
      news.add(
        collapse
            ? (title: '$title. $command shows what changed.', text: null)
            : (title: title, text: releases.map((r) => r.text).join('\n\n')),
      );
    }

    if (_den case final den?) check(den, 'den');
    for (final package in _extensions) {
      // The prefix keeps an extension with the name `den` apart from den.
      check(package, 'extension/${package.name}');
    }
    if (!changed) return;
    try {
      replaceJson(seenFile, seen);
    } on FileSystemException catch (e) {
      news.add((title: 'warning: cannot save which release notes you saw: ${e.message}', text: null));
    }
  }

  static Map<String, Object?> _readSeen(File file) {
    try {
      return (jsonDecode(file.readAsStringSync()) as Map).cast<String, Object?>();
    } catch (_) {
      // Missing or damaged: every version counts as seen for the first time.
      return {};
    }
  }

  /// All releases of the extension [name], or of den when it is empty; null when there are none.
  String? of(String name) {
    final package = name.isEmpty ? _den : _extensions.where((p) => p.name == name).firstOrNull;
    final releases = package?.releases ?? const [];
    return releases.isEmpty ? null : releases.map((r) => r.text).join('\n\n');
  }

  /// The extensions with a changelog.
  List<String> get extensions => [
    for (final package in _extensions)
      if (package.releases.isNotEmpty) package.name,
  ];
}
