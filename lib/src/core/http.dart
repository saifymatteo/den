import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../lua/host.dart';

const _defaultTimeout = Duration(seconds: 30);

/// Serves `den.http`: `{method, url, headers, body, timeout}` to `{status, body}`.
/// A non-string body goes as JSON. Any status is a result; a network failure or
/// the timeout (ms, whole request) raises [HostError].
Future<Map<String, Object?>> httpRequest(Map<String, Object?> args) async {
  final (url, method, headers, body, timeout) = (
    args['url'],
    args['method'] ?? 'GET',
    args['headers'] ?? const {},
    args['body'],
    args['timeout'],
  );
  if (url is! String) throw HostError('den.http: url must be a string');
  if (method is! String) throw HostError('den.http: method must be a string');
  if (headers is! Map) throw HostError('den.http: headers must be a table');
  if (timeout != null && timeout is! num) throw HostError('den.http: timeout must be a number of ms');
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.isScheme('http') && !uri.isScheme('https')) {
    throw HostError('den.http: not an http(s) url: $url');
  }
  final limit = timeout is num ? Duration(milliseconds: timeout.toInt()) : _defaultTimeout;

  final client = HttpClient();
  Future<Map<String, Object?>> send() async {
    final request = await client.openUrl(method.toUpperCase(), uri);
    headers.forEach((name, value) => request.headers.set('$name', '$value'));
    if (body != null) {
      if (body is! String) request.headers.contentType ??= ContentType.json;
      request.write(body is String ? body : jsonEncode(body));
    }
    final response = await request.close();
    return {'status': response.statusCode, 'body': await utf8.decodeStream(response)};
  }

  try {
    return await send().timeout(limit);
  } on TimeoutException {
    throw HostError('den.http: $method $url timed out after ${limit.inMilliseconds} ms');
  } on IOException catch (e) {
    throw HostError('den.http: $method $url: $e');
  } finally {
    client.close(force: true);
  }
}
