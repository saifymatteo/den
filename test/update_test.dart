import 'dart:io';

import 'package:den/src/update.dart';
import 'package:test/test.dart';

import 'support/harness.dart';

void main() {
  late Harness h;
  late Directory root;
  late HttpServer server;
  late String latest;
  final requests = <String>[];

  /// The fake install scripts write what they were told to `installed`.
  const scripts = {
    'install.sh': r'echo "$DEN_VERSION $DEN_INSTALL_DIR" > "$DEN_INSTALL_DIR/installed"; exit 7',
    'install.ps1': r'Set-Content "$env:DEN_INSTALL_DIR/installed" "$env:DEN_VERSION $env:DEN_INSTALL_DIR"; exit 7',
  };

  setUp(() async {
    h = Harness.create();
    root = Directory('${h.root.path}/install')..createSync();
    latest = 'v0.3.0';
    requests.clear();
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) {
      final path = request.uri.path;
      requests.add(path);
      final response = request.response;
      final script = scripts[path.split('/').last];
      if (path == '/github/releases/latest') {
        response.statusCode = HttpStatus.found;
        response.headers.set('location', '/github/releases/tag/$latest');
      } else if (path.startsWith('/raw/v0.3.0/') && script != null) {
        response.write(script);
      } else {
        response.statusCode = HttpStatus.notFound;
      }
      response.close();
    });
  });

  void installed(String version) => File('${root.path}/den-version').writeAsStringSync('$version\n');

  Future<(int, String, String)> run() async {
    final out = StringBuffer();
    final err = StringBuffer();
    final url = 'http://127.0.0.1:${server.port}';
    final code = await update(root, out: out, err: err, github: '$url/github', raw: '$url/raw');
    return (code, '$out', '$err');
  }

  test('runs the install script of the latest release on the same directory', () async {
    installed('v0.2.1');
    final (code, out, err) = await run();
    expect(err, isEmpty);
    expect(out, contains('v0.2.1 to v0.3.0'));
    expect(code, 7, reason: 'the exit code of the script');
    expect(File('${root.path}/installed').readAsStringSync().trim(), 'v0.3.0 ${root.path}');
  });

  test('does nothing on the latest release', () async {
    installed('v0.3.0');
    final (code, out, _) = await run();
    expect(code, 0);
    expect(out, contains('v0.3.0 is the latest release'));
    expect(requests, ['/github/releases/latest']);
  });

  test('leaves a build of a checkout alone', () async {
    installed('v0.2.1-3-gabc1234');
    final (code, _, err) = await run();
    expect(code, 1);
    expect(err, contains('v0.2.1-3-gabc1234'));
    expect(requests, isEmpty);
  });

  test('fails when there is no release', () async {
    installed('v0.2.1');
    latest = '';
    final (code, _, err) = await run();
    expect(code, 1);
    expect(err, contains('no release found'));
  });

  test('an install that fails halfway keeps the old version, so the next update tries again', () async {
    installed('v0.2.1');
    // A file where install.sh needs a directory makes the copy fail.
    File('${root.path}/lib').writeAsStringSync('');
    final den = Directory('${h.root.path}/package/den')..createSync(recursive: true);
    File('${den.path}/den-version').writeAsStringSync('v0.3.0\n');
    File('${den.path}/lib/library').createSync(recursive: true);
    File('${den.path}/bin/den')
      ..createSync(recursive: true)
      ..writeAsStringSync('#!/bin/sh\n');
    final script = File('install.sh').absolute.path;
    final result = await Process.run(
      'sh',
      [
        '-c',
        r'chmod +x den/bin/den && tar -czf den.tar.gz den && '
            r'{ sha256sum den.tar.gz 2>/dev/null || shasum -a 256 den.tar.gz; } > den.tar.gz.sha256 && '
            r'DEN_ARCHIVE=$PWD/den.tar.gz sh "$0"',
        script,
      ],
      workingDirectory: den.parent.path,
      environment: {'DEN_INSTALL_DIR': root.path, 'DEN_BIN_DIR': '${h.root.path}/bin'},
    );
    expect(result.exitCode, isNot(0));
    expect('${result.stderr}', contains('mkdir'), reason: 'the copy failed, not an earlier step');
    expect(installedVersion(root), 'v0.2.1');
  }, testOn: '!windows');

  test('the CLI has update and --version, and refuses other words', () async {
    // `dart test` runs no packaged den, so update stops before the network.
    final (updateCode, _, updateErr) = await h.cli(['update']);
    expect(updateCode, 1);
    expect(updateErr, contains('not a release'));

    final (versionCode, version, _) = await h.cli(['--version']);
    expect(versionCode, 0);
    expect(version, startsWith('den '));

    final (wrongCode, _, wrongErr) = await h.cli(['updaet']);
    expect(wrongCode, 64);
    expect(wrongErr, contains('updaet'));
  });
}
