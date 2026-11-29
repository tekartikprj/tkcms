import 'dart:convert';

import 'package:http/http.dart' show Request, Response;
import 'package:http/testing.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_api.dart';
import 'package:tkcms_common/tkcms_trigger.dart';

/// A fake metadata server.
class _MetadataFactory implements HttpClientFactory {
  final requests = <Request>[];
  final List<String> tokens;
  var statusCode = httpStatusCodeOk;

  _MetadataFactory(this.tokens);

  @override
  Client newClient() => MockClient((request) async {
    requests.add(request);
    if (statusCode != httpStatusCodeOk) {
      return Response('no metadata', statusCode);
    }
    // A trailing new line, as the metadata server may send.
    return Response('${tokens[requests.length - 1]}\n', statusCode);
  });
}

/// A jwt expiring at [exp] (its signature is not checked).
String _jwt(DateTime exp) {
  String part(Map<String, Object?> map) =>
      base64Url.encode(utf8.encode(jsonEncode(map))).replaceAll('=', '');
  return '${part({'alg': 'RS256'})}.'
      '${part({'exp': exp.millisecondsSinceEpoch ~/ 1000})}.sig';
}

void main() {
  const audience = 'https://example.com/run';

  test('identity token cached until 5 min before exp', () async {
    var now = DateTime.now();
    var first = _jwt(now.add(const Duration(minutes: 6)));
    var second = _jwt(now.add(const Duration(minutes: 4)));
    var third = _jwt(now.add(const Duration(hours: 1)));
    var factory = _MetadataFactory([first, second, third]);
    var provider = TkCmsIdentityTokenProvider(
      httpClientFactory: factory,
      audience: audience,
    );

    // 6 min left: kept.
    expect(await provider.token(), first);
    expect(await provider.token(), first);
    expect(factory.requests, hasLength(1));
    var request = factory.requests.first;
    expect(request.method, httpMethodGet);
    expect(
      request.url,
      TkCmsIdentityTokenProvider.metadataIdentityUri.replace(
        queryParameters: {'audience': audience},
      ),
    );
    expect(
      request.url.toString(),
      'http://metadata.google.internal/computeMetadata/v1/instance/'
      'service-accounts/default/identity'
      '?audience=https%3A%2F%2Fexample.com%2Frun',
    );
    expect(request.headers['Metadata-Flavor'], 'Google');

    // Less than 5 min left: fetched again on each call.
    provider = TkCmsIdentityTokenProvider(
      httpClientFactory: factory..requests.clear(),
      audience: audience,
    );
    factory.tokens.removeAt(0);
    expect(await provider.token(), second);
    expect(await provider.authorizationHeaders(), {
      httpHeaderAuthorization: 'Bearer $third',
    });
    expect(factory.requests, hasLength(2));
    expect(await provider.token(), third);
    expect(factory.requests, hasLength(2));
  });

  test('identity token unreadable exp, metadata error', () async {
    var factory = _MetadataFactory(['not-a-jwt']);
    var provider = TkCmsIdentityTokenProvider(
      httpClientFactory: factory,
      audience: audience,
    );
    // Kept (50 minutes) when its expiry cannot be read.
    expect(await provider.token(), 'not-a-jwt');
    expect(await provider.token(), 'not-a-jwt');
    expect(factory.requests, hasLength(1));

    var failing = _MetadataFactory([])..statusCode = 404;
    await expectLater(
      TkCmsIdentityTokenProvider(
        httpClientFactory: failing,
        audience: audience,
      ).token(),
      throwsA(anything),
    );
  });
}
