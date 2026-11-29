import 'dart:typed_data';

import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueue, TaskQueueEnqueueOptions;
import 'package:test/test.dart';
import 'package:tkcms_common/src/app/tkcms_app.dart';
import 'package:tkcms_common/src/flavor/flavor.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firestore.dart';
import 'package:tkcms_common/tkcms_job.dart';
import 'package:tkcms_common/tkcms_server.dart';

const _def = TkCmsJobQueueDef(id: 'q');

/// Accepts the tasks, runs none: the test calls the runner itself.
class _SilentTaskQueue implements TaskQueue {
  @override
  String get functionName => 'jobfunction';

  @override
  Future<void> enqueue(
    Map<String, Object?> data, {
    TaskQueueEnqueueOptions? options,
  }) async {}
}

class _App extends TkCmsServerAppV2 with TkCmsJobServerAppMixin {
  @override
  late final TkCmsJobService jobService = TkCmsJobService(
    firestore: firestore,
    appId: 'app1',
    queues: const [_def],
    taskQueue: (_) => _SilentTaskQueue(),
  );

  _App({required super.context})
    : super(apiVersion: apiVersion2, version: Version(1, 2, 3));

  @override
  Future<ApiResult> onCommand(ApiRequest apiRequest) async {
    return await onJobCommand(apiRequest) ?? await super.onCommand(apiRequest);
  }
}

Future<void> main() async {
  late TkCmsApiServiceBaseV2 apiService;
  late FfServer ffServerHttp;
  late _App app;
  late TkCmsJobRunner runner;

  setUpAll(() async {
    var ffServicesContext = await initFirebaseServicesMemory();
    var ffServerContext = await ffServicesContext.initServer();
    var ff = ffServerContext.functions;
    app = _App(
      context: TkCmsServerAppContext(
        firebaseContext: ffServerContext,
        flavorContext: FlavorContext.test,
      ),
    );
    runner = TkCmsJobRunner(
      service: app.jobService,
      handlers: {
        _def.id: (context) async {
          await context.writeFile(
            'output',
            TkCmsJobFileData(
              bytes: Uint8List.fromList([1, 2, 3]),
              mimeType: 'image/png',
            ),
          );
          return TkCmsJobResult(output: newModel()..['n'] = 1);
        },
      },
    );
    app.initFunctions();
    var ffServer = await ff.serve();
    ffServerHttp = ffServer;
    var ffContext = firebaseFunctionsContextSimOrNull = await ffServicesContext
        .init(
          firebaseApp: ffServerContext.firebaseApp,
          ffServer: ffServer,
          serverApp: app,
        );
    apiService = TkCmsApiServiceBaseV2(
      apiVersion: apiVersion2,
      callableApi: ffContext.functionsCall.callable(app.callCommand),
      httpClientFactory: httpClientFactoryMemory,
      httpsApiUri: ffServerHttp.uri.replace(path: app.command),
      app: tkCmsAppDev,
    );
    await apiService.initClient();
  });
  tearDownAll(() async {
    await ffServerHttp.close();
  });

  test('get, file, cancel through the api', () async {
    var info = await app.jobService.create(_def);
    var jobId = info.jobId;

    var queued = await apiService.getJob(jobId);
    expect(queued.jobId.v, jobId);
    expect(queued.status.v, 'queued');
    expect(queued.ahead.v, 0);
    expect(queued.running.v, 0);
    expect(queued.concurrency.v, 1);
    expect(queued.avgDurationMs.v, 15000);
    expect(queued.startInMs.v, 0);
    expect(queued.doneInMs.v, 15000);
    expect(queued.leftMs.v, isNull);
    expect(queued.output.v, isNull);

    await runner.run(queueId: _def.id, jobId: jobId, attempt: 1);

    var done = await apiService.getJob(jobId);
    expect(done.status.v, 'done');
    expect(done.output.v, {'n': 1});
    expect(done.errorCode.v, isNull);
    expect(done.doneInMs.v, isNull);

    var file = await apiService.getJobFile(jobId, 'output');
    expect(file.mimeType.v, 'image/png');
    expect(base64Decode(file.content.v!), [1, 2, 3]);
    expect(file.content.v, base64Encode([1, 2, 3]));

    // http transport too
    var viaHttp = await apiService.getApiResult<ApiJobResult>(
      ApiRequest()
        ..command.v = apiCommandJobGet
        ..data.v = (ApiJobQuery()..jobId.v = jobId).toMap(),
      preferHttp: true,
    );
    expect(viaHttp.status.v, 'done');

    await expectLater(
      apiService.getJobFile(jobId, 'nope'),
      throwsA(
        isA<ApiException>().having(
          (e) => e.error?.code.v,
          'code',
          tkCmsJobErrorFileNotFound,
        ),
      ),
    );
  });

  test('unknown job', () async {
    final stopwatch = Stopwatch()..start();
    await expectLater(
      apiService.getJob('nope'),
      throwsA(
        isA<ApiException>()
            .having((e) => e.error?.code.v, 'code', 'job_not_found')
            .having((e) => e.error?.noRetry.v, 'noRetry', isTrue),
      ),
    );
    // Not retried: a retry would wait 500 ms at least.
    expect(stopwatch.elapsedMilliseconds, lessThan(500));
  });

  test('cancel', () async {
    var info = await app.jobService.create(_def);
    var canceled = await apiService.cancelJob(info.jobId);
    expect(canceled.jobId.v, info.jobId);
    expect(canceled.status.v, 'canceled');
    expect((await apiService.getJob(info.jobId)).status.v, 'canceled');
    await expectLater(
      apiService.cancelJob('nope'),
      throwsA(
        isA<ApiException>().having(
          (e) => e.error?.code.v,
          'code',
          tkCmsJobErrorNotFound,
        ),
      ),
    );
  });

  test('other commands are not answered by the mixin', () async {
    expect(
      await app.onJobCommand(ApiRequest()..command.v = commandTimestamp),
      isNull,
    );
  });

  test('result from info and exception mapping', () {
    var error = apiExceptionFromJobException(
      TkCmsJobException('c', message: 'm', noRetry: true),
    ).error!;
    expect(error.code.v, 'c');
    expect(error.message.v, 'm');
    expect(error.noRetry.v, isTrue);
    // Always noRetry for the client, whatever the flag of the exception.
    expect(
      apiExceptionFromJobException(TkCmsJobException('c')).error!.noRetry.v,
      isTrue,
    );
  });
}
