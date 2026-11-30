import 'dart:io';

import 'package:tekartik_app_http/app_http.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueHandler;
import 'package:tekartik_firebase_functions_admin_sdk/functions_admin_sdk.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_trigger.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';

/// The Cloud Run domain of the Dart functions of the project (e.g.
/// `abcdefghij-ew.a.run.app`, a function `<name>` being at
/// `https://<name>-<domain>`): required outside the emulator, empty here
/// (emulator only).
const _cloudRunDomain = '';

/// The reference trigger stub, Dart-native build: the triggers of
/// `TkCmsTestTriggerDefs` (the Node build is tkcms_ff
/// `bin/trigger_main.dart`) declared with the native
/// `firebase.tasks.onTaskDispatched` and `firebase.scheduler.onSchedule`,
/// calling the same handlers ([tkCmsTaskForwarder], [tkCmsCallCron]) and
/// the same Dart functions (`tkcms_ff_dart/functions`).
///
/// Emulator only: the Firebase CLI deploys neither a Dart task queue nor a
/// Dart schedule yet, and a function name lives in one codebase only (the
/// task functions are named like the Node ones: never loaded next to them).
///
/// The options are literals (the functions.yaml generator drops a constant
/// inside the options constructor): the values of `TkCmsTestTriggerDefs`,
/// checked by `tkcms_ff_dart/test/trigger_functions_yaml_test.dart`.
void main(List<String> args) {
  runFunctions((firebase) async {
    var projectId =
        firebase.firebaseApp.options.projectId ??
        Platform.environment['GCLOUD_PROJECT']!;
    var emulator = isFunctionsEmulator;
    // Deployed, a Dart function is called by its Cloud Run url (its
    // cloudfunctions.net one answers a 404): the domain is required.
    if (!emulator && _cloudRunDomain.isEmpty) {
      throw StateError(
        'the Cloud Run domain of the Dart functions is required outside the '
        'emulator',
      );
    }
    Uri functionUri(String name) => emulator
        ? tkCmsTestFunctionEmulatorUri(projectId: projectId, name: name)
        : tkCmsTestFunctionCloudRunUri(
            name: name,
            cloudRunDomain: _cloudRunDomain,
          );

    /// No identity token in the emulator (no metadata server, the invoker
    /// is not checked), else one for the run function url.
    Future<Map<String, String>> Function()? identityHeaders(Uri runUri) =>
        emulator
        ? null
        : TkCmsIdentityTokenProvider(
            httpClientFactory: httpClientFactoryUniversal,
            audience: runUri.toString(),
          ).authorizationHeaders;

    TaskQueueHandler forwarder(FlavorContext flavorContext) {
      var runUri = functionUri(
        TkCmsTestTriggerDefs(flavorContext).taskRunFunction,
      );
      return tkCmsTaskForwarder(
        httpClientFactory: httpClientFactoryUniversal,
        runUri: runUri,
        headers: identityHeaders(runUri),
      );
    }

    Future<void> callCron(FlavorContext flavorContext) async {
      var defs = TkCmsTestTriggerDefs(flavorContext);
      await tkCmsCallCron(
        httpClientFactory: httpClientFactoryUniversal,
        commandUri: functionUri(defs.commandFunction),
        app: defs.app,
      );
    }

    // ignore: experimental_member_use
    firebase.tasks.onTaskDispatched(
      firebase.taskQueueHandler(forwarder(FlavorContext.dev)),
      name: 'taskv2dev',
      options: const TaskQueueOptions(
        region: Region(SupportedRegion.europeWest1),
        timeoutSeconds: TimeoutSeconds(360),
        retryConfig: TaskQueueRetryConfig(
          maxAttempts: MaxAttempts(3),
          minBackoffSeconds: TaskMinBackoffSeconds(10),
        ),
        rateLimits: TaskQueueRateLimits(
          maxConcurrentDispatches: MaxConcurrentDispatches(1),
        ),
      ),
    );
    // ignore: experimental_member_use
    firebase.tasks.onTaskDispatched(
      firebase.taskQueueHandler(forwarder(FlavorContext.prod)),
      name: 'taskv2prod',
      options: const TaskQueueOptions(
        region: Region(SupportedRegion.europeWest1),
        timeoutSeconds: TimeoutSeconds(360),
        retryConfig: TaskQueueRetryConfig(
          maxAttempts: MaxAttempts(3),
          minBackoffSeconds: TaskMinBackoffSeconds(10),
        ),
        rateLimits: TaskQueueRateLimits(
          maxConcurrentDispatches: MaxConcurrentDispatches(1),
        ),
      ),
    );

    // Named after the schedule text by the native scheduler
    // (onschedule-0-4, onschedule-0-3): each flavor its own text.
    // ignore: experimental_member_use
    firebase.scheduler.onSchedule(
      (_) => callCron(FlavorContext.dev),
      schedule: '0 4 * * *',
      options: const ScheduleOptions(
        region: Region(SupportedRegion.europeWest1),
        timeZone: TimeZone('Europe/Paris'),
      ),
    );
    // ignore: experimental_member_use
    firebase.scheduler.onSchedule(
      (_) => callCron(FlavorContext.prod),
      schedule: '0 3 * * *',
      options: const ScheduleOptions(
        region: Region(SupportedRegion.europeWest1),
        timeZone: TimeZone('Europe/Paris'),
      ),
    );
  });
}
