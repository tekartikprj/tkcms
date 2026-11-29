@TestOn('node')
library;

import 'dart:js_interop' as js;
import 'dart:js_interop_unsafe';

import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueFunctions;
import 'package:tekartik_firebase_functions_node/firebase_functions_node.dart';
// ignore: implementation_imports
import 'package:tekartik_firebase_functions_node/src/node/firebase_functions_node.dart'
    show FirebaseFunctionNode;
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_ff/src/ff_trigger_app.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';

/// The native functions of Node (firebase-functions), the registered ones
/// kept by name.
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
  SchedulerFunctions get scheduler => delegate.scheduler;

  @override
  TaskQueueFunctions get taskQueues => delegate.taskQueues;

  @override
  void operator []=(String key, FirebaseFunction function) {
    registered[key] = function;
  }
}

/// The deployment manifest of a registered native function (what the
/// Firebase CLI reads at deploy time).
Map<Object?, Object?> _endpointOf(FirebaseFunction function) =>
    (function as FirebaseFunctionNode).nativeInstance
            .getProperty<js.JSObject>('__endpoint'.toJS)
            .dartify()
        as Map<Object?, Object?>;

void main() {
  test('the stub registers its schedule and task function with the def '
      'values', () async {
    var services = await initFirebaseServicesMemory();
    var memoryContext = await services.initServer();
    for (var flavorContext in [FlavorContext.dev, FlavorContext.prod]) {
      var functions = _RecordingFunctions(firebaseFunctionsNode);
      var app = FfTriggerApp(
        context: TkCmsServerAppContext(
          firebaseContext: memoryContext.copyWith(functions: functions),
          flavorContext: flavorContext,
        ),
        projectId: 'demo-project',
        cloudRunDomain: 'abcdefghij-ew.a.run.app',
      );
      app.initFunctions();
      var defs = TkCmsTestTriggerDefs(flavorContext);
      var cronDef = defs.cronTriggerDef;
      var taskDef = app.taskForwarders.single;
      expect(
        functions.registered.keys,
        unorderedEquals([
          cronDef.name,
          taskDef.name,
          app.command,
          app.callCommand,
        ]),
      );

      var schedule = _endpointOf(functions.registered[cronDef.name]!);
      expect(schedule['region'], [regionBelgium]);
      var scheduleTrigger = schedule['scheduleTrigger'] as Map;
      expect(scheduleTrigger['schedule'], cronDef.schedule);
      expect(scheduleTrigger['timeZone'], cronDef.timeZone);

      var task = _endpointOf(functions.registered[taskDef.name]!);
      expect(task['region'], [regionBelgium]);
      expect(task['timeoutSeconds'], taskDef.timeoutSeconds);
      var taskQueueTrigger = task['taskQueueTrigger'] as Map;
      expect(
        (taskQueueTrigger['retryConfig'] as Map)['maxAttempts'],
        taskDef.maxAttempts,
      );
      expect(
        (taskQueueTrigger['retryConfig'] as Map)['minBackoffSeconds'],
        taskDef.minBackoffSeconds,
      );
      expect(
        (taskQueueTrigger['rateLimits'] as Map)['maxConcurrentDispatches'],
        taskDef.maxConcurrentDispatches,
      );

      // The Dart functions it calls, deployed or in the emulator.
      expect(taskDef.name, defs.taskFunction);
      expect(
        taskDef.runUri.toString(),
        'https://${defs.taskRunFunction}-abcdefghij-ew.a.run.app',
      );
      expect(
        app.cronCommandUri.toString(),
        'https://${defs.commandFunction}-abcdefghij-ew.a.run.app',
      );
      expect(app.cronApp, defs.app);
      // Deployed, the Cloud Run domain of the Dart functions is required.
      expect(
        () => FfTriggerApp(context: app.context, projectId: 'demo-project'),
        throwsArgumentError,
      );
      var emulatorApp = FfTriggerApp(
        context: app.context,
        projectId: 'demo-project',
        emulator: true,
      );
      expect(
        emulatorApp.cronCommandUri.toString(),
        'http://127.0.0.1:5001/demo-project/europe-west1/'
        '${defs.commandFunction}',
      );
      // No identity token in the emulator (no metadata server).
      expect(await emulatorApp.triggerIdentityHeaders(taskDef.runUri), isEmpty);
    }
  });
}
