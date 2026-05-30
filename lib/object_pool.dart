/// A high-performance, generic object pool for Dart and Flutter.
///
/// ## Overview
///
/// The `object_pool` package eliminates Garbage Collector (GC) pressure by
/// reusing pre-allocated objects instead of creating and destroying them on
/// every request. This is critical for performance-sensitive applications such
/// as games, particle systems, audio engines, and high-frequency data pipelines.
///
/// ## Core Concept
///
/// Instead of this (causes GC pressure):
/// ```dart
/// // ❌ 60,000 heap allocations/sec at 60fps — GC runs constantly
/// void onFrame() {
///   for (var i = 0; i < 1000; i++) {
///     final p = Particle(); // heap alloc
///     p.init(x: i.toDouble(), y: 0);
///     // p dies → GC must collect it → frame drops
///   }
/// }
/// ```
///
/// Do this (zero GC pressure):
/// ```dart
/// // ✅ Zero heap allocations after warmup — GC never runs
/// final pool = ObjectPool<Particle>(
///   factory: () => Particle(),
///   initialSize: 1000,
/// );
///
/// void onFrame() {
///   for (var i = 0; i < 1000; i++) {
///     final p = pool.acquire()!; // O(1), zero allocation
///     p.init(x: i.toDouble(), y: 0);
///     pool.release(p);           // O(1), zero deallocation
///   }
/// }
/// ```
///
/// ## Key Classes
///
/// - [ObjectPool] — The main pool class. Generic over type `T`.
/// - [Poolable] — Optional interface for objects that participate
///   in the pool lifecycle (`onAcquire`, `onRelease`, `isValid`).
/// - [PoolMetrics] — Immutable snapshot of pool performance statistics.
/// - [PoolOverflowStrategy] — Abstract strategy for pool-exhaustion behavior.
/// - [ExpandStrategy] — Grows the pool on exhaustion (default).
/// - [DiscardStrategy] — Returns `null` on exhaustion (silent drop).
/// - [ReplaceStrategy] — Forcibly reclaims the oldest in-use object.
///
/// ## Minimum Example
///
/// ```dart
/// import 'package:object_pool/object_pool.dart';
///
/// final pool = ObjectPool<Particle>(
///   factory: () => Particle(),
///   initialSize: 100,
///   maxSize: 500,
/// );
///
/// // Acquire
/// final p = pool.acquire();
/// if (p != null) {
///   p.init(x: 10.0, y: 20.0);
///   // ... use p ...
///   pool.release(p);
/// }
///
/// // Scoped (auto-release, RAII-style — recommended)
/// pool.use((p) {
///   p.init(x: 10.0, y: 20.0);
/// });
///
/// // Async scoped
/// await pool.useAsync((p) async {
///   await p.fetchData();
/// });
/// ```
///
/// See [ObjectPool] for the full API reference.
library object_pool;

export 'src/object_pool_base.dart';
export 'src/poolable.dart';
export 'src/pool_metrics.dart';
export 'src/pool_strategy.dart';
export 'src/strategies/expand_strategy.dart';
export 'src/strategies/discard_strategy.dart';
export 'src/strategies/replace_strategy.dart';
export 'src/exceptions/pool_exhausted_exception.dart';
export 'src/exceptions/pool_invalid_release_exception.dart';
