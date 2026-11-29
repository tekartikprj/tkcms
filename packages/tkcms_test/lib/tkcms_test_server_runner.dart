/// The shared server suite: `testServerTest(initContext)` runs it against
/// the context `initContext` builds (`initAllMemory`: the memory firebase).
///
/// `apiCommandDefsTests` checks that a server serves its declared commands
/// and that the ones needing a user refuse a call without one.
library;

export 'src/api_command_defs_test_runner.dart'
    show ApiCommandDefSend, apiCommandDefsTests;
export 'src/tkcms_test_server_test_runner.dart';
