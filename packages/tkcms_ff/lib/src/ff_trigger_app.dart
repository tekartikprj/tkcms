import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_common/tkcms_trigger.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';

/// The reference trigger stub, Node build ([TkCmsTriggerApp]): the triggers
/// of [TkCmsTestTriggerDefs] for the flavor of its context, calling the Dart
/// functions of `tkcms_ff_dart`:
///
/// - the schedule (`cronv2dev`, `0 4 * * *` Europe/Paris; `cronv2prod`,
///   `0 3 * * *`) calls the `cron` command of `commanddartv2<flavor>`;
/// - the task function (`taskv2<flavor>`, 3 attempts, 10 s minimum
///   backoff, 1 at a time, 360 s) forwards its tasks to
///   `taskrundartv2<flavor>`.
///
/// Plus its command functions (`commandv2<flavor>`, `callcommandv2<flavor>`)
/// answering `info` with the triggers. No other logic.
class FfTriggerApp extends TkCmsTriggerApp {
  /// True in the Firebase emulator: the Dart functions are reached at their
  /// emulator url and the forwarder sends no identity token (no metadata
  /// server; the emulator does not check the invoker).
  final bool emulator;

  /// The stub of the flavor of [context], in the emulator when [emulator] is
  /// true; [httpClientFactory] gives the clients of the calls (the Node one
  /// on Node).
  ///
  /// The Dart functions it calls (the `cron` command, the run function, the
  /// audience of the identity token) are at their emulator url in the
  /// emulator ([tkCmsTestFunctionEmulatorUri], project [projectId]), else at
  /// their Cloud Run url ([tkCmsTestFunctionCloudRunUri]): [cloudRunDomain]
  /// is then required (a Dart function's `cloudfunctions.net` url answers a
  /// 404), an [ArgumentError] when missing.
  FfTriggerApp({
    required TkCmsServerAppContext context,
    required String projectId,
    bool emulator = false,
    String? cloudRunDomain,
    HttpClientFactory? httpClientFactory,
  }) : this._(
         context,
         TkCmsTestTriggerDefs(context.flavorContext),
         _dartFunctionUri(
           projectId: projectId,
           emulator: emulator,
           cloudRunDomain: cloudRunDomain,
         ),
         emulator,
         httpClientFactory,
       );

  FfTriggerApp._(
    TkCmsServerAppContext context,
    TkCmsTestTriggerDefs defs,
    Uri Function(String name) dartFunctionUri,
    this.emulator,
    HttpClientFactory? httpClientFactory,
  ) : super(
        context: context,
        cronCommandUri: dartFunctionUri(defs.commandFunction),
        cronApp: defs.app,
        cronTriggers: [defs.cronTriggerDef],
        taskForwarders: [
          defs.taskForwarderDef(runUri: dartFunctionUri(defs.taskRunFunction)),
        ],
        httpClientFactory: httpClientFactory,
      );

  static Uri Function(String name) _dartFunctionUri({
    required String projectId,
    required bool emulator,
    required String? cloudRunDomain,
  }) {
    if (emulator) {
      return (name) =>
          tkCmsTestFunctionEmulatorUri(projectId: projectId, name: name);
    }
    if (cloudRunDomain == null || cloudRunDomain.isEmpty) {
      throw ArgumentError.value(
        cloudRunDomain,
        'cloudRunDomain',
        'the Cloud Run domain of the Dart functions is required outside the '
            'emulator',
      );
    }
    return (name) => tkCmsTestFunctionCloudRunUri(
      name: name,
      cloudRunDomain: cloudRunDomain,
    );
  }

  /// No identity token in the emulator, else the default one (an identity
  /// token of the metadata server for the run function url).
  @override
  Future<Map<String, String>> Function(Uri audience)
  get triggerIdentityHeaders =>
      emulator ? _noIdentityHeaders : super.triggerIdentityHeaders;
}

Future<Map<String, String>> _noIdentityHeaders(Uri audience) async =>
    const <String, String>{};
