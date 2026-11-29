import 'dart:async';

import 'package:tekartik_firebase_functions_node/firebase_functions_universal_interop.dart';
import 'package:tekartik_http_node/http_client_universal.dart';
import 'package:tekartik_platform_node/context_universal.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_ff/src/ff_trigger_app.dart';
import 'package:tkcms_ff/src/firebase_universal.dart';

/// The Cloud Run domain of the Dart functions of the project (e.g.
/// `abcdefghij-ew.a.run.app`): a Dart function is called by its Cloud Run
/// url (`https://<name>-<domain>`), its `cloudfunctions.net` url answers a
/// 404. Required outside the emulator: empty here (this reference stub is
/// not deployed), so the app throws at start, and a deploy fails when the
/// Firebase CLI loads this source to read its functions, rather than
/// deploying a stub calling urls that answer 404.
///
/// A constant, not an environment variable: the CLI loads the source of a
/// Node codebase without the variables of its `.env` files (code reading of
/// firebase-tools 15.19.0, `deploy/functions/prepare.js`).
const _cloudRunDomain = '';

/// The reference trigger stub (Node): a [FfTriggerApp] per flavor, its
/// schedule and task function calling the Dart functions of
/// `tkcms_ff_dart` (`cronv2dev`, `taskv2dev`, `commandv2dev`,
/// `callcommandv2dev` and the prod ones).
///
/// Built to `deploy_trigger/functions/index.js` (`GcfNodeAppBuilder`,
/// `srcFile: 'trigger_main.dart'`, `deployDir: 'deploy_trigger'`).
///
/// Outside the emulator it needs the Cloud Run domain of the Dart
/// functions ([_cloudRunDomain]).
Future<void> main() async {
  var ffContext = initFirebaseFunctionsUniversal();
  firebaseContextOrNull = ffContext.firebaseContext;
  // Set by the functions runtime and the emulator.
  var environment = platformUniversal.environment;
  var emulator = environment['FUNCTIONS_EMULATOR'] == 'true';
  var projectId =
      environment['GCLOUD_PROJECT'] ?? ffContext.firebaseContext.projectId;
  for (var flavorContext in [FlavorContext.dev, FlavorContext.prod]) {
    FfTriggerApp(
      context: TkCmsServerAppContext(
        firebaseFunctionsContext: ffContext,
        flavorContext: flavorContext,
      ),
      projectId: projectId,
      emulator: emulator,
      cloudRunDomain: _cloudRunDomain,
      httpClientFactory: httpClientFactoryUniversal,
    ).initFunctions();
  }
  // Last, once every function is registered.
  await firebaseFunctionsUniversal.serve();
}
