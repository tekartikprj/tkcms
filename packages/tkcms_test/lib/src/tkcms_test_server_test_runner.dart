import 'package:dev_test/test.dart';
import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:tkcms_common/firebase/auth.dart';
import 'package:tkcms_common/tkcms_app.dart';
import 'package:tkcms_common/tkcms_auth.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firestore.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_test/src/api_command_defs_test_runner.dart';
import 'package:tkcms_test/tkcms_test_server.dart';
import 'package:tkcms_test/tkcms_test_server_api.dart';

class TestServerContext extends TestApiContext {
  final FfServer ffServer;

  TestServerContext({
    required super.apiService,
    required this.ffServer,
    super.credentials,
    super.firebaseAuth,
  });

  @override
  Future<void> close() async {
    await super.close();
    await ffServer.close();
  }
}

Future<TestApiContext> initAllMemory() async {
  var ffServicesContext = await initFirebaseServicesMemory();
  var ffServerContext = await ffServicesContext.initServer();

  var httpClientFactory = httpClientFactoryMemory;
  var ff = ffServerContext.functions;
  var serverAppContext = TkCmsServerAppContext(
    firebaseContext: ffServerContext,
    flavorContext: FlavorContext.test,
  );
  var ffServerApp = TkCmsTestServerApp(context: serverAppContext);

  ffServerApp.initFunctions();
  //var httpServer = await ff.serveHttp();
  //var ffServer = FfServerHttp(httpServer);
  var ffServer = await ff.serve();
  var ffContext = firebaseFunctionsContextSimOrNull = await ffServicesContext
      .init(
        firebaseApp: ffServerContext.firebaseApp,
        ffServer: ffServer,
        serverApp: ffServerApp,
      );
  var commandUri = ffServer.uri.replace(path: ffServerApp.command);
  var apiService = TestServerApiService(
    callableApi: ffContext.functionsCall.callable(ffServerApp.callCommand),
    httpClientFactory: httpClientFactory,
    httpsApiUri: commandUri,
    app: tkCmsAppDev,
  );

  var credentials = TkCmsEmailPasswordCredentials(
    email: 'email',
    password: 'password',
  );
  await ffContext.auth.ensureUserWithCredentials(credentials);
  await apiService.initClient();
  return TestServerContext(
    apiService: apiService,
    ffServer: ffServer,
    credentials: credentials,
    firebaseAuth: ffContext.auth,
  );
}

class TestApiContext {
  final TkCmsEmailPasswordCredentials? credentials;
  final FirebaseAuth? firebaseAuth;
  final TestServerApiService apiService;

  TestApiContext({
    required this.apiService,
    this.credentials,
    this.firebaseAuth,
  });

  @mustCallSuper
  Future<void> close() async {
    await apiService.close();
  }
}

/// Server time provider counting its fetches, the first one shifted.
class _TestTimestampProvider implements TkCmsTimestampProvider {
  final TkCmsTimestampProvider serverProvider;
  final Duration firstFetchOffset;
  var fetchCount = 0;

  _TestTimestampProvider(
    this.serverProvider, {
    this.firstFetchOffset = Duration.zero,
  });

  @override
  Future<DateTime> fetchNow() async {
    var now = await serverProvider.fetchNow();
    return (fetchCount++ == 0) ? now.add(firstFetchOffset) : now;
  }
}

Future<void> main() async {
  debugWebServices = true;
  testServerTest(initAllMemory);
}

void testServerTest(Future<TestApiContext> Function() initAllContext) {
  late TestApiContext context;
  late TestServerApiService apiService;
  setUpAll(() async {
    context = await initAllContext();
    apiService = context.apiService;
  });
  tearDownAll(() async {
    await context.close();
  });
  group('http root', () {
    /// Raw http call on the command url, no api client.
    Future<Map<String, Object?>> rawHttp(
      String method, {
      List<int>? body,
      Uri? uri,
    }) async {
      var client = apiService.httpClientFactory.newClient();
      try {
        var response = await httpClientSend(
          client,
          method,
          uri ?? apiService.httpsApiUri!,
          headers: {
            if (body != null) httpHeaderContentType: httpContentTypeJson,
          },
          body: body,
        );
        expect(response.statusCode, 200);
        return jsonDecode(utf8.decode(response.bodyBytes))
            as Map<String, Object?>;
      } finally {
        client.close();
      }
    }

    test('GET root info', () async {
      var map = await rawHttp(httpMethodGet);
      expect(map['error'], isNull);
      var result = map['result'] as Map;
      expect(result['apps'], isEmpty);
      expect(result['catalog'], allOf(isA<String>(), isNotEmpty));
      expect(result.containsKey('app'), isFalse);
      expect(result.containsKey('i'), isFalse);
      expect(result.containsKey('g'), isFalse);
    });
    test('GET non-root', () async {
      var uri = apiService.httpsApiUri!;
      var map = await rawHttp(
        httpMethodGet,
        uri: uri.replace(pathSegments: [...uri.pathSegments, 'x']),
      );
      expect(map['result'], isNull);
      var error = map['error'] as Map;
      expect(error['code'], HttpsErrorCode.invalidArgument);
      expect(error['message'], 'command needed');
    });
    for (var (name, body) in [
      ('POST without command', utf8.encode('{}')),
      ('POST empty body', <int>[]),
    ]) {
      test(name, () async {
        var map = await rawHttp(httpMethodPost, body: body);
        expect(map['result'], isNull);
        var error = map['error'] as Map;
        expect(error['code'], HttpsErrorCode.invalidArgument);
        expect(error['message'], 'command needed');
      });
    }
  });
  test('info apps', () async {
    var info = await apiService.getInfo();
    expect(info.apps.v, isEmpty);
  });
  group('command defs', () {
    /// The callable when the context has one (the only transport carrying a
    /// user), signed in with the context credentials when [asUser].
    Future<String?> send(ApiRequest request, {required bool asUser}) async {
      var auth = context.firebaseAuth;
      var credentials = context.credentials;
      if (asUser) {
        if (apiService.callableApi == null ||
            auth == null ||
            credentials == null) {
          fail('no callable, auth or credentials to send as a user');
        }
        await auth.signInWithCredentials(credentials);
      } else {
        await auth?.signOut();
      }
      try {
        await apiService.getApiResult<ApiEmpty>(request, noRetry: true);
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
          await auth!.signOut();
        }
      }
    }

    // Every server of the suite is a TkCmsServerAppV2 (memory, Dart, node,
    // deployed): its base commands.
    apiCommandDefsTests(
      commandDefs: () => TkCmsServerAppV2.baseCommandDefs,
      send: send,
    );
  });
  test('callAuthMe', () async {
    var callableApi = apiService.callableApi;
    var auth = context.firebaseAuth;
    var credentials = context.credentials;

    if (callableApi != null && auth != null && credentials != null) {
      var useCredentials = await auth.signInWithCredentials(credentials);
      var userId = useCredentials.user.uid;

      var authMe = await apiService.getAuthMe();
      expect(authMe.uid.v, userId);

      await auth.signOut();
      authMe = await apiService.getAuthMe();
      expect(authMe.uid.v, null);

      // await context.
      // authMe = await client.apiService.getAuthMe();
    } else {
      if (credentials == null) {
        // ignore: avoid_print
        print('skipped null credentials');
      } else if (auth == null) {
        // ignore: avoid_print
        print('skipped null auth');
      } else if (callableApi == null) {
        // ignore: avoid_print
        print('skipped null callableApi');
      }
    }
  });
  test('callTimestamp', () async {
    if (apiService.callableApi != null) {
      var timestamp = await apiService.callGetTimestamp();
      expect(Timestamp.tryParse(timestamp.timestamp.v!), isNotNull);
      // ignore: avoid_print
      print('callTimestamp: $timestamp');
    }
  });

  test('httpTimestamp', () async {
    var timestamp = await apiService.httpGetTimestamp();
    expect(Timestamp.tryParse(timestamp.timestamp.v!), isNotNull);
    // ignore: avoid_print
    print('httpTimestamp: $timestamp');
  });
  test('echo', () async {
    var timestamp = (await apiService.getTimestamp()).timestamp.v!;
    var result = await apiService.echo(
      ApiEchoQuery()
        ..data.v = {'message': 'hello'}
        ..timestamp.v = timestamp,
    );
    expect(result.data.v, {'message': 'hello'});
    expect(result.timestamp.v, timestamp);
  });
  test('secured echo', () async {
    var timestamp = (await apiService.getTimestamp()).timestamp.v!;
    var result = await apiService.securedEcho(
      ApiEchoQuery()
        ..data.v = {'message': 'hello'}
        ..timestamp.v = timestamp,
    );
    expect(result.data.v, {'message': 'hello'});
    expect(result.timestamp.v, timestamp);
  });
  test('secured echo v1', () async {
    var timestamp = (await apiService.getTimestamp()).timestamp.v!;
    var result = await apiService.securedEchoV1(
      ApiEchoQuery()
        ..data.v = {'message': 'hello'}
        ..timestamp.v = timestamp,
    );
    expect(result.data.v, {'message': 'hello'});
    expect(result.timestamp.v, timestamp);
  });
  test('secured echo v2', () async {
    var timestamp = (await apiService.getTimestamp()).timestamp.v!;
    var result = await apiService.securedEchoV2(
      ApiEchoQuery()
        ..data.v = {'message': 'hello'}
        ..timestamp.v = timestamp,
    );
    expect(result.data.v, {'message': 'hello'});
    expect(result.timestamp.v, timestamp);
  });
  test('secured echo v3', () async {
    var timestamp = (await apiService.getTimestamp()).timestamp.v!;
    var result = await apiService.securedEchoV3(
      ApiEchoQuery()
        ..data.v = {'message': 'hello'}
        ..timestamp.v = timestamp,
    );
    expect(result.data.v, {'message': 'hello'});
    expect(result.timestamp.v, timestamp);
  });
  group('secured command user id', () {
    test('callable: the caller, never the inner request one', () async {
      var auth = context.firebaseAuth;
      var credentials = context.credentials;
      if (apiService.callableApi == null ||
          auth == null ||
          credentials == null) {
        markTestSkipped('no callable, auth or credentials');
        return;
      }
      var userId = (await auth.signInWithCredentials(credentials)).user.uid;
      try {
        var result = await apiService.securedWhoAmI();
        expect(result.uid.v, userId);
        result = await apiService.securedWhoAmI(innerUserId: 'other_user');
        expect(result.uid.v, userId);
      } finally {
        await auth.signOut();
      }
      var result = await apiService.securedWhoAmI(innerUserId: 'other_user');
      expect(result.uid.v, isNull);
    });
    test('http: a user id written in the inner request is ignored', () async {
      var result = await apiService.securedWhoAmI(
        innerUserId: 'other_user',
        preferHttp: true,
      );
      expect(result.uid.v, isNull);
    });
  });
  for (var preferHttp in [false, true]) {
    var prefix = preferHttp ? 'http' : 'call';
    test('$prefix unknown secured command', () async {
      if (!preferHttp && apiService.callableApi == null) {
        return;
      }
      // Not wrapped by the client (no options for it).
      var securedRequest = apiService.fixRequestApp(
        ApiRequest(
          command: apiCommandSecured,
          data: {
            'data': {
              'command': 'test_unknown_secured',
              'data': <String, Object?>{},
            },
            'enc': 'none',
          },
        ),
      );
      try {
        if (preferHttp) {
          await apiService.httpGetApiResult<ApiEchoResult>(securedRequest);
        } else {
          await apiService.callGetApiResult<ApiEchoResult>(securedRequest);
        }
        fail('should fail');
      } on ApiException catch (e) {
        expect(e.error?.noRetry.v, isTrue);
        var text = e.toString();
        expect(text, contains('test_unknown_secured'));
        // Neither the registered commands nor their passwords.
        expect(text, isNot(contains(apiCommandTestEchoV2)));
        expect(text, isNot(contains('EncPaths')));
      }
    });
  }
  Future<void> securedEchoV2WithProvider(
    _TestTimestampProvider provider,
  ) async {
    var securedOptions = apiService.securedOptions;
    var timestampService = securedOptions.timestampServiceOrNull;
    securedOptions.timestampServiceOrNull = TkCmsTimestampService.withProvider(
      timestampProvider: provider,
    );
    try {
      for (var i = 0; i < 2; i++) {
        var result = await apiService.securedEchoV2(
          ApiEchoQuery()..data.v = {'message': 'hello $i'},
        );
        expect(result.data.v, {'message': 'hello $i'});
      }
    } finally {
      securedOptions.timestampServiceOrNull = timestampService;
    }
  }

  test('secured echo v2 server time fetched once', () async {
    var provider = _TestTimestampProvider(apiService);
    await securedEchoV2WithProvider(provider);
    expect(provider.fetchCount, 1);
  });
  test('secured echo v2 wrong server time fetched again', () async {
    // 10 minutes late, refused by the server (5 minutes max)
    var provider = _TestTimestampProvider(
      apiService,
      firstFetchOffset: const Duration(minutes: -10),
    );
    await securedEchoV2WithProvider(provider);
    expect(provider.fetchCount, 2);
  });
  test('timestamp', () async {
    var timestamp = await apiService.getTimestamp();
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
  for (var preferHttp in [false, true]) {
    var prefix = preferHttp ? 'http' : 'call';
    test('$prefix test no arg', () async {
      var result = await apiService.test(ApiTestQuery());
      expect(result, isNotNull);
      // ignore: avoid_print
      print(result);
    });
    test('$prefix test throw no retry', () async {
      if (!preferHttp && apiService.callableApi == null) {
        return;
      }
      var timestamp = Timestamp.parse(
        (await apiService.getTimestamp()).timestamp.v!,
      );
      try {
        await apiService.test(
          ApiTestQuery()..doThrowNoRetry.v = true,
          preferHttp: preferHttp,
        );
        fail('should fail');
      } catch (e) {
        expect(e, isNot(isA<TestFailure>()));
        // ignore: avoid_print
        print(e);
      }
      var timestampAfter = Timestamp.parse(
        (await apiService.getTimestamp()).timestamp.v!,
      );
      expect(
        timestampAfter.millisecondsSinceEpoch -
            timestamp.millisecondsSinceEpoch,
        lessThan(3000),
      );
    });
    test('$prefix test throw before', () async {
      if (!preferHttp && apiService.callableApi == null) {
        return;
      }
      var timestampBefore = Timestamp.parse(
        (await apiService.getTimestamp()).timestamp.v!,
      );
      var timestamp = Timestamp.fromMillisecondsSinceEpoch(
        timestampBefore.millisecondsSinceEpoch + 10000,
      );
      try {
        await apiService.test(
          ApiTestQuery()..doThrowBefore.v = timestamp.toIso8601String(),
          preferHttp: preferHttp,
        );
        fail('should fail');
      } catch (e) {
        expect(e, isNot(isA<TestFailure>()));
        // ignore: avoid_print
        print(e);
      }
      var timestampAfter = Timestamp.parse(
        (await apiService.getTimestamp()).timestamp.v!,
      );
      expect(
        timestampAfter.millisecondsSinceEpoch -
            timestampBefore.millisecondsSinceEpoch,
        greaterThan(2000),
      );
    });
    test('$prefix test throw twice', () async {
      if (!preferHttp && apiService.callableApi == null) {
        return;
      }
      var timestamp = Timestamp.parse(
        (await apiService.getTimestamp()).timestamp.v!,
      );
      timestamp = Timestamp.fromMillisecondsSinceEpoch(
        timestamp.millisecondsSinceEpoch + 2000,
      );
      await apiService.test(
        ApiTestQuery()..doThrowBefore.v = timestamp.toIso8601String(),
        preferHttp: preferHttp,
      );
    });
  }
}
