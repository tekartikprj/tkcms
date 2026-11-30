# tkcms_ff

The node half of a tkcms backend: the command handling lives in
`TkCmsServerAppV2` (`tkcms_common`), this package builds the Firebase
services of the runtime it runs in (node when deployed, the Dart VM locally)
and serves them from a `bin/main.dart` that dart2js compiles to the
`index.js` of a Cloud Functions folder.

- `initFirebaseUniversalApp({ioAppOptions})`
  (`package:tkcms_ff/firebase_universal.dart`): a firebase app on node (the
  runtime gives the options) or on io (`ioAppOptions` required).
- `bin/main.dart`: the reference entry point, a dev and a prod `FfApp`
  (`commandv2dev` + `callcommandv2dev`, `commandv2prod` +
  `callcommandv2prod`).

Not on pub.dev: depend on it by git.

## Getting started

```yaml
dependencies:
  tkcms_ff:
    git:
      url: https://github.com/tekartikprj/tkcms.git
      path: packages/tkcms_ff
```

Dart SDK `^3.12.0`. An entry point ([bin/main.dart](bin/main.dart) does the same):

```dart
import 'package:tekartik_firebase_functions_node/firebase_functions_universal_interop.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_ff/src/ff_app.dart';
import 'package:tkcms_ff/src/firebase_universal.dart';

Future<void> main() async {
  var ffContext = initFirebaseFunctionsUniversal();
  // Published globally, tkcms_common reads it.
  firebaseContextOrNull = ffContext.firebaseContext;
  for (var flavorContext in [FlavorContext.dev, FlavorContext.prod]) {
    FfApp(
      context: TkCmsServerAppContext(
        firebaseFunctionsContext: ffContext,
        flavorContext: flavorContext,
      ),
    ).initFunctions();
  }
  // Last, once every function is registered.
  await firebaseFunctionsUniversal.serve();
}
```

## Build and deploy

The node build adds the node preamble to the dart2js output: build with
`tekartik_app_node_build` (a dev dependency), never with a plain
`build_runner` + copy (that `index.js` does not run on node). A
`tool/deploy.dart`:

```dart
import 'package:tekartik_app_node_build/gcf_build.dart';

Future<void> main() async {
  var builder = GcfNodeAppBuilder(
    options: GcfNodeAppOptions(projectId: 'my-project'),
  );
  // bin/main.dart compiled to deploy/functions/index.js
  await builder.build();
  await builder.npmInstallIfNeeded();
  await builder.deployFunctions(
    functions: ['commandv2dev', 'callcommandv2dev'],
  );
}
```

The deploy folder is `deploy/`: `firebase.json` must declare the functions
source (`"functions": [{"source": "functions", "codebase": "default"}]`),
`functions/package.json` holds the npm dependencies, at least the versions
functions_node is written for (`firebase-admin ^14.4.0`, `firebase-functions
^7.3.2`: the v2 api of the root module). `test/package_json_test.dart` checks
them (`dart test`).

## Trigger stub (`bin/trigger_main.dart`)

The reference trigger stub: the schedules and task queues the Dart runtime
cannot deploy yet, held by a Node app with no other logic (`FfTriggerApp`, a
`TkCmsTriggerApp` of `tkcms_common/tkcms_trigger.dart`, per flavor), calling
the Dart functions of `tkcms_ff_dart`:

- `cronv2dev` (`0 4 * * *` Europe/Paris; `cronv2prod`, `0 3 * * *`) calls
  the `cron` command of `commanddartv2<flavor>`;
- `taskv2dev` / `taskv2prod` (the queue too: 3 attempts, 10 s minimum
  backoff, 1 at a time, 360 s) forwards each task to the private Dart run
  function `taskrundartv2<flavor>`, with an identity token (none in the
  emulator). A task function's timeout is the run function's plus 60 s and
  stays at most 600 s, the default dispatch deadline of Cloud Tasks (past
  it the task is retried while the function still runs), unless the
  enqueue sets a longer one (`dispatchDeadlineSeconds`, 1800 s at most);
- `commandv2<flavor>` / `callcommandv2<flavor>` answer `info` with the
  triggers.

Outside the emulator `FfTriggerApp` needs the Cloud Run domain of the Dart
functions (`cloudRunDomain`, e.g. `abcdefghij-ew.a.run.app`; the constant
`_cloudRunDomain` of `bin/trigger_main.dart`, empty in this reference, not
deployed): a Dart function is called by its Cloud Run url
(`https://<name>-<domain>`), its `cloudfunctions.net` url answers a 404.
Without it the app throws at start, so a deploy fails when the CLI loads
the source (which it does without the `.env` variables: a constant, not an
environment variable).

The values are `TkCmsTestTriggerDefs` (`tkcms_test/tkcms_test_trigger.dart`),
shared with its Dart-native build (`tkcms_ff_dart/trigger_native`). Built
like the main app to its own folder, `deploy_trigger/` (codebase
`triggers`): `GcfNodeAppOptions(srcFile: 'trigger_main.dart', deployDir:
'deploy_trigger')`. Its command function names are those of `bin/main.dart`:
in one project, deploy only its trigger functions
(`functions:triggers:cronv2dev,...`).

Tests: `test/trigger_app_node_test.dart` (`dart test -p node`, the npm
modules of the root `package.json`: `npm install` first) checks the
registered endpoints; the whole chain runs in the emulator in
`tkcms_ff_dart/test/trigger_chain_emulator_test.dart`.

## What to know

- Node only: no `dart:io` (or io only package) in the code `bin/main.dart`
  reaches, it compiles to JavaScript.
- `serve()` last, after every `initFunctions()`; one app per flavor (the
  function names hold the flavor).
- Locally you rarely need this package: serve `TkCmsServerAppV2` on a memory
  or local context with `tkcms_common` on the Dart VM. The Dart runtime
  deployment is `tkcms_ff_dart`.

More in the [tkcms-ff-functions](skills/tkcms-ff-functions/SKILL.md) skill.
