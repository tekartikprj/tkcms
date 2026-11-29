import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_auth.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_test/tkcms_test_server_runner.dart';

const _app = 'my-app';

/// The declared commands of an app server (the base ones and the app users
/// ones), on memory, through the callable.
Future<void> main() async {
  // Built before the tests are declared: one test per declared command.
  var ffServicesContext = await initFirebaseServicesMemory();
  var ffServerContext = await ffServicesContext.initServer();
  var serverApp = TkAppCmsServerAppBase(
    _app,
    context: TkCmsServerAppContext(
      firebaseContext: ffServerContext,
      flavorContext: FlavorContext.test,
    ),
  );
  serverApp.initFunctions();

  late FfServer ffServer;
  late TkCmsApiServiceBaseV2 apiService;
  late FirebaseAuth auth;
  setUpAll(() async {
    ffServer = await ffServerContext.functions.serve();
    var ffContext = firebaseFunctionsContextSimOrNull = await ffServicesContext
        .init(
          firebaseApp: ffServerContext.firebaseApp,
          ffServer: ffServer,
          serverApp: serverApp,
        );
    apiService = TkCmsApiServiceBaseV2(
      apiVersion: apiVersion2,
      callableApi: ffContext.functionsCall.callable(serverApp.callCommand),
      httpClientFactory: httpClientFactoryMemory,
      httpsApiUri: ffServer.uri.replace(path: serverApp.command),
      app: _app,
    );
    auth = ffContext.auth;
  });
  tearDownAll(() async {
    await apiService.close();
    await ffServer.close();
    await ffServerContext.close();
  });

  /// Through the callable, as a new anonymous user when [asUser].
  Future<String?> send(ApiRequest request, {required bool asUser}) async {
    if (asUser) {
      await auth.signInAnonymously();
    } else {
      await auth.signOut();
    }
    try {
      await apiService.callGetApiResult<ApiEmpty>(request);
      return null;
    } on ApiException catch (e) {
      var error = e.error;
      if (error == null) {
        // Not an answer of the server (transport failure).
        rethrow;
      }
      return error.code.v;
    } finally {
      if (asUser) {
        await auth.signOut();
      }
    }
  }

  test('app server declares the app users commands', () {
    expect(
      serverApp.commandDefs.map((def) => def.name),
      containsAll(<String>[
        apiCommandAppUserSeen,
        apiCommandAppUserList,
        apiCommandAppUserGet,
        apiCommandAppUserPurge,
        apiCommandAppUserMerge,
      ]),
    );
  });
  group('command defs', () {
    apiCommandDefsTests(
      commandDefs: () => serverApp.commandDefs,
      send: send,
      app: _app,
    );
  });
}
