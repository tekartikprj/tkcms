import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueEnqueueOptions, TaskQueueRequest, TaskQueueService;
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_common/tkcms_trigger.dart';

import 'tkcms_test_server.dart';

/// The host of the functions emulator in the emulator tests (the
/// `emulators.functions.port` of their `firebase.json`): a function process
/// of the emulator gets no functions emulator host in its environment.
const tkCmsTestFunctionsEmulatorHost = '127.0.0.1:5001';

/// The functions emulator url of the https function [name] of the project
/// [projectId], region europe-west1:
/// `http://127.0.0.1:5001/<projectId>/europe-west1/<name>` (see
/// [tkCmsTestFunctionsEmulatorHost]), for a Node or a Dart function.
Uri tkCmsTestFunctionEmulatorUri({
  required String projectId,
  required String name,
}) => Uri.parse(
  'http://$tkCmsTestFunctionsEmulatorHost/$projectId/$regionBelgium/$name',
);

/// The url of the deployed Dart function [name]: its Cloud Run url,
/// `https://<name>-<cloudRunDomain>`, [cloudRunDomain] being the Cloud Run
/// domain of the project's functions in their region (e.g.
/// `abcdefghij-ew.a.run.app` in europe-west1, given by the deploy of the
/// Dart functions).
///
/// A Dart function is called by its Cloud Run url: its
/// `https://<region>-<project>.cloudfunctions.net/<name>` url answers a 404.
/// The url is the audience of the identity token too.
Uri tkCmsTestFunctionCloudRunUri({
  required String name,
  required String cloudRunDomain,
}) => Uri.parse('https://$name-$cloudRunDomain');

/// The reference trigger stub of the tkcms test server, for one flavor (dev
/// for any flavor but prod and prodx): what the stub declares (its Node
/// build, `tkcms_ff` `bin/trigger_main.dart`, and its Dart-native build,
/// `tkcms_ff_dart/trigger_native`) and what it calls in the Dart functions
/// of `tkcms_ff_dart` ([TkCmsTestTriggerServerApp]).
///
/// - one schedule ([cronTriggerDef]: [cronFunction] on [schedule] in
///   [timeZone]) calling the `cron` command of [commandFunction] for [app];
/// - one task function ([taskForwarderDef]: [taskFunction], its queue
///   too) forwarding its tasks to the run function [taskRunFunction].
class TkCmsTestTriggerDefs {
  /// The flavor of the functions.
  final FlavorContext flavorContext;

  /// The reference triggers of [flavorContext].
  const TkCmsTestTriggerDefs(this.flavorContext);

  bool get _isProd => flavorContext.isProd;

  String get _suffix => _isProd ? 'prod' : 'dev';

  /// The app sent with each `cron` command: `tkcms_dev` or `tkcms_prod`.
  String get app => 'tkcms_$_suffix';

  /// The scheduled function: `cronv2dev` or `cronv2prod`.
  String get cronFunction => 'cronv2$_suffix';

  /// The schedule: `0 4 * * *` (dev), `0 3 * * *` (prod), each flavor its
  /// own text (a Dart-native scheduled function is named after it).
  String get schedule => _isProd ? '0 3 * * *' : '0 4 * * *';

  /// The time zone of [schedule].
  String get timeZone => 'Europe/Paris';

  /// The task function and its Cloud Tasks queue: `taskv2dev` or
  /// `taskv2prod` (the same name in both builds of the stub: the queue
  /// persists across a switch).
  String get taskFunction => 'taskv2$_suffix';

  /// The private Dart https run function the tasks are forwarded to:
  /// `taskrundartv2dev` or `taskrundartv2prod`.
  String get taskRunFunction => 'taskrundartv2$_suffix';

  /// The Dart https command function whose `cron` command the schedule
  /// calls: `commanddartv2dev` or `commanddartv2prod`.
  String get commandFunction =>
      _isProd ? functionCommandDartV2Prod : functionCommandDartV2Dev;

  /// The schedule of the stub, calling the app's single cron work (no
  /// `cronName`).
  TkCmsCronTriggerDef get cronTriggerDef => TkCmsCronTriggerDef(
    name: cronFunction,
    schedule: schedule,
    timeZone: timeZone,
  );

  /// The task forwarder of the stub to [runUri] (the url of
  /// [taskRunFunction]), with the default queue limits: 3 attempts, 10 s
  /// minimum backoff, 1 task at a time, a 360 s timeout.
  TkCmsTaskForwarderDef taskForwarderDef({required Uri runUri}) =>
      TkCmsTaskForwarderDef(name: taskFunction, runUri: runUri);

  /// The Firestore collection where [TkCmsTestTriggerServerApp] records each
  /// `cron` command: `test_trigger/<app>/cron`.
  String get cronRecordsPath => 'test_trigger/$app/cron';

  /// The Firestore collection where [TkCmsTestTriggerServerApp] records each
  /// attempt of a forwarded task: `test_trigger/<app>/task`.
  String get taskRecordsPath => 'test_trigger/$app/task';
}

/// The command enqueuing a test task to the task function of the stub
/// ([ApiTestTriggerEnqueueQuery]), answered by [TkCmsTestTriggerServerApp].
const apiCommandTestTriggerEnqueue = 'test-trigger/enqueue';

/// The query of [apiCommandTestTriggerEnqueue]: the task data.
class ApiTestTriggerEnqueueQuery extends ApiQuery {
  /// The id of the run, naming its records (`<runId>_<retryCount>`); no `/`.
  final runId = CvField<String>('runId');

  /// The attempts failing on purpose before one succeeds (0 or null: none),
  /// to check the retries.
  final failUntil = CvField<int>('failUntil');

  @override
  CvFields get fields => [runId, failUntil];
}

/// The tkcms test server app ([TkCmsTestServerApp]) answering the reference
/// trigger stub ([TkCmsTestTriggerDefs]), in the Dart functions.
///
/// In the Firebase emulator only ([emulator] true; elsewhere it answers as
/// [TkCmsTestServerApp], nothing written, nothing enqueued):
///
/// - its `cron` command ([onCronCommand]) records each call (the `app`, the
///   `cronName`) in [TkCmsTestTriggerDefs.cronRecordsPath];
/// - its run function handler ([onTriggerTask], behind
///   `tkCmsHandleForwardedTask`) records each attempt of a task in
///   [TkCmsTestTriggerDefs.taskRecordsPath], failing on purpose the first
///   `failUntil` ones;
/// - [apiCommandTestTriggerEnqueue] enqueues such a task to the task
///   function of the stub, as an app's create command does.
class TkCmsTestTriggerServerApp extends TkCmsTestServerApp {
  /// The task queues (the admin sdk one in the Dart functions), null when
  /// [apiCommandTestTriggerEnqueue] is not served.
  final TaskQueueService? taskQueueService;

  /// True in the Firebase emulator: the only place where the app records
  /// the calls and enqueues (passing the emulator url of the task function:
  /// the admin sdk would target the production one). False by default: a
  /// deployed test server writes and enqueues nothing for its callers.
  final bool emulator;

  /// The reference triggers of the flavor of the app.
  late final triggerDefs = TkCmsTestTriggerDefs(flavorContext);

  /// The test server app in [context], recording and enqueuing (through
  /// [taskQueueService]) only when [emulator] is true.
  TkCmsTestTriggerServerApp({
    required super.context,
    this.taskQueueService,
    this.emulator = false,
  }) {
    cvAddConstructor(ApiTestTriggerEnqueueQuery.new);
  }

  @override
  List<ApiCommandDef> get commandDefs => [
    for (var def in super.commandDefs)
      if (def.name != commandCron) def,
    ApiCommandDef(
      name: commandCron,
      description:
          'In the emulator, records the call (app, cron name) in the '
          'trigger test records; an empty result.',
      newResult: ApiEmpty.new,
    ),
    ApiCommandDef(
      name: apiCommandTestTriggerEnqueue,
      description:
          'In the emulator, enqueues a test task (run id, failing attempts) '
          'to the task function of the reference trigger stub; refused '
          'elsewhere (no retry).',
      newQuery: ApiTestTriggerEnqueueQuery.new,
      newResult: ApiEmpty.new,
    ),
  ];

  /// In the emulator, records the call in
  /// [TkCmsTestTriggerDefs.cronRecordsPath] (`app`, `cronName`: the
  /// [ApiCronQuery] name, null for none, `at`: ISO 8601, UTC), one document
  /// per call; elsewhere the base cron (nothing).
  @override
  Future<ApiResult> onCronCommand(ApiRequest apiRequest) async {
    if (!emulator) {
      return super.onCronCommand(apiRequest);
    }
    await firestore.collection(triggerDefs.cronRecordsPath).add({
      'app': apiRequest.app.v,
      'cronName': apiRequest.queryOrNull<ApiCronQuery>()?.name.v,
      'at': DateTime.timestamp().toIso8601String(),
    });
    return ApiEmpty();
  }

  /// The handler of the forwarded tasks (its run function answers with
  /// `tkCmsHandleForwardedTask`): in the emulator, records the attempt as
  /// `<runId>_<retryCount>` in [TkCmsTestTriggerDefs.taskRecordsPath]
  /// (`runId`, `retryCount`, `executionCount`, `taskId`, `queueName`,
  /// `failed`), then throws while `retryCount` is below the task's
  /// `failUntil`, so that the task is retried.
  ///
  /// A task without a valid `runId` (a string without `/`), or any task
  /// outside the emulator, is acknowledged without a record: completing, it
  /// is never retried.
  Future<void> onTriggerTask(TaskQueueRequest request) async {
    var data = request.data;
    var runId = data is Map ? data['runId'] : null;
    if (!emulator || runId is! String || runId.isEmpty || runId.contains('/')) {
      // ignore: avoid_print
      print(
        'test-trigger task ${request.id} ignored '
        '(${emulator ? 'no run id' : 'not in the emulator'}): $data',
      );
      return;
    }
    var failUntil = (data as Map)['failUntil'];
    var failed = failUntil is num && request.retryCount < failUntil;
    await firestore
        .doc('${triggerDefs.taskRecordsPath}/${runId}_${request.retryCount}')
        .set({
          'runId': runId,
          'retryCount': request.retryCount,
          'executionCount': request.executionCount,
          'taskId': request.id,
          'queueName': request.queueName,
          'failed': failed,
        });
    if (failed) {
      throw StateError(
        'test-trigger task $runId attempt ${request.retryCount + 1} '
        'fails on purpose',
      );
    }
  }

  /// In the emulator, enqueues the task of [query] to
  /// [TkCmsTestTriggerDefs.taskFunction] (region europe-west1) at its
  /// emulator url (`uri`); elsewhere, or without [taskQueueService], throws
  /// an [ApiException] (no retry).
  Future<void> onTestTriggerEnqueue(ApiTestTriggerEnqueueQuery query) async {
    var service = taskQueueService;
    if (!emulator || service == null) {
      throw ApiException(
        message: '$apiCommandTestTriggerEnqueue is served in the emulator only',
        error: ApiError()..noRetry.v = true,
      );
    }
    var name = triggerDefs.taskFunction;
    await service.taskQueue(name, region: regionBelgium).enqueue(
      {'runId': query.runId.v, 'failUntil': ?query.failUntil.v},
      options: TaskQueueEnqueueOptions(
        uri: tkCmsTestFunctionEmulatorUri(
          projectId: firebaseContext.projectId,
          name: name,
        ).toString(),
      ),
    );
  }

  @override
  Future<ApiResult> onCommand(ApiRequest apiRequest) async {
    if (apiRequest.command.v == apiCommandTestTriggerEnqueue) {
      await onTestTriggerEnqueue(
        apiRequest.queryOrNull<ApiTestTriggerEnqueueQuery>() ??
            ApiTestTriggerEnqueueQuery(),
      );
      return ApiEmpty();
    }
    return super.onCommand(apiRequest);
  }
}
