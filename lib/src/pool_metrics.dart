import 'dart:math' as math;

/// An immutable snapshot of [ObjectPool] performance statistics captured
/// at a specific point in time.
///
/// Obtain an instance via [ObjectPool.metrics]. Because [PoolMetrics] is
/// immutable, it represents a consistent view of the pool at the moment it
/// was captured and will not change as the pool continues operating.
///
/// ## Key Indicators
///
/// | Property | Healthy Range | Action if Outside Range |
/// |---|---|---|
/// | [utilizationRate] | 0.5 – 0.85 | < 0.5 → shrink pool; > 0.85 → grow pool |
/// | [hitRate] | > 0.95 | Increase [ObjectPool] `initialSize` |
/// | [exhaustionCount] | 0 (ideally) | Increase pool size or switch strategy |
/// | [expansionCount] | Low | Pre-size pool better with [ObjectPool.prewarm] |
///
/// ## Example
///
/// ```dart
/// final m = pool.metrics;
/// print('Pool utilization : ${(m.utilizationRate * 100).toStringAsFixed(1)}%');
/// print('Pool hit rate     : ${(m.hitRate * 100).toStringAsFixed(1)}%');
/// print('Acquires/sec      : ${m.acquiresPerSecond.toStringAsFixed(0)}');
/// print('GC events avoided : ${m.totalReleased}');
/// if (m.exhaustionCount > 0) {
///   print('⚠ Pool exhausted ${m.exhaustionCount} times — consider growing it');
/// }
/// ```
final class PoolMetrics {
  // ── Raw counters ────────────────────────────────────────────────────────────

  /// Total successful [ObjectPool.acquire] / [ObjectPool.acquireOrThrow] calls
  /// since the pool was created.
  final int totalAcquired;

  /// Total [ObjectPool.release] calls since the pool was created.
  ///
  /// Each release represents one GC collection cycle *avoided*.
  final int totalReleased;

  /// Number of times [ObjectPool.acquire] was called, the pool was empty,
  /// and the configured strategy returned `null` (i.e., the request was
  /// dropped).
  ///
  /// A non-zero value means some callers got `null` back. If this is
  /// unexpected, increase the pool's size or switch to [ExpandStrategy].
  final int exhaustionCount;

  /// Number of new objects created beyond the initial size because the pool
  /// was exhausted and [ExpandStrategy] was active.
  ///
  /// Each expansion means a heap allocation happened on the hot path.
  /// Minimise this by setting [ObjectPool] `initialSize` to the expected
  /// peak concurrency plus a safety margin.
  final int expansionCount;

  // ── Current state ────────────────────────────────────────────────────────────

  /// Number of objects currently checked out (in use by callers).
  final int activeCount;

  /// Total number of objects in the pool right now (in use + available).
  final int totalSize;

  // ── Historical peak ──────────────────────────────────────────────────────────

  /// The highest number of objects that were simultaneously in use at any
  /// point during this pool's lifetime.
  ///
  /// Use this to set a tight [ObjectPool] `initialSize` and [maxSize]:
  ///   - `initialSize` should be ≥ [peakActiveCount]
  ///   - `maxSize` can be set to `peakActiveCount * 1.25` for headroom.
  final int peakActiveCount;

  // ── Timing ───────────────────────────────────────────────────────────────────

  /// Wall-clock time when the pool that produced this snapshot was created.
  final DateTime createdAt;

  // ── Constructor ──────────────────────────────────────────────────────────────

  /// Creates an immutable [PoolMetrics] snapshot.
  ///
  /// Normally you do not construct this directly — use [ObjectPool.metrics].
  const PoolMetrics({
    required this.totalAcquired,
    required this.totalReleased,
    required this.exhaustionCount,
    required this.expansionCount,
    required this.activeCount,
    required this.totalSize,
    required this.peakActiveCount,
    required this.createdAt,
  });

  // ── Derived properties ───────────────────────────────────────────────────────

  /// Number of objects currently available (not in use).
  ///
  /// `availableCount = totalSize - activeCount`
  int get availableCount => totalSize - activeCount;

  /// Fraction of the pool currently in use, in the range `[0.0, 1.0]`.
  ///
  /// - `0.0` → pool is completely idle.
  /// - `1.0` → every object is checked out.
  ///
  /// A sustained value above `0.85` is a signal to increase the pool's size.
  double get utilizationRate =>
      totalSize == 0 ? 0.0 : activeCount / totalSize;

  /// Fraction of [ObjectPool.acquire] calls served **without** creating a
  /// new object (i.e., from the pool's existing inventory).
  ///
  /// Range: `[0.0, 1.0]`. A value close to `1.0` means the pool is working
  /// optimally. A value significantly below `1.0` indicates the pool
  /// expands too often — increase [ObjectPool] `initialSize`.
  ///
  /// Computed as:
  /// ```
  /// hitRate = (totalAcquired - expansionCount) / totalAcquired
  /// ```
  double get hitRate {
    if (totalAcquired == 0) return 1.0;
    return math.max(0.0, (totalAcquired - expansionCount) / totalAcquired);
  }

  /// Total time this pool has been alive.
  Duration get uptime => DateTime.now().difference(createdAt);

  /// Average [ObjectPool.acquire] calls per second since pool creation.
  ///
  /// Useful for capacity planning: if your pool is running at 60,000
  /// acquires/sec, make sure [initialSize] and [maxSize] are tuned
  /// accordingly.
  double get acquiresPerSecond {
    final seconds = uptime.inMicroseconds / 1e6;
    return seconds < 0.001 ? 0.0 : totalAcquired / seconds;
  }

  /// Average releases per second since pool creation.
  double get releasesPerSecond {
    final seconds = uptime.inMicroseconds / 1e6;
    return seconds < 0.001 ? 0.0 : totalReleased / seconds;
  }

  /// Objects currently "leaked" — checked out but never returned.
  ///
  /// Computed as `totalAcquired - totalReleased - activeCount`.
  /// A non-zero value during steady state indicates a **pool leak**
  /// (objects acquired but never released).
  ///
  /// > Note: during a burst of activity this may be temporarily positive.
  /// > Only flag it as a leak if it grows monotonically over time.
  int get leakEstimate =>
      math.max(0, totalAcquired - totalReleased - activeCount);

  // ── Formatting ───────────────────────────────────────────────────────────────

  @override
  String toString() => '''
PoolMetrics {
  size          : $totalSize  (active: $activeCount, available: $availableCount)
  utilization   : ${(utilizationRate * 100).toStringAsFixed(1)}%
  hitRate       : ${(hitRate * 100).toStringAsFixed(1)}%
  totalAcquired : $totalAcquired
  totalReleased : $totalReleased
  exhaustions   : $exhaustionCount
  expansions    : $expansionCount
  peakActive    : $peakActiveCount
  leakEstimate  : $leakEstimate
  acq/sec       : ${acquiresPerSecond.toStringAsFixed(0)}
  uptime        : ${uptime.inSeconds}s
}''';
}
