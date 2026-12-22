import 'dart:async';
import 'dart:typed_data';

import 'package:tekartik_firebase_firestore/firestore_logger.dart';
import 'package:tekartik_firebase_firestore_sembast/firestore_sembast.dart';
import 'package:tekartik_firebase_functions/firebase_functions_tasks.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_firestore.dart';
import 'package:tkcms_common/tkcms_job.dart';

/// Records the enqueued tasks without running them, or throws when [fail].
class _RecordingTaskQueue implements TaskQueue {
  final tasks = <({Map<String, Object?> data, String? id})>[];
  var fail = false;

  @override
  String get functionName => 'jobfunction';

  @override
  Future<void> enqueue(
    Map<String, Object?> data, {
    TaskQueueEnqueueOptions? options,
  }) async {
    if (fail) {
      throw StateError('enqueue refused');
    }
    tasks.add((data: data, id: options?.id));
  }
}

TkCmsJobFileData _file(int size, [String mimeType = 'image/jpeg']) =>
    TkCmsJobFileData(bytes: Uint8List(size), mimeType: mimeType);

Matcher _jobException(String code) =>
    isA<TkCmsJobException>().having((e) => e.code, 'code', code);

void main() {
  const def = TkCmsJobQueueDef(id: 'q');
  late Firestore firestore;
  late _RecordingTaskQueue taskQueue;
  late DateTime now;
  late TkCmsJobService service;
  late List<FirestoreLoggerEvent> events;
  final paths = TkCmsJobFirestorePaths('app1');

  TkCmsJobService newService({List<TkCmsJobQueueDef> queues = const [def]}) =>
      TkCmsJobService(
        firestore: firestore,
        appId: 'app1',
        queues: queues,
        taskQueue: (_) => taskQueue,
        now: () => now,
      );

  setUp(() {
    events = <FirestoreLoggerEvent>[];
    // Logs the writes only (set, upd, del, add), transactions included: a
    // file written under a job never written is invisible to a read.
    firestore = FirestoreLogger(
      firestore: newFirestoreMemory(),
      options: FirestoreLoggerOptions.all(
        read: false,
        list: false,
        log: events.add,
      ),
    );
    taskQueue = _RecordingTaskQueue();
    now = DateTime.utc(2026, 1, 1, 12);
    service = newService();
  });

  Future<TkCmsFsJobQueueState> readState([String queueId = 'q']) =>
      firestore.refGet(paths.queue(queueId));
  Future<TkCmsFsJob> readJob(String jobId) =>
      firestore.refGet(paths.job(jobId));
  Future<bool> fileExists(String jobId, String name) async =>
      (await firestore.refGet(paths.file(jobId, name))).exists;
  Future<List<TkCmsFsJob>> allJobs() => paths.jobs.get(firestore);
  Timestamp ts(DateTime dateTime) => Timestamp.fromDateTime(dateTime);

  /// The writes logged since [events] was last cleared: their type (`set`,
  /// `upd`, `del`, `add`) and document path.
  List<({String type, String path})> writes() => [
    for (final event in events)
      if (event.toString().split(' ') case [final type, final path, ...])
        (type: type, path: path),
  ];
  bool isFilePath(String path) => path.contains('/file/');

  /// How long a job of [def] may be queued: a full line, each job for the
  /// whole timeout, its own attempts, and 10 minutes.
  Duration maxQueued(TkCmsJobQueueDef def) =>
      def.timeout *
          ((def.maxWaiting / def.concurrency).ceil() + def.maxAttempts + 1) +
      const Duration(minutes: 10);

  test('queueDef', () {
    expect(service.queueDef('q'), same(def));
    expect(() => service.queueDef('unknown'), throwsArgumentError);
  });

  test('create: queued, in waiting, task enqueued, estimate', () async {
    final info = await service.create(
      def,
      input: newModel()..['k'] = 'v',
      files: {'in1': _file(10)},
    );
    final jobId = info.jobId;
    expect(tkCmsIsValidStrictDocumentId(jobId), isTrue);
    expect(info.job.statusValue, TkCmsJobStatus.queued);
    expect(info.job.queueId.v, 'q');
    expect(info.job.input.v, {'k': 'v'});
    expect(info.job.inputFiles.v, ['in1']);
    expect(info.job.attempt.v, 0);

    final state = await readState();
    expect(state.waiting.v, [jobId]);
    expect(state.concurrency.v, 1);

    final estimate = info.estimate!;
    expect(estimate.ahead, 0);
    expect(estimate.startInMs, 0);
    expect(estimate.doneInMs, 15000);

    expect(taskQueue.tasks, hasLength(1));
    expect(taskQueue.tasks.single.data, {
      tkCmsJobTaskQueueIdKey: 'q',
      tkCmsJobTaskJobIdKey: jobId,
    });
    expect(taskQueue.tasks.single.data, {'queueId': 'q', 'jobId': jobId});
    expect(taskQueue.tasks.single.id, jobId);

    final job = await readJob(jobId);
    expect(job.createdAt.v, ts(now));
    expect(job.expiresAt.v, ts(now.add(const Duration(hours: 24))));
    expect(job.statusValue, TkCmsJobStatus.queued);

    final file = await firestore.refGet(paths.file(jobId, 'in1'));
    expect(file.size.v, 10);
    expect(file.mimeType.v, 'image/jpeg');
  });

  test('two creates at once are both queued', () async {
    final infos = await Future.wait([service.create(def), service.create(def)]);
    final state = await readState();
    expect(state.waiting.v, unorderedEquals(infos.map((info) => info.jobId)));
    expect(state.waiting.v, hasLength(2));
  });

  test('queue full', () async {
    service = newService(
      queues: [const TkCmsJobQueueDef(id: 'q', maxWaiting: 2)],
    );
    final full = service.queueDef('q');
    await service.create(full);
    await service.create(full);
    events.clear();
    // Refused in the transaction, which writes the files too.
    await expectLater(
      service.create(full),
      throwsA(_jobException(tkCmsJobErrorQueueFull)),
    );
    await expectLater(
      service.create(full, files: {'in1': _file(10)}),
      throwsA(_jobException(tkCmsJobErrorQueueFull)),
    );
    // Nothing written at all, no file either.
    expect(writes(), isEmpty);
    expect(await allJobs(), hasLength(2));
    expect((await readState()).waiting.v, hasLength(2));
    expect(taskQueue.tasks, hasLength(2));
  });

  test(
    'two creates at once, one place: the refused one writes nothing',
    () async {
      service = newService(
        queues: [const TkCmsJobQueueDef(id: 'q', maxWaiting: 1)],
      );
      final full = service.queueDef('q');
      Future<Object> tryCreate() async {
        try {
          return await service.create(
            full,
            files: {'in1': _file(10), 'in2': _file(20)},
          );
        } catch (e) {
          return e;
        }
      }

      final results = await Future.wait([tryCreate(), tryCreate()]);
      final created = results.whereType<TkCmsJobInfo>().single;
      expect(
        results.whereType<TkCmsJobException>().single.code,
        tkCmsJobErrorQueueFull,
      );

      // Only the files of the created job are written, none deleted.
      final fileWrites = writes()
          .where((write) => isFilePath(write.path))
          .toList();
      expect(fileWrites.map((write) => write.type), everyElement('set'));
      expect(
        fileWrites.map((write) => write.path),
        unorderedEquals([
          paths.file(created.jobId, 'in1').path,
          paths.file(created.jobId, 'in2').path,
        ]),
      );
      expect(await fileExists(created.jobId, 'in1'), isTrue);
      expect(await fileExists(created.jobId, 'in2'), isTrue);
      expect(await allJobs(), hasLength(1));
      expect((await readState()).waiting.v, [created.jobId]);
      expect(taskQueue.tasks, hasLength(1));
    },
  );

  test('a create failing while writing its files writes nothing', () async {
    String? failedJobId;
    final memory = (firestore as FirestoreLogger).firestore;
    firestore = FirestoreLogger(
      firestore: memory,
      options: FirestoreLoggerOptions.all(
        read: false,
        list: false,
        log: (event) {
          final text = event.toString();
          if (failedJobId == null &&
              text.startsWith('set ') &&
              text.split(' ')[1].endsWith('/file/in2')) {
            failedJobId = text.split(' ')[1].split('/job/')[1].split('/')[0];
            throw StateError('write refused');
          }
        },
      ),
    );
    service = newService();
    await expectLater(
      service.create(def, files: {'in1': _file(10), 'in2': _file(20)}),
      throwsStateError,
    );
    expect(failedJobId, isNotNull);
    expect(await fileExists(failedJobId!, 'in1'), isFalse);
    expect(await fileExists(failedJobId!, 'in2'), isFalse);
    expect(await allJobs(), isEmpty);
    expect((await readState()).exists, isFalse);
    expect(taskQueue.tasks, isEmpty);
  });

  test('file too large', () async {
    await expectLater(
      service.create(
        def,
        files: {'in1': _file(10), 'in2': _file(900 * 1024 + 1)},
      ),
      throwsA(_jobException(tkCmsJobErrorFileTooLarge)),
    );
    // Nothing written at all: no file (a file under a job never written is
    // invisible to the reads below), no job, no queue state.
    expect(writes().where((write) => isFilePath(write.path)), isEmpty);
    expect(writes(), isEmpty);
    expect(await allJobs(), isEmpty);
    expect((await readState()).exists, isFalse);
    expect(taskQueue.tasks, isEmpty);
  });

  test('enqueue failure', () async {
    taskQueue.fail = true;
    await expectLater(
      service.create(def, files: {'in1': _file(10)}),
      throwsA(_jobException(tkCmsJobErrorLaunchFailed)),
    );
    final jobs = await allJobs();
    expect(jobs, hasLength(1));
    final job = jobs.single;
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, tkCmsJobErrorLaunchFailed);
    expect(job.doneAt.v, ts(now));
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    expect(await fileExists(job.id, 'in1'), isFalse);
    expect((await readState()).waiting.v, isEmpty);
  });

  test('get: place in line', () async {
    await service.create(def);
    await service.create(def);
    final third = await service.create(def);
    expect(third.estimate!.ahead, 2);
    final info = await service.get(third.jobId);
    expect(info.job.statusValue, TkCmsJobStatus.queued);
    final estimate = info.estimate!;
    expect(estimate.ahead, 2);
    expect(estimate.concurrency, 1);
    expect(estimate.startInMs, 30000);
    expect(estimate.doneInMs, 45000);
  });

  test('get: running job', () async {
    final info = await service.create(def);
    await service.start(info.jobId, attempt: 1);
    now = now.add(const Duration(seconds: 6));
    var estimate = (await service.get(info.jobId)).estimate!;
    expect(estimate.running, 1);
    expect(estimate.leftMs, 9000);
    expect(estimate.progress, closeTo(0.4, 0.0001));

    await service.setProgress(info.jobId, 0.7);
    estimate = (await service.get(info.jobId)).estimate!;
    expect(estimate.progress, 0.7);

    // A second job waits for the running one.
    final second = await service.get((await service.create(def)).jobId);
    expect(second.estimate!.ahead, 0);
    expect(second.estimate!.startInMs, 9000);
  });

  test('get unknown', () async {
    await expectLater(
      service.get('unknown'),
      throwsA(_jobException(tkCmsJobErrorNotFound)),
    );
    await expectLater(
      service.get('a/b'),
      throwsA(_jobException(tkCmsJobErrorNotFound)),
    );
  });

  test('cancel queued', () async {
    final info = await service.create(def, files: {'in1': _file(10)});
    now = now.add(const Duration(seconds: 3));
    final canceled = await service.cancel(info.jobId);
    expect(canceled.job.statusValue, TkCmsJobStatus.canceled);
    expect(canceled.estimate, isNull);
    final job = await readJob(info.jobId);
    expect(job.statusValue, TkCmsJobStatus.canceled);
    expect(job.doneAt.v, ts(now));
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    expect((await readState()).waiting.v, isEmpty);
    expect(await fileExists(info.jobId, 'in1'), isFalse);

    // A canceled job is not started.
    expect(await service.start(info.jobId, attempt: 1), isNull);
  });

  test('cancel running, then end is refused', () async {
    final info = await service.create(def);
    await service.start(info.jobId, attempt: 1);
    final canceled = await service.cancel(info.jobId);
    expect(canceled.job.statusValue, TkCmsJobStatus.canceled);
    expect((await readState()).running.v, isEmpty);
    expect(
      await service.end(
        info.jobId,
        attempt: 1,
        status: TkCmsJobStatus.done,
        output: newModel()..['a'] = 1,
      ),
      isFalse,
    );
    expect((await readJob(info.jobId)).statusValue, TkCmsJobStatus.canceled);
  });

  test('cancel an ended job changes nothing', () async {
    final info = await service.create(def);
    await service.start(info.jobId, attempt: 1);
    await service.end(info.jobId, attempt: 1, status: TkCmsJobStatus.done);
    final before = await readJob(info.jobId);
    now = now.add(const Duration(seconds: 3));
    final after = await service.cancel(info.jobId);
    expect(after.job.statusValue, TkCmsJobStatus.done);
    expect((await readJob(info.jobId)).toMap(), before.toMap());
  });

  test('cancel unknown', () async {
    await expectLater(
      service.cancel('unknown'),
      throwsA(_jobException(tkCmsJobErrorNotFound)),
    );
  });

  test('start/end and average', () async {
    final info = await service.create(def, files: {'in1': _file(10)});
    final jobId = info.jobId;
    final startedAt = now;
    final started = await service.start(jobId, attempt: 1);
    expect(started!.statusValue, TkCmsJobStatus.running);
    expect(started.attempt.v, 1);
    expect(started.startedAt.v, ts(startedAt));
    var state = await readState();
    expect(state.waiting.v, isEmpty);
    expect(state.running.v, {jobId: ts(startedAt)});
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.running);

    await service.writeFile(jobId, 'out1', _file(5, 'image/png'));
    now = now.add(const Duration(seconds: 8));
    expect(
      await service.end(
        jobId,
        attempt: 1,
        status: TkCmsJobStatus.done,
        output: newModel()..['a'] = 1,
      ),
      isTrue,
    );
    final job = await readJob(jobId);
    expect(job.statusValue, TkCmsJobStatus.done);
    expect(job.output.v, {'a': 1});
    expect(job.doneAt.v, ts(now));
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    state = await readState();
    expect(state.running.v, isEmpty);
    expect(state.avgDurationMs.v, 8000);
    expect(state.durationCount.v, 1);
    expect(await fileExists(jobId, 'in1'), isFalse);
    expect(await fileExists(jobId, 'out1'), isTrue);

    final info2 = await service.get(jobId);
    expect(info2.estimate, isNull);

    // A second end is refused.
    expect(
      await service.end(jobId, attempt: 1, status: TkCmsJobStatus.done),
      isFalse,
    );

    // The next job folds its duration: (8000 + 12000) / 2.
    final next = await service.create(def);
    await service.start(next.jobId, attempt: 1);
    now = now.add(const Duration(seconds: 12));
    await service.end(next.jobId, attempt: 1, status: TkCmsJobStatus.done);
    state = await readState();
    expect(state.avgDurationMs.v, 10000);
    expect(state.durationCount.v, 2);
  });

  test('a failed end keeps the average', () async {
    final info = await service.create(def);
    await service.start(info.jobId, attempt: 1);
    now = now.add(const Duration(seconds: 8));
    expect(
      await service.end(
        info.jobId,
        attempt: 1,
        status: TkCmsJobStatus.failed,
        errorCode: 'bad_input',
        errorMessage: 'Bad input',
      ),
      isTrue,
    );
    final job = await readJob(info.jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, 'bad_input');
    expect(job.errorMessage.v, 'Bad input');
    final state = await readState();
    expect(state.durationCount.v, isNull);
    expect(state.avgDurationMs.v, isNull);
    expect(state.running.v, isEmpty);
  });

  test('end: only a running job of the same attempt', () async {
    final info = await service.create(def);
    final jobId = info.jobId;
    expect(
      await service.end(jobId, attempt: 1, status: TkCmsJobStatus.done),
      isFalse,
    );
    await service.start(jobId, attempt: 2);
    expect(
      await service.end(jobId, attempt: 1, status: TkCmsJobStatus.done),
      isFalse,
    );
    expect(
      await service.end('unknown', attempt: 1, status: TkCmsJobStatus.done),
      isFalse,
    );
    await expectLater(
      service.end(jobId, attempt: 2, status: TkCmsJobStatus.running),
      throwsArgumentError,
    );
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.running);
  });

  test('start: duplicate, retry', () async {
    final info = await service.create(def);
    final jobId = info.jobId;
    expect(await service.start(jobId, attempt: 1), isNotNull);
    // The same attempt again (a duplicate task) or an older one: refused.
    expect(await service.start(jobId, attempt: 1), isNull);
    expect(await service.start(jobId, attempt: 0), isNull);
    // A retry takes the job again.
    now = now.add(const Duration(seconds: 2));
    final retried = await service.start(jobId, attempt: 2);
    expect(retried!.attempt.v, 2);
    expect(retried.startedAt.v, ts(now));
    expect((await readState()).running.v, {jobId: ts(now)});
    expect(await service.start('unknown', attempt: 1), isNull);
  });

  test('stale running entry', () async {
    final first = await service.create(def, files: {'in1': _file(10)});
    await service.start(first.jobId, attempt: def.maxAttempts);
    now = now.add(def.timeout + const Duration(seconds: 1));

    // The estimate ignores the stale entry.
    final waiting = await service.create(def);
    final job = await readJob(first.jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, tkCmsJobErrorTimeout);
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    expect(await fileExists(first.jobId, 'in1'), isFalse);
    final state = await readState();
    expect(state.running.v, isEmpty);
    expect(state.waiting.v, [waiting.jobId]);
    expect(waiting.estimate!.startInMs, 0);
  });

  test('stale running entry ignored by get', () async {
    final first = await service.create(def);
    await service.start(first.jobId, attempt: 1);
    final second = await service.create(def);
    now = now.add(def.timeout + const Duration(seconds: 1));
    final info = await service.get(second.jobId);
    expect(info.estimate!.running, 0);
    expect(info.estimate!.startInMs, 0);
  });

  test('stale running entry with attempts left: back in line', () async {
    final first = await service.create(def, files: {'in1': _file(10)});
    await service.start(first.jobId, attempt: 1);
    await service.setProgress(first.jobId, 0.5);
    now = now.add(def.timeout + const Duration(seconds: 1));

    // Killed (memory, timeout): another job changes the queue.
    final second = await service.create(def);
    final job = await readJob(first.jobId);
    expect(job.statusValue, TkCmsJobStatus.queued);
    expect(job.errorCode.v, isNull);
    expect(job.expiresAt.v, isNot(ts(now.add(def.retention))));
    expect(job.progress.v, isNull);
    expect(await fileExists(first.jobId, 'in1'), isTrue);
    final state = await readState();
    expect(state.running.v, isEmpty);
    expect(state.waiting.v, unorderedEquals([first.jobId, second.jobId]));
    // Its retry takes it, with its files.
    expect(await service.start(first.jobId, attempt: 2), isNotNull);
    expect((await readState()).waiting.v, [second.jobId]);
  });

  test('a job killed at each attempt ends failed', () async {
    for (final byCleanup in [true, false]) {
      final info = await service.create(def, files: {'in1': _file(10)});
      Future<TkCmsJobStatus?> check() async {
        now = now.add(def.timeout + const Duration(seconds: 1));
        if (byCleanup) {
          await service.cleanupExpired();
        } else {
          await service.get(info.jobId);
        }
        return (await readJob(info.jobId)).statusValue;
      }

      for (var attempt = 1; attempt < def.maxAttempts; attempt++) {
        expect(await service.start(info.jobId, attempt: attempt), isNotNull);
        expect(await check(), TkCmsJobStatus.queued, reason: '$attempt');
        // Once is enough.
        expect((await readState()).waiting.v, [info.jobId]);
        expect(
          (await service.get(info.jobId)).job.statusValue,
          TkCmsJobStatus.queued,
        );
        expect((await readState()).waiting.v, [info.jobId]);
      }
      await service.start(info.jobId, attempt: def.maxAttempts);
      expect(await check(), TkCmsJobStatus.failed);
      expect((await readJob(info.jobId)).errorCode.v, tkCmsJobErrorTimeout);
      expect(await fileExists(info.jobId, 'in1'), isFalse);
      expect((await readState()).waiting.v, isEmpty);
    }
  });

  test('a killed job whose retry never comes ends failed', () async {
    for (final seenMeanwhile in [true, false]) {
      final info = await service.create(def, files: {'in1': _file(10)});
      await service.start(info.jobId, attempt: 1);
      final startedAt = now;
      if (seenMeanwhile) {
        now = startedAt.add(def.timeout + const Duration(seconds: 1));
        await service.cleanupExpired();
        expect((await readJob(info.jobId)).statusValue, TkCmsJobStatus.queued);
      }
      now = startedAt.add(maxQueued(def) + const Duration(seconds: 1));
      final job = (await service.get(info.jobId)).job;
      expect(job.statusValue, TkCmsJobStatus.failed);
      expect(job.errorCode.v, tkCmsJobErrorTimeout);
      expect((await readState()).waiting.v, isEmpty);
      expect((await readState()).running.v, isEmpty);
    }
  });

  test('get: a stale running job is failed', () async {
    final info = await service.create(def, files: {'in1': _file(10)});
    await service.start(info.jobId, attempt: def.maxAttempts);
    // Still running at the timeout.
    now = now.add(def.timeout);
    var got = await service.get(info.jobId);
    expect(got.job.statusValue, TkCmsJobStatus.running);
    expect(got.estimate, isNotNull);

    // Killed on its last attempt: nothing else touches the queue.
    now = now.add(const Duration(seconds: 1));
    got = await service.get(info.jobId);
    expect(got.job.statusValue, TkCmsJobStatus.failed);
    expect(got.job.errorCode.v, tkCmsJobErrorTimeout);
    expect(got.estimate, isNull);
    final job = await readJob(info.jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, tkCmsJobErrorTimeout);
    expect(job.doneAt.v, ts(now));
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    expect(await fileExists(info.jobId, 'in1'), isFalse);
    expect((await readState()).running.v, isEmpty);
    // A task sent again finds it ended.
    expect(
      await service.start(info.jobId, attempt: def.maxAttempts + 1),
      isNull,
    );
  });

  test('a retry of a stale job takes it again', () async {
    final info = await service.create(def);
    await service.start(info.jobId, attempt: 1);
    now = now.add(def.timeout + const Duration(seconds: 1));
    final retried = await service.start(info.jobId, attempt: 2);
    expect(retried!.statusValue, TkCmsJobStatus.running);
    expect((await readState()).running.v, {info.jobId: ts(now)});
  });

  test('setProgress', () async {
    final info = await service.create(def);
    // Not running: ignored.
    await service.setProgress(info.jobId, 0.5);
    expect((await readJob(info.jobId)).progress.v, isNull);
    await service.start(info.jobId, attempt: 1);
    await service.setProgress(info.jobId, 0.5);
    expect((await readJob(info.jobId)).progress.v, 0.5);
    await service.setProgress(info.jobId, 2);
    expect((await readJob(info.jobId)).progress.v, 1.0);
    await service.setProgress('unknown', 0.5);
  });

  test('readFile and writeFile', () async {
    final bytes = Uint8List.fromList([1, 2, 3]);
    final info = await service.create(
      def,
      files: {'in.jpg': TkCmsJobFileData(bytes: bytes, mimeType: 'image/jpeg')},
    );
    final jobId = info.jobId;
    var data = await service.readFile(jobId, 'in.jpg');
    expect(data.bytes, [1, 2, 3]);
    expect(data.mimeType, 'image/jpeg');

    await service.writeFile(
      jobId,
      'out.png',
      TkCmsJobFileData(
        bytes: Uint8List.fromList([4, 5]),
        mimeType: 'image/png',
      ),
    );
    data = await service.readFile(jobId, 'out.png');
    expect(data.bytes, [4, 5]);
    expect(data.mimeType, 'image/png');
    // A file written by the runner is not an input file.
    expect((await readJob(jobId)).inputFiles.v, ['in.jpg']);

    await expectLater(
      service.readFile(jobId, 'missing'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );
    await expectLater(
      service.readFile(jobId, 'a/b'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );
    await expectLater(
      service.readFile('unknown', 'in.jpg'),
      throwsA(_jobException(tkCmsJobErrorFileNotFound)),
    );
    await expectLater(
      service.writeFile(jobId, 'big', _file(900 * 1024 + 1)),
      throwsA(_jobException(tkCmsJobErrorFileTooLarge)),
    );
    await expectLater(
      service.writeFile('unknown', 'out.png', _file(1)),
      throwsA(_jobException(tkCmsJobErrorNotFound)),
    );
    await expectLater(
      service.writeFile(jobId, 'a/b', _file(1)),
      throwsArgumentError,
    );
  });

  test('writeFile and setProgress of an attempt', () async {
    final notRunning = throwsA(
      isA<TkCmsJobException>()
          .having((e) => e.code, 'code', tkCmsJobErrorNotRunning)
          .having((e) => e.noRetry, 'noRetry', isTrue),
    );
    Future<int?> fileSize(String jobId, String name) async =>
        (await firestore.refGet(paths.file(jobId, name))).size.v;
    Future<double?> progress(String jobId) async =>
        (await readJob(jobId)).progress.v;

    final jobId = (await service.create(def)).jobId;
    // Queued: refused, ignored.
    await expectLater(
      service.writeFile(jobId, 'out', _file(1), attempt: 1),
      notRunning,
    );
    await service.setProgress(jobId, 0.5, attempt: 1);
    expect(await fileSize(jobId, 'out'), isNull);
    expect(await progress(jobId), isNull);

    await service.start(jobId, attempt: 1);
    await service.writeFile(jobId, 'out', _file(1), attempt: 1);
    await service.setProgress(jobId, 0.2, attempt: 1);
    expect(await fileSize(jobId, 'out'), 1);
    expect(await progress(jobId), 0.2);

    // Taken by attempt 2: attempt 1 is refused, ignored.
    await service.start(jobId, attempt: 2);
    await service.setProgress(jobId, 0.4, attempt: 2);
    await expectLater(
      service.writeFile(jobId, 'out', _file(2), attempt: 1),
      notRunning,
    );
    await service.setProgress(jobId, 0.9, attempt: 1);
    expect(await fileSize(jobId, 'out'), 1);
    expect(await progress(jobId), 0.4);
    await service.writeFile(jobId, 'out', _file(3), attempt: 2);
    expect(await fileSize(jobId, 'out'), 3);
    await expectLater(
      service.writeFile(jobId, 'big', _file(900 * 1024 + 1), attempt: 2),
      throwsA(_jobException(tkCmsJobErrorFileTooLarge)),
    );

    // Ended: refused, ignored.
    await service.end(jobId, attempt: 2, status: TkCmsJobStatus.done);
    await expectLater(
      service.writeFile(jobId, 'out', _file(4), attempt: 2),
      notRunning,
    );
    await service.setProgress(jobId, 1, attempt: 2);
    expect(await fileSize(jobId, 'out'), 3);
    expect(await progress(jobId), 0.4);

    await expectLater(
      service.writeFile('unknown', 'out', _file(1), attempt: 1),
      throwsA(_jobException(tkCmsJobErrorNotFound)),
    );
    await expectLater(
      service.writeFile(jobId, 'a/b', _file(1), attempt: 2),
      throwsArgumentError,
    );
    // Without an attempt, as before: any job's file is written.
    await service.writeFile(jobId, 'out', _file(5));
    expect(await fileSize(jobId, 'out'), 5);
  });

  test('cleanupExpired', () async {
    final done = await service.create(def, files: {'in1': _file(10)});
    await service.start(done.jobId, attempt: 1);
    await service.writeFile(done.jobId, 'out1', _file(5));
    await service.end(done.jobId, attempt: 1, status: TkCmsJobStatus.done);
    expect(await service.cleanupExpired(), 0);

    now = now.add(def.retention + const Duration(seconds: 1));
    final fresh = await service.create(def, files: {'in1': _file(10)});
    expect(await service.cleanupExpired(), 1);
    expect((await readJob(done.jobId)).exists, isFalse);
    expect(await paths.files(done.jobId).get(firestore), isEmpty);
    expect((await readJob(fresh.jobId)).exists, isTrue);
    expect(await fileExists(fresh.jobId, 'in1'), isTrue);
    expect((await readState()).waiting.v, [fresh.jobId]);
    expect(await service.cleanupExpired(), 0);
  });

  test('cleanupExpired fails a stale running job', () async {
    // Killed on its last attempt, nothing else touches the queue.
    final info = await service.create(def, files: {'in1': _file(10)});
    await service.start(info.jobId, attempt: 3);
    now = now.add(def.timeout);
    expect(await service.cleanupExpired(), 0);
    expect((await readJob(info.jobId)).statusValue, TkCmsJobStatus.running);

    now = now.add(const Duration(seconds: 1));
    expect(await service.cleanupExpired(), 0);
    final job = await readJob(info.jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, tkCmsJobErrorTimeout);
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    expect(await fileExists(info.jobId, 'in1'), isFalse);
    expect((await readState()).running.v, isEmpty);

    // Then deleted once its retention is over.
    now = now.add(def.retention + const Duration(seconds: 1));
    expect(await service.cleanupExpired(), 1);
    expect((await readJob(info.jobId)).exists, isFalse);
  });

  test('cleanupExpired fails a job queued for too long', () async {
    // Its task never dispatched: queued for more than a full line takes.
    expect(maxQueued(def), const Duration(hours: 2, minutes: 10));
    final lost = await service.create(def, files: {'in1': _file(10)});
    now = now.add(maxQueued(def));
    final young = await service.create(def, files: {'in1': _file(10)});
    expect(await service.cleanupExpired(), 0);
    expect((await readJob(lost.jobId)).statusValue, TkCmsJobStatus.queued);
    expect((await readState()).waiting.v, [lost.jobId, young.jobId]);

    now = now.add(const Duration(seconds: 1));
    expect(await service.cleanupExpired(), 0);
    final job = await readJob(lost.jobId);
    expect(job.statusValue, TkCmsJobStatus.failed);
    expect(job.errorCode.v, tkCmsJobErrorTimeout);
    expect(job.doneAt.v, ts(now));
    expect(job.expiresAt.v, ts(now.add(def.retention)));
    expect(await fileExists(lost.jobId, 'in1'), isFalse);
    // The young one waits on.
    expect((await readJob(young.jobId)).statusValue, TkCmsJobStatus.queued);
    expect(await fileExists(young.jobId, 'in1'), isTrue);
    expect((await readState()).waiting.v, [young.jobId]);
  });

  test('cleanupExpired: queued for too long, the queue full', () async {
    service = newService(
      queues: [const TkCmsJobQueueDef(id: 'q', maxWaiting: 2)],
    );
    final small = service.queueDef('q');
    await service.create(small);
    await service.create(small);
    await expectLater(
      service.create(small),
      throwsA(_jobException(tkCmsJobErrorQueueFull)),
    );
    now = now.add(maxQueued(small) + const Duration(minutes: 1));
    await service.cleanupExpired();
    expect((await readState()).waiting.v, isEmpty);
    // The line is open again.
    await service.create(small);
  });

  test('cleanupExpired: a full line of long jobs is not lost', () async {
    // 20 jobs of 4 minutes, one at a time, the cleanup every 15 minutes: the
    // last one starts after 76 minutes.
    final ids = [
      for (var i = 0; i < def.maxWaiting; i++)
        (await service.create(def, files: {'in1': _file(1)})).jobId,
    ];
    var nextCleanup = now.add(const Duration(minutes: 15));
    for (final id in ids) {
      if (!now.isBefore(nextCleanup)) {
        await service.cleanupExpired();
        nextCleanup = nextCleanup.add(const Duration(minutes: 15));
      }
      expect(await service.start(id, attempt: 1), isNotNull, reason: id);
      expect(await fileExists(id, 'in1'), isTrue);
      now = now.add(const Duration(minutes: 4));
      expect(
        await service.end(id, attempt: 1, status: TkCmsJobStatus.done),
        isTrue,
      );
    }
    expect((await readState()).durationCount.v, def.maxWaiting);
  });

  test('a job queued for too long: a concurrency counts the line', () async {
    const wide = TkCmsJobQueueDef(id: 'q', concurrency: 8, maxWaiting: 20);
    service = newService(queues: const [wide]);
    expect(maxQueued(wide), const Duration(minutes: 45));
    final info = await service.create(wide);
    now = now.add(maxQueued(wide));
    await service.cleanupExpired();
    expect((await readJob(info.jobId)).statusValue, TkCmsJobStatus.queued);
    now = now.add(const Duration(seconds: 1));
    await service.cleanupExpired();
    expect((await readJob(info.jobId)).statusValue, TkCmsJobStatus.failed);
  });

  test('requeue: a retry never coming ends the job', () async {
    for (final byCleanup in [true, false]) {
      final info = await service.create(def, files: {'in1': _file(10)});
      final jobId = info.jobId;
      // Started late, then back in line: it waits since its start.
      now = now.add(const Duration(hours: 1));
      await service.start(jobId, attempt: 1);
      final startedAt = now;
      expect(await service.requeue(jobId, attempt: 1), isTrue);
      expect(await service.requeue(jobId, attempt: 1), isFalse);

      now = startedAt.add(maxQueued(def));
      await service.cleanupExpired();
      expect((await service.get(jobId)).job.statusValue, TkCmsJobStatus.queued);

      now = now.add(const Duration(seconds: 1));
      if (byCleanup) {
        await service.cleanupExpired();
      } else {
        // Polled, no cleanup scheduled.
        final job = (await service.get(jobId)).job;
        expect(job.statusValue, TkCmsJobStatus.failed);
      }
      final job = await readJob(jobId);
      expect(job.statusValue, TkCmsJobStatus.failed);
      expect(job.errorCode.v, tkCmsJobErrorTimeout);
      expect(await fileExists(jobId, 'in1'), isFalse);
      expect((await readState()).waiting.v, isEmpty);
      expect(await service.start(jobId, attempt: 2), isNull);
    }
  });

  test('requeue: only a running job of the same attempt', () async {
    expect(await service.requeue('unknown', attempt: 1), isFalse);
    expect(await service.requeue('a/b', attempt: 1), isFalse);
    final jobId = (await service.create(def)).jobId;
    expect(await service.requeue(jobId, attempt: 0), isFalse);
    await service.start(jobId, attempt: 2);
    expect(await service.requeue(jobId, attempt: 1), isFalse);
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.running);
    await service.end(jobId, attempt: 2, status: TkCmsJobStatus.done);
    expect(await service.requeue(jobId, attempt: 2), isFalse);
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.done);
  });

  test('the records of the version before requeue', () async {
    // A job whose attempt threw was left running, a queued one had never
    // started.
    Future<void> store(String jobId, Map<String, Object?> data) =>
        firestore.doc(paths.job(jobId).path).set({
          'queueId': 'q',
          'createdAt': ts(now),
          'expiresAt': ts(now.add(def.maxLifetime)),
          ...data,
        });
    await store('retried', {
      'status': 'running',
      'attempt': 1,
      'startedAt': ts(now),
    });
    await store('waiting', {'status': 'queued', 'attempt': 0});
    await firestore.doc(paths.queue('q').path).set({
      'concurrency': 1,
      'waiting': ['waiting'],
      'running': {'retried': ts(now)},
    });

    now = now.add(const Duration(minutes: 1));
    await service.cleanupExpired();
    expect(
      (await service.get('retried')).job.statusValue,
      TkCmsJobStatus.running,
    );
    expect((await service.get('waiting')).estimate!.ahead, 0);
    for (final (jobId, attempt) in [('retried', 2), ('waiting', 1)]) {
      expect(await service.start(jobId, attempt: attempt), isNotNull);
      expect(
        await service.end(jobId, attempt: attempt, status: TkCmsJobStatus.done),
        isTrue,
      );
    }
    final state = await readState();
    expect(state.waiting.v, isEmpty);
    expect(state.running.v, isEmpty);

    // Never dispatched: its age is the one of its creation.
    await store('lost', {'status': 'queued', 'attempt': 0});
    now = now.add(maxQueued(def) + const Duration(seconds: 1));
    expect((await service.get('lost')).job.errorCode.v, tkCmsJobErrorTimeout);
  });

  test('cleanupExpired: a job ending meanwhile keeps its files', () async {
    // Past its max lifetime, still running, its output just written.
    final info = await service.create(def, files: {'in1': _file(10)});
    final jobId = info.jobId;
    now = now.add(def.maxLifetime + const Duration(seconds: 1));
    await service.start(jobId, attempt: 1);
    await service.writeFile(jobId, 'out1', _file(5), attempt: 1);

    // Its end holds the transactions while the cleanup finds it expired.
    // No queue known to this service: its first transaction is the delete.
    final ending = Completer<void>();
    final release = Completer<void>();
    final end = firestore.runTransaction((txn) async {
      final ref = firestore.doc(paths.job(jobId).path);
      await txn.get(ref);
      ending.complete();
      await release.future;
      txn.update(ref, {
        'status': 'done',
        'expiresAt': ts(now.add(def.retention)),
      });
    });
    await ending.future;
    final cleanup = newService(queues: const []).cleanupExpired();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    release.complete();
    await end;
    expect(await cleanup, 0);
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.done);
    expect(await fileExists(jobId, 'out1'), isTrue);

    // Then deleted once its retention is over.
    now = now.add(def.retention + const Duration(seconds: 1));
    expect(await service.cleanupExpired(), 1);
    expect((await readJob(jobId)).exists, isFalse);
    expect(await fileExists(jobId, 'out1'), isFalse);
  });

  test('cleanupExpired: a running job expired is ended first', () async {
    service = newService(
      queues: [
        const TkCmsJobQueueDef(id: 'q', deleteInputFilesWhenDone: false),
      ],
    );
    final info = await service.create(
      service.queueDef('q'),
      files: {'in1': _file(10)},
    );
    final jobId = info.jobId;
    now = now.add(def.maxLifetime + const Duration(seconds: 1));
    await service.start(jobId, attempt: 1);
    // The delete of its file is refused: the job is kept, ended.
    final failingPath = paths.file(jobId, 'in1').path;
    final logged = firestore;
    firestore = FirestoreLogger(
      firestore: (logged as FirestoreLogger).firestore,
      options: FirestoreLoggerOptions.all(
        read: false,
        list: false,
        log: (event) {
          if (event.toString().startsWith('del $failingPath')) {
            throw StateError('delete refused');
          }
        },
      ),
    );
    service = newService();
    expect(await service.cleanupExpired(), 0);
    expect((await readJob(jobId)).statusValue, TkCmsJobStatus.failed);
    expect((await readState()).running.v, isEmpty);
    // Its runner can neither end it nor write a file.
    expect(
      await service.end(jobId, attempt: 1, status: TkCmsJobStatus.done),
      isFalse,
    );
    await expectLater(
      service.writeFile(jobId, 'out1', _file(5), attempt: 1),
      throwsA(_jobException(tkCmsJobErrorNotRunning)),
    );
    // Still expired: the next run deletes it.
    firestore = logged;
    service = newService();
    expect(await service.cleanupExpired(), 1);
    expect((await readJob(jobId)).exists, isFalse);
    expect(await fileExists(jobId, 'in1'), isFalse);
  });

  test('cleanupExpired: a waiting id without job leaves the line', () async {
    final info = await service.create(def);
    await firestore.refDelete(paths.job(info.jobId));
    expect(await service.cleanupExpired(), 0);
    expect((await readState()).waiting.v, isEmpty);
  });

  test('cleanupExpired goes on after a job it fails to delete', () async {
    final first = await service.create(def, files: {'in1': _file(10)});
    final second = await service.create(def, files: {'in1': _file(10)});
    for (final info in [first, second]) {
      await service.cancel(info.jobId);
    }
    // The input files are kept by this queue: deleted with the job.
    service = newService(
      queues: [
        const TkCmsJobQueueDef(id: 'q', deleteInputFilesWhenDone: false),
      ],
    );
    final kept = await service.create(
      service.queueDef('q'),
      files: {'in1': _file(10)},
    );
    await service.cancel(kept.jobId);
    expect(await fileExists(kept.jobId, 'in1'), isTrue);
    // The delete of its file throws (once).
    final failingPath = paths.file(kept.jobId, 'in1').path;
    var failed = false;
    firestore = FirestoreLogger(
      firestore: (firestore as FirestoreLogger).firestore,
      options: FirestoreLoggerOptions.all(
        read: false,
        list: false,
        log: (event) {
          if (!failed && event.toString().startsWith('del $failingPath')) {
            failed = true;
            throw StateError('delete refused');
          }
        },
      ),
    );
    service = newService(
      queues: [
        const TkCmsJobQueueDef(id: 'q', deleteInputFilesWhenDone: false),
      ],
    );
    now = now.add(def.retention + const Duration(seconds: 1));
    expect(await service.cleanupExpired(), 2);
    expect(failed, isTrue);
    expect((await readJob(first.jobId)).exists, isFalse);
    expect((await readJob(second.jobId)).exists, isFalse);
    expect((await readJob(kept.jobId)).exists, isTrue);
    // The next run deletes it.
    expect(await service.cleanupExpired(), 1);
    expect((await readJob(kept.jobId)).exists, isFalse);
    expect(await fileExists(kept.jobId, 'in1'), isFalse);
  });

  test('a job never ended expires after its max lifetime', () async {
    // Shorter than the time a job may stay queued (2 h 10 by default): the
    // job is deleted, not failed first.
    service = newService(
      queues: [
        const TkCmsJobQueueDef(id: 'q', maxLifetime: Duration(minutes: 20)),
      ],
    );
    final info = await service.create(
      service.queueDef('q'),
      files: {'in1': _file(10)},
    );
    expect(
      (await readJob(info.jobId)).expiresAt.v,
      ts(now.add(const Duration(minutes: 20))),
    );
    now = now.add(const Duration(minutes: 20, seconds: 1));
    expect(await service.cleanupExpired(), 1);
    expect((await readJob(info.jobId)).exists, isFalse);
    expect(await fileExists(info.jobId, 'in1'), isFalse);
    expect((await readState()).waiting.v, isEmpty);
  });
}
