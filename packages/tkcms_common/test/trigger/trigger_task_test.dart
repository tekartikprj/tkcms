import 'dart:convert';

import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart';
import 'package:tekartik_firebase_functions_admin_sdk/functions_admin_sdk.dart'
    show Request, Response;
import 'package:test/test.dart';
import 'package:tkcms_common/server/server_admin_sdk.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_common/tkcms_trigger.dart';

Future<void> main() async {
  late FfServer ffServer;
  late Uri runUri;
  late Uri runHeadersUri;
  var requests = <TaskQueueRequest>[];
  StateError? failWith;
  String? lastAuthorization;

  Future<void> handler(TaskQueueRequest request) async {
    var error = failWith;
    if (error != null) {
      throw error;
    }
    requests.add(request);
  }

  setUpAll(() async {
    var services = await initFirebaseServicesMemory();
    var context = await services.initServer();
    var ff = context.functions;
    ff['run'] = ff.https.onRequest(
      (request) => tkCmsHandleForwardedTask(request, handler),
    );
    ff['runheaders'] = ff.https.onRequest((request) {
      lastAuthorization = request.headers.value(httpHeaderAuthorization);
      return tkCmsHandleForwardedTask(request, handler);
    });
    ffServer = await ff.serve();
    runUri = ffServer.uri.replace(path: 'run');
    runHeadersUri = ffServer.uri.replace(path: 'runheaders');
  });
  tearDownAll(() async {
    await ffServer.close();
  });
  setUp(() {
    requests.clear();
    failWith = null;
    lastAuthorization = null;
  });

  Future<HttpClientResponse> post(Object body) async {
    var client = httpClientFactoryMemory.newClient();
    try {
      return await httpClientSend(
        client,
        httpMethodPost,
        runUri,
        headers: {httpHeaderContentType: httpContentTypeJson},
        body: body is String ? body : jsonEncode(body),
      );
    } finally {
      client.close();
    }
  }

  test('forwarded task: 200, 500, 400', () async {
    var forwarder = tkCmsTaskForwarder(
      httpClientFactory: httpClientFactoryMemory,
      runUri: runUri,
    );
    const task = TaskQueueRequestData(data: {'a': 1}, id: 't1', queueName: 'q');

    // The handler completes: 200, the forwarder completes.
    await forwarder(task);
    expect(requests, hasLength(1));

    // The handler throws: 500, the forwarder throws (Cloud Tasks retries).
    failWith = StateError('job failed');
    await expectLater(
      forwarder(task),
      throwsA(
        isA<TkCmsTriggerException>().having(
          (e) => e.message,
          'message',
          contains('500'),
        ),
      ),
    );
    failWith = null;

    // Not a forwarded task: 400, the handler is not called.
    expect((await post('x')).statusCode, httpStatusCodeBadRequest);
    expect((await post({'data': 1})).statusCode, httpStatusCodeBadRequest);
    expect(
      (await post({
        'id': 't1',
        'queueName': 'q',
        'retryCount': '0',
        'executionCount': 0,
      })).statusCode,
      httpStatusCodeBadRequest,
    );
    expect(requests, hasLength(1));

    // The forwarder throws on a 400 too.
    var badForwarder = tkCmsTaskForwarder(
      httpClientFactory: httpClientFactoryMemory,
      runUri: runUri.replace(path: 'nothing'),
    );
    await expectLater(
      badForwarder(task),
      throwsA(isA<TkCmsTriggerException>()),
    );
    // Unreachable.
    var unreachableForwarder = tkCmsTaskForwarder(
      httpClientFactory: httpClientFactoryMemory,
      runUri: runUri.replace(port: 1),
    );
    await expectLater(
      unreachableForwarder(task),
      throwsA(isA<TkCmsTriggerException>()),
    );
  });

  test(
    'forwarded task carries data, id, queue name, retry and execution counts',
    () async {
      var forwarder = tkCmsTaskForwarder(
        httpClientFactory: httpClientFactoryMemory,
        runUri: runHeadersUri,
        headers: () async => {httpHeaderAuthorization: 'Bearer token1'},
      );
      await forwarder(
        const TaskQueueRequestData(
          data: {
            'jobId': 'j1',
            'list': [1, 'two'],
          },
          id: 'task1',
          queueName: 'queue1',
          retryCount: 2,
          executionCount: 3,
        ),
      );
      var request = requests.single;
      expect(request.data, {
        'jobId': 'j1',
        'list': [1, 'two'],
      });
      expect(request.id, 'task1');
      expect(request.queueName, 'queue1');
      expect(request.retryCount, 2);
      expect(request.executionCount, 3);
      expect(lastAuthorization, 'Bearer token1');

      // No data, no headers.
      requests.clear();
      await tkCmsTaskForwarder(
        httpClientFactory: httpClientFactoryMemory,
        runUri: runHeadersUri,
      )(const TaskQueueRequestData(data: null, id: 'task2', queueName: 'q'));
      request = requests.single;
      expect(request.data, isNull);
      expect(request.id, 'task2');
      expect(request.retryCount, 0);
      expect(request.executionCount, 0);
      expect(lastAuthorization, isNull);

      // The wire format.
      requests.clear();
      var response = await post({
        'data': {'x': 1},
        'id': 'task3',
        'queueName': 'queue3',
        'retryCount': 1,
        'executionCount': 1,
      });
      expect(response.statusCode, httpStatusCodeOk);
      request = requests.single;
      expect(request.data, {'x': 1});
      expect(request.id, 'task3');
      expect(request.queueName, 'queue3');
      expect(request.retryCount, 1);
      expect(request.executionCount, 1);
    },
  );

  test('forwarded task on the Dart runtime: 200, 500, 400', () async {
    // The run function of a Dart (admin sdk) functions package, as
    // `firebase.https.onRequest` calls it.
    Future<Response> send(Object body) => tkCmsHandleForwardedTaskAdminSdk(
      Request(
        httpMethodPost,
        Uri.parse('http://localhost/run'),
        headers: {httpHeaderContentType: httpContentTypeJson},
        body: body is String ? body : jsonEncode(body),
      ),
      handler,
    );
    var response = await send({
      'data': {'x': 1},
      'id': 'task4',
      'queueName': 'queue4',
      'retryCount': 2,
      'executionCount': 1,
    });
    expect(response.statusCode, httpStatusCodeOk);
    var request = requests.single;
    expect(request.data, {'x': 1});
    expect(request.id, 'task4');
    expect(request.queueName, 'queue4');
    expect(request.retryCount, 2);
    expect(request.executionCount, 1);

    // The handler throws: 500 (the forwarder throws, Cloud Tasks retries).
    failWith = StateError('job failed');
    response = await send({
      'data': null,
      'id': 'task5',
      'queueName': 'queue5',
      'retryCount': 0,
      'executionCount': 0,
    });
    expect(response.statusCode, httpStatusCodeInternalServerError);
    expect(await response.readAsString(), contains('task5'));
    failWith = null;

    // Not a forwarded task: 400, the handler is not called.
    requests.clear();
    expect((await send('x')).statusCode, httpStatusCodeBadRequest);
    expect((await send('')).statusCode, httpStatusCodeBadRequest);
    expect((await send([1])).statusCode, httpStatusCodeBadRequest);
    expect((await send({'data': 1})).statusCode, httpStatusCodeBadRequest);
    expect(requests, isEmpty);
  });
}
