import 'package:tekartik_common_utils/common_utils_import.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueHandler, TaskQueueRequest;
import 'package:tekartik_firebase_functions_admin_sdk/functions_admin_sdk.dart';
import 'package:tkcms_common/src/server/server_v2.dart';
import 'package:tkcms_common/src/trigger/trigger_task.dart'
    show tkCmsForwardedTaskFromBodyOrNull;
import 'package:tkcms_common/tkcms_api.dart';

/// Options must be declared here
const tkCmsDartHttpsOptions = HttpsOptions(
  cors: Cors(['*']),
  region: Region(SupportedRegion.europeWest1),
);

/// Options must be declared here
const tkCmsDartCallableOptions = CallableOptions(
  cors: Cors(['*']),
  region: Region(SupportedRegion.europeWest1),
);

/// True when [request] targets the function root: nothing left in the path
/// past the handler, or exactly one segment followed by a `/` (the tekartik
/// memory transport delivers the root as `<name>/` with a `/` handler path).
/// Any other path, `GET /x` included, is not the root.
bool _isFunctionRoot(Request request) {
  var path = request.url.path;
  if (path.isEmpty) {
    return true;
  }
  var segments = request.url.pathSegments.where(
    (segment) => segment.isNotEmpty,
  );
  return path.endsWith('/') && segments.length == 1;
}

/// Helper for admin sdk suport
extension TkCmsServerAppAdminSdkExt on TkCmsServerAppV2 {
  /// Handler for the test call function.
  Future<CallableResult<Model>> functionsCallDartV2Handler(
    FirebaseFunctions firebaseFunctions,
    CallableRequest<Object?> request,
    CallableResponse<Model> response,
  ) async {
    late ApiResponse response;
    try {
      var data = request.data as Map;
      // set user id
      var apiRequest = data.cv<ApiRequest>();
      var userId = request.auth?.uid;
      apiRequest.userId.v = userId;
      var result = await onCommand(apiRequest);
      response = ApiResponse()..result.v = (CvMapModel()..copyFrom(result));
    } catch (e, st) {
      response = apiResponseFromException(e, st: st);
    }

    return CallableResult(response.toMap());
  }

  /// Handler for the test functions.
  Future<Response> functionsHttpDartV2Handler(
    FirebaseFunctions firebaseFunctions,
    Request request,
  ) async {
    late ApiResponse response;
    try {
      if (request.method.toUpperCase() == httpMethodGet &&
          _isFunctionRoot(request)) {
        // A GET on the function root answers the info.
        var result = await onGetInfoCommand(
          ApiRequest()..command.v = commandInfo,
        );
        response = ApiResponse()..result.v = (CvMapModel()..copyFrom(result));
        return Response.ok(response.toJson());
      }
      var body = await request.readAsString();
      var requestMap = body.isEmpty ? <String, Object?>{} : body.jsonToMap();
      var apiRequest = requestMap.cv<ApiRequest>();
      tkCmsApiRequestCheckCommand(apiRequest);
      // The http transport is NOT authenticated: any client can put any
      // userId in the body. Never trust it, only the callable transport can
      // set it (from `request.context.auth`).
      apiRequest.userId.clear();
      var result = await onCommand(apiRequest);
      response = ApiResponse()..result.v = (CvMapModel()..copyFrom(result));
    } catch (e, st) {
      response = apiResponseFromException(e, st: st);
    }
    return Response.ok(response.toJson());
  }
}

/// Answers a task forwarded by `tkCmsTaskForwarder` (the Node build of a
/// trigger app) in the body of a Dart (admin sdk) https run function: the
/// Dart runtime counterpart of `tkCmsHandleForwardedTask`, which needs an
/// `ExpressHttpRequest` (Node, the memory and http servers); native
/// `firebase.https.onRequest` handlers get a [Request]:
///
/// ```dart
/// firebase.https.onRequest(
///   name: 'taskrundartv2dev',
///   options: const HttpsOptions(
///     region: Region(SupportedRegion.europeWest1),
///     invoker: Invoker.private(),
///   ),
///   (request) => tkCmsHandleForwardedTaskAdminSdk(request, app.onTask),
/// );
/// ```
///
/// Runs [handler] with the task of the body of [request], as a Dart-native
/// task function would, so that both call the same handler.
///
/// Returns a 400 response when the body is not a forwarded task (a json
/// object with an `id` and a `queueName` strings, `retryCount` and
/// `executionCount` numbers, any `data`), without calling [handler]; a 200
/// one when [handler] completes; a 500 one when it throws (logged), so that
/// the forwarder throws and Cloud Tasks retries the task.
Future<Response> tkCmsHandleForwardedTaskAdminSdk(
  Request request,
  TaskQueueHandler handler,
) async {
  TaskQueueRequest? task;
  try {
    var body = await request.readAsString();
    task = tkCmsForwardedTaskFromBodyOrNull(
      body.isEmpty ? null : jsonDecode(body),
    );
  } catch (_) {
    task = null;
  }
  if (task == null) {
    return Response(httpStatusCodeBadRequest, body: 'not a forwarded task');
  }
  try {
    await handler(task);
  } catch (e) {
    // ignore: avoid_print
    print('forwarded task ${task.id} (${task.queueName}) error: $e');
    return Response(
      httpStatusCodeInternalServerError,
      body: 'task ${task.id} failed: $e',
    );
  }
  return Response.ok('ok');
}
