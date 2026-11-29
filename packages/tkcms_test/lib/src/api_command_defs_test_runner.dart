import 'package:dev_test/test.dart';
import 'package:tkcms_common/tkcms_server.dart';

/// Sends [request] to the server under test and answers the error code of
/// its answer, null when it answers a result.
///
/// [asUser] true sends it as a signed in user (the callable), false without
/// any user. An exception that is not an answer of the server (a transport
/// failure) is thrown, not answered as a code.
typedef ApiCommandDefSend =
    Future<String?> Function(ApiRequest request, {required bool asUser});

/// The error codes of a call refused for want of a user.
const _refusedCodes = [
  HttpsErrorCode.unauthenticated,
  HttpsErrorCode.permissionDenied,
];

/// Declares, for each command of [commandDefs] (called once, while
/// declaring: the test names come from it), that the server [send] reaches
/// serves it as declared.
///
/// - `<name> is served`: sent with an empty `data` and the `app` of the
///   declaration (else [app]), as a user unless the command is public, the
///   answer is not `unimplemented` ([apiErrorCodeUnimplemented]), nor
///   `unauthenticated` when sent as a user (the user must reach the server);
/// - `<name> refuses a call without a user` (commands that are not public):
///   sent without a user, the answer is `unauthenticated` or
///   `permission-denied`.
///
/// The name of an app scoped command is followed by ` (<app>)`. A failure
/// names the command and its declaration: correct the declaration to what
/// the handler does, never the test.
void apiCommandDefsTests({
  required List<ApiCommandDef> Function() commandDefs,
  required ApiCommandDefSend send,
  String app = 'my-app',
}) {
  for (var def in commandDefs()) {
    var defApp = def.app;
    var label = defApp == null ? def.name : '${def.name} ($defApp)';
    var declared =
        '${def.name} declared ${def.access.name}'
        '${defApp == null ? '' : ' for $defApp'}';
    var isPublic = def.access == ApiCommandAccess.public;
    ApiRequest newRequest() =>
        ApiRequest(command: def.name, data: <String, Object?>{})
          ..app.v = defApp ?? app;

    test('$label is served', () async {
      var code = await send(newRequest(), asUser: !isPublic);
      expect(
        code,
        isNot(apiErrorCodeUnimplemented),
        reason: '$declared is not served by the server',
      );
      if (!isPublic) {
        // Else the refusal check below would pass for nothing.
        expect(
          code,
          isNot(HttpsErrorCode.unauthenticated),
          reason:
              '$declared answers unauthenticated to a call as a user: the '
              'user did not reach the server',
        );
      }
    });
    if (!isPublic) {
      test('$label refuses a call without a user', () async {
        var code = await send(newRequest(), asUser: false);
        expect(
          code,
          isIn(_refusedCodes),
          reason: '$declared answers a call without a user',
        );
      });
    }
  }
}
