import 'package:tekartik_firebase_functions/firebase_functions.dart';
import 'package:tekartik_firebase_functions_admin_sdk/functions_emulator.dart';
import 'package:tkcms_common/firebase/firebase.dart';
import 'package:tkcms_common/firebase/firestore.dart';
import 'package:tkcms_common/server/server_common.dart';
import 'package:tkcms_common/src/flavor/flavor.dart';
import 'package:tkcms_common/tkcms_api.dart';
import 'package:tkcms_common/tkcms_app_user.dart';
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firestore.dart'
    show
        TkCmsFirestoreDatabaseServiceEntityAccess,
        TkCmsFsApp,
        tkCmsFsAppCollectionInfo;

//import 'package:tkcms_common/tkcms_server.dart';

/// base options.
final baseCmsServerSecuredOptions = TkCmsApiSecuredOptions()
  ..add(apiCommandEcho, apiCommandEchoSecuredOptions)
  ..add(apiCommandEchoSecured, apiCommandEchoSecuredOptionsV2);

/// Throws an `invalid-argument` api error (`command needed`, no retry) when
/// [apiRequest] has no command (null or empty); does nothing otherwise.
void tkCmsApiRequestCheckCommand(ApiRequest apiRequest) {
  var command = apiRequest.command.v;
  if (command == null || command.isEmpty) {
    throw (ApiError()
          ..code.v = HttpsErrorCode.invalidArgument
          ..message.v = 'command needed'
          ..noRetry.v = true)
        .exception();
  }
}

/// With app reference
class TkAppCmsServerAppBase extends TkCmsServerAppV2 {
  /// App name.
  final String app;

  /// App flavor context
  late final appFlavorContext = AppFlavorContext(
    flavorContext: flavorContext,
    app: app,
    //local: this.firebaseContext.local,
  );

  /// Server app base.
  TkAppCmsServerAppBase(
    this.app, {
    super.version,
    required super.context,
    super.apiVersion = apiVersion2,
  });

  @override
  List<String> get infoApps => [app];

  /// How often a client tells the server it uses the app.
  Duration get appUserSeenInterval => tkCmsAppUserSeenIntervalDefault;

  /// The purge of the users run by [cronPurgeAppUsers], null (the default)
  /// for none.
  TkCmsAppUserPurgePolicy? get appUserPurgePolicy => null;

  /// What the app purges for a user besides its private data, nothing by
  /// default.
  Future<void> onPurgeAppUser(String userId) async {}

  /// What the app hands from an anonymous user to an account, nothing by
  /// default.
  Future<void> onMergeAppUser({
    required String fromUserId,
    required String toUserId,
  }) async {}

  /// True when [userId] is an admin of the app entity
  /// (`access/app/entity_id/<app>/user_access/<userId>`).
  Future<bool> isAppAdmin(String userId) async {
    var access = await TkCmsFirestoreDatabaseServiceEntityAccess<TkCmsFsApp>(
      entityCollectionInfo: tkCmsFsAppCollectionInfo,
      firestore: firestore,
    ).fsEntityUserAccessRef(appFlavorContext.app, userId).get(firestore);
    return access.exists && (access.admin.v ?? false);
  }

  /// The users of the app, with admin rights.
  late final appUsers = TkCmsAppUsersFirestore(
    firestore: firestore,
    auth: this.firebaseContext.auth,
    app: appFlavorContext.app,
    seenInterval: appUserSeenInterval,
    retention:
        appUserPurgePolicy?.anonymousRetention ?? tkCmsAppUserRetentionDefault,
    onPurgeUser: onPurgeAppUser,
    onMergeUser: onMergeAppUser,
  );

  /// Answers the `app-user/*` commands.
  late final appUsersHandler = TkCmsAppUsersServerHandler(
    appUsers: appUsers,
    isAppAdmin: isAppAdmin,
  );

  /// The base commands and the `app-user/*` ones ([appUsersHandler]).
  @override
  List<ApiCommandDef> get commandDefs => [
    ...super.commandDefs,
    ...appUsersHandler.commandDefs,
  ];

  @override
  Future<ApiResult> onCommand(ApiRequest apiRequest) async {
    var result = await appUsersHandler.onCommandOrNull(apiRequest);
    if (result != null) {
      return result;
    }
    return await super.onCommand(apiRequest);
  }

  /// Purges the users per [appUserPurgePolicy], null without one. For the
  /// cron ([onCronCommand]); a failure is reported, never thrown.
  Future<ApiAppUserPurgeResult?> cronPurgeAppUsers() async {
    var policy = appUserPurgePolicy;
    if (policy == null) {
      return null;
    }
    try {
      var result = await appUsers.purge(policy.query());
      // ignore: avoid_print
      print(
        'CRON app users ${policy.dryRun ? '(dry run) ' : ''}'
        'purged ${result.purgedIds.v?.length}, '
        'skipped ${result.skippedIds.v?.length}, '
        'errors ${result.errors.v?.length}',
      );
      return result;
    } catch (e) {
      // ignore: avoid_print
      print('CRON app users purge error $e');
      return null;
    }
  }
}

/// Server app.
///
/// Declares its commands ([commandDefs], [baseCommandDefs] here) and tells
/// the hash of their catalog in `info` ([catalogHash]).
class TkCmsServerAppV2
    implements TkCmsCommonServerApp, ApiCommandCatalogProvider {
  /// Secured options.
  final securedOptions = TkCmsApiSecuredOptions();

  /// version.
  final Version? version;

  /// To set to true in firebase function to force extra debug mode
  bool? debug;
  @override
  final int apiVersion;

  /// App context.
  final TkCmsServerAppContext context;

  /// Instance call count.
  int instanceCallCount = 0;

  /// Global call count.
  static int globalInstanceCallCount = 0;

  /// Firebase functions context.
  FirebaseFunctionsContext get firebaseFunctionsContext =>
      context.firebaseFunctionsContext;

  /// Flavor context.
  FlavorContext get flavorContext => context.flavorContext;

  /// Firebase context.
  FirebaseContext get firebaseContext =>
      firebaseFunctionsContext.firebaseContext;

  /// Firebase functions.
  FirebaseFunctions get functions => firebaseFunctionsContext.functions;

  /// Command uri.
  late Uri commandUri;

  /// Server app v2
  TkCmsServerAppV2({
    required this.context,
    required this.apiVersion,
    this.version,
  }) {
    assert(apiVersion >= apiVersion2);
    initApiBuilders();
    securedOptions.add(apiCommandEcho, apiCommandEchoSecuredOptions);
    securedOptions.timestampServiceOrNull = TkCmsTimestampService.local();
  }

  /// Firestore
  Firestore get firestore => firebaseContext.firestore;

  /// Command V2 Https function.
  HttpsFunction get commandV2 => functions.https.onRequest(
    onHttpsCommand,
    httpsOptions: HttpsOptions(cors: true, region: regionBelgium),
  );

  /// Command V2 Https callable function.
  HttpsCallableFunction get callCommandV2 => functions.https.onCall(
    onCallableCommand,
    callableOptions: HttpsCallableOptions(region: regionBelgium, cors: true),
  );

  /// Handle secured command.
  ///
  /// The inner request gets the user id of [apiRequest], the one of the
  /// transport (set from the verified auth on the callable, cleared on http):
  /// a user id written in the inner request by the client is never trusted.
  Future<ApiResult> handleSecuredCommandRequest(ApiRequest apiRequest) async {
    try {
      var command = apiRequest.securedInnerRequestCommand;
      var options = securedOptions.get(command);
      if (options == null) {
        // Never the registered options in the answer.
        throw ApiException(
          error: ApiError()
            ..message.v = 'secured options not found for $command'
            ..noRetry.v = true,
        );
      }
      late ApiRequest innerRequest;
      if (options.version == apiSecuredEncOptionsVersion1) {
        innerRequest = securedOptions.unwrapSecuredRequest(apiRequest);
      } else if (options.version == apiSecuredEncOptionsVersion2) {
        // Handle missing timestamp as v1
        if (apiRequest.securedQueryTimestampOrNull == null) {
          innerRequest = securedOptions.unwrapSecuredRequest(apiRequest);
        } else {
          innerRequest = await securedOptions.unwrapSecuredRequestV2Async(
            apiRequest,
          );
        }
      } else {
        throw StateError('Invalid encoding options');
      }
      innerRequest.userId.setValue(apiRequest.userId.v);

      return await onSecuredCommand(innerRequest);
    } catch (e, st) {
      if (isDebug) {
        // ignore: avoid_print
        print('handleSecuredCommand error $e');
        // ignore: avoid_print
        print(st);
      }
      rethrow;
    }
  }

  /// Handle command once unwrapped.
  ///
  /// [apiRequest] is the inner request, with the user id of the transport
  /// (null on https).
  Future<ApiResult> onSecuredCommand(ApiRequest apiRequest) async {
    switch (apiRequest.command.v!) {
      case apiCommandEcho:
        return onEchoCommand(apiRequest);
      default:
        throw apiUnimplementedCommandException(
          'secured command ${apiRequest.command.v!}',
        );
    }
  }

  /// Echo for test.
  Future<ApiResult> onEchoCommand(ApiRequest apiRequest) async {
    var echoQuery = apiRequest.query<ApiEchoQuery>();
    return ApiEchoResult()
      ..data.v = echoQuery.data.v
      ..timestamp.v = echoQuery.timestamp.v;
  }

  /// Apps this server serves, told in the `info` answer: none by default,
  /// [TkAppCmsServerAppBase] overrides it with its app.
  List<String> get infoApps => const [];

  /// The declarations of the commands answered by [onCommand] in every
  /// server: `echo`, `secured`, `timestamp`, `info`, `cron` and `auth/me`,
  /// a new list on each call.
  ///
  /// What [commandDefs] answers unless overridden; usable without a server
  /// (the shared server test suite).
  static List<ApiCommandDef> get baseCommandDefs => [
    ApiCommandDef(
      name: apiCommandEcho,
      description:
          'Answers the data and the timestamp of the query as they were '
          'sent.',
      readOnly: true,
      newQuery: ApiEchoQuery.new,
      newResult: ApiEchoResult.new,
    ),
    ApiCommandDef(
      name: apiCommandSecured,
      description:
          'Runs the inner command of a secured envelope, checked with the '
          'secured options the server has for that command (echo in the base '
          'server), and answers its result.',
      newQuery: ApiSecuredQuery.new,
    ),
    ApiCommandDef(
      name: commandTimestamp,
      description: 'Answers the server time, an iso8601 UTC timestamp.',
      readOnly: true,
      newResult: ApiGetTimestampResult.new,
    ),
    ApiCommandDef(
      name: commandInfo,
      description:
          'Answers what the server tells about itself: the app of the '
          'request, its version, the apps it serves, the hash of its command '
          'catalog, its project id, whether it runs in the functions '
          'emulator; debug adds its call counts.',
      readOnly: true,
      newQuery: ApiGetInfoQuery.new,
      newResult: ApiGetInfoResult.new,
    ),
    ApiCommandDef(
      name: commandCron,
      description:
          'The scheduled job, reached by any caller: nothing in the base '
          'server, an empty result.',
      readOnly: true,
      newResult: ApiEmpty.new,
    ),
    ApiCommandDef(
      name: apiCommandAuthMe,
      description:
          'Answers the uid of the signed in user of the callable, null '
          'without one (always on https).',
      readOnly: true,
      newResult: ApiAuthMeResult.new,
    ),
  ];

  /// The commands this server declares, [baseCommandDefs] here: a subclass
  /// adds its own (or those of its handlers), and declares again a base
  /// command whose behavior it changes (an [onCronCommand] that writes).
  @override
  List<ApiCommandDef> get commandDefs => baseCommandDefs;

  /// The hash of the catalog of [commandDefs]
  /// ([tkCmsApiCommandCatalogHash]), told by `info`.
  ///
  /// Computed on each call: handlers added after the construction are in it.
  String get catalogHash =>
      tkCmsApiCommandCatalogHash(tkCmsApiCommandCatalog(this));

  /// Get info on the server.
  ///
  /// A failure computing [catalogHash] (a declaration that throws) is
  /// printed and leaves `catalog` out: `info` (the GET root info too) still
  /// answers.
  Future<ApiResult> onGetInfoCommand(ApiRequest apiRequest) async {
    var getInfoQuery = apiRequest.queryOrNull<ApiGetInfoQuery>();
    var debug = getInfoQuery?.debug.v ?? false;
    var app = apiRequest.app.v;
    String? catalog;
    try {
      catalog = catalogHash;
    } catch (e) {
      // ignore: avoid_print
      print('info catalog hash error $e');
    }

    var result = ApiGetInfoResult()
      ..app.setValue(app)
      ..version.setValue(version?.toString())
      ..apps.setValue(infoApps)
      ..catalog.setValue(catalog)
      ..projectId.setValue(firebaseContext.projectId)
      ..emulator.setValue(isFunctionsEmulator);
    var instanceCallCount = ++this.instanceCallCount;
    var globalInstanceCallCount = ++TkCmsServerAppV2.globalInstanceCallCount;
    if (debug) {
      result
        ..instanceCallCount.setValue(instanceCallCount)
        ..globalInstanceCallCount.setValue(globalInstanceCallCount);
    }
    return result;
  }

  /// Get info on the server.
  Future<ApiResult> onAuthMeCommand(ApiRequest apiRequest) async {
    var result = ApiAuthMeResult()..uid.setValue(apiRequest.apiUserId);

    return result;
  }

  /// Cron command.
  ///
  /// Reached by any client of the https function (no caller check): keep it
  /// idempotent and cheap.
  ///
  /// Declared read only here ([baseCommandDefs]): an override that writes (a
  /// purge) declares `cron` again in [commandDefs], `readOnly: false`.
  Future<ApiResult> onCronCommand(ApiRequest apiRequest) async {
    return ApiEmpty();
  }

  /// Main command handler.
  Future<ApiResult> onCommand(ApiRequest apiRequest) async {
    var command = apiRequest.command.v!;
    switch (command) {
      case apiCommandEcho:
        return onEchoCommand(apiRequest);
      case apiCommandSecured:
        return handleSecuredCommandRequest(apiRequest);
      case commandTimestamp:
        return ApiGetTimestampResponse()
          ..timestamp.v = DateTime.timestamp().toIso8601String();
      case commandInfo:
        return await onGetInfoCommand(apiRequest);
      case commandCron:
        return await onCronCommand(apiRequest);
      case apiCommandAuthMe:
        return await onAuthMeCommand(apiRequest);
      default:
        throw apiUnimplementedCommandException(
          'command ${apiRequest.command.v!}',
        );
    }
  }

  /// Callable command handler.
  Future<Object> onCallableCommand(CallRequest request) async {
    try {
      var requestMap = request.dataAsMap;
      // set user id
      var apiRequest = requestMap.cv<ApiRequest>();
      var userId = request.context.auth?.uid;
      apiRequest.userId.v = userId;
      var result = await onCommand(apiRequest);

      return (ApiResponse()..result.v = (CvMapModel()..copyFrom(result)))
          .toMap();
    } catch (e, st) {
      return apiResponseFromException(e, st: st, debug: debug).toMap();
    }
  }

  /// Https command handler
  ///
  /// A GET on the function root answers the info (see [onGetInfoCommand]),
  /// the other requests are api commands in the body.
  Future<void> onHttpsCommand(ExpressHttpRequest request) async {
    try {
      if (request.method.toUpperCase() == httpMethodGet) {
        // The uri is already rewritten past the function name.
        var path = request.uri.path;
        if (path.isEmpty || path == '/') {
          var result = await onGetInfoCommand(
            ApiRequest()..command.v = commandInfo,
          );
          await sendResponse(
            request,
            ApiResponse()..result.v = (CvMapModel()..copyFrom(result)),
          );
          return;
        }
      }
      var requestMap = request.bodyAsMapOrNull ?? <String, Object?>{};
      var apiRequest = requestMap.cv<ApiRequest>();
      tkCmsApiRequestCheckCommand(apiRequest);
      // The http transport is NOT authenticated: any client can put any
      // userId in the body. Never trust it, only the callable transport can
      // set it (from `request.context.auth`).
      apiRequest.userId.clear();
      var result = await onCommand(apiRequest);

      await sendResponse(
        request,
        ApiResponse()..result.v = (CvMapModel()..copyFrom(result)),
      );
    } catch (e, st) {
      await sendResponse(
        request,
        apiResponseFromException(e, st: st, debug: debug),
      );
    }
  }

  /// Send catch response.
  Future<void> sendCatchErrorResponse(
    ExpressHttpRequest request,
    dynamic e,
    StackTrace st,
  ) async {
    await sendErrorResponse(
      request,
      httpStatusCodeInternalServerError,
      ApiErrorResponse()
        ..message.v = e.toString()
        ..stackTrace.v = st.toString(),
    );
  }

  /// Send a response
  Future<void> sendResponse(ExpressHttpRequest request, CvModel model) async {
    var res = request.response;
    res.headers.set(httpHeaderContentType, httpContentTypeJson);
    await res.send(model.toMap());
  }

  void _setHtmlContentType(ExpressHttpRequest request) {
    request.response.headers.add(
      'Cache-Control',
      'public, s-maxage=600, max-age=300',
    );
    _setHtmlContentTypeNoCache(request);
  }

  void _setHtmlContentTypeNoCache(ExpressHttpRequest request) {
    request.response.headers.add('Content-Type', 'text/html; charset=utf-8');
  }

  /// Send a response
  Future<void> sendHtml(ExpressHttpRequest request, String html) async {
    var res = request.response;
    _setHtmlContentType(request);

    const httpHeaderHtmlMimeTypeFixed = 'text/html; charset=utf-8';
    res.headers.set(httpHeaderContentType, httpHeaderHtmlMimeTypeFixed);
    await res.send(html);
  }

  /// Send error response.
  Future<void> sendErrorResponse(
    ExpressHttpRequest request,
    int statusCode,
    CvModel model,
  ) async {
    var res = request.response;
    try {
      res.statusCode = statusCode;
    } catch (_) {}
    try {
      res.headers.set(httpHeaderContentType, httpContentTypeJson);
    } catch (_) {}

    await res.send(model.toMap());
  }

  @override
  late String command;
  @override
  late String callCommand;

  @override
  void initFunctions() {
    switch (flavorContext) {
      case FlavorContext.prod:
      case FlavorContext.prodx:
        command = functionCommandV2Prod;
        callCommand = callableFunctionCommandV2Prod;
        break;
      case FlavorContext.dev:
      case FlavorContext.devx:
      default:
        command = functionCommandV2Dev;
        callCommand = callableFunctionCommandV2Dev;
        break;
    }
    switch (apiVersion) {
      case apiVersion2:
        functions[command] = commandV2;
        functions[callCommand] = callCommandV2;
        break;
      default:
        throw StateError('unsupported version $apiVersion');
    }
  }
}
