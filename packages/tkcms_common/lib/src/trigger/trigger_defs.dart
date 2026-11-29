/// A schedule of a trigger app: a scheduled function calling the `cron`
/// command of an app (`tkCmsCallCron`), declared by
/// `TkCmsTriggerAppMixin.cronTriggers`.
class TkCmsCronTriggerDef {
  /// The full function name of the schedule in its flavor (e.g.
  /// `crondailydev`).
  final String name;

  /// The schedule, in Unix crontab (`0 3 * * *`) or App Engine
  /// (`every 15 minutes`) syntax.
  final String schedule;

  /// The time zone of [schedule] (e.g. `Europe/Paris`), null for the
  /// platform default (UTC).
  final String? timeZone;

  /// The cron work to run, sent as `ApiCronQuery.name`: null for the app's
  /// single cron work, a name (e.g. `cleanup`) when the app has several
  /// schedules.
  final String? cronName;

  /// The timeout of the scheduled function in seconds, null for the
  /// platform default: the schedule waits for the answer of the `cron`
  /// command, give it at least the command's timeout.
  final int? timeoutSeconds;

  /// A schedule [name] calling the cron work [cronName] (the single one when
  /// null) on [schedule] in [timeZone], waiting [timeoutSeconds] at most.
  const TkCmsCronTriggerDef({
    required this.name,
    required this.schedule,
    this.timeZone,
    this.cronName,
    this.timeoutSeconds,
  });

  @override
  String toString() =>
      'TkCmsCronTriggerDef($name, $schedule'
      '${timeZone != null ? ' $timeZone' : ''}'
      '${cronName != null ? ', cron $cronName' : ''})';
}

/// A task forwarder of a trigger app: a task queue function forwarding each
/// task to a private run function (`tkCmsTaskForwarder`), declared by
/// `TkCmsTriggerAppMixin.taskForwarders`.
///
/// The queue is named after the function: the Dart side enqueues to [name].
class TkCmsTaskForwarderDef {
  /// The name of the task function, and of its Cloud Tasks queue.
  final String name;

  /// The url of the private run function the tasks are forwarded to (the
  /// audience of the identity token too).
  final Uri runUri;

  /// How many times a task is tried, first try included (3 by default).
  final int maxAttempts;

  /// The minimum delay in seconds before a failed task is tried again (10
  /// by default).
  final int minBackoffSeconds;

  /// How many tasks of the queue run at the same time at most (1 by
  /// default).
  final int maxConcurrentDispatches;

  /// The timeout of the task function in seconds (360 by default): the run
  /// function's timeout plus a margin, so that the forwarder never gives up
  /// before the run function answers.
  final int timeoutSeconds;

  /// A task function [name] forwarding its tasks to [runUri], with the queue
  /// limits [maxAttempts], [minBackoffSeconds], [maxConcurrentDispatches]
  /// and the function timeout [timeoutSeconds].
  const TkCmsTaskForwarderDef({
    required this.name,
    required this.runUri,
    this.maxAttempts = 3,
    this.minBackoffSeconds = 10,
    this.maxConcurrentDispatches = 1,
    this.timeoutSeconds = 360,
  });

  @override
  String toString() =>
      'TkCmsTaskForwarderDef($name -> $runUri, attempts $maxAttempts, '
      'backoff ${minBackoffSeconds}s, concurrency $maxConcurrentDispatches, '
      'timeout ${timeoutSeconds}s)';
}

/// A trigger failed to reach its target: a transport error, a non 2xx
/// answer or an error answer of the `cron` command. Thrown by
/// `tkCmsCallCron` and the handler of `tkCmsTaskForwarder` (Cloud Tasks then
/// retries the task).
class TkCmsTriggerException implements Exception {
  /// What failed, with the target uri.
  final String message;

  /// The original error (a transport error, an `ApiException`), if any.
  final Object? cause;

  /// A trigger failure described by [message], caused by [cause].
  TkCmsTriggerException(this.message, {this.cause});

  @override
  String toString() =>
      'TkCmsTriggerException: $message${cause != null ? ' ($cause)' : ''}';
}
