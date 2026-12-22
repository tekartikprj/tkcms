/// The definition of a job queue: its id and its limits, the same on the
/// client, the service and the runner.
class TkCmsJobQueueDef {
  /// The queue id, a document id of `app/<appId>/job_queue`.
  final String id;

  /// How many jobs run at the same time.
  final int concurrency;

  /// How many times a job is tried before it fails.
  final int maxAttempts;

  /// How many jobs wait at most, a job created beyond is refused.
  final int maxWaiting;

  /// The duration assumed until a first job is done, in milliseconds.
  final int defaultDurationMs;

  /// A running job older than this is considered lost: back in line for its
  /// retry while it has attempts left ([maxAttempts]), failed otherwise.
  final Duration timeout;

  /// How long an ended job is kept before it is cleaned.
  final Duration retention;

  /// A job never ended is cleaned after this.
  final Duration maxLifetime;

  /// Deletes the input files of a job once it is ended.
  final bool deleteInputFilesWhenDone;

  /// The biggest size of a job file, in bytes.
  final int maxFileBytes;

  /// A queue definition, with the default limits.
  const TkCmsJobQueueDef({
    required this.id,
    this.concurrency = 1,
    this.maxAttempts = 3,
    this.maxWaiting = 20,
    this.defaultDurationMs = 15000,
    this.timeout = const Duration(minutes: 5),
    this.retention = const Duration(hours: 1),
    this.maxLifetime = const Duration(hours: 24),
    this.deleteInputFilesWhenDone = true,
    this.maxFileBytes = 900 * 1024,
  });
}
