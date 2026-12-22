import 'package:tkcms_common/tkcms_firestore.dart';

/// The status of a job, stored by its `name`.
enum TkCmsJobStatus {
  /// Waiting for a free slot, or for the retry of an attempt that threw.
  queued,

  /// Being run.
  running,

  /// Ended with an output.
  done,

  /// Ended with an error.
  failed,

  /// Ended by a cancel.
  canceled;

  /// True once the job will not change anymore (done, failed, canceled).
  bool get isEnded => switch (this) {
    done || failed || canceled => true,
    queued || running => false,
  };
}

var _jobBuildersInitialized = false;

/// Registers the job models, idempotent.
void initTkCmsJobBuilders() {
  if (_jobBuildersInitialized) {
    return;
  }
  _jobBuildersInitialized = true;
  cvAddConstructors([
    TkCmsFsJob.new,
    TkCmsFsJobFile.new,
    TkCmsFsJobQueueState.new,
  ]);
}

/// A job, `app/<appId>/job/<jobId>`.
class TkCmsFsJob extends CvFirestoreDocumentBase {
  /// The queue the job belongs to.
  final queueId = CvField<String>('queueId');

  /// A [TkCmsJobStatus] name, see [statusValue].
  final status = CvField<String>('status');

  /// What the job is asked to do, free form.
  final input = CvField<Model>('input');

  /// What the job produced, free form.
  final output = CvField<Model>('output');

  /// Advance written by the handler, 0 to 1.
  final progress = CvField<double>('progress');

  /// The error code of a failed job.
  final errorCode = CvField<String>('errorCode');

  /// The error message of a failed job.
  final errorMessage = CvField<String>('errorMessage');

  /// How many times the job was started.
  final attempt = CvField<int>('attempt');

  /// The names of the files written when the job was created.
  final inputFiles = CvListField<String>('inputFiles');

  /// Server time of the creation.
  final createdAt = CvField<Timestamp>('createdAt');

  /// Server time of the last start.
  final startedAt = CvField<Timestamp>('startedAt');

  /// Server time of the end.
  final doneAt = CvField<Timestamp>('doneAt');

  /// When the job is cleaned.
  final expiresAt = CvField<Timestamp>('expiresAt');

  /// The [status] as an enum, null when unset or unknown.
  TkCmsJobStatus? get statusValue {
    final name = status.v;
    for (final value in TkCmsJobStatus.values) {
      if (value.name == name) {
        return value;
      }
    }
    return null;
  }

  @override
  CvFields get fields => [
    queueId,
    status,
    input,
    output,
    progress,
    errorCode,
    errorMessage,
    attempt,
    inputFiles,
    createdAt,
    startedAt,
    doneAt,
    expiresAt,
  ];
}

/// A file of a job, `app/<appId>/job/<jobId>/file/<name>`.
class TkCmsFsJobFile extends CvFirestoreDocumentBase {
  /// The mime type of the content.
  final mimeType = CvField<String>('mimeType');

  /// The content.
  final bytes = CvField<Blob>('bytes');

  /// The size of the content in bytes.
  final size = CvField<int>('size');

  @override
  CvFields get fields => [mimeType, bytes, size];
}

/// The state of a queue, `app/<appId>/job_queue/<queueId>`.
class TkCmsFsJobQueueState extends CvFirestoreDocumentBase {
  /// How many jobs run at the same time.
  final concurrency = CvField<int>('concurrency');

  /// The ids of the waiting jobs, in line: the oldest first, a job waiting
  /// for its retry after the ones it found there.
  final waiting = CvListField<String>('waiting');

  /// The running jobs: job id to the server time it started.
  final running = CvField<Model>('running');

  /// The mean duration of the last jobs, in milliseconds.
  final avgDurationMs = CvField<int>('avgDurationMs');

  /// How many durations the mean covers.
  final durationCount = CvField<int>('durationCount');

  @override
  CvFields get fields => [
    concurrency,
    waiting,
    running,
    avgDurationMs,
    durationCount,
  ];
}

/// The firestore paths of the jobs of an app, under `app/<appId>`.
class TkCmsJobFirestorePaths {
  /// The app id.
  final String appId;

  /// The paths of an app.
  TkCmsJobFirestorePaths(this.appId);

  CvDocumentReference<CvFirestoreDocument> get _app => fsAppRoot(appId);

  /// `app/<appId>/job_queue/<queueId>`
  CvDocumentReference<TkCmsFsJobQueueState> queue(String queueId) =>
      _app.collection<TkCmsFsJobQueueState>('job_queue').doc(queueId);

  /// `app/<appId>/job`
  CvCollectionReference<TkCmsFsJob> get jobs =>
      _app.collection<TkCmsFsJob>('job');

  /// `app/<appId>/job/<jobId>`
  CvDocumentReference<TkCmsFsJob> job(String jobId) => jobs.doc(jobId);

  /// `app/<appId>/job/<jobId>/file`
  CvCollectionReference<TkCmsFsJobFile> files(String jobId) =>
      job(jobId).collection<TkCmsFsJobFile>('file');

  /// `app/<appId>/job/<jobId>/file/<name>`
  CvDocumentReference<TkCmsFsJobFile> file(String jobId, String name) =>
      files(jobId).doc(name);
}
