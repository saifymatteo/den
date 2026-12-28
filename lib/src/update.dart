import 'dart:io';

/// The file in the root of an installed den that holds its version.
/// `tool/package.sh` writes it.
const _versionFile = 'den-version';

/// The root of the installed den: the directory that holds `bin` and `lib`.
/// Follows the link on PATH.
Directory installedRoot() => File(File(Platform.resolvedExecutable).resolveSymbolicLinksSync()).parent.parent;

/// The version of the den in [root]: a release tag, `git describe` output for
/// a build of a checkout, or null when den runs without a package (`dart run`).
String? installedVersion(Directory root) {
  final file = File('${root.path}${Platform.pathSeparator}$_versionFile');
  return file.existsSync() ? file.readAsStringSync().trim() : null;
}
