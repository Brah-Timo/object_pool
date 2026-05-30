import '../pool_entry.dart';
import '../pool_strategy.dart';

/// An overflow strategy that **grows** the pool when it is exhausted.
///
/// When all objects are in use, [ExpandStrategy] creates [growthIncrement]
/// new object(s) via the factory and adds them to the pool permanently.
/// The first newly created object is returned to the caller.
///
/// If the pool has reached [maxSize], it falls back to returning `null`
/// (same behaviour as [DiscardStrategy]).
///
/// This is the **default** strategy used by [ObjectPool] when none is
/// explicitly provided.
///
/// ## When to Use
///
/// - General-purpose pools where peak load is unpredictable.
/// - Development/staging environments where you want automatic growth
///   instead of mysterious null returns.
/// - Any pool where memory is not severely constrained.
///
/// ## Growth Strategies
///
/// ```dart
/// // Grow one at a time (lowest memory overhead):
/// ExpandStrategy(maxSize: 200, growthIncrement: 1)
///
/// // Grow in chunks of 10 (amortises factory call overhead):
/// ExpandStrategy(maxSize: 200, growthIncrement: 10)
///
/// // Unbounded growth — use with caution:
/// ExpandStrategy()  // maxSize is null by default
/// ```
///
/// ## Example
///
/// ```dart
/// final pool = ObjectPool<MyObject>(
///   factory: () => MyObject(),
///   initialSize: 50,
///   strategy: ExpandStrategy(maxSize: 500, growthIncrement: 10),
/// );
/// ```
final class ExpandStrategy<T> implements PoolOverflowStrategy<T> {
  /// Maximum number of objects the pool may grow to.
  ///
  /// `null` means the pool can grow without bound.
  /// Once this limit is reached, [onPoolExhausted] returns `null` instead
  /// of creating new objects.
  final int? maxSize;

  /// Number of new objects to create each time the pool expands.
  ///
  /// Defaults to `1`. Set to a larger value to amortise factory overhead
  /// across many consecutive expansions (similar to `List.add` doubling).
  /// All newly created entries beyond the first are left in the free list
  /// for future acquisitions.
  final int growthIncrement;

  /// Creates an [ExpandStrategy].
  ///
  /// - [maxSize]: Hard cap on pool size. `null` = unlimited.
  /// - [growthIncrement]: Objects to create per expansion event.
  const ExpandStrategy({
    this.maxSize,
    this.growthIncrement = 1,
  }) : assert(growthIncrement >= 1, 'growthIncrement must be >= 1');

  @override
  PoolEntry<T>? onPoolExhausted(
    List<PoolEntry<T>> allEntries,
    T Function() factory,
  ) {
    // If we've already hit the cap, refuse to grow.
    if (maxSize != null && allEntries.length >= maxSize!) {
      return null;
    }

    PoolEntry<T>? firstNew;

    for (var i = 0; i < growthIncrement; i++) {
      // Respect maxSize on every iteration.
      if (maxSize != null && allEntries.length >= maxSize!) break;

      final entry = PoolEntry<T>(object: factory(), inUse: false);
      allEntries.add(entry);

      // Remember the first new entry — that is the one to return.
      firstNew ??= entry;
    }

    return firstNew;
  }
}
