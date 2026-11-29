import 'package:test/test.dart';
import 'package:tkcms_common/tkcms_job.dart';

void main() {
  test('free slot, nobody ahead', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 1,
      avgDurationMs: 15000,
      runningElapsedMs: [],
      ahead: 0,
    );
    expect([e.startInMs, e.doneInMs], [0, 15000]);
  });
  test('one running for 5 s, X 1', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 1,
      avgDurationMs: 15000,
      runningElapsedMs: [5000],
      ahead: 0,
    );
    expect([e.startInMs, e.doneInMs], [10000, 25000]);
  });
  test('X 2, one running: starts now', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 2,
      avgDurationMs: 15000,
      runningElapsedMs: [5000],
      ahead: 0,
    );
    expect(e.startInMs, 0);
  });
  test('X 1, two ahead, one just started', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 1,
      avgDurationMs: 15000,
      runningElapsedMs: [0],
      ahead: 2,
    );
    expect([e.startInMs, e.doneInMs], [45000, 60000]);
  });
  test('X 2, three ahead, running 0 s and 10 s', () {
    // slots [15000, 5000] → +d three times on the smallest:
    // [15000, 20000] → [30000, 20000] → [30000, 35000]
    final e = tkCmsJobEstimateWaiting(
      concurrency: 2,
      avgDurationMs: 15000,
      runningElapsedMs: [0, 10000],
      ahead: 3,
    );
    expect(e.startInMs, 30000);
  });
  test('a running job past the average keeps 1 s', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 1,
      avgDurationMs: 15000,
      runningElapsedMs: [40000],
      ahead: 0,
    );
    expect(e.startInMs, 1000);
  });
  test('a negative elapsed (clock skew) counts as 0', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 1,
      avgDurationMs: 15000,
      runningElapsedMs: [-3000],
      ahead: 0,
    );
    expect(e.startInMs, 15000);
  });
  test('a concurrency below 1 counts as 1', () {
    for (final concurrency in [0, -2]) {
      final e = tkCmsJobEstimateWaiting(
        concurrency: concurrency,
        avgDurationMs: 15000,
        runningElapsedMs: [],
        ahead: 1,
      );
      expect([e.concurrency, e.startInMs, e.doneInMs], [1, 15000, 30000]);
    }
  });
  test('waiting fields', () {
    final e = tkCmsJobEstimateWaiting(
      concurrency: 2,
      avgDurationMs: 15000,
      runningElapsedMs: [5000],
      ahead: 3,
    );
    expect(
      [e.ahead, e.running, e.concurrency, e.avgDurationMs],
      [3, 1, 2, 15000],
    );
    expect([e.leftMs, e.progress], [null, null]);
  });
  test('running: left and progress', () {
    final e = tkCmsJobEstimateRunning(
      concurrency: 1,
      avgDurationMs: 10000,
      runningCount: 1,
      elapsedMs: 4000,
    );
    expect([e.leftMs, e.progress], [6000, 0.4]);
    final late = tkCmsJobEstimateRunning(
      concurrency: 1,
      avgDurationMs: 10000,
      runningCount: 1,
      elapsedMs: 20000,
    );
    expect([late.leftMs, late.progress], [0, 0.95]);
    expect(
      tkCmsJobEstimateRunning(
        concurrency: 1,
        avgDurationMs: 10000,
        runningCount: 1,
        elapsedMs: 4000,
        progress: 0.7,
      ).progress,
      0.7,
    );
  });
  test('average of the last 10', () {
    expect(
      tkCmsJobAverageDuration(avgDurationMs: 0, count: 1, durationMs: 8000),
      8000,
    );
    expect(
      tkCmsJobAverageDuration(
        avgDurationMs: 10000,
        count: 2,
        durationMs: 20000,
      ),
      15000,
    );
    expect(
      tkCmsJobAverageDuration(
        avgDurationMs: 10000,
        count: 25,
        durationMs: 20000,
      ),
      11000,
    );
  });
}
