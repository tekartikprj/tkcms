import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/firebase/firestore.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_common/tkcms_trigger.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';

/// The enqueued tasks, then dispatched to [inner] (in process).
class _RecordingTaskQueueService implements TaskQueueService {
  final TaskQueueServiceMemory inner;
  final enqueued = <(String, String?, Map<String, Object?>, String?)>[];

  _RecordingTaskQueueService(this.inner);

  @override
  TaskQueue taskQueue(String functionName, {String? region}) =>
      _RecordingTaskQueue(this, functionName, region);
}

class _RecordingTaskQueue implements TaskQueue {
  final _RecordingTaskQueueService service;
  @override
  final String functionName;
  final String? region;

  _RecordingTaskQueue(this.service, this.functionName, this.region);

  @override
  Future<void> enqueue(
    Map<String, Object?> data, {
    TaskQueueEnqueueOptions? options,
  }) async {
    service.enqueued.add((functionName, region, data, options?.uri));
    await service.inner
        .taskQueue(functionName, region: region)
        .enqueue(data, options: options);
  }
}

Future<void> main() async {
  test('the reference triggers of each flavor', () {
    var dev = TkCmsTestTriggerDefs(FlavorContext.dev);
    var prod = TkCmsTestTriggerDefs(FlavorContext.prod);
    expect(dev.app, 'tkcms_dev');
    expect(prod.app, 'tkcms_prod');
    expect(dev.commandFunction, functionCommandDartV2Dev);
    expect(prod.commandFunction, functionCommandDartV2Prod);
    expect(dev.taskRunFunction, 'taskrundartv2dev');
    expect(prod.taskRunFunction, 'taskrundartv2prod');

    var cron = dev.cronTriggerDef;
    expect(cron.name, 'cronv2dev');
    expect(cron.schedule, '0 4 * * *');
    expect(cron.timeZone, 'Europe/Paris');
    expect(cron.cronName, isNull);
    // Each flavor its own schedule text: the Dart-native scheduled function
    // is named after it.
    expect(prod.cronTriggerDef.name, 'cronv2prod');
    expect(prod.cronTriggerDef.schedule, '0 3 * * *');

    var runUri = Uri.parse('https://run.example/taskrundartv2dev');
    var task = dev.taskForwarderDef(runUri: runUri);
    expect(task.name, 'taskv2dev');
    expect(task.runUri, runUri);
    expect(
      (
        task.maxAttempts,
        task.minBackoffSeconds,
        task.maxConcurrentDispatches,
        task.timeoutSeconds,
      ),
      (3, 10, 1, 360),
    );
    expect(prod.taskForwarderDef(runUri: runUri).name, 'taskv2prod');

    expect(
      tkCmsTestFunctionEmulatorUri(
        projectId: 'demo-project',
        name: 'taskv2dev',
      ).toString(),
      'http://127.0.0.1:5001/demo-project/europe-west1/taskv2dev',
    );
    // Deployed, a Dart function is called by its Cloud Run url.
    expect(
      tkCmsTestFunctionCloudRunUri(
        name: 'taskrundartv2dev',
        cloudRunDomain: 'abcdefghij-ew.a.run.app',
      ).toString(),
      'https://taskrundartv2dev-abcdefghij-ew.a.run.app',
    );
  });

  test(
    'outside the emulator the test server writes and enqueues nothing',
    () async {
      var services = await initFirebaseServicesMemory();
      var context = await services.initServer();
      var tasks = TaskQueueServiceMemory();
      var taskQueueService = _RecordingTaskQueueService(tasks);
      var app = TkCmsTestTriggerServerApp(
        context: TkCmsServerAppContext(
          firebaseContext: context,
          flavorContext: FlavorContext.dev,
        ),
        taskQueueService: taskQueueService,
      );
      expect(app.emulator, isFalse);
      var defs = app.triggerDefs;

      // cron: the base one, nothing recorded.
      expect(
        await app.onCommand(ApiRequest(command: commandCron)..app.v = defs.app),
        isA<ApiEmpty>(),
      );
      // enqueue: refused, no retry, nothing enqueued.
      await expectLater(
        app.onCommand(
          ApiRequest(command: apiCommandTestTriggerEnqueue)
            ..setQuery(ApiTestTriggerEnqueueQuery()..runId.v = 'run1'),
        ),
        throwsA(
          isA<ApiException>().having(
            (e) => e.error?.noRetry.v,
            'noRetry',
            isTrue,
          ),
        ),
      );
      expect(taskQueueService.enqueued, isEmpty);
      // A forwarded task is acknowledged, not recorded.
      await app.onTriggerTask(
        const TaskQueueRequestData(
          data: {'runId': 'run1', 'failUntil': 1},
          id: 't',
          queueName: 'q',
        ),
      );
      expect(
        (await context.firestore.collection(defs.cronRecordsPath).get()).docs,
        isEmpty,
      );
      expect(
        (await context.firestore.collection(defs.taskRecordsPath).get()).docs,
        isEmpty,
      );
      await tasks.close();
    },
  );

  group('the chain in process', () {
    var defs = TkCmsTestTriggerDefs(FlavorContext.dev);
    late FfServer ffServer;
    late Firestore firestore;
    late TkCmsTestTriggerServerApp target;
    late TkCmsTriggerApp stub;
    late TaskQueueServiceMemory tasks;
    late _RecordingTaskQueueService taskQueueService;

    setUpAll(() async {
      var services = await initFirebaseServicesMemory();
      var context = await services.initServer();
      firestore = context.firestore;
      var ff = context.functions;
      tasks = TaskQueueServiceMemory();
      taskQueueService = _RecordingTaskQueueService(tasks);
      var serverAppContext = TkCmsServerAppContext(
        firebaseContext: context,
        flavorContext: FlavorContext.dev,
      );
      // The Dart functions: the command function and the run function.
      target = TkCmsTestTriggerServerApp(
        context: serverAppContext,
        taskQueueService: taskQueueService,
        emulator: true,
      );
      target.initFunctions();
      ff[defs.taskRunFunction] = ff.https.onRequest(
        (request) => tkCmsHandleForwardedTask(request, target.onTriggerTask),
      );
      ffServer = await ff.serve();
      // The stub, its handlers called in process.
      stub = TkCmsTriggerApp(
        context: serverAppContext,
        cronCommandUri: ffServer.uri.replace(path: target.command),
        cronApp: defs.app,
        cronTriggers: [defs.cronTriggerDef],
        taskForwarders: [
          defs.taskForwarderDef(
            runUri: ffServer.uri.replace(path: defs.taskRunFunction),
          ),
        ],
        httpClientFactory: httpClientFactoryMemory,
      );
      var forwarderDef = stub.taskForwarders.single;
      tasks.onTaskDispatched(
        forwarderDef.name,
        tkCmsTaskForwarder(
          httpClientFactory: httpClientFactoryMemory,
          runUri: forwarderDef.runUri,
        ),
        maxAttempts: forwarderDef.maxAttempts,
      );
    });
    tearDownAll(() async {
      await tasks.close();
      await ffServer.close();
    });

    test('the schedule of the stub reaches onCronCommand', () async {
      await stub.onCronTrigger(stub.cronTriggers.single);
      var records =
          (await firestore.collection(defs.cronRecordsPath).get()).docs;
      expect(records, hasLength(1));
      expect(records.single.data['app'], 'tkcms_dev');
      expect(records.single.data['cronName'], isNull);
      expect(records.single.data['at'], isA<String>());
    });

    test('a task enqueued by the Dart command reaches the run handler, '
        'retried once', () async {
      var request = ApiRequest(command: apiCommandTestTriggerEnqueue)
        ..setQuery(
          ApiTestTriggerEnqueueQuery()
            ..runId.v = 'run1'
            ..failUntil.v = 1,
        );
      await target.onCommand(request);
      var (name, region, data, uri) = taskQueueService.enqueued.single;
      expect(name, 'taskv2dev');
      expect(region, 'europe-west1');
      expect(data, {'runId': 'run1', 'failUntil': 1});
      // The emulator url of the task function (emulator: true).
      expect(
        uri,
        'http://127.0.0.1:5001/${target.firebaseContext.projectId}/'
        'europe-west1/taskv2dev',
      );
      await tasks.waitForTasks();
      expect(tasks.taskErrors, isEmpty);

      var records = {
        for (var doc
            in (await firestore.collection(defs.taskRecordsPath).get()).docs)
          doc.ref.id: doc.data,
      };
      expect(records.keys, unorderedEquals(['run1_0', 'run1_1']));
      expect(records['run1_0']!['failed'], isTrue);
      expect(records['run1_0']!['retryCount'], 0);
      expect(records['run1_1']!['failed'], isFalse);
      expect(records['run1_1']!['retryCount'], 1);
      expect(records['run1_1']!['runId'], 'run1');
      expect(records['run1_1']!['queueName'], 'taskv2dev');
      expect(records['run1_1']!['taskId'], isNotEmpty);
    });

    test('a task without a run id is acknowledged, not recorded', () async {
      Future<List<String>> recordIds() async => [
        for (var doc
            in (await firestore.collection(defs.taskRecordsPath).get()).docs)
          doc.ref.id,
      ];
      var before = await recordIds();
      // Completes (a 2xx for Cloud Tasks): never retried.
      await target.onTriggerTask(
        const TaskQueueRequestData(data: {'x': 1}, id: 't', queueName: 'q'),
      );
      await target.onTriggerTask(
        const TaskQueueRequestData(data: null, id: 't', queueName: 'q'),
      );
      await target.onTriggerTask(
        const TaskQueueRequestData(
          data: {'runId': 'a/b'},
          id: 't',
          queueName: 'q',
        ),
      );
      expect(await recordIds(), unorderedEquals(before));
    });
  });
}
