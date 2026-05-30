/// Thrown by [ObjectPool.acquireOrThrow] when the pool is exhausted and
/// the configured [PoolOverflowStrategy] cannot provide an object (i.e., it
/// returns `null`).
///
/// This exception indicates a **programming error** or an under-sized pool:
/// the pool was not large enough to handle the current peak load, and no
/// strategy was in place to grow or reclaim objects.
///
/// ## Distinguishing Exhaustion from Normal null Returns
///
/// - [ObjectPool.acquire] → returns `null` silently (no exception).
/// - [ObjectPool.acquireOrThrow] → throws [PoolExhaustedException].
///
/// Use [acquireOrThrow] in code paths where exhaustion should never happen
/// (sized pools with strict lifecycle contracts) so that violations surface
/// immediately during testing.
///
/// ## Example
///
/// ```dart
/// try {
///   final obj = pool.acquireOrThrow();
///   obj.doWork();
///   pool.release(obj);
/// } on PoolExhaustedException catch (e) {
///   print(e); // → PoolExhaustedException: Pool<MyObject> exhausted. ...
///   // Increase pool size, or switch to ExpandStrategy.
/// }
/// ```
final class PoolExhaustedException implements Exception {
  /// The Dart runtime [Type] of objects managed by the exhausted pool.
  final Type poolType;

  /// Total number of objects in the pool at the time of exhaustion.
  final int poolSize;

  /// Number of objects currently in use (checked out) at the time of
  /// exhaustion. Should equal [poolSize] for fixed-size pools.
  final int activeCount;

  /// Creates a [PoolExhaustedException].
  const PoolExhaustedException({
    required this.poolType,
    required this.poolSize,
    required this.activeCount,
  });

  @override
  String toString() =>
      'PoolExhaustedException: Pool<$poolType> is exhausted — '
      'all $poolSize objects are in use ($activeCount active). '
      'Consider increasing initialSize, raising maxSize, or using '
      'ExpandStrategy to allow the pool to grow.';
}
