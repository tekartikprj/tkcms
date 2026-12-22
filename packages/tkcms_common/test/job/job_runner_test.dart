import 'dart:async';
import 'dart:typed_data';

import 'package:tekartik_firebase_firestore_sembast/firestore_sembast.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_firestore.dart';
import 'package:tkcms_common/tkcms_job.dart';

const _functionName = 'jobfunction';

/// Forwards the enqueued tasks to [queue], or keeps them while [hold] is
/// set, until [release].
class _HoldingTaskQueue implements TaskQueue {
  final TaskQueue queue;
  var hold = false;
  final _held =
      <({Map<String, Object?> data, TaskQueueEnqueueOptions? options})>[];

  _HoldingTaskQueue(this.queue);

  @override
  String get functionName => queue.functionName;

  @override
  Future<void> enqueue(
    Map<String, Object?> data, {
    TaskQueueEnqueueOptions? options,
  }) async {
    if (hold) {
      _held.add((data: data, options: options));
      return;
    }
    await queue.enqueue(data, options: options);
  }

  Future<void> release() async {
    hold = false;
    final held = List.of(_held);
    _held.clear();
    for (final task in held) {
      await queue.enqueue(task.data, options: task.options);
    }
  }
}

TkCmsJobFileData _file(List<int> bytes, [String mimeType = 'image/jpeg']) =>
    TkCmsJobFileData(bytes: Uint8List.fromList(bytes), mimeType: mimeType);

Matcher _jobException(String code) =>
    isA<TkCmsJobException>().having((e) => e.code, 'code', code);

/// A write refused to an attempt the job is no longer running for.
final _notRunning = isA<TkCmsJobException>()
    .having((e) => e.code, 'code', tkCmsJobErrorNotRunning)
    .having((e) => e.noRetry, 'noRetry', isTrue);

TaskQueueRequest _request(Object? data, {int retryCount = 0}) =>
    TaskQueueRequestData(
      data: data,
      id: 'task1',
      queueName: _functionName,
      retryCount: retryCount,
      executionCount: retryCount,
    );

Map<String, Object?> _taskData(String queueId, String jobId) => {
  tkCmsJobTaskQueueIdKey: queueId,
  tkCmsJobTaskJobIdKey: jobId,
};

/// A service whose [requeue] throws (firestore not reachable).
class _RequeueFailingService extends TkCmsJobService {
  _RequeueFailingService({
    required super.firestore,
    required super.appId,
    required super.queues,
    required super.taskQueue,
    super.now,
  });

  @override
  Future<bool> requeue(String jobId, {required int attempt}) async =>
      throw StateError('requeue refused');
}

void main() {
  const def = TkCmsJobQueueDef(id: 'q');
  late Firestore firestore;
  late TaskQueueServiceMemory tasks;
  late _HoldingTaskQueue taskQueue;
  late DateTime now;
  late TkCmsJobService service;
  late TkCmsJobRunner runner;
  final paths = TkCmsJobFirestorePaths('app1');

  /// The handler of the queue `q`, set by each test.
  late TkCmsJobHandler handler;

  /// The attempts the handler was called for.
  late List<int> handlerAttempts;

  /// The throws of `runner.onTask`, with the job as left by each.
  late List<({Object error, TkCmsJobStatus? status, int? attempt})>
  onTaskThrows;

  Future<TkCmsFsJob> readJob(String jobId) =>
      firestore.refGet(paths.job(jobId));
  Future<TkCmsFsJobQueueState> readState() =>
      firestore.refGet(paths.queue(def.id));
  TkCmsJobResult result(String key, Object value) =>
      TkCmsJobResult(output: newModel()..[key] = value);

  setUp(() {
    firestore = newFirestoreMemory();
    tasks = TaskQueueServiceMemory();
    taskQueue = _HoldingTaskQueue(tasks.taskQueue(_functionName));
    now = DateTime.utc(2026, 1, 1, 12);
    service = TkCmsJobService(
      firestore: firestore,
      appId: 'app1',
      queues: const [def],
      taskQueue: (_) => taskQueue,
      now: () => now,
    );
    handlerAttempts = <int>[];
    onTaskThrows = [];
    runner = TkCmsJobRunner(
      service: service,
      handlers: {
        def.id: (context) {
          handlerAttempts.add(context.attempt);
          return handler(context);
        },
      },
    );
    // runner.onTask, recording its throws (a throw asks for a retry).
    tasks.onTaskDispatched(_functionName, (request) async {
      try {
        await runner.onTask(request);
      } catch (e) {
        final data = request.data as Map;
        final job = await readJob(data[tkCmsJobTaskJobIdKey] as String);
        onTaskThrows.add((
          error: e,
          status: job.statusValue,
          attempt: job.attempt.v,
        ));
        rethrow;
      }
    }, maxAttempts: 3);
  });

  tearDown(() => tasks.close());

  test('end to end: create, run, done, output file', () async {
    String? contextJobId;
    Model? input;
    List<int>? sourceBytes;
    handler = (context) async {
      contextJobId = context.jobId;
      input = context.input;
      final source = await context.readFile('in1');
      sourceBytes = source.bytes;
      await context.writeFile(
        'output',
        _file(source.bytes.reversed.toList(), 'image/png'),
      );
      return result('n', 1);
    };
    final info = await service.create(
      def,
      input: newModel()..['k'] = 'v',
      files: {
        'in1': _file([1, 2, 3]),
      },
    );
    final jobId = info.jobId;
    await tasks.waitForTasks();

    expect(handlerAttempts, [1]);
    expect(contextJobId, jobId);
    expect(input, {'k': 'v'});
    expect(sourceBytes, [1, 2, 3]);
    expect(onTaskThrows, isEmpty);
    expect(tasks.taskErrors, isEmpty);

    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.done);
    expect(job.attempt.v, 1);
    expect(job.output.v, {'n': 1});
    expect(job.errorCode.v, isNull);
    expect(job.doneAt.v, Timestamp.fromDateTime(now));

    final output = await service.readFile(jobId, 'output');
    expect(output.bytes, [3, 2, 1]);
    expect(output.mimeType, 'image/png');
    // The input files are gone.
    await expectLater(
      service.readFile(jobId, 'in1'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );

    final state = await readState();
    expect(state.waiting.v, isEmpty);
    expect(state.running.v, isEmpty);
    expect(state.durationCount.v, 1);
  });

  test('a job without input has an empty input', () async {
    Model? input;
    handler = (context) async {
      input = context.input;
      return const TkCmsJobResult();
    };
    final jobId = (await service.create(def)).jobId;
    await tasks.waitForTasks();
    expect(input, isEmpty);
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.done);
    expect(job.output.v, isNull);
  });

  test('duplicate task after done does nothing', () async {
    handler = (context) async => result('n', 1);
    final jobId = (await service.create(def)).jobId;
    await tasks.waitForTasks();
    final before = await readJob(jobId);
    expect(before.statusValue, TkCmsJobStatus.done);

    now = now.add(const Duration(seconds: 5));
    // The same task delivered again, then a retry of it.
    await runner.run(queueId: def.id, jobId: jobId, attempt: 1);
    await runner.onTask(_request(_taskData(def.id, jobId), retryCount: 1));

    expect(handlerAttempts, [1]);
    final after = await readJob(jobId);
    expect(after.doneAt.v, before.doneAt.v);
    expect(after.toMap(), before.toMap());
    expect((await readState()).durationCount.v, 1);
  });

  test('canceled while queued: no work', () async {
    handler = (context) async => result('n', 1);
    taskQueue.hold = true;
    final jobId = (await service.create(
      def,
      files: {
        'in1': _file([1]),
      },
    )).jobId;
    await service.cancel(jobId);
    await taskQueue.release();
    await tasks.waitForTasks();

    expect(handlerAttempts, isEmpty);
    expect(tasks.taskErrors, isEmpty);
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.canceled);
    expect(job.attempt.v, 0);
    expect(job.startedAt.v, isNull);
    expect(job.output.v, isNull);
  });

  test('canceled while running: result dropped', () async {
    final canceled = <bool>[];
    handler = (context) async {
      canceled.add(await context.isCanceled());
      await service.cancel(context.jobId);
      canceled.add(await context.isCanceled());
      return result('n', 1);
    };
    final jobId = (await service.create(def)).jobId;
    await tasks.waitForTasks();

    expect(canceled, [false, true]);
    expect(handlerAttempts, [1]);
    expect(onTaskThrows, isEmpty);
    expect(tasks.taskErrors, isEmpty);
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.canceled);
    expect(job.output.v, isNull);
    final state = await readState();
    expect(state.running.v, isEmpty);
    expect(state.durationCount.v, isNull);
  });

  test('noRetry failure', () async {
    handler = (context) async => throw TkCmsJobException(
      'no_face',
      message: 'No face found',
      noRetry: true,
    );
    final jobId = (await service.create(
      def,
      files: {
        'in1': _file([1]),
      },
    )).jobId;
    await tasks.waitForTasks();

    // Failed at once: no retry, onTask completed.
    expect(handlerAttempts, [1]);
    expect(onTaskThrows, isEmpty);
    expect(tasks.taskErrors, isEmpty);
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, 'no_face');
    expect(job.errorMessage.v, 'No face found');
    expect(job.output.v, isNull);
    await expectLater(
      service.readFile(jobId, 'in1'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );
    final state = await readState();
    expect(state.running.v, isEmpty);
    expect(state.durationCount.v, isNull);
  });

  test('retry then success', () async {
    handler = (context) async {
      if (context.attempt == 1) {
        throw StateError('model unavailable');
      }
      return result('n', 2);
    };
    final jobId = (await service.create(def)).jobId;
    await tasks.waitForTasks();

    expect(handlerAttempts, [1, 2]);
    // Attempt 1 rethrew, the job back in line for the retry.
    expect(onTaskThrows, hasLength(1));
    final thrown = onTaskThrows.single;
    expect(thrown.error, isA<StateError>());
    expect(thrown.status, TkCmsJobStatus.queued);
    expect(thrown.attempt, 1);
    expect(tasks.taskErrors, isEmpty);

    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.done);
    expect(job.attempt.v, 2);
    expect(job.output.v, {'n': 2});
    expect(job.errorCode.v, isNull);
    expect((await readState()).running.v, isEmpty);
  });

  test('last attempt failure', () async {
    handler = (context) async => throw StateError('model down');
    final jobId = (await service.create(
      def,
      files: {
        'in1': _file([1]),
      },
    )).jobId;
    await tasks.waitForTasks();

    expect(handlerAttempts, [1, 2, 3]);
    // Attempts 1 and 2 rethrew (job back in line), attempt 3 completed.
    expect(onTaskThrows.map((thrown) => thrown.attempt), [1, 2]);
    expect(
      onTaskThrows.map((thrown) => thrown.status),
      everyElement(TkCmsJobStatus.queued),
    );
    expect(tasks.taskErrors, isEmpty);

    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.attempt.v, 3);
    expect(job.errorCode.v, tkCmsJobErrorFailed);
    // The message of an unknown error is not stored (told to the client).
    expect(job.errorMessage.v, isNull);
    await expectLater(
      service.readFile(jobId, 'in1'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );
    expect((await readState()).running.v, isEmpty);
  });

  test('last attempt failure keeps the code of a job exception', () async {
    handler = (context) async =>
        throw TkCmsJobException('model_busy', message: 'Busy');
    final jobId = (await service.create(def)).jobId;
    await tasks.waitForTasks();

    expect(handlerAttempts, [1, 2, 3]);
    expect(onTaskThrows, hasLength(2));
    expect(tasks.taskErrors, isEmpty);
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, 'model_busy');
    expect(job.errorMessage.v, 'Busy');
  });

  test('a job waiting for its retry behind the line is not lost', () async {
    // The tasks are run by hand, in the order Cloud Tasks would take them:
    // the retry goes after the tasks enqueued before it.
    taskQueue.hold = true;
    late String first;
    var thrown = false;
    handler = (context) async {
      if (context.jobId == first && !thrown) {
        thrown = true;
        await context.setProgress(0.5);
        now = now.add(const Duration(seconds: 2));
        throw StateError('model unavailable');
      }
      now = now.add(const Duration(minutes: 2));
      return result('attempt', context.attempt);
    };
    first = (await service.create(
      def,
      files: {
        'in1': _file([1]),
      },
    )).jobId;
    final others = [
      for (var i = 0; i < 3; i++) (await service.create(def)).jobId,
    ];
    await expectLater(
      runner.run(queueId: def.id, jobId: first, attempt: 1),
      throwsStateError,
    );

    // Told as waiting, behind the three others.
    var info = await service.get(first);
    expect(info.job.statusValue, TkCmsJobStatus.queued);
    expect(info.job.progress.v, isNull);
    expect(info.job.attempt.v, 1);
    expect(info.estimate!.ahead, 3);
    expect((await readState()).waiting.v, [...others, first]);
    expect((await readState()).running.v, isEmpty);

    // 6 minutes, more than the timeout (5): polled, cleaned meanwhile.
    for (final other in others) {
      await runner.run(queueId: def.id, jobId: other, attempt: 1);
      info = await service.get(first);
      expect(info.job.statusValue, TkCmsJobStatus.queued);
      await service.cleanupExpired();
    }
    expect(info.estimate!.ahead, 0);
    expect((await service.readFile(first, 'in1')).bytes, [1]);

    // The task of attempt 1 delivered again is not a retry.
    await runner.run(queueId: def.id, jobId: first, attempt: 1);
    expect((await readJob(first)).statusValue, TkCmsJobStatus.queued);

    await runner.run(queueId: def.id, jobId: first, attempt: 2);
    final job = await readJob(first);
    expect(job.statusValue, TkCmsJobStatus.done);
    expect(job.output.v, {'attempt': 2});
    final state = await readState();
    expect(state.waiting.v, isEmpty);
    expect(state.running.v, isEmpty);
    // Its duration is the one of its last attempt.
    expect(state.avgDurationMs.v, const Duration(minutes: 2).inMilliseconds);
  });

  test('a late throw of an older attempt changes nothing', () async {
    taskQueue.hold = true;
    final jobId = (await service.create(def)).jobId;
    final started1 = Completer<void>();
    final release1 = Completer<void>();
    late TkCmsFsJob while2;
    late Future<void> first;
    handler = (context) async {
      if (context.attempt == 1) {
        started1.complete();
        await release1.future;
        throw StateError('too late');
      }
      // Attempt 1 throws while attempt 2 runs.
      release1.complete();
      await expectLater(first, throwsStateError);
      while2 = await readJob(jobId);
      return result('attempt', 2);
    };
    first = runner.run(queueId: def.id, jobId: jobId, attempt: 1);
    await started1.future;
    await runner.run(queueId: def.id, jobId: jobId, attempt: 2);

    expect(while2.statusValue, TkCmsJobStatus.running);
    expect(while2.attempt.v, 2);
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.done);
    expect((await readState()).waiting.v, isEmpty);
  });

  test('canceled, then the attempt throws: still canceled', () async {
    taskQueue.hold = true;
    final jobId = (await service.create(def)).jobId;
    handler = (context) async {
      await service.cancel(context.jobId);
      throw StateError('stopped');
    };
    await expectLater(
      runner.run(queueId: def.id, jobId: jobId, attempt: 1),
      throwsStateError,
    );
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.canceled);
    expect((await readState()).waiting.v, isEmpty);
    // The retry finds it ended.
    await runner.run(queueId: def.id, jobId: jobId, attempt: 2);
    expect(handlerAttempts, [1]);
  });

  test('not put back in line: the task is retried all the same', () async {
    taskQueue.hold = true;
    final failing = TkCmsJobRunner(
      service: _RequeueFailingService(
        firestore: firestore,
        appId: 'app1',
        queues: const [def],
        taskQueue: (_) => taskQueue,
        now: () => now,
      ),
      handlers: {
        def.id: (context) async => context.attempt == 1
            ? throw ArgumentError('of the handler')
            : result('attempt', context.attempt),
      },
    );
    final jobId = (await service.create(def)).jobId;
    await expectLater(
      failing.run(queueId: def.id, jobId: jobId, attempt: 1),
      throwsArgumentError,
    );
    // Left running, as a job of the version before `requeue`.
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.running);
    await failing.run(queueId: def.id, jobId: jobId, attempt: 2);
    expect((await readJob(jobId)).output.v, {'attempt': 2});
  });

  test('overlapping attempts end once', () async {
    taskQueue.hold = true;
    final jobId = (await service.create(def)).jobId;
    final started1 = Completer<void>();
    final release1 = Completer<void>();
    final canceled = <int, bool>{};
    late TkCmsJobContext context1;
    bool? canceled1WhileRunning2;
    double? progressWhileRunning2;
    Object? write1WhileRunning2;
    Object? write1AfterDone;
    var returned1 = false;
    handler = (context) async {
      if (context.attempt == 1) {
        context1 = context;
        started1.complete();
        await release1.future;
        canceled[1] = await context.isCanceled();
        // Too late, the job is attempt 2's: its progress and its output
        // file are kept, the write throws (the result is dropped).
        await context.setProgress(0.9);
        try {
          await context.writeFile('output', _file([1]));
        } catch (e) {
          write1AfterDone = e;
          rethrow;
        }
        returned1 = true;
        return result('attempt', 1);
      }
      await context.setProgress(0.3);
      // The job is running, but for attempt 2: attempt 1 can neither change
      // its progress nor its files.
      canceled1WhileRunning2 = await context1.isCanceled();
      await context1.setProgress(0.9);
      progressWhileRunning2 = (await readJob(jobId)).progress.v;
      try {
        await context1.writeFile('output', _file([1]));
      } catch (e) {
        write1WhileRunning2 = e;
      }
      canceled[2] = await context.isCanceled();
      await context.writeFile('output', _file([2]));
      return result('attempt', 2);
    };

    final first = runner.run(queueId: def.id, jobId: jobId, attempt: 1);
    await started1.future;
    // A retry while attempt 1 still runs (Cloud Tasks gave up on it).
    now = now.add(const Duration(seconds: 2));
    await runner.run(queueId: def.id, jobId: jobId, attempt: 2);
    expect(canceled1WhileRunning2, isTrue);
    expect(progressWhileRunning2, 0.3);
    expect(write1WhileRunning2, _notRunning);
    final done = await readJob(jobId);
    expect(done.statusValue, TkCmsJobStatus.done);
    expect(done.attempt.v, 2);
    expect(done.output.v, {'attempt': 2});
    expect((await service.readFile(jobId, 'output')).bytes, [2]);

    // Attempt 1 ends later: its result is dropped, its refused write
    // acknowledged (run completes).
    now = now.add(const Duration(seconds: 2));
    release1.complete();
    await first;
    expect(canceled, {2: false, 1: true});
    expect(write1AfterDone, _notRunning);
    expect(returned1, isFalse);
    expect((await readJob(jobId)).toMap(), done.toMap());
    expect((await service.readFile(jobId, 'output')).bytes, [2]);
    expect((await readState()).durationCount.v, 1);
  });

  test('canceled while running: no file written after', () async {
    Object? writeError;
    handler = (context) async {
      await context.writeFile('before', _file([1]));
      await service.cancel(context.jobId);
      try {
        await context.writeFile('output', _file([2]));
      } catch (e) {
        writeError = e;
        rethrow;
      }
      return result('n', 1);
    };
    final jobId = (await service.create(def)).jobId;
    await tasks.waitForTasks();

    // The refused write fails the handler without retry, acknowledged.
    expect(writeError, _notRunning);
    expect(handlerAttempts, [1]);
    expect(onTaskThrows, isEmpty);
    expect(tasks.taskErrors, isEmpty);
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.canceled);
    expect((await service.readFile(jobId, 'before')).bytes, [1]);
    await expectLater(
      service.readFile(jobId, 'output'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );
  });

  test('progress is stored', () async {
    final progressSet = Completer<void>();
    final release = Completer<void>();
    handler = (context) async {
      await context.setProgress(0.5);
      progressSet.complete();
      await release.future;
      return const TkCmsJobResult();
    };
    final jobId = (await service.create(def)).jobId;
    await progressSet.future;

    final info = await service.get(jobId);
    expect(info.job.statusValue, TkCmsJobStatus.running);
    expect(info.job.progress.v, 0.5);
    expect(info.estimate!.progress, 0.5);

    release.complete();
    await tasks.waitForTasks();
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.done);
  });

  test('no handler, unknown queue or bad task: acknowledged', () async {
    handler = (context) async => result('n', 1);
    taskQueue.hold = true;
    final jobId = (await service.create(def)).jobId;

    // A queue without handler.
    final noHandler = TkCmsJobRunner(service: service, handlers: {});
    await noHandler.run(queueId: def.id, jobId: jobId, attempt: 1);
    await noHandler.onTask(_request(_taskData(def.id, jobId)));
    // A handler of a queue unknown to the service.
    final unknownQueue = TkCmsJobRunner(
      service: service,
      handlers: {'other': (context) async => result('n', 1)},
    );
    await unknownQueue.onTask(_request(_taskData('other', jobId)));
    // Tasks without a job.
    await runner.onTask(_request(null));
    await runner.onTask(_request({tkCmsJobTaskQueueIdKey: def.id}));
    await runner.onTask(_request({tkCmsJobTaskQueueIdKey: def.id, 'x': 1}));
    await runner.onTask(_request(_taskData(def.id, 'unknown')));
    await runner.run(queueId: def.id, jobId: 'a/b', attempt: 1);

    expect(handlerAttempts, isEmpty);
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.queued);
    expect(job.attempt.v, 0);
    expect((await readState()).waiting.v, [jobId]);
  });

  test('run: attempt at least 1', () async {
    handler = (context) async => result('n', 1);
    taskQueue.hold = true;
    final jobId = (await service.create(def)).jobId;
    await expectLater(
      runner.run(queueId: def.id, jobId: jobId, attempt: 0),
      throwsArgumentError,
    );
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.queued);
  });
}
