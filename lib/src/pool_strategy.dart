import 'pool_entry.dart';

/// Defines the behavior of [ObjectPool] when [ObjectPool.acquire] is called
/// but no objects are available in the pool (pool is exhausted).
///
/// ## Built-in Implementations
///
/// | Strategy | Behavior on exhaustion | Best for |
/// |---|---|---|
/// | [ExpandStrategy] | Creates new objects, grows the pool | General use (default) |
/// | [DiscardStrategy] | Returns `null` silently | Particles, sound FX |
/// | [ReplaceStrategy] | Forcibly reclaims oldest in-use object | Sound, visual FX |
///
/// ## Custom Strategy
///
/// Implement this interface to define bespoke behavior:
///
/// ```dart
/// /// A strategy that logs exhaustion events before discarding.
/// final class LoggingDiscardStrategy<T> implements PoolOverflowStrategy<T> {
///   final void Function(String message) logger;
///   const LoggingDiscardStrategy({required this.logger});
///
///   @override
///   PoolEntry<T>? onPoolExhausted(
///     List<PoolEntry<T>> allEntries,
///     T Function() factory,
///   ) {
///     logger(
///       '[ObjectPool] Pool<$T> exhausted — '
///       '${allEntries.length} objects all in use. Request dropped.',
///     );
///     return null;
///   }
/// }
/// ```
///
/// ## Contract
///
/// Implementations **must** respect these invariants:
///
/// 1. If a new [PoolEntry] is created via [factory], it **must** be appended
///    to [allEntries] so the pool can track it and register it in its
///    identity map.
///
/// 2. If an existing entry is forcibly reclaimed (like [ReplaceStrategy]),
///    set `entry.inUse = false` before returning it, so the pool's metrics
///    accounting stays consistent.
///
/// 3. Return `null` to signal that the request cannot be served (the pool
///    will increment its exhaustion counter and return `null` to the caller).
abstract interface class PoolOverflowStrategy<T> {
  /// Called by [ObjectPool] when it has no available objects.
  ///
  /// Parameters:
  ///
  /// - [allEntries]: A **mutable** list of all entries (both in-use and
  ///   available) currently registered in the pool. Strategies that
  ///   create new objects must `add` them here.
  ///
  /// - [factory]: The pool's factory function. Call it to construct
  ///   a new `T` when the strategy decides to grow the pool.
  ///
  /// Returns:
  ///
  /// - A [PoolEntry<T>] whose `object` will be returned to the caller.
  ///   The [ObjectPool] will mark it as `inUse = true` and update metrics
  ///   after this method returns.
  ///
  /// - `null` to indicate the request cannot be served.
  PoolEntry<T>? onPoolExhausted(
    List<PoolEntry<T>> allEntries,
    T Function() factory,
  );
}
