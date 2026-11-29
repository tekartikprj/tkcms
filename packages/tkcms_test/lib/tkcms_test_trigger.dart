/// The reference trigger stub of the tkcms test server: its triggers per
/// flavor ([TkCmsTestTriggerDefs]: one schedule calling the `cron` command,
/// one task function forwarding to a private run function), the urls of the
/// Dart functions (in the emulator: [tkCmsTestFunctionEmulatorUri];
/// deployed: their Cloud Run url, [tkCmsTestFunctionCloudRunUri]) and the
/// test server app answering them in the Dart functions
/// ([TkCmsTestTriggerServerApp]: in the emulator only, it records the
/// `cron` calls and the forwarded tasks, enqueues a test task with
/// [apiCommandTestTriggerEnqueue]).
///
/// Shared by the two builds of the stub (Node: `tkcms_ff`; Dart-native:
/// `tkcms_ff_dart/trigger_native`) and their tests. Runtime agnostic.
library;

export 'src/tkcms_test_trigger.dart'
    show
        TkCmsTestTriggerDefs,
        TkCmsTestTriggerServerApp,
        ApiTestTriggerEnqueueQuery,
        apiCommandTestTriggerEnqueue,
        tkCmsTestFunctionEmulatorUri,
        tkCmsTestFunctionCloudRunUri,
        tkCmsTestFunctionsEmulatorHost;
