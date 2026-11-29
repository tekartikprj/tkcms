import 'dart:math';

/// What a client shows about a job: its place in the queue (waiting) or its
/// advance (running), all durations in milliseconds.
class TkCmsJobEstimate {
  /// The jobs waiting before this one.
  final int ahead;

  /// The jobs running now.
  final int running;

  /// How many jobs run at the same time.
  final int concurrency;

  /// The mean duration of a job.
  final int avgDurationMs;

  /// When the job starts, 0 when it is running.
  final int startInMs;

  /// When the job is done.
  final int doneInMs;

  /// Time left of a running job, null for a waiting one.
  final int? leftMs;

  /// Advance of a running job, 0 to 1, null for a waiting one.
  final double? progress;

  /// An estimate.
  const TkCmsJobEstimate({
    required this.ahead,
    required this.running,
    required this.concurrency,
    required this.avgDurationMs,
    required this.startInMs,
    required this.doneInMs,
    this.leftMs,
    this.progress,
  });

  @override
  String toString() =>
      'TkCmsJobEstimate(ahead: $ahead, running: $running, '
      'concurrency: $concurrency, avgDurationMs: $avgDurationMs, '
      'startInMs: $startInMs, doneInMs: $doneInMs, leftMs: $leftMs, '
      'progress: $progress)';
}

/// The shortest time a running job is still expected to take.
const _minLeftMs = 1000;

/// The highest progress computed from the time (not from the job).
const _maxComputedProgress = 0.95;

/// The estimate of a waiting job: [runningElapsedMs] the time each running
/// job is running, [ahead] the jobs waiting before it.
///
/// Slot simulation: a slot per running job is free in `avg - elapsed` (at
/// least 1 s), padded with free slots up to [concurrency]; each job ahead
/// takes the earliest slot for `avg`. A [concurrency] below 1 counts as 1
/// (the returned estimate tells the one used).
TkCmsJobEstimate tkCmsJobEstimateWaiting({
  required int concurrency,
  required int avgDurationMs,
  required List<int> runningElapsedMs,
  required int ahead,
}) {
  final slotCount = max(concurrency, 1);
  final slots = <int>[
    for (final elapsed in runningElapsedMs)
      max(avgDurationMs - max(elapsed, 0), _minLeftMs),
  ];
  while (slots.length < slotCount) {
    slots.add(0);
  }
  for (var i = 0; i < ahead; i++) {
    var smallest = 0;
    for (var j = 1; j < slots.length; j++) {
      if (slots[j] < slots[smallest]) {
        smallest = j;
      }
    }
    slots[smallest] += avgDurationMs;
  }
  final startInMs = slots.reduce(min);
  return TkCmsJobEstimate(
    ahead: ahead,
    running: runningElapsedMs.length,
    concurrency: slotCount,
    avgDurationMs: avgDurationMs,
    startInMs: startInMs,
    doneInMs: startInMs + avgDurationMs,
  );
}

/// The estimate of a running job: [elapsedMs] since it started, [progress]
/// the one the job reports, computed from the time (at most 0.95) when null.
TkCmsJobEstimate tkCmsJobEstimateRunning({
  required int concurrency,
  required int avgDurationMs,
  required int runningCount,
  required int elapsedMs,
  double? progress,
}) {
  final elapsed = max(elapsedMs, 0);
  final leftMs = max(avgDurationMs - elapsed, 0);
  progress ??= avgDurationMs <= 0
      ? 0.0
      : min(elapsed / avgDurationMs, _maxComputedProgress);
  return TkCmsJobEstimate(
    ahead: 0,
    running: runningCount,
    concurrency: concurrency,
    avgDurationMs: avgDurationMs,
    startInMs: 0,
    doneInMs: leftMs,
    leftMs: leftMs,
    progress: progress,
  );
}

/// The new mean duration after a job took [durationMs], [count] already
/// including this sample: the mean of the last 10 durations,
/// `avg += (d - avg) / min(count, 10)`.
int tkCmsJobAverageDuration({
  required int avgDurationMs,
  required int count,
  required int durationMs,
}) {
  final window = max(1, min(count, 10));
  return (avgDurationMs + (durationMs - avgDurationMs) / window).round();
}
