import 'dart:convert';

import 'package:tkcms_common/tkcms_api.dart';

import 'trigger_defs.dart';

/// Calls the `cron` command ([commandCron]) of the https command function
/// at [commandUri] for [app], and waits for its answer: what a schedule of
/// a trigger app runs (Node, or a Dart-native scheduled function).
///
/// POSTs `ApiRequest(command: cron)` with its `app` set to [app] and, when
/// [cronName] is not null, an [ApiCronQuery] naming the cron work (the
/// app's `onCronCommand` routes on it; null for its single cron work).
/// [httpClientFactory] gives the client of the call.
///
/// Returns the result of the answer, its fields as sent (`toMap()`), or null
/// when the answer has none.
///
/// Throws a [TkCmsTriggerException] when the function cannot be reached, its
/// answer is not 2xx or not an api response, or the command answers an
/// error ([TkCmsTriggerException.cause] is the `ApiException`). Never
/// retried: the next run of the schedule calls again.
Future<ApiResult?> tkCmsCallCron({
  required HttpClientFactory httpClientFactory,
  required Uri commandUri,
  required String app,
  String? cronName,
}) async {
  initTkCmsApiBuilders();
  var request = ApiRequest(command: commandCron)..app.v = app;
  if (cronName != null) {
    request.setQuery(ApiCronQuery()..name.v = cronName);
  }
  var target = tkCmsCronTriggerTarget(commandUri, cronName);
  HttpClientResponse response;
  var client = httpClientFactory.newClient();
  try {
    response = await httpClientSend(
      client,
      httpMethodPost,
      commandUri,
      headers: {
        httpHeaderContentType: httpContentTypeJson,
        httpHeaderAccept: httpContentTypeJson,
      },
      body: utf8.encode(jsonEncode(request.toMap())),
    );
  } catch (e) {
    throw TkCmsTriggerException('$target unreachable', cause: e);
  } finally {
    client.close();
  }
  var body = utf8.decode(response.bodyBytes, allowMalformed: true);
  if (!response.isSuccessful) {
    throw TkCmsTriggerException(
      '$target answered ${response.statusCode}: ${tkCmsTriggerShortText(body)}',
    );
  }
  ApiResponse apiResponse;
  try {
    apiResponse = body.cv<ApiResponse>();
  } catch (e) {
    throw TkCmsTriggerException(
      '$target answered no api response: ${tkCmsTriggerShortText(body)}',
      cause: e,
    );
  }
  var error = apiResponse.error.v;
  if (error != null) {
    throw TkCmsTriggerException(
      '$target failed: ${error.message.v ?? error.code.v}',
      cause: error.exception(),
    );
  }
  var result = apiResponse.result.v;
  if (result == null) {
    return null;
  }
  return _ApiAnyResult(result);
}

/// What a cron trigger calls, as told by `info` (`ApiTriggerInfo.target`):
/// [commandUri] followed by ` cron` and ` <cronName>` when not null.
String tkCmsCronTriggerTarget(Uri commandUri, String? cronName) =>
    '$commandUri $commandCron${cronName != null ? ' $cronName' : ''}';

/// [text] cut to 200 characters, for an error message.
String tkCmsTriggerShortText(String text) =>
    text.length > 200 ? '${text.substring(0, 200)}...' : text;

/// A result of any command, its fields being the keys of the answer.
class _ApiAnyResult extends ApiResult {
  @override
  final CvFields fields;

  _ApiAnyResult(Map map)
    : fields = [for (var key in map.keys) CvField<Object?>(key.toString())] {
    fromMap(map);
  }
}
