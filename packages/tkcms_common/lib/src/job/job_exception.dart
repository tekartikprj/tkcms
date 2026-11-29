/// The queue holds `maxWaiting` jobs already, the job is refused.
const tkCmsJobErrorQueueFull = 'job_queue_full';

/// No job has this id.
const tkCmsJobErrorNotFound = 'job_not_found';

/// The job has no file of this name.
const tkCmsJobErrorFileNotFound = 'job_file_not_found';

/// A file is larger than the `maxFileBytes` of its queue.
const tkCmsJobErrorFileTooLarge = 'job_file_too_large';

/// The task of the job could not be enqueued, the job failed.
const tkCmsJobErrorLaunchFailed = 'job_launch_failed';

/// The job ran longer than the `timeout` of its queue, it failed.
const tkCmsJobErrorTimeout = 'job_timeout';

/// The job failed, without a more precise code.
const tkCmsJobErrorFailed = 'job_failed';

/// The job is no longer running for the attempt writing to it (canceled,
/// ended, or taken by a later attempt): the write is refused, retrying
/// cannot help.
const tkCmsJobErrorNotRunning = 'job_not_running';

/// An error of the job queue, or one thrown by a job handler: [code] is
/// stored in the job (the app translates it), [message] is for a human.
class TkCmsJobException implements Exception {
  /// The error code, a `tkCmsJobError...` constant or an app one.
  final String code;

  /// A human readable detail, optional.
  final String? message;

  /// True when retrying cannot help: the runner fails the job at once
  /// instead of letting the task be retried.
  final bool noRetry;

  /// An error of [code], with an optional [message]; [noRetry] fails the
  /// job at once when thrown by a handler.
  TkCmsJobException(this.code, {this.message, this.noRetry = false});

  @override
  String toString() =>
      'TkCmsJobException($code${message == null ? '' : ', $message'}'
      '${noRetry ? ', noRetry' : ''})';
}
