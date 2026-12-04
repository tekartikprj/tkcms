import 'package:tkcms_common/firebase/firebase.dart';
import 'package:tkcms_common/tkcms_flavor.dart';

export 'function_names.dart';

/// Common server app interface.
abstract interface class TkCmsCommonServerApp {
  /// Api version.
  int get apiVersion;

  /// init functions.
  void initFunctions();
  // v1 & v2
  /// command.
  String get command;
  // v2
  /// callable command.
  String get callCommand;
}

/// Server app context.
class TkCmsServerAppContext {
  /// Compat
  FirebaseFunctionsContext get firebaseFunctionsContext => firebaseContext;

  /// Firebase context.
  late final FirebaseContext firebaseContext;

  /// Flavor context.
  final FlavorContext flavorContext;

  /// Server app context.
  TkCmsServerAppContext({
    /// Compat
    FirebaseFunctionsContext? firebaseFunctionsContext,
    FirebaseContext? firebaseContext,
    required this.flavorContext,
  }) : firebaseContext = firebaseContext ?? firebaseFunctionsContext!;
}
