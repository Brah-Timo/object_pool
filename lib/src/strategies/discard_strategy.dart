import '../pool_entry.dart';
import '../pool_strategy.dart';

/// An overflow strategy that **silently discards** requests when the pool
/// is exhausted.
///
/// [ObjectPool.acquire] returns `null` when no objects are available.
/// The pool size never grows beyond its initial/maximum size.
/// **The caller must handle the `null` return.**
///
/// No exceptions are thrown. If you want an exception instead of `null`,
/// use [ObjectPool.acquireOrThrow].
///
/// ## When to Use
///
/// - **Particle systems** — missing a few particles is visually
///   acceptable and far better than causing a GC spike.
/// - **Sound effect pools** — dropping a sound effect is preferable
///   to degraded performance or a crash.
/// - **Visual decorations** — sparkles, screen shake, UI animations
///   where occasional drops are imperceptible.
/// - Any situation where the cost of missing a request is lower than
///   the cost of blocking/expanding.
///
/// ## Example
///
/// ```dart
/// final particlePool = ObjectPool<Particle>(
///   factory: () => Particle(),
///   initialSize: 100,
///   maxSize: 100,
///   strategy: const DiscardStrategy(),
/// );
///
/// void spawnParticle(double x, double y) {
///   final p = particlePool.acquire(); // may be null — that is fine!
///   if (p == null) return;            // pool full → just skip this particle
///   p.init(x: x, y: y);
/// }
/// ```
///
/// ## Detecting Exhaustion
///
/// Monitor [PoolMetrics.exhaustionCount] to know how often requests are
/// being dropped. A high exhaustion rate suggests the pool needs a larger
/// [initialSize].
final class DiscardStrategy<T> implements PoolOverflowStrategy<T> {
  /// Creates a [DiscardStrategy].
  const DiscardStrategy();

  /// Always returns `null` — the request is silently dropped.
  @override
  PoolEntry<T>? onPoolExhausted(
    List<PoolEntry<T>> allEntries,
    T Function() factory,
  ) =>
      null; // Nothing to do — tell the pool to return null to the caller.
}
