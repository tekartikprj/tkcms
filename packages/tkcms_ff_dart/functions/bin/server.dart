import 'package:tekartik_firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:tekartik_firebase_admin_sdk/firebase_auth_admin_sdk.dart';
import 'package:tekartik_firebase_admin_sdk/firebase_storage_admin_sdk.dart';
import 'package:tekartik_firebase_admin_sdk/firestore_admin_sdk.dart';
import 'package:tekartik_firebase_functions_admin_sdk/functions_admin_sdk.dart';
import 'package:tkcms_common/firebase/firebase.dart';
import 'package:tkcms_common/server/server_admin_sdk.dart';
import 'package:tkcms_common/server/server_common.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_test/tkcms_test_trigger.dart';

const _httpsOptions = HttpsOptions(
  cors: Cors(['*']),
  region: Region(SupportedRegion.europeWest1),
);
const _callableOptions = CallableOptions(
  cors: Cors(['*']),
  region: Region(SupportedRegion.europeWest1),
);

/// Memory based
FirebaseServicesContext initFirebaseServicesAdminSdk() {
  var firebase = firebaseAdminSdk;
  var firestoreService = firestoreServiceAdminSdk;

  var authService = firebaseAuthServiceAdminSdk;
  var storageService = firebaseStorageServiceAdminSdk;
  var firebaseServicesContext = FirebaseServicesContext(
    firebase: firebase,
    authService: authService,
    firestoreService: firestoreService,
    storageService: storageService,
  );
  return firebaseServicesContext;
}

void main(List<String> args) {
  runFunctions((firebase) async {
    var fbContext = (initFirebaseServicesAdminSdk().copyWith(
      firebaseApp: firebase.firebaseApp,
    )).initSync();
    // The test task enqueued by `test-trigger/enqueue` (the emulator url of
    // the task function of the stub in the emulator).
    var taskQueueService = taskQueueServiceAdminSdk(
      firebase.firebaseApp,
      defaultRegion: 'europe-west1',
    );

    TkCmsTestTriggerServerApp newApp(FlavorContext flavorContext) =>
        TkCmsTestTriggerServerApp(
          context: TkCmsServerAppContext(
            firebaseContext: fbContext,
            flavorContext: flavorContext,
          ),
          taskQueueService: taskQueueService,
          emulator: isFunctionsEmulator,
        );
    var appDev = newApp(FlavorContext.dev);

    // https://firebase.google.com/docs/functions/http-events
    firebase.https.onRequest(
      name: functionCommandDartV2Dev,
      options: _httpsOptions,
      firebase.httpsHandler(appDev.functionsHttpDartV2Handler),
    );
    firebase.https.onCall(
      name: callableFunctionCommandDartV2Dev,
      options: _callableOptions,
      firebase.callHandler(appDev.functionsCallDartV2Handler),
    );
    var appProd = newApp(FlavorContext.prod);

    // https://firebase.google.com/docs/functions/http-events
    firebase.https.onRequest(
      name: functionCommandDartV2Prod,
      options: _httpsOptions,
      firebase.httpsHandler(appProd.functionsHttpDartV2Handler),
    );
    firebase.https.onCall(
      name: callableFunctionCommandDartV2Prod,
      options: _callableOptions,
      firebase.callHandler(appProd.functionsCallDartV2Handler),
    );

    // The run functions the task functions of the trigger stub forward to
    // (tkcms_ff bin/trigger_main.dart; trigger_native in the emulator):
    // private (the invoker of the stub's service account is granted by
    // hand), the job timeout (the task function waits 60 s more). Literals
    // (the functions.yaml generator reads no constant here): the
    // TkCmsTestTriggerDefs names, checked by
    // test/trigger_functions_yaml_test.dart.
    firebase.https.onRequest(
      name: 'taskrundartv2dev',
      options: const HttpsOptions(
        region: Region(SupportedRegion.europeWest1),
        timeoutSeconds: TimeoutSeconds(300),
        invoker: Invoker.private(),
      ),
      (request) =>
          tkCmsHandleForwardedTaskAdminSdk(request, appDev.onTriggerTask),
    );
    firebase.https.onRequest(
      name: 'taskrundartv2prod',
      options: const HttpsOptions(
        region: Region(SupportedRegion.europeWest1),
        timeoutSeconds: TimeoutSeconds(300),
        invoker: Invoker.private(),
      ),
      (request) =>
          tkCmsHandleForwardedTaskAdminSdk(request, appProd.onTriggerTask),
    );
  });
}
