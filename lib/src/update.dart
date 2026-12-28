import 'dart:async';
import 'dart:io';

/// The file in the root of an installed den that holds its version.
/// `tool/package.sh` writes it.
const _versionFile = 'den-version';

final _releaseTag = RegExp(r'^v\d+\.\d+\.\d+$');

/// The root of the installed den: the directory that holds `bin` and `lib`.
/// Follows the link on PATH.
Directory installedRoot() => File(File(Platform.resolvedExecutable).resolveSymbolicLinksSync()).parent.parent;

/// The version of the den in [root]: a release tag, `git describe` output for
/// a build of a checkout, or null when den runs without a package (`dart run`).
String? installedVersion(Directory root) {
  final file = File('${root.path}${Platform.pathSeparator}$_versionFile');
  return file.existsSync() ? file.readAsStringSync().trim() : null;
}

/// Replaces the den in [root] with the latest release. Returns the exit code.
///
/// The install script of that release does the work: it checks the SHA-256 and
/// swaps the files in a way that a running den survives. [github] and [raw]
/// are the repository's page and its raw files; tests replace them.
Future<int> update(
  Directory root, {
  required StringSink out,
  required StringSink err,
  String github = 'https://github.com/saifymatteo/den',
  String raw = 'https://raw.githubusercontent.com/saifymatteo/den',
}) async {
  final current = installedVersion(root);
  if (current == null || !_releaseTag.hasMatch(current)) {
    err.writeln('den: this den (${current ?? 'no version'}) is not a release; update the checkout it came from');
    return 1;
  }

  final temp = Directory.systemTemp.createTempSync('den_update_');
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 30);
  try {
    final latest = await _latestTag(client, Uri.parse('$github/releases/latest'));
    if (latest == current) {
      out.writeln('den $current is the latest release');
      return 0;
    }
    out.writeln('updating den $current to $latest');
    final name = Platform.isWindows ? 'install.ps1' : 'install.sh';
    final script = File('${temp.path}${Platform.pathSeparator}$name');
    await _download(client, Uri.parse('$raw/$latest/$name'), script);
    return await _runInstaller(script, root, latest);
  } on TimeoutException {
    err.writeln('den: update failed: GitHub did not answer in time');
    return 1;
  } on IOException catch (e) {
    err.writeln('den: update failed: $e');
    return 1;
  } finally {
    client.close(force: true);
    temp.deleteSync(recursive: true);
  }
}

const _timeout = Duration(seconds: 30);

/// GitHub redirects [url] to the page of the latest release, whose last path
/// segment is the tag. Unlike the API, this has no rate limit.
Future<String> _latestTag(HttpClient client, Uri url) async {
  final request = await client.getUrl(url).timeout(_timeout);
  request.followRedirects = false;
  final response = await request.close().timeout(_timeout);
  await response.drain<void>().timeout(_timeout);
  final location = Uri.tryParse(response.headers.value(HttpHeaders.locationHeader) ?? '');
  final tag = location?.pathSegments.lastOrNull ?? '';
  if (!_releaseTag.hasMatch(tag)) throw HttpException('no release found (HTTP ${response.statusCode})', uri: url);
  return tag;
}

Future<void> _download(HttpClient client, Uri url, File to) async {
  final request = await client.getUrl(url).timeout(_timeout);
  final response = await request.close().timeout(_timeout);
  if (response.statusCode != HttpStatus.ok) throw HttpException('HTTP ${response.statusCode}', uri: url);
  await response.pipe(to.openWrite()).timeout(_timeout);
}

Future<int> _runInstaller(File script, Directory root, String version) async {
  final environment = {...Platform.environment}
    ..remove('DEN_ARCHIVE') // It would install a local archive, not the release.
    // PowerShell 7 sets this for its own modules; Windows PowerShell then does not find Get-FileHash.
    ..removeWhere((name, _) => name.toUpperCase() == 'PSMODULEPATH');
  environment['DEN_VERSION'] = version;
  environment['DEN_INSTALL_DIR'] = root.path;
  final (command, args) = Platform.isWindows
      ? ('powershell', ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', script.path])
      : ('sh', [script.path]);
  final process = await Process.start(
    command,
    args,
    environment: environment,
    includeParentEnvironment: false,
    mode: ProcessStartMode.inheritStdio,
  );
  return process.exitCode;
}
