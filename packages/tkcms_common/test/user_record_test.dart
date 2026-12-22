import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_auth.dart';
import 'package:tkcms_common/tkcms_firebase.dart';

void main() {
  test('unverifiedEmailWarning', () async {
    var firebaseContext = initFirebaseServicesLocalMemory(
      projectId: 'demo-test',
    ).initContext();
    var auth = firebaseContext.auth as FirebaseAuthAdmin;
    Future<UserRecord> create(String? email, {bool verified = false}) =>
        auth.createUser(
          FirebaseAuthCreateUserRequest(
            email: email,
            password: email == null ? null : 'password',
            emailVerified: verified,
          ),
        );
    var user = await create('bob@example.com');
    expect(
      (await auth.getUserByEmail('bob@example.com'))!.unverifiedEmailWarning,
      allOf(contains('bob@example.com'), contains(user.uid)),
    );
    user = await create('alice@example.com', verified: true);
    expect((await auth.getUser(user.uid))!.unverifiedEmailWarning, isNull);
  });
}
