import 'dart:convert';

import 'package:tekartik_firebase_functions/firebase_functions.dart'
    show ExpressHttpRequest, ExpressHttpRequestExt;
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueHandler, TaskQueueRequest, TaskQueueRequestData;
import 'package:tkcms_common/tkcms_api.dart';

import 'trigger_cron.dart' show tkCmsTriggerShortText;
import 'trigger_defs.dart';

const _keyData = 'data';
const _keyId = 'id';
const _keyQueueName = 'queueName';
const _keyRetryCount = 'retryCount';
const _keyExecutionCount = 'executionCount';

/// The handler of a task queue function forwarding each task to the private
/// run function at [runUri]: what a task forwarder of a trigger app runs
/// (Node, or a Dart-native task function through
/// `firebase.taskQueueHandler`).
///
/// POSTs the task as json (read by [tkCmsHandleForwardedTask]):
///
/// ```json
/// {"data": {"jobId": "..."}, "id": "...", "queueName": "...",
///  "retryCount": 0, "executionCount": 0}
/// ```
///
/// `data` being the task data as enqueued, with the headers given by
/// [headers] if any
/// (the `Authorization` of an identity token, see
/// `TkCmsIdentityTokenProvider`), using a client of [httpClientFactory].
///
/// The returned handler completes on a 2xx answer, throws a
/// [TkCmsTriggerException] when the run function cannot be reached or
/// answers anything else: Cloud Tasks then retries the task.
TaskQueueHandler tkCmsTaskForwarder({
  required HttpClientFactory httpClientFactory,
  required Uri runUri,
  Future<Map<String, String>> Function()? headers,
}) {
  return (TaskQueueRequest request) async {
    var body = jsonEncode({
      _keyData: request.data,
      _keyId: request.id,
      _keyQueueName: request.queueName,
      _keyRetryCount: request.retryCount,
      _keyExecutionCount: request.executionCount,
    });
    var target = 'task ${request.id} to $runUri';
    var requestHeaders = <String, String>{
      httpHeaderContentType: httpContentTypeJson,
      ...?await headers?.call(),
    };
    HttpClientResponse response;
    var client = httpClientFactory.newClient();
    try {
      response = await httpClientSend(
        client,
        httpMethodPost,
        runUri,
        headers: requestHeaders,
        body: utf8.encode(body),
      );
    } catch (e) {
      throw TkCmsTriggerException('$target unreachable', cause: e);
    } finally {
      client.close();
    }
    if (!response.isSuccessful) {
      var text = utf8.decode(response.bodyBytes, allowMalformed: true);
      throw TkCmsTriggerException(
        '$target answered ${response.statusCode}: '
        '${tkCmsTriggerShortText(text)}',
      );
    }
  };
}

/// Answers a task forwarded by [tkCmsTaskForwarder] (the body of an https
/// run function): runs [handler] with the task, as a Dart-native task
/// function would, so that both call the same handler (e.g.
/// `TkCmsJobRunner.onTask`).
///
/// Answers 400 when the body is not a forwarded task (a json object with an
/// `id` and a `queueName` strings, `retryCount` and `executionCount`
/// integers, any `data`), without calling [handler]; 200 when [handler]
/// completes; 500 when it throws (logged), so that the forwarder throws and
/// Cloud Tasks retries the task.
Future<void> tkCmsHandleForwardedTask(
  ExpressHttpRequest request,
  TaskQueueHandler handler,
) async {
  var task = _forwardedTaskOrNull(request);
  var response = request.response;
  if (task == null) {
    response.statusCode = httpStatusCodeBadRequest;
    await response.send('not a forwarded task');
    return;
  }
  try {
    await handler(task);
  } catch (e) {
    // ignore: avoid_print
    print('forwarded task ${task.id} (${task.queueName}) error: $e');
    response.statusCode = httpStatusCodeInternalServerError;
    await response.send('task ${task.id} failed: $e');
    return;
  }
  response.statusCode = httpStatusCodeOk;
  await response.send('ok');
}

TaskQueueRequest? _forwardedTaskOrNull(ExpressHttpRequest request) {
  Map<String, Object?>? map;
  try {
    map = request.bodyAsMapOrNull;
  } catch (_) {
    return null;
  }
  return tkCmsForwardedTaskFromBodyOrNull(map);
}

/// The task sent by [tkCmsTaskForwarder] in [body] (its decoded json), null
/// when [body] is not one: a json object with an `id` and a `queueName`
/// strings, `retryCount` and `executionCount` numbers, any `data`.
///
/// Shared by [tkCmsHandleForwardedTask] and its Dart runtime (admin sdk)
/// counterpart.
TaskQueueRequest? tkCmsForwardedTaskFromBodyOrNull(Object? body) {
  if (body is! Map) {
    return null;
  }
  var map = body;
  var id = map[_keyId];
  var queueName = map[_keyQueueName];
  var retryCount = map[_keyRetryCount];
  var executionCount = map[_keyExecutionCount];
  if (id is! String ||
      queueName is! String ||
      retryCount is! num ||
      executionCount is! num) {
    return null;
  }
  return TaskQueueRequestData(
    data: map[_keyData],
    id: id,
    queueName: queueName,
    retryCount: retryCount.toInt(),
    executionCount: executionCount.toInt(),
  );
}
