/// Triggers the Dart runtime cannot deploy yet (schedules, task queues),
/// held by a small trigger app (a stub) calling the Dart functions of an
/// app, where the logic lives:
///
/// - a schedule ([TkCmsCronTriggerDef]) calls the `cron` command of the
///   app's command function ([tkCmsCallCron], an optional [ApiCronQuery]
///   naming the cron work);
/// - a task of a task queue ([TkCmsTaskForwarderDef]) is forwarded to a
///   private Dart https run function ([tkCmsTaskForwarder], with an identity
///   token from [TkCmsIdentityTokenProvider]), which runs it
///   ([tkCmsHandleForwardedTask]).
///
/// [TkCmsTriggerApp] (or [TkCmsTriggerAppMixin] on another server app)
/// registers them through the tekartik functions abstraction (the Node
/// build) and lists them in its `info` answer ([ApiTriggerInfo]); a Dart
/// build declares them natively and calls the same handlers. Runtime
/// agnostic.
library;

export 'src/api/model/api_models.dart'
    show
        ApiCronQuery,
        ApiTriggerInfo,
        apiTriggerKindSchedule,
        apiTriggerKindTask;
export 'src/trigger/identity_token.dart' show TkCmsIdentityTokenProvider;
export 'src/trigger/trigger_app.dart'
    show TkCmsTriggerApp, TkCmsTriggerAppMixin;
export 'src/trigger/trigger_cron.dart' show tkCmsCallCron;
export 'src/trigger/trigger_defs.dart'
    show TkCmsCronTriggerDef, TkCmsTaskForwarderDef, TkCmsTriggerException;
export 'src/trigger/trigger_task.dart'
    show tkCmsTaskForwarder, tkCmsHandleForwardedTask;
