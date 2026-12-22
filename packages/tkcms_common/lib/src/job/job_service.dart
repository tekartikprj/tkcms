import 'dart:math';
import 'dart:typed_data';

import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueue, TaskQueueEnqueueOptions;
import 'package:tkcms_common/tkcms_firestore.dart';

import 'job_estimate.dart';
import 'job_exception.dart';
import 'job_models.dart';
import 'job_queue_def.dart';

/// The key of the queue id in the data of a job task.
const tkCmsJobTaskQueueIdKey = 'queueId';

/// The key of the job id in the data of a job task.
const tkCmsJobTaskJobIdKey = 'jobId';

/// The content of a job file.
class TkCmsJobFileData {
  /// The content.
  final Uint8List bytes;

  /// The mime type of the content.
  final String mimeType;

  /// A file content: its [bytes] and their [mimeType].
  const TkCmsJobFileData({required this.bytes, required this.mimeType});
}

/// A job as told to its client: [job] and, while it is queued or running,
/// its [estimate].
class TkCmsJobInfo {
  /// The job id.
  final String jobId;

  /// The job.
  final TkCmsFsJob job;

  /// The place in the line or the advance, null once the job is ended.
  final TkCmsJobEstimate? estimate;

  /// The [job] of [jobId] with its [estimate] (null once ended).
  const TkCmsJobInfo({required this.jobId, required this.job, this.estimate});
}

/// The jobs of the queues of an app, stored in [firestore] under
/// `app/<appId>`: create, follow, cancel and clean them, and the steps a
/// runner takes ([start], [setProgress], [writeFile], [end]).
///
/// Every change of the lists of a queue (`waiting`, `running`) is one
/// transaction, which also fails the stale running jobs of the queue
/// (running for longer than its `timeout`, [tkCmsJobErrorTimeout]). A job
/// waiting for the retry of an attempt that threw is not running: it is
/// `queued` again ([requeue]).
class TkCmsJobService {
  /// The firestore holding the jobs.
  final Firestore firestore;

  /// The queues served, by id.
  final List<TkCmsJobQueueDef> queues;

  /// The firestore paths of the jobs of the app.
  final TkCmsJobFirestorePaths paths;

  final TaskQueue Function(TkCmsJobQueueDef def) _taskQueue;

  final DateTime Function() _now;

  final Map<String, TkCmsJobQueueDef> _queues;

  /// The jobs of the app [appId] in [firestore] for [queues] (unique ids),
  /// enqueued to the [taskQueue] of their queue, its task data holding
  /// [tkCmsJobTaskQueueIdKey] and [tkCmsJobTaskJobIdKey]; [now], the clock,
  /// defaults to [DateTime.now] (settable for tests).
  TkCmsJobService({
    required this.firestore,
    required String appId,
    required this.queues,
    required this._taskQueue,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       paths = TkCmsJobFirestorePaths(appId),
       _queues = {for (final def in queues) def.id: def} {
    if (_queues.length != queues.length) {
      throw ArgumentError.value(queues, 'queues', 'Duplicated queue id');
    }
    initTkCmsJobBuilders();
  }

  /// The definition of the queue [queueId], an [ArgumentError] when it is
  /// not one of [queues].
  TkCmsJobQueueDef queueDef(String queueId) {
    final def = _queues[queueId];
    if (def == null) {
      throw ArgumentError.value(queueId, 'queueId', 'Unknown job queue');
    }
    return def;
  }

  /// Creates a job `queued` in [def] (one of [queues]) with its [input] and
  /// its input [files] (names that are document ids), then enqueues its
  /// task (the job id as task id).
  ///
  /// The job, its files and its place in `waiting` are written in one
  /// transaction (the files, at most `maxFileBytes` each, count in the 10
  /// MiB of a commit): a create refused or failing writes nothing.
  ///
  /// Throws a [TkCmsJobException]: [tkCmsJobErrorFileTooLarge] (nothing
  /// written), [tkCmsJobErrorQueueFull] (`maxWaiting` jobs waiting, nothing
  /// written), [tkCmsJobErrorLaunchFailed] (the enqueue threw, the job is
  /// `failed`). Returns the job and its first estimate.
  Future<TkCmsJobInfo> create(
    TkCmsJobQueueDef def, {
    Model? input,
    Map<String, TkCmsJobFileData> files = const {},
  }) async {
    final queue = queueDef(def.id);
    for (final entry in files.entries) {
      tkCmsCheckDocumentId(entry.key, 'files');
      _checkFileSize(queue, entry.key, entry.value);
    }
    final fileNames = files.keys.toList();
    final jobId = AutoIdGenerator.autoId();
    final createdAt = _now();
    final job = TkCmsFsJob()
      ..path = paths.job(jobId).path
      ..queueId.v = queue.id
      ..status.v = TkCmsJobStatus.queued.name
      ..attempt.v = 0
      ..createdAt.v = Timestamp.fromDateTime(createdAt)
      ..expiresAt.v = Timestamp.fromDateTime(createdAt.add(queue.maxLifetime));
    if (input != null) {
      job.input.v = input;
    }
    if (fileNames.isNotEmpty) {
      job.inputFiles.v = fileNames;
    }
    late TkCmsFsJobQueueState state;
    final queued = await firestore.cvRunTransaction((txn) async {
      // Every read (the queue state, its stale jobs) before the writes.
      final q = await _QueueTransaction.read(this, txn, queue, createdAt);
      state = q.state;
      if (q.waiting.length >= queue.maxWaiting) {
        q.write();
        return false;
      }
      q.addWaiting(jobId);
      txn.refSet(paths.job(jobId), job);
      for (final entry in files.entries) {
        txn.refSet(paths.file(jobId, entry.key), _fsFile(entry.value));
      }
      q.write();
      return true;
    });
    if (!queued) {
      throw _queueFull(queue);
    }
    try {
      await _taskQueue(queue).enqueue({
        tkCmsJobTaskQueueIdKey: queue.id,
        tkCmsJobTaskJobIdKey: jobId,
      }, options: TaskQueueEnqueueOptions(id: jobId));
    } catch (e) {
      await _endJob(
        jobId,
        status: TkCmsJobStatus.failed,
        errorCode: tkCmsJobErrorLaunchFailed,
        canEnd: (job) => job.statusValue == TkCmsJobStatus.queued,
      );
      throw TkCmsJobException(
        tkCmsJobErrorLaunchFailed,
        message: 'Enqueue failed: $e',
      );
    }
    return TkCmsJobInfo(
      jobId: jobId,
      job: job,
      estimate: _estimate(queue, jobId, job, state, createdAt),
    );
  }

  /// The job [jobId] and its estimate, a [TkCmsJobException]
  /// [tkCmsJobErrorNotFound] when there is none.
  ///
  /// A job running for longer than the `timeout` of its queue (its runner
  /// killed) is first put back in line for its retry, or, on its last
  /// attempt, ended `failed` [tkCmsJobErrorTimeout], and told so; so is one
  /// queued for too long (its task or its retry never came, see
  /// [cleanupExpired]).
  Future<TkCmsJobInfo> get(String jobId) async {
    var job = await _readJob(jobId);
    final def = _queues[job.queueId.v];
    TkCmsJobEstimate? estimate;
    if (def != null && _isInterrupted(def, job, _now())) {
      job = await _requeueInterrupted(def, jobId);
    } else if (def != null && _isLost(def, job, _now())) {
      final result = await _endJob(
        jobId,
        status: TkCmsJobStatus.failed,
        errorCode: tkCmsJobErrorTimeout,
        // Checked again in the transaction: a retry may have taken it.
        canEnd: (read) => _isLost(def, read, _now()),
      );
      if (result == null) {
        throw _notFound(jobId);
      }
      job = result.job;
    }
    if (def != null && !(job.statusValue?.isEnded ?? true)) {
      final state = await firestore.refGet(paths.queue(def.id));
      estimate = _estimate(def, jobId, job, state, _now());
    }
    return TkCmsJobInfo(jobId: jobId, job: job, estimate: estimate);
  }

  /// The file [name] of the job [jobId], a [TkCmsJobException]
  /// [tkCmsJobErrorFileNotFound] when there is none (no job either).
  Future<TkCmsJobFileData> readFile(String jobId, String name) async {
    if (!_isJobId(jobId) || !tkCmsIsValidDocumentId(name)) {
      throw _fileNotFound(name);
    }
    final file = await firestore.refGet(paths.file(jobId, name));
    final bytes = file.bytes.v;
    if (!file.exists || bytes == null) {
      throw _fileNotFound(name);
    }
    return TkCmsJobFileData(
      bytes: bytes.data,
      mimeType: file.mimeType.v ?? 'application/octet-stream',
    );
  }

  /// Cancels the job [jobId]: a queued job leaves the line, a running one
  /// is `canceled` (its runner's [end] is then refused); its input files
  /// are deleted when its queue says so. An ended job is left as is.
  ///
  /// Throws a [TkCmsJobException] [tkCmsJobErrorNotFound] when there is no
  /// such job. Returns the job (no estimate, it is ended).
  Future<TkCmsJobInfo> cancel(String jobId) async {
    final result = await _endJob(
      jobId,
      status: TkCmsJobStatus.canceled,
      canEnd: (job) => !(job.statusValue?.isEnded ?? false),
    );
    if (result == null) {
      throw _notFound(jobId);
    }
    return TkCmsJobInfo(jobId: jobId, job: result.job);
  }

  /// Cleans the jobs, for a scheduled function.
  ///
  /// First, one transaction per queue looks at its stale running jobs
  /// (running for longer than its `timeout`, their runner killed): one with
  /// attempts left goes back in line, its task being retried; and fails
  /// ([tkCmsJobErrorTimeout]) the jobs no runner will end: the stale ones on
  /// their last attempt and its jobs queued for too long (their task lost
  /// or never dispatched, their retry never coming), which leave the line;
  /// their input files are deleted when the queue says so, the jobs are kept
  /// for the retention.
  ///
  /// Too long is more than a full line can take, since the job was created
  /// or last started: `timeout × (maxWaiting / concurrency + maxAttempts +
  /// 1)` plus 10 minutes, 2 h 10 with the default limits. A queue whose
  /// `maxLifetime` is shorter deletes the job then.
  ///
  /// Then deletes the jobs whose `expiresAt` is past, with their files, and
  /// removes them from the lists of their queue.
  ///
  /// A queue or a job whose cleanup throws is logged and skipped, cleaned
  /// by the next run. Returns how many jobs were deleted.
  Future<int> cleanupExpired() async {
    final nowDate = _now();
    for (final def in queues) {
      try {
        await _failLostJobs(def, nowDate);
      } catch (e, st) {
        _log('cleanup of the queue ${def.id} failed: $e\n$st');
      }
    }
    final nowTimestamp = Timestamp.fromDateTime(nowDate);
    final expired = await paths.jobs
        .query()
        .where(_jobModel.expiresAt.name, isLessThan: nowTimestamp)
        .get(firestore);
    var count = 0;
    for (final job in expired) {
      try {
        if (await _deleteExpired(job.id, nowDate)) {
          count++;
        }
      } catch (e, st) {
        _log('cleanup of the job ${job.id} failed: $e\n$st');
      }
    }
    return count;
  }

  /// Fails the stale running jobs of [def] (back in line with attempts left)
  /// and its jobs queued for too long (see [cleanupExpired]), in one
  /// transaction; a waiting id without job leaves the line.
  Future<void> _failLostJobs(TkCmsJobQueueDef def, DateTime nowDate) =>
      firestore.cvRunTransaction((txn) async {
        final q = await _QueueTransaction.read(this, txn, def, nowDate);
        final waitingJobs = <TkCmsFsJob>[
          for (final id in q.waiting) await txn.refGet(paths.job(id)),
        ];
        for (final job in waitingJobs) {
          if (!job.exists) {
            q.remove(job.id);
          } else if (job.statusValue == TkCmsJobStatus.queued &&
              _isLost(def, job, nowDate)) {
            q.endJob(
              job,
              TkCmsJobStatus.failed,
              errorCode: tkCmsJobErrorTimeout,
            );
          }
        }
        q.write();
      });

  /// Deletes the job [jobId] and its files when it is expired at [nowDate];
  /// true when deleted.
  Future<bool> _deleteExpired(String jobId, DateTime nowDate) async {
    final nowTimestamp = Timestamp.fromDateTime(nowDate);
    // Nothing is deleted before this transaction read the job expired: one
    // ended since the query is kept for its retention, with its files.
    final expired = await firestore.cvRunTransaction((txn) async {
      final read = await txn.refGet(paths.job(jobId));
      final expiresAt = read.expiresAt.v;
      if (!read.exists ||
          expiresAt == null ||
          expiresAt.compareTo(nowTimestamp) >= 0) {
        return false;
      }
      final def = _queues[read.queueId.v];
      final q = def == null
          ? null
          : await _QueueTransaction.read(
              this,
              txn,
              def,
              nowDate,
              exceptJobId: jobId,
            );
      if (!(read.statusValue?.isEnded ?? false)) {
        // Ended (still expired): no runner takes it, ends it nor writes a
        // file of it from now on.
        read
          ..status.v = TkCmsJobStatus.failed.name
          ..errorCode.v = tkCmsJobErrorTimeout
          ..doneAt.v = nowTimestamp;
        txn.refSet(paths.job(jobId), read);
      }
      q?.remove(jobId);
      q?.write();
      return true;
    });
    if (!expired) {
      return false;
    }
    // The job last: deleted first it would leave its files forever if this
    // stopped in between, the next cleanup finds it again.
    await _deleteAllFiles(jobId);
    await firestore.refDelete(paths.job(jobId));
    return true;
  }

  /// For the runner: takes the job [jobId] for its [attempt] (a job
  /// `queued`, or `running`, last started for a lower attempt: a retry),
  /// which becomes `running` (`attempt`, `startedAt`, no progress) and moves from
  /// `waiting` to `running`. Returns the job taken, null when it is not to
  /// be run (unknown, ended, or a duplicate task).
  Future<TkCmsFsJob?> start(String jobId, {required int attempt}) async {
    if (!_isJobId(jobId)) {
      return null;
    }
    final nowDate = _now();
    return firestore.cvRunTransaction((txn) async {
      final job = await txn.refGet(paths.job(jobId));
      if (!job.exists) {
        return null;
      }
      final def = queueDef(job.queueId.v ?? '');
      final q = await _QueueTransaction.read(
        this,
        txn,
        def,
        nowDate,
        exceptJobId: jobId,
      );
      final status = job.statusValue;
      final takes =
          (status == TkCmsJobStatus.queued ||
              status == TkCmsJobStatus.running) &&
          (job.attempt.v ?? 0) < attempt;
      if (takes) {
        final startedAt = Timestamp.fromDateTime(nowDate);
        job
          ..status.v = TkCmsJobStatus.running.name
          ..attempt.v = attempt
          ..startedAt.v = startedAt
          ..progress.clear();
        q.setRunning(jobId, startedAt);
        txn.refSet(paths.job(jobId), job);
      }
      q.write();
      return takes ? job : null;
    });
  }

  /// For the runner: puts the job [jobId], whose [attempt] threw, back in
  /// line until its retry: `queued`, last in `waiting` (its retry goes after
  /// the tasks enqueued before it), out of `running`, so that the time
  /// it waits is not counted as running. Only a job `running` with the same
  /// attempt is (false otherwise: a canceled job, a stale attempt).
  ///
  /// A retry never coming ends it as any job queued for too long, see
  /// [cleanupExpired].
  Future<bool> requeue(String jobId, {required int attempt}) async {
    if (!_isJobId(jobId)) {
      return false;
    }
    final nowDate = _now();
    return firestore.cvRunTransaction((txn) async {
      final job = await txn.refGet(paths.job(jobId));
      if (!job.exists) {
        return false;
      }
      final def = queueDef(job.queueId.v ?? '');
      final q = await _QueueTransaction.read(
        this,
        txn,
        def,
        nowDate,
        exceptJobId: jobId,
      );
      final requeued = _isRunning(job, attempt);
      if (requeued) {
        q.requeueJob(job);
      }
      q.write();
      return requeued;
    });
  }

  /// Puts the job [jobId] of [def], found [_isInterrupted], back in line, if
  /// it still is (its retry may have taken it meanwhile). Returns the job as
  /// it is then.
  Future<TkCmsFsJob> _requeueInterrupted(TkCmsJobQueueDef def, String jobId) {
    final nowDate = _now();
    return firestore.cvRunTransaction((txn) async {
      final job = await txn.refGet(paths.job(jobId));
      if (!job.exists) {
        throw _notFound(jobId);
      }
      final q = await _QueueTransaction.read(
        this,
        txn,
        def,
        nowDate,
        exceptJobId: jobId,
      );
      if (_isInterrupted(def, job, nowDate)) {
        q.requeueJob(job);
      }
      q.write();
      return job;
    });
  }

  /// For the runner: ends the job [jobId] of [attempt] with [status] (an
  /// ended one), its [output] or its [errorCode] and [errorMessage]. Only a
  /// job `running` with the same attempt is ended (false otherwise: a
  /// canceled job, a stale attempt). Sets `doneAt`, `expiresAt` (now plus
  /// the retention), removes the job from `running`, deletes its input
  /// files when its queue says so; a `done` job folds its duration into
  /// the mean.
  Future<bool> end(
    String jobId, {
    required int attempt,
    required TkCmsJobStatus status,
    Model? output,
    String? errorCode,
    String? errorMessage,
  }) async {
    if (!status.isEnded) {
      throw ArgumentError.value(status, 'status', 'Not an end status');
    }
    final result = await _endJob(
      jobId,
      status: status,
      output: output,
      errorCode: errorCode,
      errorMessage: errorMessage,
      canEnd: (job) => _isRunning(job, attempt),
    );
    return result?.ended ?? false;
  }

  /// For the runner: the [progress] (0 to 1, clamped) of the running job
  /// [jobId]; ignored when the job is not running, or, with [attempt], not
  /// running for this attempt (a later one took it).
  Future<void> setProgress(
    String jobId,
    double progress, {
    int? attempt,
  }) async {
    if (!_isJobId(jobId) || progress.isNaN) {
      return;
    }
    final value = progress.clamp(0.0, 1.0);
    await firestore.cvRunTransaction((txn) async {
      final ref = paths.job(jobId);
      final job = await txn.refGet(ref);
      if (!_isRunning(job, attempt)) {
        return;
      }
      txn.refUpdateMap(ref, {_jobModel.progress.name: value});
    });
  }

  /// For the runner: writes the file [name] (a document id, an
  /// [ArgumentError] otherwise) of the job [jobId], an output file (not an
  /// input one, kept until the job is cleaned). With [attempt], the job is
  /// checked and the file written in one transaction: only while the job is
  /// running for this attempt.
  ///
  /// Throws a [TkCmsJobException]: [tkCmsJobErrorNotFound] (no such job),
  /// [tkCmsJobErrorNotRunning] (with [attempt], the job not running for it:
  /// canceled, ended, or taken by a later attempt; `noRetry`),
  /// [tkCmsJobErrorFileTooLarge] (above the `maxFileBytes` of its queue).
  Future<void> writeFile(
    String jobId,
    String name,
    TkCmsJobFileData data, {
    int? attempt,
  }) async {
    tkCmsCheckDocumentId(name, 'name');
    if (attempt == null) {
      final job = await _readJob(jobId);
      _checkFileSize(queueDef(job.queueId.v ?? ''), name, data);
      await firestore.refSet(paths.file(jobId, name), _fsFile(data));
      return;
    }
    if (!_isJobId(jobId)) {
      throw _notFound(jobId);
    }
    await firestore.cvRunTransaction((txn) async {
      final job = await txn.refGet(paths.job(jobId));
      if (!job.exists) {
        throw _notFound(jobId);
      }
      if (!_isRunning(job, attempt)) {
        throw TkCmsJobException(
          tkCmsJobErrorNotRunning,
          message:
              'Job $jobId is ${job.status.v}, attempt ${job.attempt.v}, '
              'not running for attempt $attempt',
          noRetry: true,
        );
      }
      _checkFileSize(queueDef(job.queueId.v ?? ''), name, data);
      txn.refSet(paths.file(jobId, name), _fsFile(data));
    });
  }

  /// Ends [jobId] with [status] in one transaction when [canEnd] accepts
  /// the job read. Returns the job (ended or as read) and whether it was
  /// ended, null when there is no such job.
  Future<({TkCmsFsJob job, bool ended})?> _endJob(
    String jobId, {
    required TkCmsJobStatus status,
    required bool Function(TkCmsFsJob job) canEnd,
    Model? output,
    String? errorCode,
    String? errorMessage,
  }) async {
    if (!_isJobId(jobId)) {
      return null;
    }
    final nowDate = _now();
    return firestore.cvRunTransaction((txn) async {
      final job = await txn.refGet(paths.job(jobId));
      if (!job.exists) {
        return null;
      }
      final def = queueDef(job.queueId.v ?? '');
      final q = await _QueueTransaction.read(
        this,
        txn,
        def,
        nowDate,
        exceptJobId: jobId,
      );
      final ended = canEnd(job);
      if (ended) {
        final startedAt = job.startedAt.v;
        if (status == TkCmsJobStatus.done && startedAt != null) {
          q.foldDuration(
            max(0, nowDate.difference(startedAt.toDateTime()).inMilliseconds),
          );
        }
        q.endJob(
          job,
          status,
          output: output,
          errorCode: errorCode,
          errorMessage: errorMessage,
        );
      }
      q.write();
      return (job: job, ended: ended);
    });
  }

  Future<TkCmsFsJob> _readJob(String jobId) async {
    if (_isJobId(jobId)) {
      final job = await firestore.refGet(paths.job(jobId));
      if (job.exists) {
        return job;
      }
    }
    throw _notFound(jobId);
  }

  /// The estimate of [job] (null once ended) in [def] whose [state] is
  /// read, stale running entries left out.
  TkCmsJobEstimate? _estimate(
    TkCmsJobQueueDef def,
    String jobId,
    TkCmsFsJob job,
    TkCmsFsJobQueueState state,
    DateTime nowDate,
  ) {
    final avgDurationMs = (state.durationCount.v ?? 0) > 0
        ? (state.avgDurationMs.v ?? def.defaultDurationMs)
        : def.defaultDurationMs;
    final runningElapsedMs = <int>[
      for (final startedAt in (state.running.v ?? const {}).values)
        if (startedAt is Timestamp && !_isStale(def, startedAt, nowDate))
          nowDate.difference(startedAt.toDateTime()).inMilliseconds,
    ];
    switch (job.statusValue) {
      case TkCmsJobStatus.queued:
        final waiting = state.waiting.v ?? const <String>[];
        final index = waiting.indexOf(jobId);
        return tkCmsJobEstimateWaiting(
          concurrency: def.concurrency,
          avgDurationMs: avgDurationMs,
          runningElapsedMs: runningElapsedMs,
          ahead: index < 0 ? waiting.length : index,
        );
      case TkCmsJobStatus.running:
        final startedAt = job.startedAt.v;
        return tkCmsJobEstimateRunning(
          concurrency: def.concurrency,
          avgDurationMs: avgDurationMs,
          runningCount: max(runningElapsedMs.length, 1),
          elapsedMs: startedAt == null
              ? 0
              : nowDate.difference(startedAt.toDateTime()).inMilliseconds,
          progress: job.progress.v,
        );
      case TkCmsJobStatus.done ||
          TkCmsJobStatus.failed ||
          TkCmsJobStatus.canceled ||
          null:
        return null;
    }
  }

  Future<void> _deleteFiles(String jobId, List<String> names) async {
    for (final name in names) {
      await firestore.refDelete(paths.file(jobId, name));
    }
  }

  Future<void> _deleteAllFiles(String jobId) async {
    final files = await paths
        .files(jobId)
        .query()
        .select([_fileModel.size.name])
        .get(firestore);
    await _deleteFiles(jobId, files.map((file) => file.id).toList());
  }
}

final _jobModel = TkCmsFsJob();
final _fileModel = TkCmsFsJobFile();

/// Job ids are strict document ids ([AutoIdGenerator.autoId]): any other
/// one names no job.
bool _isJobId(String jobId) => tkCmsIsValidStrictDocumentId(jobId);

/// True when [job] is running, for [attempt] when given.
bool _isRunning(TkCmsFsJob job, int? attempt) =>
    job.statusValue == TkCmsJobStatus.running &&
    (attempt == null || job.attempt.v == attempt);

bool _isStale(TkCmsJobQueueDef def, Object? startedAt, DateTime nowDate) =>
    _isBefore(startedAt, nowDate.subtract(def.timeout));

/// True when [timestamp] is before [dateTime], or not a timestamp.
bool _isBefore(Object? timestamp, DateTime dateTime) =>
    timestamp is! Timestamp || timestamp.toDateTime().isBefore(dateTime);

/// Added to the longest time a full line takes, see [_maxQueued].
const _queuedMargin = Duration(minutes: 10);

/// The longest time a job of [def] may be queued since it was created or
/// last started: the jobs running and a full line run before it, each for
/// the whole `timeout`, `concurrency` at a time, and its own attempts.
Duration _maxQueued(TkCmsJobQueueDef def) {
  final line = (def.maxWaiting / max(def.concurrency, 1)).ceil();
  return def.timeout * (line + def.maxAttempts + 1) + _queuedMargin;
}

/// True when no runner will end [job]: running for longer than the `timeout`
/// of [def] (its runner killed) on its last attempt, or queued for longer
/// than [_maxQueued] (its task lost or never dispatched, its retry never
/// coming, whether it was seen killed before or not).
bool _isLost(TkCmsJobQueueDef def, TkCmsFsJob job, DateTime nowDate) =>
    switch (job.statusValue) {
      TkCmsJobStatus.running =>
        _isStale(def, job.startedAt.v, nowDate) &&
            (!_hasAttemptLeft(def, job) || _isOverdue(def, job, nowDate)),
      TkCmsJobStatus.queued => _isOverdue(def, job, nowDate),
      _ => false,
    };

/// True when the runner of [job] was killed (running for longer than the
/// `timeout` of [def]) and its retry is still to come: it waits in line for
/// it, not `failed`.
bool _isInterrupted(TkCmsJobQueueDef def, TkCmsFsJob job, DateTime nowDate) =>
    job.statusValue == TkCmsJobStatus.running &&
    _isStale(def, job.startedAt.v, nowDate) &&
    !_isLost(def, job, nowDate);

bool _hasAttemptLeft(TkCmsJobQueueDef def, TkCmsFsJob job) =>
    (job.attempt.v ?? 0) < def.maxAttempts;

/// True when [job] was created, or last started (it waits for its retry
/// since then), more than [_maxQueued] ago.
bool _isOverdue(TkCmsJobQueueDef def, TkCmsFsJob job, DateTime nowDate) =>
    _isBefore(
      job.startedAt.v ?? job.createdAt.v,
      nowDate.subtract(_maxQueued(def)),
    );

void _log(String message) {
  // ignore: avoid_print
  print('TkCmsJobService: $message');
}

void _checkFileSize(TkCmsJobQueueDef def, String name, TkCmsJobFileData data) {
  final size = data.bytes.length;
  if (size > def.maxFileBytes) {
    throw TkCmsJobException(
      tkCmsJobErrorFileTooLarge,
      message: 'File $name: $size bytes, at most ${def.maxFileBytes}',
      noRetry: true,
    );
  }
}

TkCmsFsJobFile _fsFile(TkCmsJobFileData data) => TkCmsFsJobFile()
  ..mimeType.v = data.mimeType
  ..bytes.v = Blob(data.bytes)
  ..size.v = data.bytes.length;

TkCmsJobException _queueFull(TkCmsJobQueueDef def) => TkCmsJobException(
  tkCmsJobErrorQueueFull,
  message: '${def.maxWaiting} jobs waiting in ${def.id}',
);

TkCmsJobException _notFound(String jobId) =>
    TkCmsJobException(tkCmsJobErrorNotFound, message: 'No job $jobId');

TkCmsJobException _fileNotFound(String name) =>
    TkCmsJobException(tkCmsJobErrorFileNotFound, message: 'No file $name');

/// One transaction on the lists of a queue: [read] its state and its stale
/// running jobs (every read before the first write), change the lists,
/// end jobs, then [write] (the stale jobs back in line for their retry, or
/// `failed` [tkCmsJobErrorTimeout] on their last attempt).
class _QueueTransaction {
  final TkCmsJobService service;
  final CvFirestoreTransaction txn;
  final TkCmsJobQueueDef def;
  final DateTime nowDate;
  final TkCmsFsJobQueueState state;
  final List<String> waiting;
  final Model running;
  final List<TkCmsFsJob> staleJobs;
  var _changed = false;

  _QueueTransaction._({
    required this.service,
    required this.txn,
    required this.def,
    required this.nowDate,
    required this.state,
    required this.staleJobs,
  }) : waiting = List<String>.of(state.waiting.v ?? const <String>[]),
       running = Map<String, Object?>.of(state.running.v ?? const {});

  /// Reads the state of [def] and its stale running jobs, [exceptJobId]
  /// (the job the transaction is about) left to the caller.
  static Future<_QueueTransaction> read(
    TkCmsJobService service,
    CvFirestoreTransaction txn,
    TkCmsJobQueueDef def,
    DateTime nowDate, {
    String? exceptJobId,
  }) async {
    final paths = service.paths;
    final state = await txn.refGet(paths.queue(def.id));
    final staleIds = <String>[
      for (final entry in (state.running.v ?? const {}).entries)
        if (entry.key != exceptJobId && _isStale(def, entry.value, nowDate))
          entry.key,
    ];
    final staleJobs = <TkCmsFsJob>[
      for (final id in staleIds) await txn.refGet(paths.job(id)),
    ];
    return _QueueTransaction._(
      service: service,
      txn: txn,
      def: def,
      nowDate: nowDate,
      state: state,
      staleJobs: staleJobs,
    );
  }

  void addWaiting(String jobId) {
    waiting.add(jobId);
    _changed = true;
  }

  void setRunning(String jobId, Timestamp startedAt) {
    waiting.remove(jobId);
    running[jobId] = startedAt;
    _changed = true;
  }

  void remove(String jobId) {
    final removed = waiting.remove(jobId);
    if (removed || running.containsKey(jobId)) {
      running.remove(jobId);
      _changed = true;
    }
  }

  /// Puts [job] back in line until its retry (written, last in `waiting`,
  /// out of `running`).
  void requeueJob(TkCmsFsJob job) {
    final jobId = job.id;
    job
      ..status.v = TkCmsJobStatus.queued.name
      ..progress.clear();
    remove(jobId);
    addWaiting(jobId);
    txn.refSet(service.paths.job(jobId), job);
  }

  void foldDuration(int durationMs) {
    final count = (state.durationCount.v ?? 0) + 1;
    state
      ..avgDurationMs.v = tkCmsJobAverageDuration(
        avgDurationMs: state.avgDurationMs.v ?? 0,
        count: count,
        durationMs: durationMs,
      )
      ..durationCount.v = count;
    _changed = true;
  }

  /// Ends [job] (written, out of the lists, its input files deleted when
  /// the queue says so).
  void endJob(
    TkCmsFsJob job,
    TkCmsJobStatus status, {
    Model? output,
    String? errorCode,
    String? errorMessage,
  }) {
    final paths = service.paths;
    final jobId = job.id;
    job
      ..status.v = status.name
      ..doneAt.v = Timestamp.fromDateTime(nowDate)
      ..expiresAt.v = Timestamp.fromDateTime(nowDate.add(def.retention));
    if (output != null) {
      job.output.v = output;
    }
    if (errorCode != null) {
      job.errorCode.v = errorCode;
    }
    if (errorMessage != null) {
      job.errorMessage.v = errorMessage;
    }
    remove(jobId);
    txn.refSet(paths.job(jobId), job);
    if (def.deleteInputFilesWhenDone) {
      for (final name in job.inputFiles.v ?? const <String>[]) {
        txn.refDelete(paths.file(jobId, name));
      }
    }
  }

  /// Puts the stale jobs back in line, or fails those on their last attempt,
  /// then writes the state when it changed.
  void write() {
    for (final job in staleJobs) {
      if (job.exists && _isInterrupted(def, job, nowDate)) {
        requeueJob(job);
      } else if (job.exists && job.statusValue == TkCmsJobStatus.running) {
        endJob(job, TkCmsJobStatus.failed, errorCode: tkCmsJobErrorTimeout);
      } else {
        remove(job.id);
      }
    }
    if (!_changed) {
      return;
    }
    state
      ..concurrency.v = def.concurrency
      ..waiting.v = waiting
      ..running.v = running;
    txn.refSet(service.paths.queue(def.id), state);
  }
}
