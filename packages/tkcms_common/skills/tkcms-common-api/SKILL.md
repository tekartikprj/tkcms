---
name: tkcms-common-api
description: >-
  Use when calling or implementing the tkcms secured api - the cloud function
  that every tkcms client talks to: ApiRequest, ApiResponse, ApiQuery,
  ApiResult, ApiError, ApiException, initApiBuilders,
  TkCmsApiServiceBaseV2 (getApiResult, getSecuredApiResult, getInfo,
  getTimestamp, getAuthMe, echo), TkCmsServerAppV2 / TkAppCmsServerAppBase with
  TkCmsServerAppContext and onCommand, FestenaoApiHandler.onCommandOrNull,
  ApiSecuredEncOptions, TkCmsApiSecuredOptions, TkCmsTimestampService, the
  apiCommand* constants and the commandv2dev/callcommandv2dev function names;
  or when declaring the commands of a server or a handler for the api
  explorer catalog (ApiCommandDef, ApiCommandAccess,
  ApiCommandCatalogProvider, commandDefs, tkCmsApiCommandCatalog, catalogHash
  in info).
---

# The tkcms api, client and server (tkcms_common)

A tkcms backend exposes exactly two cloud functions per flavor: one https
endpoint and one callable, both taking the same `ApiRequest` envelope and
answering an `ApiResponse`. `tkcms_common` ships both ends — the client
`TkCmsApiServiceBaseV2` and the server `TkCmsServerAppV2` — so a command is
added in one place and reached over either transport.

## Guidelines

* The package is not on pub.dev, depend on it by git:

  ```yaml
  dependencies:
    tkcms_common:
      git:
        url: https://github.com/tekartikprj/tkcms.git
        path: packages/tkcms_common
  ```

* Imports: `package:tkcms_common/tkcms_api.dart` for the models and the client
  (it re-exports `package:cv/cv_json.dart` and
  `package:tekartik_http/http_client.dart`);
  `package:tkcms_common/tkcms_api_ioweb.dart` when you also want
  `tekartik_app_http` (`httpClientFactoryUniversal`) — *not* on node;
  `package:tkcms_common/tkcms_server.dart` on the server (it re-exports
  `tkcms_api.dart` plus `tekartik_firebase_functions`). Never import `src/`.
* Call `initApiBuilders()` (alias `initTkCmsApiBuilders()`) once before
  decoding anything; both service bases already do it in their constructor.
  Register your own payload models with `cvAddConstructor(MyQuery.new)`.
* The envelope is `ApiRequest(command:, data:, userId:)` with an `app` field.
  Server side read it with the `ApiRequestExt` getters `apiCommand`,
  `apiUserId`, `query<T>()` / `queryOrNull<T>()`; client side fill it with
  `setQuery(query)` or build it from the query: `myQuery.request('my/command')`.
* A payload model extends `ApiQuery` (request side) or `ApiResult` (response
  side) — both are `CvModelBase`, so the fields are `CvField`s. `ApiEmpty`
  implements both, for a command with no payload. `result.response()` wraps a
  result into an `ApiResponse`.
* Errors travel as data: `ApiResponse.error` is an `ApiError` with `code`,
  `message`, `details` and `noRetry`. Throw one with
  `(ApiError()..code.v = apiErrorCodeUnimplemented).exception()`; catch an
  `ApiException` on the client and read `e.error?.code.v`, `e.statusCode`,
  `e.message`. Codes: `apiErrorCodeInternal`, `apiErrorCodeUnimplemented`,
  `apiErrorCodeAuthFailed`, `apiErrorCodeLoginFailed`, `apiErrorCodeSecured`,
  `apiErrorCodeSecuredTimestamp`. Helpers:
  `wrapActionToApiResponse(action, debug:)`, `apiResponseFromException(e, st:)`,
  `apiExceptionWrapAction(action)`, `apiResultWrapResponseString<T>(text)`.
* Client: `TkCmsApiServiceBaseV2(httpClientFactory:, apiVersion: apiVersion2,
  httpsApiUri:, callableApi:, app:)`. It uses `callableApi` when it is set and
  falls back to `httpsApiUri` (`preferHttp: true` forces http). Built-ins:
  `getInfo({query})`, `getTimestamp()`, `callGetTimestamp()`,
  `httpGetTimestamp()`, `getAuthMe()`, `echo(query)`, `securedEcho(query)`,
  `cron()`, and `close()` when done. Your own commands go through
  `getApiResult<MyResult>(request)`, which retries 4 times with a backoff
  unless the error says `noRetry`.
* **Only the callable transport is authenticated.** The server sets
  `apiRequest.userId` from `request.context.auth?.uid` on a callable, and
  *clears* it on the https one, whatever the body says. A command that needs a
  user must therefore be reached through `callableApi`; `userIdOrNull` on the
  client is deprecated and ignored.
* Server: `TkCmsServerAppV2(context: TkCmsServerAppContext(firebaseContext:,
  flavorContext:), apiVersion: apiVersion2, version:)`. Subclass it and
  override `onCommand(apiRequest)`, always delegating the unknown command to
  `super.onCommand` which answers `echo`, `secured`, `timestamp`, `info`,
  `cron` and `auth/me`. `TkAppCmsServerAppBase(app, context:, ...)` adds the
  app name, an `appFlavorContext` and the `app-user/*` commands. `cron`
  (`onCronCommand`) is reached by any client of the https function: keep it
  idempotent and cheap.
* `initFunctions()` must be called before serving: it picks the function names
  from the flavor (`functionCommandV2Dev` = `commandv2dev` and
  `callableFunctionCommandV2Dev` = `callcommandv2dev` on dev/devx,
  `…V2Prod` on prod/prodx), fills `command` / `callCommand` and registers both
  functions. The `…Dart…` constants (`commanddartv2dev`) name the dart runtime
  deployment so it never collides with the node one.
* A feature package plugs into `onCommand` with the `FestenaoApiHandler`
  interface: `Future<ApiResult?> onCommandOrNull(ApiRequest)` returning `null`
  for a command it does not know, so the app writes
  `await handler.onCommandOrNull(request) ?? await super.onCommand(request)`.
* A new command gets its declaration (what the api explorer lists): an
  `ApiCommandDef(name:, description:, access:, readOnly:, newQuery:,
  newResult:, app:, aliasOf:)`. `access` is an `ApiCommandAccess`: `public`
  (anyone), `user` (a signed in user, their own data), `entity` (a right on
  the entity named in the query, checked by the handler) or `appAdmin`;
  `readOnly` is true only when the command changes nothing; `newQuery` /
  `newResult` are the factories of its cv models (`MyQuery.new`, their json
  schemas come from `tkCmsCvModelJsonSchema`); `app` limits it to the app of
  an app scoped handler; `aliasOf` names the command a compat name aliases.
  A handler declares its commands with `implements
  ApiCommandCatalogProvider` (`List<ApiCommandDef> get commandDefs`), opt
  in: `FestenaoApiHandler` is unchanged. A server overrides `commandDefs`
  with `[...super.commandDefs, ...its own, ...its handlers' ones]`
  (`TkCmsServerAppV2.baseCommandDefs` are the six base commands,
  `TkAppCmsServerAppBase` adds the `app-user/*` ones), and declares again a
  base command whose behavior it changes (an `onCronCommand` that writes:
  `cron` with `readOnly: false`).
* A declaration is the truth of the code: its access and `readOnly` are
  what the handler checks and does, and a subclass that changes a check
  declares the command again. Check them with tkcms_test's
  `apiCommandDefsTests` (each declared command is served, each one that is
  not public refuses a call without a user).
* The catalog: `tkCmsApiCommandCatalog(server)` is `{"version": 1,
  "commands": [...]}`, sorted by name then app, map keys sorted;
  `tkCmsApiCommandCatalogHash(catalog)` the first 12 hex characters of the
  sha256 of its json text. `info` answers `server.catalogHash` in `catalog`
  (`ApiGetInfoResult.catalog`, the GET root info too; left out, `info` still
  answering, when a declaration throws): only the hash goes out, never the
  commands.
* Secured commands: register the *same* `ApiSecuredEncOptions(encPaths:,
  password:, version:)` on both sides (`securedOptions.add(command, options)`
  or `addCommands([...], options)`), then call `getSecuredApiResult<R>(request)`
  on the client and override `onSecuredCommand` on the server. The request
  travels as an `apiCommandSecured` (`'secured'`) request holding the inner
  request **in clear** and `enc`, computed from the `encPaths` values of the
  inner data. `apiSecuredEncOptionsVersion2` also
  hashes a server aligned timestamp (checked within 5 minutes), so it needs
  `securedOptions.timestampServiceOrNull` (already set: the api service is
  itself a `TkCmsTimestampProvider`, the server uses
  `TkCmsTimestampService.local()`). The password is 16, 24 or 32 characters
  (AES key) and every client holds it.
* A secured command is a speed bump against casual abuse, never the check
  that protects data: use the callable with a signed in user and server side
  checks for that. `onSecuredCommand` sees the user id of the transport
  (verified on the callable, null on https), never one written in the inner
  request. An unknown secured command answers `secured options not found`
  (`noRetry`).
* `TkCmsTimestampService.withProvider(timestampProvider:)` fetches the time
  once and offsets it with a stopwatch, fetching again after
  `refreshInterval` (1 hour by default): use `now()` for a server aligned
  clock, `now(forceFetch: true)` to refetch. `getSecuredApiResult` refetches
  and signs again on a `secured_timestamp` error. `.local()` is the local
  clock.
* Debug: `debugWebServices = true` logs every call, `debugTkCmsApiFull = true`
  logs the full body instead of a summary.
* Anti-patterns: trusting `apiRequest.apiUserId` on the http transport;
  relying on a secured command to protect data or money (see above);
  throwing a bare `Exception` out of a handler (wrap it so the client gets a
  code); forgetting `cvAddConstructor` for a custom query/result (it then
  decodes empty); calling `initFunctions()` twice or serving without it;
  a new command without its `ApiCommandDef`, or one declared with an access
  or a `readOnly` its handler does not have.

## Examples

### Server and client end to end, in memory

An app's demo and tests use `initTkCmsMemoryBackend` (`tkcms_server.dart`),
which does all of the below with a firebase app of its own per backend:
`initTkCmsMemoryBackend(name:, projectId:, flavorContext:, serverApp:
(context) => MyServerApp(context: context), apiService: (callableApi) =>
MyApiService(..., callableApi: callableApi))`, a
`TkCmsMemoryBackend<S, A>` (`firebaseContext`, `serverApp`, `apiService`,
`close()`; one at a time, its functions server holds its port). The long
form:

```dart
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';
import 'package:tkcms_common/tkcms_server.dart';

Future<void> main() async {
  var servicesContext = await initFirebaseServicesMemory();
  var serverContext = await servicesContext.initServer();

  var serverApp = TkCmsServerAppV2(
    context: TkCmsServerAppContext(
      firebaseContext: serverContext,
      flavorContext: FlavorContext.test,
    ),
    apiVersion: apiVersion2,
    version: Version(1, 2, 3),
  );
  serverApp.initFunctions();
  var ffServer = await serverContext.functions.serve();

  // The client side, over the same in-memory transport.
  var context = await servicesContext.init(
    firebaseApp: serverContext.firebaseApp,
    ffServer: ffServer,
    serverApp: serverApp,
  );
  var apiService = TkCmsApiServiceBaseV2(
    apiVersion: apiVersion2,
    httpClientFactory: httpClientFactoryMemory,
    callableApi: context.functionsCall.callable(serverApp.callCommand),
    httpsApiUri: ffServer.uri.replace(path: serverApp.command),
    app: 'my_app_test',
  );

  var info = await apiService.getInfo(query: ApiGetInfoQuery()..debug.v = true);
  print('${info.version.v} ${info.instanceCallCount.v}');
  print((await apiService.getTimestamp()).timestamp.v);

  await apiService.close();
  await ffServer.close();
  await context.close();
}
```

### A custom command, both ends

```dart
import 'package:tkcms_common/tkcms_common.dart';
import 'package:tkcms_common/tkcms_server.dart';

/// `greet` command.
const commandGreet = 'greet';

class GreetQuery extends ApiQuery {
  final name = CvField<String>('name');
  @override
  CvFields get fields => [name];
}

class GreetResult extends ApiResult {
  final message = CvField<String>('message');
  @override
  CvFields get fields => [message];
}

void initMyApiBuilders() {
  initApiBuilders();
  cvAddConstructors([GreetQuery.new, GreetResult.new]);
}

class MyServerApp extends TkCmsServerAppV2 {
  MyServerApp({required super.context})
    : super(apiVersion: apiVersion2, version: Version(1, 0, 0)) {
    initMyApiBuilders();
  }

  @override
  Future<ApiResult> onCommand(ApiRequest apiRequest) async {
    switch (apiRequest.apiCommand) {
      case commandGreet:
        var query = apiRequest.query<GreetQuery>();
        // Only the callable transport carries a verified user id.
        var userId = apiRequest.apiUserId;
        if (userId == null) {
          throw (ApiError()
                ..code.v = apiErrorCodeAuthFailed
                ..message.v = 'Missing userId'
                ..noRetry.v = true)
              .exception();
        }
        return GreetResult()..message.v = 'Hello ${query.name.v} ($userId)';
      default:
        return await super.onCommand(apiRequest);
    }
  }

  /// Its declaration next to the base commands (the catalog, its hash in
  /// `info`).
  @override
  List<ApiCommandDef> get commandDefs => [
    ...super.commandDefs,
    ApiCommandDef(
      name: commandGreet,
      description: 'Answers a greeting of name for the signed in user.',
      access: ApiCommandAccess.user,
      readOnly: true,
      newQuery: GreetQuery.new,
      newResult: GreetResult.new,
    ),
  ];
}

/// Client side.
Future<String?> greet(TkCmsApiServiceBaseV2 apiService, String name) async {
  initMyApiBuilders();
  var result = await apiService.getApiResult<GreetResult>(
    (GreetQuery()..name.v = name).request(commandGreet),
  );
  return result.message.v;
}
```

### Handling a refused command

```dart
import 'package:tkcms_common/tkcms_api.dart';

Future<void> callIt(TkCmsApiServiceBaseV2 apiService) async {
  try {
    var result = await apiService.echo(
      ApiEchoQuery()..data.v = {'hello': 'world'},
    );
    print(result.data.v);
  } on ApiException catch (e) {
    // Error code as sent by the server, http status code for a transport error.
    print('${e.error?.code.v} ${e.statusCode}: ${e.message}');
    if (e.error?.noRetry.v == true) {
      rethrow;
    }
  }
}
```

### A secured command

Both sides declare the same options; the client signs, the server checks.
`encPaths` name fields of the inner data (string, int, bool or null values):
here the `timestamp` of the echo query.

```dart
import 'package:tkcms_common/tkcms_server.dart';

final myCommandSecuredOptions = ApiSecuredEncOptions(
  encPaths: ['timestamp'],
  // 16, 24 or 32 characters; every client holds it, see above.
  password: 'replace-with-your-32-char-secret',
  version: apiSecuredEncOptionsVersion2,
);

class MySecuredServerApp extends TkCmsServerAppV2 {
  MySecuredServerApp({required super.context})
    : super(apiVersion: apiVersion2) {
    securedOptions.add(apiCommandEcho, myCommandSecuredOptions);
  }

  @override
  Future<ApiResult> onSecuredCommand(ApiRequest apiRequest) async {
    // Reached once enc and the timestamp are checked; apiRequest.apiUserId
    // is the transport's (null on https).
    return await super.onSecuredCommand(apiRequest);
  }
}

Future<void> securedEcho(TkCmsApiServiceBaseV2 apiService) async {
  apiService.securedOptions.add(apiCommandEcho, myCommandSecuredOptions);
  var query = ApiEchoQuery()
    ..timestamp.v = DateTime.timestamp().toIso8601String()
    ..data.v = <String, Object?>{'hello': 'world'};
  var result = await apiService.getSecuredApiResult<ApiEchoResult>(
    query.request(apiCommandEcho),
  );
  print('${result.timestamp.v} ${result.data.v}');
}
```
