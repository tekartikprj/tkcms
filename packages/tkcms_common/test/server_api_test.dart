import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:tekartik_firebase_functions/firebase_functions.dart'
    show HttpsErrorCode;
import 'package:tekartik_firebase_functions_admin_sdk/functions_admin_sdk.dart'
    as ffa
    show Request;
import 'package:test/test.dart';
import 'package:tkcms_common/src/app/tkcms_app.dart';
import 'package:tkcms_common/src/flavor/flavor.dart';
import 'package:tkcms_common/src/server/server_admin_sdk.dart';
import 'package:tkcms_common/src/server/server_v1.dart';
import 'package:tkcms_common/src/server/server_v2.dart';
import 'package:tkcms_common/tkcms_api.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firestore.dart';

Future<void> main() async {
  late TkCmsApiServiceBaseV2 apiService;
  late FfServer ffServerHttp;
  late TkCmsServerAppV2 ffServerApp;
  // debugWebServices = devWarning(true);
  setUpAll(() async {
    var ffServicesContext = await initFirebaseServicesMemory();
    var ffServerContext = await ffServicesContext.initServer();

    var httpClientFactory = httpClientFactoryMemory;
    var ff = ffServerContext.functions;
    var serverAppContext = TkCmsServerAppContext(
      firebaseContext: ffServerContext,
      flavorContext: FlavorContext.test,
    );
    ffServerApp = TkCmsServerAppV2(
      context: serverAppContext,
      apiVersion: apiVersion2,
      version: Version(1, 2, 3),
    );

    ffServerApp.initFunctions();
    //var httpServer = await ff.serveHttp();
    //var ffServer = FfServerHttp(httpServer);
    var ffServer = await ff.serve();
    ffServerHttp = ffServer;
    var ffContext = firebaseFunctionsContextSimOrNull = await ffServicesContext
        .init(
          firebaseApp: ffServerContext.firebaseApp,
          ffServer: ffServer,
          serverApp: ffServerApp,
        );
    var commandUri = ffServerHttp.uri.replace(path: ffServerApp.command);
    apiService = TkCmsApiServiceBaseV2(
      apiVersion: apiVersion2,
      callableApi: ffContext.functionsCall.callable(ffServerApp.callCommand),
      httpClientFactory: httpClientFactory,
      httpsApiUri: commandUri,
      app: tkCmsAppDev,
    );

    await apiService.initClient();
  });
  tearDownAll(() async {
    await ffServerHttp.close();
  });

  test('info', () async {
    var info = await apiService.getInfo();
    expect(info.version.v, '1.2.3');
    expect(info.apps.v, isEmpty);
    expect(info.instanceCallCount.v, isNull);
    // ignore: avoid_print
    print(info);
    info = await apiService.getInfo(query: ApiGetInfoQuery()..debug.v = true);
    expect(info.instanceCallCount.v, greaterThan(1));
    // ignore: avoid_print
    print(info);
    //    expect(info.version.v, appVersion.toString());
  });
  test('info answers the catalog hash', () async {
    var hash = ffServerApp.catalogHash;
    expect(hash, matches(RegExp(r'^[0-9a-f]{12}$')));
    expect((await apiService.getInfo()).catalog.v, hash);
    expect(
      (await apiService.getApiResult<ApiGetInfoResult>(
        ApiRequest(command: commandInfo),
        preferHttp: true,
      )).catalog.v,
      hash,
    );
  });
  test('catalog of an app server', () async {
    var ffServicesContext = await initFirebaseServicesMemory();
    var ffServerContext = await ffServicesContext.initServer();
    addTearDown(ffServerContext.close);
    var app = TkAppCmsServerAppBase(
      'my-app',
      context: TkCmsServerAppContext(
        firebaseContext: ffServerContext,
        flavorContext: FlavorContext.test,
      ),
    );
    var commands = (tkCmsApiCommandCatalog(app)['commands'] as List)
        .cast<Map>();
    expect(
      {
        for (var command in commands)
          command['name']: '${command['access']} ${command['readOnly']}',
      },
      {
        'app-user/get': 'appAdmin true',
        'app-user/list': 'appAdmin true',
        'app-user/merge': 'user false',
        'app-user/purge': 'appAdmin false',
        'app-user/seen': 'user false',
        'auth/me': 'public true',
        'cron': 'public true',
        'echo': 'public true',
        'info': 'public true',
        'secured': 'public false',
        'timestamp': 'public true',
      },
    );
    expect(commands.map((command) => command['app']), everyElement(isNull));
    expect(app.catalogHash, isNot(ffServerApp.catalogHash));
  });
  test('infoApps of an app server', () async {
    var ffServicesContext = await initFirebaseServicesMemory();
    var ffServerContext = await ffServicesContext.initServer();
    addTearDown(ffServerContext.close);
    var app = TkAppCmsServerAppBase(
      'my-app',
      context: TkCmsServerAppContext(
        firebaseContext: ffServerContext,
        flavorContext: FlavorContext.test,
      ),
    );
    expect(app.infoApps, ['my-app']);
  });
  test(
    'function root handler: GET on a single segment is not the root',
    () async {
      // Production (official server) passes the request through with the
      // handler path `/`: only the root answers the info.
      var ffServicesContext = await initFirebaseServicesMemory();
      var ffServerContext = await ffServicesContext.initServer();
      addTearDown(ffServerContext.close);
      var app = TkCmsServerAppV2(
        context: TkCmsServerAppContext(
          firebaseContext: ffServerContext,
          flavorContext: FlavorContext.test,
        ),
        apiVersion: apiVersion2,
        version: Version(1, 2, 3),
      );
      Future<Map<String, Object?>> get(String url) async {
        var response = await app.functionsHttpDartV2Handler(
          ffServerContext.functions,
          ffa.Request('GET', Uri.parse(url)),
        );
        return jsonDecode(await response.readAsString())
            as Map<String, Object?>;
      }

      var root = await get('http://localhost/');
      expect(root['error'], isNull);
      expect(root['result'], isNotNull);
      // The GET info tells the catalog too (prod included).
      expect((root['result'] as Map)['catalog'], app.catalogHash);
      var other = await get('http://localhost/x');
      expect(other['result'], isNull);
      var error = other['error'] as Map;
      expect(error['code'], HttpsErrorCode.invalidArgument);
      expect(error['message'], 'command needed');
    },
  );
  /*
  test('infofb', () async {
    var info = await apiService.getInfoFb();
    // ignore: avoid_print
    print(info);
  }, skip: 'TODO');

   */
  test('callTimestamp', () async {
    var timestamp = await apiService.callGetTimestamp();
    expect(Timestamp.tryParse(timestamp.timestamp.v!), isNotNull);
    // ignore: avoid_print
    print(timestamp);
  });
  test('httpTimestamp', () async {
    var timestamp = await apiService.httpGetTimestamp();
    expect(Timestamp.tryParse(timestamp.timestamp.v!), isNotNull);
    // ignore: avoid_print
    print(timestamp);
  });
  test('timestamp', () async {
    var timestamp = await apiService.getTimestamp();
    expect(Timestamp.tryParse(timestamp.timestamp.v!), isNotNull);
    // ignore: avoid_print
    print(timestamp);
  });
}
