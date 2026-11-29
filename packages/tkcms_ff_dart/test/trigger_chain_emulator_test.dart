@TestOn('vm')
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:path/path.dart';
import 'package:process_run/shell.dart';
import 'package:tekartik_app_node_build/gcf_build.dart';
import 'package:tekartik_firebase_emulator/firebase_emulator.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/server/server_common.dart';
import 'package:tkcms_common/tkcms_api.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';

import 'src/trigger_functions_expect.dart';

/// The whole chain of the reference trigger stub in the Firebase emulator
/// (functions, firestore and tasks emulators, project [_projectId]), once
/// per build of the stub, each in its own emulator run (a function name
/// lives in one codebase only: the two builds declare the same names):
///
/// - `trigger_chain/node`: the Node build (tkcms_ff `bin/trigger_main.dart`,
///   built with dart2js here) next to the Dart functions (`functions/`);
/// - `trigger_chain/native`: the Dart-native build (`trigger_native/`) next
///   to the same Dart functions.
///
/// In each: a task enqueued by a Dart command (admin sdk, with the emulator
/// url of the task function as `uri`) is dispatched by the Cloud Tasks
/// emulator to the task function of the stub, which forwards it to the Dart
/// run function: its first attempt fails on purpose (500), the retry
/// succeeds; the schedule of the stub, fired by hand, calls the `cron`
/// command of the Dart functions. The effects are read in the Firestore
/// emulator.
///
/// The emulator does not check the invoker of the private run function
/// (none of a deployment's IAM is tested here), the forwarder sends no
/// identity token there.
///
/// Skipped where the emulator cannot run (no firebase CLI): never a pass.
/// On the Mac, put /opt/homebrew/bin first in the PATH (firebase, node 20+).
const _projectId = 'demo-tkcms-trigger-chain';
const _region = 'europe-west1';
final _defs = TkCmsTestTriggerDefs(FlavorContext.dev);

/// Why the chain cannot run on this machine, null when it can.
Future<String?> _unsupportedReason() async {
  var service = FirebaseEmulatorService(path: join('trigger_chain', 'node'));
  if (!await service.isSupported()) {
    return 'Firebase emulator not supported here (firebase CLI 15.14+)';
  }
  if (whichSync('java') == null) {
    return 'java not found (the Firestore emulator)';
  }
  return null;
}

/// Fails unless the `node` found first runs version 20 or more (the
/// firebase CLI and the functions emulator refuse older ones).
Future<void> _checkNode() async {
  var node = whichSync('node');
  expect(node, isNotNull, reason: 'node not found');
  var version = (await run('node --version', verbose: false)).outText.trim();
  var major = int.parse(version.substring(1).split('.').first);
  expect(
    major,
    greaterThanOrEqualTo(20),
    reason:
        '$node is $version, 20+ needed (on the Mac: /opt/homebrew/bin first '
        'in the PATH)',
  );
}

/// The Node build of the stub: bin/trigger_main.dart to
/// deploy_trigger/functions/index.js, its npm modules installed.
Future<void> _buildNodeStub() async {
  var builder = GcfNodeAppBuilder(
    options: GcfNodeAppOptions(
      projectId: _projectId,
      packageTop: join('..', 'tkcms_ff'),
      srcFile: 'trigger_main.dart',
      deployDir: 'deploy_trigger',
    ),
  );
  await builder.build();
  await builder.npmInstallIfNeeded();
}

/// A running emulator of the chain, its hosts read from its hub.
class _Chain {
  final FirebaseEmulator emulator;
  final String functionsHost;
  final String firestoreHost;

  _Chain(
    this.emulator, {
    required this.functionsHost,
    required this.firestoreHost,
  });

  /// Starts the emulator of `trigger_chain/<name>` (the machine lock held
  /// until [stop]); fails when an emulator not started here was running,
  /// and unless functions, firestore and tasks answer in its hub.
  static Future<_Chain> start(String name) async {
    var service = FirebaseEmulatorService(path: join('trigger_chain', name));
    var emulator = await service.start(
      options: FirebaseEmulatorOptions(projectId: _projectId),
      timeout: const Duration(minutes: 5),
    );
    if (emulator is FirebaseRunningEmulator) {
      await emulator.stop();
      fail('an emulator not started by this test is running: stop it first');
    }
    try {
      var hub =
          jsonDecode(
                (await http.get(
                  Uri.parse('http://127.0.0.1:4400/emulators'),
                )).body,
              )
              as Map;
      String hostOf(String emulatorName) {
        var info = hub[emulatorName];
        expect(info, isA<Map>(), reason: '$emulatorName in the hub $hub');
        info as Map;
        return '${info['host']}:${info['port']}';
      }

      expect(hub['tasks'], isA<Map>(), reason: 'tasks in the hub $hub');
      return _Chain(
        emulator,
        functionsHost: hostOf('functions'),
        firestoreHost: hostOf('firestore'),
      );
    } catch (_) {
      await emulator.stop();
      rethrow;
    }
  }

  Future<void> stop() => emulator.stop();

  /// The emulator url of the https function [name].
  Uri functionUri(String name) =>
      Uri.parse('http://$functionsHost/$_projectId/$_region/$name');

  /// Sends [request] to the Dart command function, answers its result
  /// (fails on an error answer).
  Future<Map> command(ApiRequest request) async {
    var response = await http.post(
      functionUri(_defs.commandFunction),
      headers: {'content-type': 'application/json'},
      body: jsonEncode(request.toMap()),
    );
    expect(response.statusCode, 200, reason: response.body);
    var apiResponse = response.body.cv<ApiResponse>();
    expect(apiResponse.error.v, isNull, reason: response.body);
    return apiResponse.result.v ?? const {};
  }

  /// The documents of the Firestore collection [path] (REST, as the owner),
  /// by id, their fields decoded.
  Future<Map<String, Map<String, Object?>>> documents(String path) async {
    var response = await http.get(
      Uri.parse(
        'http://$firestoreHost/v1/projects/$_projectId/databases/(default)/'
        'documents/$path',
      ),
      headers: {'Authorization': 'Bearer owner'},
    );
    expect(response.statusCode, 200, reason: response.body);
    var documents = (jsonDecode(response.body) as Map)['documents'] as List?;
    return {
      for (var document in documents ?? const [])
        (document['name'] as String).split('/').last: {
          for (var MapEntry(:key, :value)
              in ((document['fields'] as Map?) ?? const {}).entries)
            key as String: _firestoreValue(value as Map),
        },
    };
  }

  /// Waits (polling) until [path] holds the document [id], at most
  /// [timeout].
  Future<Map<String, Map<String, Object?>>> waitForDocument(
    String path,
    String id, {
    Duration timeout = const Duration(seconds: 90),
  }) async {
    var end = DateTime.now().add(timeout);
    while (true) {
      var docs = await documents(path);
      if (docs.containsKey(id)) {
        return docs;
      }
      if (DateTime.now().isAfter(end)) {
        fail('$path/$id not written after $timeout, found ${docs.keys}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  /// Fires the scheduled function [name] by hand (the emulator runs no
  /// schedule): the key of its trigger is read from the 404 of its https
  /// route, then posted to the background trigger route; answers its status
  /// code (200 once the handler is done).
  Future<int> fireSchedule(String name) async {
    var listing = await http.post(functionUri(name));
    expect(listing.statusCode, 404, reason: listing.body);
    var key = RegExp(
      '${RegExp.escape('$_region-$name-')}\\d+',
    ).firstMatch(listing.body)?.group(0);
    expect(key, isNotNull, reason: listing.body);
    var response = await http.post(
      Uri.parse(
        'http://$functionsHost/functions/projects/$_projectId/triggers/$key',
      ),
      headers: {
        'X-CloudScheduler-JobName': 'trigger-chain-test',
        'X-CloudScheduler-ScheduleTime': DateTime.timestamp().toIso8601String(),
      },
    );
    return response.statusCode;
  }
}

/// A value of the Firestore REST api.
Object? _firestoreValue(Map value) {
  if (value.containsKey('stringValue')) return value['stringValue'];
  if (value.containsKey('integerValue')) {
    return int.parse(value['integerValue'] as String);
  }
  if (value.containsKey('booleanValue')) return value['booleanValue'];
  if (value.containsKey('nullValue')) return null;
  return value;
}

/// The chain tests of one emulator run (`trigger_chain/<name>`), the
/// schedule of the stub being [scheduleFunction]; [nodeStub] builds the Node
/// stub first and checks its `info`.
void _chainTests(
  String name, {
  required String scheduleFunction,
  bool nodeStub = false,
}) {
  _Chain? started;
  _Chain chain() => started!;
  setUpAll(() async {
    await _checkNode();
    if (nodeStub) {
      await _buildNodeStub();
    }
    started = await _Chain.start(name);
  });
  tearDownAll(() async {
    await started?.stop();
  });

  // The emulator regenerated the functions.yaml of its Dart codebases at
  // start (build_runner, before loading them): the literals of the sources
  // as loaded, not only the committed files.
  test('the functions.yaml regenerated by the emulator hold the reference '
      'literals', () {
    expect(chain().emulator, isNot(isA<FirebaseRunningEmulator>()));
    expectDartFunctionsEndpoints(functionsYamlEndpoints('functions'));
    if (!nodeStub) {
      expectNativeTriggerEndpoints(functionsYamlEndpoints('trigger_native'));
    }
  });

  if (nodeStub) {
    test('the stub (dart2js) answers info with its triggers', () async {
      var response = await http.get(chain().functionUri(functionCommandV2Dev));
      expect(response.statusCode, 200, reason: response.body);
      var result = response.body.cv<ApiResponse>().result.v!;
      var info = ApiGetInfoResult()..fromMap(result);
      var triggers = {
        for (var trigger in info.triggers.v!) trigger.name.v: trigger,
      };
      expect(
        triggers.keys,
        unorderedEquals([_defs.cronFunction, _defs.taskFunction]),
      );
      // The Dart run function at its emulator url.
      expect(
        triggers[_defs.taskFunction]!.target.v,
        tkCmsTestFunctionEmulatorUri(
          projectId: _projectId,
          name: _defs.taskRunFunction,
        ).toString(),
      );
    });
  }

  test('a task enqueued by the Dart command reaches the Dart run function '
      'through the stub, retried once', () async {
    var runId = 'run${DateTime.now().microsecondsSinceEpoch}';
    await chain().command(
      ApiRequest(command: apiCommandTestTriggerEnqueue)..setQuery(
        ApiTestTriggerEnqueueQuery()
          ..runId.v = runId
          ..failUntil.v = 1,
      ),
    );
    // The first attempt fails (500, the stub throws), Cloud Tasks retries
    // after the minimum backoff (10 s).
    var records = await chain().waitForDocument(
      _defs.taskRecordsPath,
      '${runId}_1',
    );
    var first = records['${runId}_0']!;
    var second = records['${runId}_1']!;
    expect(first['failed'], isTrue);
    expect(first['retryCount'], 0);
    expect(second['failed'], isFalse);
    expect(second['retryCount'], 1);
    expect(second['runId'], runId);
    expect(second['taskId'], first['taskId']);
    // The emulator queue key (queue:<project>-<region>-<name>), the queue
    // name when deployed.
    expect(second['queueName'], endsWith(_defs.taskFunction));
  });

  test(
    'the schedule of the stub, fired by hand, reaches onCronCommand',
    () async {
      expect(await chain().fireSchedule(scheduleFunction), 200);
      var records = await chain().documents(_defs.cronRecordsPath);
      expect(records, hasLength(1));
      expect(records.values.single['app'], _defs.app);
      expect(records.values.single['cronName'], isNull);
    },
  );
}

Future<void> main() async {
  initTkCmsApiBuilders();
  var unsupported = await _unsupportedReason();
  group(
    'trigger chain',
    () {
      group('Node stub', () {
        _chainTests(
          'node',
          scheduleFunction: _defs.cronFunction,
          nodeStub: true,
        );
      });
      group('Dart-native stub', () {
        _chainTests(
          'native',
          scheduleFunction: nativeScheduleFunctions.entries
              .firstWhere((entry) => entry.value == FlavorContext.dev)
              .key,
        );
      });
    },
    skip: unsupported,
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
