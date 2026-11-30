import 'package:http/testing.dart';
import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_common/tkcms_trigger.dart';

class _RecordedSchedule implements ScheduleFunction {
  final ScheduleOptions options;
  final ScheduleHandler handler;

  _RecordedSchedule(this.options, this.handler);
}

class _RecordedTaskQueue implements TaskQueueFunction {
  final TaskQueueFunctionOptions options;
  final TaskQueueHandler handler;

  _RecordedTaskQueue(this.options, this.handler);
}

class _Scheduler with SchedulerFunctionsDefaultMixin {
  @override
  ScheduleFunction onSchedule(
    ScheduleOptions scheduleOptions,
    ScheduleHandler handler,
  ) => _RecordedSchedule(scheduleOptions, handler);
}

class _TaskQueues with TaskQueueFunctionsDefaultMixin {
  @override
  TaskQueueFunction onTaskDispatched(
    TaskQueueFunctionOptions options,
    TaskQueueHandler handler,
  ) => _RecordedTaskQueue(options, handler);
}

/// Records the triggers (as Node does, through the abstraction), serves the
/// https functions with [delegate].
class _RecordingFunctions with FirebaseFunctionsDefaultMixin {
  final FirebaseFunctions delegate;
  final registered = <String, FirebaseFunction>{};

  _RecordingFunctions(this.delegate);

  @override
  Type get type => FirebaseFunctions;

  @override
  void dispose() {}

  @override
  HttpsFunctions get https => delegate.https;

  @override
  final SchedulerFunctions scheduler = _Scheduler();

  @override
  final TaskQueueFunctions taskQueues = _TaskQueues();

  @override
  void operator []=(String key, FirebaseFunction function) {
    registered[key] = function;
    delegate[key] = function;
  }
}

class _Event implements ScheduleEvent {
  @override
  String? get jobName => null;

  @override
  String? get scheduleTime => null;
}

/// The Dart command function the cron triggers call.
class _TargetApp extends TkCmsServerAppV2 {
  final calls = <(String?, String?)>[];

  _TargetApp({required super.context}) : super(apiVersion: apiVersion2);

  @override
  Future<ApiResult> onCronCommand(ApiRequest apiRequest) async {
    calls.add((
      apiRequest.app.v,
      apiRequest.queryOrNull<ApiCronQuery>()?.name.v,
    ));
    return ApiEmpty();
  }
}

class _TestTriggerApp extends TkCmsTriggerApp {
  final audiences = <Uri>[];

  _TestTriggerApp({
    required super.context,
    required super.cronCommandUri,
    required super.cronApp,
    super.cronTriggers,
    super.taskForwarders,
    super.version,
  }) : super(httpClientFactory: httpClientFactoryMemory);

  @override
  Future<Map<String, String>> Function(Uri audience)
  get triggerIdentityHeaders => (audience) async {
    audiences.add(audience);
    return {httpHeaderAuthorization: 'Bearer test'};
  };
}

Future<void> main() async {
  late FfServer ffServer;
  late FirebaseContext context;
  late _TargetApp target;
  late Uri commandUri;
  late Uri runUri;
  var tasks = <TaskQueueRequest>[];
  var authorizations = <String?>[];

  setUpAll(() async {
    var services = await initFirebaseServicesMemory();
    context = await services.initServer();
    var ff = context.functions;
    // The Dart side, prod flavor: commandv2prod.
    target = _TargetApp(
      context: TkCmsServerAppContext(
        firebaseContext: context,
        flavorContext: FlavorContext.prod,
      ),
    );
    target.initFunctions();
    ff['jobrun'] = ff.https.onRequest((request) {
      authorizations.add(request.headers.value(httpHeaderAuthorization));
      return tkCmsHandleForwardedTask(request, (task) async {
        tasks.add(task);
      });
    });
    ffServer = await ff.serve();
    commandUri = ffServer.uri.replace(path: target.command);
    runUri = ffServer.uri.replace(path: 'jobrun');
  });
  tearDownAll(() async {
    await ffServer.close();
  });

  test('trigger app registers its triggers and lists them in info', () async {
    var functions = _RecordingFunctions(context.functions);
    var app = _TestTriggerApp(
      context: TkCmsServerAppContext(
        firebaseContext: context.copyWith(functions: functions),
        flavorContext: FlavorContext.dev,
      ),
      version: Version(1, 2, 3),
      cronCommandUri: commandUri,
      cronApp: 'app1',
      cronTriggers: const [
        TkCmsCronTriggerDef(
          name: 'crondaily',
          schedule: '0 3 * * *',
          timeZone: 'Europe/Paris',
        ),
        TkCmsCronTriggerDef(
          name: 'croncleanup',
          schedule: 'every 15 minutes',
          cronName: 'cleanup',
          timeoutSeconds: 120,
        ),
      ],
      taskForwarders: [TkCmsTaskForwarderDef(name: 'jobqueue', runUri: runUri)],
    );
    app.initFunctions();

    // The triggers, then the command functions of the stub (its info).
    expect(functions.registered.keys, [
      'crondaily',
      'croncleanup',
      'jobqueue',
      functionCommandV2Dev,
      callableFunctionCommandV2Dev,
    ]);
    var daily = functions.registered['crondaily'] as _RecordedSchedule;
    expect(daily.options.schedule, '0 3 * * *');
    expect(daily.options.timeZone, 'Europe/Paris');
    expect(daily.options.region, regionBelgium);
    expect(daily.options.timeoutSeconds, isNull);
    var cleanup = functions.registered['croncleanup'] as _RecordedSchedule;
    expect(cleanup.options.schedule, 'every 15 minutes');
    expect(cleanup.options.timeZone, isNull);
    expect(cleanup.options.timeoutSeconds, 120);
    var queue = functions.registered['jobqueue'] as _RecordedTaskQueue;
    expect(queue.options.maxAttempts, 3);
    expect(queue.options.minBackoffSeconds, 10);
    expect(queue.options.maxConcurrentDispatches, 1);
    expect(queue.options.timeoutSeconds, 360);
    expect(queue.options.region, regionBelgium);

    // The schedules call the cron command of the app.
    await daily.handler(_Event());
    await cleanup.handler(_Event());
    expect(target.calls, [('app1', null), ('app1', 'cleanup')]);

    // The task is forwarded with the identity of the run uri.
    await queue.handler(
      const TaskQueueRequestData(
        data: {'jobId': 'j1'},
        id: 'task1',
        queueName: 'jobqueue',
        retryCount: 1,
        executionCount: 1,
      ),
    );
    expect(tasks.single.data, {'jobId': 'j1'});
    expect(tasks.single.retryCount, 1);
    expect(app.audiences, [runUri]);
    expect(authorizations, ['Bearer test']);

    // info, through the stub's command function.
    var apiService = TkCmsApiServiceBaseV2(
      apiVersion: apiVersion2,
      httpClientFactory: httpClientFactoryMemory,
      httpsApiUri: ffServer.uri.replace(path: app.command),
      app: 'app1',
    );
    var info = await apiService.getInfo();
    expect(info.version.v, '1.2.3');
    expect(info.triggers.v!.map((trigger) => trigger.toMap()), [
      {
        'kind': 'schedule',
        'name': 'crondaily',
        'schedule': '0 3 * * *',
        'timeZone': 'Europe/Paris',
        'target': '$commandUri cron',
      },
      {
        'kind': 'schedule',
        'name': 'croncleanup',
        'schedule': 'every 15 minutes',
        'target': '$commandUri cron cleanup',
      },
      {
        'kind': 'task',
        'name': 'jobqueue',
        'maxAttempts': 3,
        'minBackoffSeconds': 10,
        'maxConcurrentDispatches': 1,
        'target': '$runUri',
      },
    ]);
    await apiService.close();

    // A plain server tells no trigger.
    var plainInfo =
        await target.onGetInfoCommand(ApiRequest(command: commandInfo))
            as ApiGetInfoResult;
    expect(plainInfo.triggers.v, isNull);
  });

  test(
    'a runtime without triggers skips them, info still lists them',
    () async {
      // The memory functions have no scheduler nor task queues.
      var services = await initFirebaseServicesMemory();
      var memoryContext = await services.initServer();
      var app = TkCmsTriggerApp(
        context: TkCmsServerAppContext(
          firebaseContext: memoryContext,
          flavorContext: FlavorContext.dev,
        ),
        cronCommandUri: commandUri,
        cronApp: 'app1',
        cronTriggers: const [
          TkCmsCronTriggerDef(name: 'crondaily', schedule: '0 3 * * *'),
        ],
        taskForwarders: [
          TkCmsTaskForwarderDef(name: 'jobqueue', runUri: runUri),
        ],
      );
      var printed = <String>[];
      runZoned(
        app.initFunctions,
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) => printed.add(line),
        ),
      );
      expect(printed, [contains('crondaily'), contains('jobqueue')]);
      var info =
          await app.onGetInfoCommand(ApiRequest(command: commandInfo))
              as ApiGetInfoResult;
      expect(info.triggers.v!.map((trigger) => trigger.name.v), [
        'crondaily',
        'jobqueue',
      ]);
    },
  );

  test('default identity headers: a token per audience, none without '
      'metadata server', () async {
    var audiences = <String?>[];
    var metadataUp = true;
    var app = TkCmsTriggerApp(
      context: TkCmsServerAppContext(
        firebaseContext: context,
        flavorContext: FlavorContext.dev,
      ),
      cronCommandUri: commandUri,
      cronApp: 'app1',
      // A fake metadata server.
      httpClientFactory: _MockClientFactory(
        MockClient((request) async {
          if (!metadataUp) {
            throw StateError('no metadata server');
          }
          var audience = request.url.queryParameters['audience'];
          audiences.add(audience);
          return Response('token-$audience', httpStatusCodeOk);
        }),
      ),
    );
    var uri1 = Uri.parse('https://example.com/run1');
    var uri2 = Uri.parse('https://example.com/run2');
    expect(await app.triggerIdentityHeaders(uri1), {
      httpHeaderAuthorization: 'Bearer token-$uri1',
    });
    expect(await app.triggerIdentityHeaders(uri2), {
      httpHeaderAuthorization: 'Bearer token-$uri2',
    });
    // Kept per audience.
    expect(await app.triggerIdentityHeaders(uri1), {
      httpHeaderAuthorization: 'Bearer token-$uri1',
    });
    expect(audiences, ['$uri1', '$uri2']);

    // Without metadata server (the emulator): no header, no throw, logged as
    // an error naming the audience (a structured log line: a deployed
    // private function refuses the call).
    metadataUp = false;
    var printed = <String>[];
    var headers = await runZoned(
      () => app.triggerIdentityHeaders(Uri.parse('https://example.com/run3')),
      zoneSpecification: ZoneSpecification(
        print: (self, parent, zone, line) => printed.add(line),
      ),
    );
    expect(headers, isEmpty);
    expect(printed, hasLength(1));
    var log = jsonDecode(printed.single) as Map;
    expect(log['severity'], 'ERROR');
    expect(log['message'], contains('audience https://example.com/run3'));
    expect(log['message'], contains('no metadata server'));
  });
}

class _MockClientFactory implements HttpClientFactory {
  final Client client;

  _MockClientFactory(this.client);

  @override
  Client newClient() => client;
}
