import 'dart:convert';

import 'package:tkcms_common/tkcms_api.dart';

/// Identity tokens of the service account the code runs as on Google Cloud
/// (a Cloud Run service, a gen2 Node or Dart cloud function), read from the
/// metadata server, to call the private Cloud Run service or function at
/// [audience] (its url). The account needs `roles/run.invoker` on it.
///
/// A token is kept until 5 minutes before it expires (they last an hour).
class TkCmsIdentityTokenProvider {
  /// The metadata server endpoint of identity tokens.
  static final metadataIdentityUri = Uri.parse(
    'http://metadata.google.internal/computeMetadata/v1/instance/'
    'service-accounts/default/identity',
  );

  /// The http client factory of the calls (the metadata server is plain
  /// http).
  final HttpClientFactory httpClientFactory;

  /// The url of the called service, the `aud` of the token.
  final String audience;

  String? _token;
  DateTime? _renewAfter;

  /// A provider of tokens for [audience] fetched with clients of
  /// [httpClientFactory].
  TkCmsIdentityTokenProvider({
    required this.httpClientFactory,
    required this.audience,
  });

  /// A valid identity token for [audience], the one kept while it expires in
  /// more than 5 minutes, a new one otherwise; throws when the metadata
  /// server cannot be reached (outside Google Cloud) or answers an error.
  Future<String> token() async {
    var token = _token;
    var renewAfter = _renewAfter;
    if (token != null &&
        renewAfter != null &&
        DateTime.now().isBefore(renewAfter)) {
      return token;
    }
    var client = httpClientFactory.newClient();
    try {
      token = (await httpClientRead(
        client,
        httpMethodGet,
        metadataIdentityUri.replace(queryParameters: {'audience': audience}),
        headers: {'Metadata-Flavor': 'Google'},
      )).trim();
    } finally {
      client.close();
    }
    _token = token;
    _renewAfter = _expiry(token).subtract(const Duration(minutes: 5));
    return token;
  }

  /// `{'Authorization': 'Bearer <token>'}`, with the [token] for
  /// [audience]; throws as [token] does.
  Future<Map<String, String>> authorizationHeaders() async => {
    httpHeaderAuthorization: 'Bearer ${await token()}',
  };

  /// The `exp` of the jwt [token], or 55 minutes from now when unreadable
  /// (the token is then kept 50 minutes).
  static DateTime _expiry(String token) {
    try {
      var payload = token.split('.')[1];
      payload = payload.padRight((payload.length + 3) ~/ 4 * 4, '=');
      var map =
          jsonDecode(utf8.decode(base64Url.decode(payload)))
              as Map<String, Object?>;
      return DateTime.fromMillisecondsSinceEpoch(
        (map['exp'] as num).toInt() * 1000,
      );
    } catch (_) {
      return DateTime.now().add(const Duration(minutes: 55));
    }
  }
}
