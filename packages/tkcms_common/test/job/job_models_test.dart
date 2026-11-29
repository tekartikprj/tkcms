import 'dart:typed_data';

import 'package:tekartik_firebase_firestore_sembast/firestore_sembast.dart';
import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_firestore.dart';
import 'package:tkcms_common/tkcms_job.dart';

void main() {
  initTkCmsJobBuilders();
  late Firestore firestore;
  setUp(() {
    firestore = newFirestoreMemory();
  });

  test('status', () {
    expect(TkCmsJobStatus.values.map((e) => e.name), [
      'queued',
      'running',
      'done',
      'failed',
      'canceled',
    ]);
    expect(TkCmsJobStatus.values.where((e) => e.isEnded), [
      TkCmsJobStatus.done,
      TkCmsJobStatus.failed,
      TkCmsJobStatus.canceled,
    ]);
    expect(
      (TkCmsFsJob()..status.v = 'running').statusValue,
      TkCmsJobStatus.running,
    );
    expect((TkCmsFsJob()..status.v = 'nope').statusValue, isNull);
    expect(TkCmsFsJob().statusValue, isNull);
  });

  test('queue def defaults', () {
    const def = TkCmsJobQueueDef(id: 'q');
    expect(def.concurrency, 1);
    expect(def.maxAttempts, 3);
    expect(def.maxWaiting, 20);
    expect(def.defaultDurationMs, 15000);
    expect(def.timeout, const Duration(minutes: 5));
    expect(def.retention, const Duration(hours: 1));
    expect(def.maxLifetime, const Duration(hours: 24));
    expect(def.deleteInputFilesWhenDone, isTrue);
    expect(def.maxFileBytes, 900 * 1024);
  });

  test('paths', () {
    final paths = TkCmsJobFirestorePaths('app1');
    expect(paths.queue('q').path, 'app/app1/job_queue/q');
    expect(paths.job('j').path, 'app/app1/job/j');
    expect(paths.jobs.path, 'app/app1/job');
    expect(paths.files('j').path, 'app/app1/job/j/file');
    expect(paths.file('j', 'f').path, 'app/app1/job/j/file/f');
  });

  test('TkCmsFsJob round trip', () async {
    final paths = TkCmsJobFirestorePaths('app1');
    final ref = paths.job('j');
    final job = TkCmsFsJob()
      ..queueId.v = 'q'
      ..status.v = 'done'
      ..input.v = (newModel()..['a'] = 1)
      ..output.v = (newModel()..['b'] = 'x')
      ..progress.v = 0.5
      ..errorCode.v = 'code'
      ..errorMessage.v = 'message'
      ..attempt.v = 2
      ..inputFiles.v = ['in1', 'in2']
      ..createdAt.v = Timestamp(1, 0)
      ..startedAt.v = Timestamp(2, 0)
      ..doneAt.v = Timestamp(3, 0)
      ..expiresAt.v = Timestamp(4, 0);
    await firestore.refSet(ref, job);
    final read = await firestore.refGet(ref);
    expect(read.toMap(), job.toMap());
    expect(read.inputFiles.v, ['in1', 'in2']);
    expect(read.input.v, {'a': 1});
    expect(read.createdAt.v, Timestamp(1, 0));
  });

  test('TkCmsFsJobFile round trip', () async {
    final paths = TkCmsJobFirestorePaths('app1');
    final ref = paths.file('j', 'f');
    final file = TkCmsFsJobFile()
      ..mimeType.v = 'image/jpeg'
      ..bytes.v = Blob(Uint8List.fromList([1, 2, 3]))
      ..size.v = 3;
    await firestore.refSet(ref, file);
    final read = await firestore.refGet(ref);
    expect(read.mimeType.v, 'image/jpeg');
    expect(read.bytes.v!.data, [1, 2, 3]);
    expect(read.size.v, 3);
  });

  test('TkCmsFsJobQueueState round trip', () async {
    final paths = TkCmsJobFirestorePaths('app1');
    final ref = paths.queue('q');
    final state = TkCmsFsJobQueueState()
      ..concurrency.v = 2
      ..waiting.v = ['a', 'b']
      ..running.v = (newModel()..['c'] = Timestamp(5, 0))
      ..avgDurationMs.v = 12000
      ..durationCount.v = 4;
    await firestore.refSet(ref, state);
    final read = await firestore.refGet(ref);
    expect(read.toMap(), state.toMap());
    expect(read.waiting.v, ['a', 'b']);
    expect(read.running.v!['c'], Timestamp(5, 0));
  });
}
