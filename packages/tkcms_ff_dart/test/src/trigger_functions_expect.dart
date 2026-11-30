import 'dart:io';

import 'package:path/path.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';
import 'package:yaml/yaml.dart';

/// The checks of the Dart declarations of the reference triggers against
/// [TkCmsTestTriggerDefs]: the `functions.yaml` generator reads a top-level
/// const options object, but not a constant inside the options constructor
/// (`TimeoutSeconds(someConstant)` is silently dropped), so the values are
/// written twice, the defs and the literals of `bin/server.dart`.
///
/// Checked on the source (`bin/server.dart`), on the committed
/// `functions.yaml` (`test/trigger_functions_yaml_test.dart`), and on the
/// `functions.yaml` the emulator regenerates at start
/// (`test/trigger_chain_emulator_test.dart`).

/// The flavors of the reference triggers.
const triggerFlavors = [FlavorContext.dev, FlavorContext.prod];

/// The Dart-native scheduled functions of `trigger_native`, named after
/// their schedule text by the native scheduler.
const nativeScheduleFunctions = {
  'onschedule-0-4': FlavorContext.dev,
  'onschedule-0-3': FlavorContext.prod,
};

/// The endpoints of the `functions.yaml` of the Dart functions package at
/// [packagePath] (`functions`, `trigger_native`).
Map<String, YamlMap> functionsYamlEndpoints(String packagePath) {
  var text = File(join(packagePath, 'functions.yaml')).readAsStringSync();
  var endpoints = (loadYaml(text) as YamlMap)['endpoints'] as YamlMap;
  return {
    for (var entry in endpoints.entries)
      entry.key as String: entry.value as YamlMap,
  };
}

/// The `bin/server.dart` source of the Dart functions package at
/// [packagePath].
String serverSource(String packagePath) =>
    File(join(packagePath, 'bin', 'server.dart')).readAsStringSync();

/// The run function timeout: the task function of the stub waits 60 s more.
int _runTimeoutSeconds(TkCmsTestTriggerDefs defs) =>
    defs.taskForwarderDef(runUri: Uri()).timeoutSeconds - 60;

/// Expects the endpoints of `functions/functions.yaml`: the private run
/// functions with the job timeout, no task queue nor schedule, no name of
/// the stub.
void expectDartFunctionsEndpoints(Map<String, YamlMap> endpoints) {
  for (var flavorContext in triggerFlavors) {
    var defs = TkCmsTestTriggerDefs(flavorContext);
    var endpoint = endpoints[defs.taskRunFunction];
    expect(endpoint, isNotNull, reason: defs.taskRunFunction);
    expect(endpoint!['region'], ['europe-west1']);
    expect((endpoint['httpsTrigger'] as YamlMap)['invoker'], ['private']);
    expect(endpoint['timeoutSeconds'], _runTimeoutSeconds(defs));
    expect(endpoints[defs.commandFunction], isNotNull);
    // A function name lives in one codebase only: the triggers are the
    // stub's (Node now, trigger_native later).
    expect(endpoints.keys, isNot(contains(defs.taskFunction)));
    expect(endpoints.keys, isNot(contains(defs.cronFunction)));
  }
  for (var MapEntry(:key, :value) in endpoints.entries) {
    expect(value['taskQueueTrigger'], isNull, reason: key);
    expect(value['scheduleTrigger'], isNull, reason: key);
  }
}

/// Expects the endpoints of `trigger_native/functions.yaml`: exactly the
/// task functions and the schedules of the defs, with their values.
void expectNativeTriggerEndpoints(Map<String, YamlMap> endpoints) {
  var defsList = [for (var f in triggerFlavors) TkCmsTestTriggerDefs(f)];
  expect(
    endpoints.keys,
    unorderedEquals([
      for (var defs in defsList) defs.taskFunction,
      ...nativeScheduleFunctions.keys,
    ]),
  );
  for (var defs in defsList) {
    var def = defs.taskForwarderDef(runUri: Uri());
    var endpoint = endpoints[def.name]!;
    expect(endpoint['region'], ['europe-west1'], reason: def.name);
    expect(endpoint['timeoutSeconds'], def.timeoutSeconds, reason: def.name);
    var trigger = endpoint['taskQueueTrigger'] as YamlMap;
    var retryConfig = trigger['retryConfig'] as YamlMap;
    expect(retryConfig['maxAttempts'], def.maxAttempts, reason: def.name);
    expect(
      retryConfig['minBackoffSeconds'],
      def.minBackoffSeconds,
      reason: def.name,
    );
    expect(
      (trigger['rateLimits'] as YamlMap)['maxConcurrentDispatches'],
      def.maxConcurrentDispatches,
      reason: def.name,
    );
  }
  for (var MapEntry(key: name, value: flavorContext)
      in nativeScheduleFunctions.entries) {
    var def = TkCmsTestTriggerDefs(flavorContext).cronTriggerDef;
    var endpoint = endpoints[name]!;
    expect(endpoint['region'], ['europe-west1'], reason: name);
    expect(endpoint['entryPoint'], name, reason: name);
    var trigger = endpoint['scheduleTrigger'] as YamlMap;
    expect(trigger['schedule'], def.schedule, reason: name);
    expect(trigger['timeZone'], def.timeZone, reason: name);
  }
}

final _declarationStart = RegExp(
  r'firebase\.(tasks\.onTaskDispatched|scheduler\.onSchedule|'
  r'https\.onRequest|https\.onCall)\(',
);

/// The native declarations of [source] by kind (`tasks.onTaskDispatched`,
/// `scheduler.onSchedule`, `https.onRequest`, `https.onCall`): the text from
/// each declaration to the next one (or the end).
Map<String, List<String>> _declarations(String source) {
  var matches = _declarationStart.allMatches(source).toList();
  var declarations = <String, List<String>>{};
  for (var i = 0; i < matches.length; i++) {
    var end = i + 1 < matches.length ? matches[i + 1].start : source.length;
    (declarations[matches[i].group(1)!] ??= []).add(
      source.substring(matches[i].start, end),
    );
  }
  return declarations;
}

/// The single declaration of [declarations] holding [marker].
String _declarationWith(List<String>? declarations, String marker) {
  var found = [
    for (var declaration in declarations ?? const <String>[])
      if (declaration.contains(marker)) declaration,
  ];
  expect(found, hasLength(1), reason: 'one declaration with $marker');
  return found.single;
}

void _expectContains(String declaration, List<String> literals, String what) {
  for (var literal in literals) {
    expect(declaration, contains(literal), reason: '$what: $literal');
  }
}

/// Expects the literals of `functions/bin/server.dart`: each run function
/// declared with its name, the job timeout, the private invoker, calling
/// the app of its flavor; no task queue nor schedule declared.
void expectDartFunctionsSource(String source) {
  var declarations = _declarations(source);
  expect(declarations['tasks.onTaskDispatched'], isNull);
  expect(declarations['scheduler.onSchedule'], isNull);
  for (var flavorContext in triggerFlavors) {
    var defs = TkCmsTestTriggerDefs(flavorContext);
    var name = defs.taskRunFunction;
    _expectContains(
      _declarationWith(declarations['https.onRequest'], "name: '$name'"),
      [
        'Region(SupportedRegion.europeWest1)',
        'TimeoutSeconds(${_runTimeoutSeconds(defs)})',
        'Invoker.private()',
        flavorContext.isProd ? 'appProd.onTriggerTask' : 'appDev.onTriggerTask',
      ],
      name,
    );
  }
}

/// Expects the literals of `trigger_native/bin/server.dart`: each task
/// function and schedule of the defs declared once with their values,
/// calling the handlers of their flavor.
void expectNativeTriggerSource(String source) {
  var declarations = _declarations(source);
  expect(declarations['tasks.onTaskDispatched'], hasLength(2));
  expect(declarations['scheduler.onSchedule'], hasLength(2));
  expect(declarations['https.onRequest'], isNull);
  for (var flavorContext in triggerFlavors) {
    var defs = TkCmsTestTriggerDefs(flavorContext);
    var flavorLiteral = flavorContext.isProd
        ? 'FlavorContext.prod'
        : 'FlavorContext.dev';
    var def = defs.taskForwarderDef(runUri: Uri());
    _expectContains(
      _declarationWith(
        declarations['tasks.onTaskDispatched'],
        "name: '${def.name}'",
      ),
      [
        'Region(SupportedRegion.europeWest1)',
        'TimeoutSeconds(${def.timeoutSeconds})',
        'MaxAttempts(${def.maxAttempts})',
        'TaskMinBackoffSeconds(${def.minBackoffSeconds})',
        'MaxConcurrentDispatches(${def.maxConcurrentDispatches})',
        'forwarder($flavorLiteral)',
      ],
      def.name,
    );
    var cron = defs.cronTriggerDef;
    _expectContains(
      _declarationWith(
        declarations['scheduler.onSchedule'],
        "schedule: '${cron.schedule}'",
      ),
      [
        'Region(SupportedRegion.europeWest1)',
        "TimeZone('${cron.timeZone}')",
        'callCron($flavorLiteral)',
      ],
      cron.name,
    );
  }
}
