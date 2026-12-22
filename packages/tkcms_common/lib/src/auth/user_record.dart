import 'package:tekartik_firebase_auth/auth.dart';

/// Helpers on the account an admin tool found by its email.
extension TkCmsUserRecordExt on UserRecord {
  /// What a tool giving a right to this account, found by its email, tells:
  /// anyone can open an account with the email of someone else, only a verified
  /// one tells whose it is. Null when it is verified, or without email.
  String? get unverifiedEmailWarning => email == null || emailVerified
      ? null
      : 'Warning: the email $email of the account $uid is not verified, '
            'someone else may have opened it. Check who it is, remove the '
            'access otherwise.';
}
