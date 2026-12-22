import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart'
    show TaskQueueRequest;
import 'package:tkcms_common/tkcms_firestore.dart';

import 'job_exception.dart';
import 'job_models.dart';
import 'job_queue_def.dart';
import 'job_service.dart';

/// The work of the jobs of a queue, written by the app: reads the job
/// [TkCmsJobContext.input] and files, writes its output files, returns its
/// [TkCmsJobResult].
///
/// A throw fails the job or asks for a retry, see [TkCmsJobRunner.run]: a
/// [TkCmsJobException] with `noRetry` fails it at once with its code.
typedef TkCmsJobHandler =
    Future<TkCmsJobResult> Function(TkCmsJobContext context);

/// What a [TkCmsJobHandler] produced.
class TkCmsJobResult {
  /// A result, with the [output] map stored in the job.
  const TkCmsJobResult({this.output});

  /// The output map stored in the job (`output`), small and app defined,
  /// null for none; a bigger output is a job file
  /// ([TkCmsJobContext.writeFile]).
  final Model? output;
}

/// The job a [TkCmsJobHandler] runs, and what the handler can do with it.
abstract class TkCmsJobContext {
  /// The id of the job run.
  String get jobId;

  /// The attempt running, 1 for the first one.
  int get attempt;

  /// The input of the job given when it was created, empty when none.
  Model get input;

  /// The file [name] of the job (an input file, or one written before);
  /// throws a [TkCmsJobException] [tkCmsJobErrorFileNotFound] when there is
  /// none.
  Future<TkCmsJobFileData> readFile(String name);

  /// Writes the output file [name] (a document id) of the job with [data],
  /// only while the job is running for this attempt.
  ///
  /// Throws a [TkCmsJobException]: [tkCmsJobErrorNotRunning] once the job
  /// is no longer run by this attempt (see [isCanceled]; `noRetry`, so a
  /// handler letting it through is acknowledged without changing the job),
  /// [tkCmsJobErrorFileTooLarge] above the `maxFileBytes` of the queue.
  Future<void> writeFile(String name, TkCmsJobFileData data);

  /// Stores the advance of the job, [fraction] from 0 to 1 (clamped), told
  /// to the client instead of the one computed from the mean duration;
  /// ignored once the job is no longer run by this attempt.
  Future<void> setProgress(double fraction);

  /// True when the job is no longer run by this attempt (canceled, ended,
  /// deleted, or taken by a later attempt): its result will be dropped, the
  /// handler may stop.
  Future<bool> isCanceled();
}

/// Runs the jobs of the queues of [service], each with the handler of its
/// queue in [handlers].
///
/// [onTask] is the handler of the task queue function the jobs are
/// enqueued to (the `taskQueue` of [service]), its max attempts the
/// `maxAttempts` of the queue.
class TkCmsJobRunner {
  /// The jobs and their queues.
  final TkCmsJobService service;

  /// The handler of each queue, by queue id.
  final Map<String, TkCmsJobHandler> handlers;

  /// A runner of the jobs of [service], each run by the handler of its
  /// queue in [handlers] (by queue id).
  TkCmsJobRunner({required this.service, required this.handlers});

  /// Handles a task of a job, its data holding [tkCmsJobTaskQueueIdKey] and
  /// [tkCmsJobTaskJobIdKey]: [run] for the attempt `retryCount + 1` of
  /// [request]. A task without them is acknowledged without work.
  ///
  /// Throws as [run] does, for the task to be retried.
  Future<void> onTask(TaskQueueRequest request) async {
    if (request.data case {
      tkCmsJobTaskQueueIdKey: final String queueId,
      tkCmsJobTaskJobIdKey: final String jobId,
    }) {
      await run(
        queueId: queueId,
        jobId: jobId,
        attempt: request.retryCount + 1,
      );
    } else {
      _log('task ${request.id} names no job, acknowledged');
    }
  }

  /// Runs the job [jobId] of the queue [queueId] for its [attempt] (1 for
  /// the first one, an [ArgumentError] below):
  ///
  /// - a queue without handler or unknown to [service], a job not to run
  ///   (unknown, ended, canceled, a duplicate task: see
  ///   [TkCmsJobService.start]): acknowledged without work, completes;
  /// - the result of the handler ends the job `done` with its output, unless
  ///   the job was canceled or taken by a later attempt meanwhile (the
  ///   result is dropped);
  /// - a [TkCmsJobException] with `noRetry`, or any throw of the last
  ///   attempt (the `maxAttempts` of the queue), ends the job `failed` with
  ///   the exception code and message ([tkCmsJobErrorFailed] and no message
  ///   for another error), and completes;
  /// - any other throw is rethrown, for the task to be retried: the job is
  ///   `queued` again until the retry takes it ([TkCmsJobService.requeue]).
  Future<void> run({
    required String queueId,
    required String jobId,
    required int attempt,
  }) async {
    if (attempt < 1) {
      throw ArgumentError.value(attempt, 'attempt', 'At least 1');
    }
    final handler = handlers[queueId];
    final def = _queueDef(queueId);
    if (handler == null || def == null) {
      _log(
        '${handler == null ? 'no handler for' : 'unknown'} queue $queueId, '
        'job $jobId acknowledged without work',
      );
      return;
    }
    final job = await service.start(jobId, attempt: attempt);
    if (job == null) {
      return;
    }
    final context = _TkCmsJobContext(
      service: service,
      jobId: jobId,
      attempt: attempt,
      input: job.input.v ?? newModel(),
    );
    final TkCmsJobResult result;
    try {
      result = await handler(context);
    } catch (e, st) {
      final jobException = e is TkCmsJobException ? e : null;
      if ((jobException?.noRetry ?? false) || attempt >= def.maxAttempts) {
        if (jobException == null) {
          _log('job $jobId failed on attempt $attempt: $e\n$st');
        }
        await service.end(
          jobId,
          attempt: attempt,
          status: TkCmsJobStatus.failed,
          errorCode: jobException?.code ?? tkCmsJobErrorFailed,
          errorMessage: jobException?.message,
        );
        return;
      }
      await _requeue(jobId, attempt);
      rethrow;
    }
    await service.end(
      jobId,
      attempt: attempt,
      status: TkCmsJobStatus.done,
      output: result.output,
    );
  }

  /// Puts the job back in line for its retry; when that throws the job is
  /// left `running`, the retry takes it as well.
  Future<void> _requeue(String jobId, int attempt) async {
    try {
      await service.requeue(jobId, attempt: attempt);
    } catch (e, st) {
      _log('job $jobId not put back in line after attempt $attempt: $e\n$st');
    }
  }

  TkCmsJobQueueDef? _queueDef(String queueId) {
    for (final def in service.queues) {
      if (def.id == queueId) {
        return def;
      }
    }
    return null;
  }
}

void _log(String message) {
  // ignore: avoid_print
  print('TkCmsJobRunner: $message');
}

class _TkCmsJobContext implements TkCmsJobContext {
  final TkCmsJobService service;

  @override
  final String jobId;

  @override
  final int attempt;

  @override
  final Model input;

  _TkCmsJobContext({
    required this.service,
    required this.jobId,
    required this.attempt,
    required this.input,
  });

  @override
  Future<TkCmsJobFileData> readFile(String name) =>
      service.readFile(jobId, name);

  @override
  Future<void> writeFile(String name, TkCmsJobFileData data) =>
      service.writeFile(jobId, name, data, attempt: attempt);

  @override
  Future<void> setProgress(double fraction) =>
      service.setProgress(jobId, fraction, attempt: attempt);

  @override
  Future<bool> isCanceled() async {
    final job = await service.firestore.refGet(service.paths.job(jobId));
    return !(job.exists &&
        job.statusValue == TkCmsJobStatus.running &&
        job.attempt.v == attempt);
  }
}
