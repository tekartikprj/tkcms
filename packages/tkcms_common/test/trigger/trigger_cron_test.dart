import 'package:tekartik_firebase_functions/ff_server.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';
import 'package:tkcms_common/tkcms_trigger.dart';

/// Records the app and the cron name of each `cron` command; the name
/// `fail` answers an api error.
class _CronApp extends TkCmsServerAppV2 {
  final calls = <(String?, String?)>[];

  _CronApp({required super.context}) : super(apiVersion: apiVersion2);

  @override
  Future<ApiResult> onCronCommand(ApiRequest apiRequest) async {
    var name = apiRequest.queryOrNull<ApiCronQuery>()?.name.v;
    if (name == 'fail') {
      throw ApiException(
        error: ApiError()
          ..code.v = 'cron_failed'
          ..message.v = 'cron failed'
          ..noRetry.v = true,
      );
    }
    calls.add((apiRequest.app.v, name));
    return ApiEchoResult()..data.v = {'name': name};
  }
}

Future<void> main() async {
  late FfServer ffServer;
  late _CronApp app;
  late Uri commandUri;

  setUpAll(() async {
    var services = await initFirebaseServicesMemory();
    var context = await services.initServer();
    app = _CronApp(
      context: TkCmsServerAppContext(
        firebaseContext: context,
        flavorContext: FlavorContext.test,
      ),
    );
    app.initFunctions();
    ffServer = await context.functions.serve();
    commandUri = ffServer.uri.replace(path: app.command);
  });
  tearDownAll(() async {
    await ffServer.close();
  });
  setUp(() {
    app.calls.clear();
  });

  test('cron call reaches onCronCommand with the app and the name', () async {
    var result = await tkCmsCallCron(
      httpClientFactory: httpClientFactoryMemory,
      commandUri: commandUri,
      app: 'app1',
      cronName: 'cleanup',
    );
    expect(app.calls, [('app1', 'cleanup')]);
    // The answer of the command, as it was sent.
    expect(result!.toMap(), {
      'data': {'name': 'cleanup'},
    });

    // No name: the app's single cron work.
    await tkCmsCallCron(
      httpClientFactory: httpClientFactoryMemory,
      commandUri: commandUri,
      app: 'app2',
    );
    expect(app.calls, [('app1', 'cleanup'), ('app2', null)]);
  });

  test('cron call throws on an error answer', () async {
    await expectLater(
      tkCmsCallCron(
        httpClientFactory: httpClientFactoryMemory,
        commandUri: commandUri,
        app: 'app1',
        cronName: 'fail',
      ),
      throwsA(
        isA<TkCmsTriggerException>()
            .having((e) => e.message, 'message', contains('cron failed'))
            .having((e) => e.cause, 'cause', isA<ApiException>()),
      ),
    );
    expect(app.calls, isEmpty);
  });

  test('cron call throws when unreachable', () async {
    // Nothing listens on that port.
    await expectLater(
      tkCmsCallCron(
        httpClientFactory: httpClientFactoryMemory,
        commandUri: commandUri.replace(port: 1),
        app: 'app1',
      ),
      throwsA(
        isA<TkCmsTriggerException>().having((e) => e.cause, 'cause', isNotNull),
      ),
    );
    // A non 2xx answer (no such function).
    await expectLater(
      tkCmsCallCron(
        httpClientFactory: httpClientFactoryMemory,
        commandUri: commandUri.replace(path: 'nothing'),
        app: 'app1',
      ),
      throwsA(isA<TkCmsTriggerException>()),
    );
    expect(app.calls, isEmpty);
  });
}
