/// Where an extension comes from: an item of `extensions` in `settings.json`. [source] is a directory, or a git
/// repository with an optional `@<branch, tag or commit>`. [directory] names one extension of a git collection, and is
/// null for the whole source.
typedef Installed = ({String source, String? directory});

/// Whether [source] is a git source, not a directory.
bool isGitSource(String source) => RegExp(r'^(git:|https://|ssh://|file://|[\w.-]+@[\w.-]+:)').hasMatch(source);

/// Reads `<git source>:<directory>`, `<git source>` or `<path>`. A ref of git has no `:`, so the last one after the
/// start of the path can only stand before a directory.
Installed parseInstalled(String text) {
  if (isGitSource(text)) {
    final match = RegExp(r':([A-Za-z0-9_][A-Za-z0-9_-]*)$').firstMatch(text);
    if (match != null && match.start > _pathStart(text)) {
      return (source: text.substring(0, match.start), directory: match[1]);
    }
  }
  return (source: text, directory: null);
}

String installedText(Installed entry) => [entry.source, ?entry.directory].join(':');

/// Where the path starts in a git source: after the host, whose port or user can have a `:` or an `@` too. -1 when
/// there is no path.
int _pathStart(String source) {
  if (source.startsWith('git:')) return source.indexOf('/');
  final scheme = source.indexOf('://');
  return scheme < 0 ? source.indexOf(':') : source.indexOf('/', scheme + 3);
}

/// Splits a git source into the URL and the branch, tag or full commit id
/// after its last `@`. `git:host/path` means `https://host/path`.
({String url, String? ref}) parseGitSource(String source) {
  final path = _pathStart(source);
  if (path < 0) throw StateError('"$source" names no repository');
  final host = source.substring(0, path);
  if ((source.startsWith('https://') || source.startsWith('git:')) && host.contains('@')) {
    throw StateError('leave the user and password out of the URL; git asks its credential helper');
  }
  String url(String text) => text.startsWith('git:') ? 'https://${text.substring(4)}' : text;
  final at = source.indexOf('@', path);
  if (at < 0) return (url: url(source), ref: null);
  if (RegExp(r':[\w-]+$').hasMatch(source.substring(path + 1, at))) {
    throw StateError('in "$source" the ref goes first: <repository>@<ref>:<directory>');
  }
  final ref = source.substring(at + 1);
  if (ref.isEmpty || ref.startsWith('-')) throw StateError('bad ref in "$source"');
  return (url: url(source.substring(0, at)), ref: ref);
}
