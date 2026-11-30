import 'dart:convert';

import 'package:tekartik_app_http/app_http.dart'
    show httpClientFactoryUniversal;
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueFunctionOptions;
import 'package:tkcms_common/tkcms_server.dart';

import 'identity_token.dart';
import 'trigger_cron.dart';
import 'trigger_defs.dart';
import 'trigger_task.dart';

/// A server app holding triggers (a trigger app, or stub): its schedules
/// ([cronTriggers]) call the `cron` command of an app ([cronCommandUri],
/// [cronApp]), its task functions ([taskForwarders]) forward their tasks to
/// private run functions; it holds no other logic.
///
/// [initFunctions] registers the triggers through the tekartik functions
/// abstraction ([FirebaseFunctions.scheduler], `FirebaseFunctions.taskQueues`:
/// the Node build), then the command functions of the server, which answer
/// `info` with the [triggers][ApiGetInfoResult.triggers] listed.
///
/// A Dart (admin SDK) build declares the same triggers natively, with
/// literal options, calling [tkCmsCallCron] and [tkCmsTaskForwarder].
mixin TkCmsTriggerAppMixin on TkCmsServerAppV2 {
  /// The schedules calling the `cron` command, none by default.
  List<TkCmsCronTriggerDef> get cronTriggers => const [];

  /// The task functions forwarding their tasks, none by default.
  List<TkCmsTaskForwarderDef> get taskForwarders => const [];

  /// The url of the https command function whose `cron` command the
  /// schedules call.
  Uri get cronCommandUri;

  /// The app sent with each `cron` command (`ApiRequest.app`).
  String get cronApp;

  /// The http client factory of the calls of the triggers.
  HttpClientFactory get triggerHttpClientFactory;

  final _identityTokenProviders = <String, TkCmsIdentityTokenProvider>{};

  /// The headers a task forwarder sends to the run function at `audience`
  /// (its url).
  ///
  /// By default the `Authorization` of an identity token for `audience`
  /// ([TkCmsIdentityTokenProvider], one per audience); none when the
  /// metadata server cannot give one, never a throw: the emulator accepts
  /// the call, a deployed private function refuses it (the task is
  /// retried), so it is logged as an error naming the audience (a JSON line
  /// of severity `ERROR`, read by Cloud Logging). Tests override it.
  Future<Map<String, String>> Function(Uri audience)
  get triggerIdentityHeaders => _identityHeaders;

  Future<Map<String, String>> _identityHeaders(Uri audience) async {
    var key = audience.toString();
    var provider = _identityTokenProviders[key] ??= TkCmsIdentityTokenProvider(
      httpClientFactory: triggerHttpClientFactory,
      audience: key,
    );
    try {
      return await provider.authorizationHeaders();
    } catch (e) {
      // A structured log line (stdout, the Node and Dart runtimes alike):
      // Cloud Logging reads its severity.
      // ignore: avoid_print
      print(
        jsonEncode({
          'severity': 'ERROR',
          'message':
              'trigger identity token for audience $key unavailable, none '
              'sent (a private function refuses the call): $e',
        }),
      );
      return const <String, String>{};
    }
  }

  /// Runs the schedule [def]: calls the `cron` command ([tkCmsCallCron]),
  /// logs the outcome; a failure is rethrown, failing the run.
  Future<void> onCronTrigger(TkCmsCronTriggerDef def) async {
    var target = tkCmsCronTriggerTarget(cronCommandUri, def.cronName);
    try {
      await tkCmsCallCron(
        httpClientFactory: triggerHttpClientFactory,
        commandUri: cronCommandUri,
        app: cronApp,
        cronName: def.cronName,
      );
      // ignore: avoid_print
      print('trigger ${def.name}: $target done');
    } catch (e) {
      // ignore: avoid_print
      print('trigger ${def.name}: $target error $e');
      rethrow;
    }
  }

  /// Registers each schedule of [cronTriggers] (region europe-west1) and
  /// each task function of [taskForwarders] under its name.
  ///
  /// Called by [initFunctions] before the command functions. A runtime
  /// without schedules or task queues (the memory one) skips them, logged:
  /// `info` still lists them.
  void initTriggerFunctions() {
    for (var def in cronTriggers) {
      _register(
        def.name,
        () => functions.scheduler.onSchedule(
          ScheduleOptions(
            schedule: def.schedule,
            timeZone: def.timeZone,
            region: regionBelgium,
            timeoutSeconds: def.timeoutSeconds,
          ),
          (_) => onCronTrigger(def),
        ),
      );
    }
    for (var def in taskForwarders) {
      _register(
        def.name,
        () => functions.taskQueues.onTaskDispatched(
          TaskQueueFunctionOptions(
            maxAttempts: def.maxAttempts,
            minBackoffSeconds: def.minBackoffSeconds,
            maxConcurrentDispatches: def.maxConcurrentDispatches,
            timeoutSeconds: def.timeoutSeconds,
            region: regionBelgium,
          ),
          tkCmsTaskForwarder(
            httpClientFactory: triggerHttpClientFactory,
            runUri: def.runUri,
            headers: () => triggerIdentityHeaders(def.runUri),
          ),
        ),
      );
    }
  }

  void _register(String name, FirebaseFunction Function() declare) {
    FirebaseFunction function;
    try {
      function = declare();
    } on UnimplementedError catch (e) {
      // ignore: avoid_print
      print('trigger $name not registered, unsupported here: $e');
      return;
    }
    functions[name] = function;
  }

  /// The triggers told by `info`: one [ApiTriggerInfo] per schedule of
  /// [cronTriggers] then per task function of [taskForwarders].
  List<ApiTriggerInfo> get triggerInfos => [
    for (var def in cronTriggers)
      ApiTriggerInfo()
        ..kind.v = apiTriggerKindSchedule
        ..name.v = def.name
        ..schedule.v = def.schedule
        ..timeZone.setValue(def.timeZone)
        ..target.v = tkCmsCronTriggerTarget(cronCommandUri, def.cronName),
    for (var def in taskForwarders)
      ApiTriggerInfo()
        ..kind.v = apiTriggerKindTask
        ..name.v = def.name
        ..maxAttempts.v = def.maxAttempts
        ..minBackoffSeconds.v = def.minBackoffSeconds
        ..maxConcurrentDispatches.v = def.maxConcurrentDispatches
        ..target.v = def.runUri.toString(),
  ];

  /// Registers the triggers ([initTriggerFunctions]), then the command
  /// functions.
  @override
  void initFunctions() {
    initTriggerFunctions();
    super.initFunctions();
  }

  /// The info of the server, with its [triggerInfos] (when any) in
  /// [ApiGetInfoResult.triggers].
  @override
  Future<ApiResult> onGetInfoCommand(ApiRequest apiRequest) async {
    var result = await super.onGetInfoCommand(apiRequest);
    var infos = triggerInfos;
    if (result is ApiGetInfoResult && infos.isNotEmpty) {
      result.triggers.v = infos;
    }
    return result;
  }
}

/// A trigger app needing nothing else ([TkCmsTriggerAppMixin], runtime
/// agnostic): its schedules call the `cron` command at [cronCommandUri] for
/// [cronApp], its task functions forward to their run functions; its
/// command functions answer `info` (its [version], its triggers).
///
/// An app server may use [TkCmsTriggerAppMixin] instead.
class TkCmsTriggerApp extends TkCmsServerAppV2 with TkCmsTriggerAppMixin {
  @override
  final Uri cronCommandUri;

  @override
  final String cronApp;

  @override
  final List<TkCmsCronTriggerDef> cronTriggers;

  @override
  final List<TkCmsTaskForwarderDef> taskForwarders;

  @override
  final HttpClientFactory triggerHttpClientFactory;

  /// A trigger app in [context], with the schedules [cronTriggers] calling
  /// the `cron` command at [cronCommandUri] for [cronApp], and the task
  /// functions [taskForwarders]; [httpClientFactory] gives the clients of
  /// the calls (`httpClientFactoryUniversal` by default: pass the Node one
  /// on Node), [version] is told by `info`.
  TkCmsTriggerApp({
    required super.context,
    required this.cronCommandUri,
    required this.cronApp,
    this.cronTriggers = const [],
    this.taskForwarders = const [],
    HttpClientFactory? httpClientFactory,
    super.version,
  }) : triggerHttpClientFactory =
           httpClientFactory ?? httpClientFactoryUniversal,
       super(apiVersion: apiVersion2);
}
