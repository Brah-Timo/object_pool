import 'dart:collection';

import 'package:meta/meta.dart';

import 'exceptions/pool_exhausted_exception.dart';
import 'exceptions/pool_invalid_release_exception.dart';
import 'pool_entry.dart';
import 'pool_metrics.dart';
import 'pool_strategy.dart';
import 'poolable.dart';
import 'strategies/expand_strategy.dart';

/// A high-performance, generic object pool that eliminates Garbage Collector
/// (GC) pressure by reusing pre-allocated objects instead of creating and
/// destroying them on every request.
///
/// ## How it Works
///
/// [ObjectPool] pre-allocates [initialSize] objects at construction time
/// and stores them in an **embedded free list** — a data structure that
/// achieves O(1) time complexity for both [acquire] and [release] without
/// any additional memory allocation.
///
/// ```
/// Pool internals (size=4, active=2):
///
///   _entries (List):  [Entry0] [Entry1] [Entry2] [Entry3]
///                      inUse:T  inUse:F  inUse:T  inUse:F
///
///   _freeListHead ──► Entry1 ──► Entry3 ──► null
///
///   acquire():  pop Entry1 from free list   → O(1)
///   release():  push returned entry to head → O(1)
/// ```
///
/// Pre-allocated objects live in Dart's **Old Generation** (tenured heap).
/// Because they are never de-allocated, the GC never visits them during
/// minor collections, effectively making them invisible to the GC.
///
/// ## Type Parameter
///
/// [T] can be any Dart type. If [T] implements [Poolable], the pool
/// automatically calls [Poolable.onAcquire] and [Poolable.onRelease],
/// giving each object the chance to reset its state before reuse.
///
/// ## Thread Safety
///
/// This implementation is **single-isolate safe**. Dart's concurrency
/// model means that within a single isolate (the typical Flutter use-case),
/// async code never truly runs in parallel — so this pool is safe for all
/// `async/await` code.
///
/// For multi-isolate use, create one pool instance **per isolate**.
/// Sharing a pool across isolate boundaries is not supported (Dart objects
/// cannot be shared across isolates anyway).
///
/// ## Basic Usage
///
/// ```dart
/// // 1. Create
/// final pool = ObjectPool<Particle>(
///   factory: () => Particle(),
///   initialSize: 100,
///   maxSize: 500,
/// );
///
/// // 2. Acquire (O(1) — no heap allocation)
/// final p = pool.acquire();
/// if (p != null) {
///   p.init(x: 10.0, y: 20.0);
///
///   // 3. Release when done (O(1) — no GC)
///   pool.release(p);
/// }
/// ```
///
/// ## Scoped Usage (Recommended — prevents leaks)
///
/// ```dart
/// // Synchronous
/// pool.use((p) {
///   p.init(x: 10.0, y: 20.0);
///   p.render(canvas);
/// });
///
/// // Asynchronous
/// await pool.useAsync((conn) async {
///   final rows = await conn.query('SELECT * FROM events');
///   return rows;
/// });
/// ```
///
/// ## Performance Monitoring
///
/// ```dart
/// final m = pool.metrics;
/// print('Utilization : ${(m.utilizationRate * 100).toStringAsFixed(1)}%');
/// print('Hit rate    : ${(m.hitRate * 100).toStringAsFixed(1)}%');
/// print('Acq/sec     : ${m.acquiresPerSecond.toStringAsFixed(0)}');
/// ```
///
/// ## See Also
///
/// - [Poolable] — interface for objects that participate in pool lifecycle.
/// - [PoolMetrics] — pool performance statistics.
/// - [ExpandStrategy] — the default overflow strategy.
/// - [DiscardStrategy] — returns null when exhausted (no growth).
/// - [ReplaceStrategy] — reclaims oldest in-use object when exhausted.
final class ObjectPool<T> {
  // ─── Configuration ─────────────────────────────────────────────────────────

  /// Factory function that creates new instances of [T].
  ///
  /// Called [initialSize] times at construction, and again whenever the
  /// pool expands via [ExpandStrategy]. The returned object is owned
  /// by the pool for its lifetime.
  final T Function() _factory;

  /// Strategy invoked when [acquire] is called but no objects are free.
  final PoolOverflowStrategy<T> _strategy;

  /// Whether to call [Poolable.isValid] before returning an object from
  /// [acquire]. Requires [T] to implement [Poolable].
  ///
  /// Invalid objects are discarded (removed from the pool) and replaced
  /// with a fresh factory instance. Defaults to `false` because validity
  /// checking adds overhead on the hot path.
  final bool _validateOnAcquire;

  /// Whether to call [Poolable.onRelease] when an object is returned to
  /// the pool via [release]. Requires [T] to implement [Poolable].
  ///
  /// Setting this to `false` disables automatic state reset — useful when
  /// you prefer to reset state manually in your application code.
  /// Defaults to `true`.
  final bool _resetOnRelease;

  // ─── Internal State ─────────────────────────────────────────────────────────

  /// All entries managed by this pool (in-use and available).
  ///
  /// Using a growable [List] allows [ExpandStrategy] to append new entries.
  /// Accessed by strategies via [PoolOverflowStrategy.onPoolExhausted].
  final List<PoolEntry<T>> _entries;

  /// Identity-keyed map from pooled object to its [PoolEntry].
  ///
  /// Using `HashMap.identity()` (reference equality + identity hash code)
  /// is critical because:
  ///   1. It avoids calling user-defined `==` / `hashCode` on [T].
  ///   2. It guarantees O(1) lookup regardless of how [T] defines equality.
  ///   3. It prevents false positives when [T] overrides `==`.
  final Map<T, PoolEntry<T>> _entryMap;

  /// Head of the embedded free list.
  ///
  /// Points to the first [PoolEntry] that is available for acquisition.
  /// `null` when no entries are available.
  PoolEntry<T>? _freeListHead;

  // ─── Metrics State ──────────────────────────────────────────────────────────

  int _totalAcquired = 0;
  int _totalReleased = 0;
  int _exhaustionCount = 0;
  int _expansionCount = 0;
  int _activeCount = 0;
  int _peakActiveCount = 0;
  final DateTime _createdAt;

  // ─── Constructor ────────────────────────────────────────────────────────────

  /// Creates an [ObjectPool].
  ///
  /// ### Parameters
  ///
  /// **[factory]** *(required)*
  /// A zero-argument function that returns a fresh instance of [T].
  /// This is called [initialSize] times immediately, and again whenever
  /// the pool needs to grow (depending on the [strategy]).
  ///
  /// ```dart
  /// factory: () => Particle()
  /// factory: () => MyObject(config: defaultConfig)
  /// ```
  ///
  /// **[initialSize]** *(optional, default: `10`)*
  /// Number of objects to pre-allocate immediately. Set this to the
  /// **expected peak concurrency** (maximum simultaneous in-use objects)
  /// for best performance. Too low → early expansions. Too high → wasted
  /// memory.
  ///
  /// **[maxSize]** *(optional, default: `null` = unlimited)*
  /// Hard upper bound on the total number of pooled objects.
  /// Passed to the default [ExpandStrategy] when no explicit [strategy]
  /// is provided. Has no direct effect when a custom [strategy] is used.
  ///
  /// **[strategy]** *(optional, default: `ExpandStrategy(maxSize: maxSize)`)*
  /// The [PoolOverflowStrategy] to invoke when all objects are checked out.
  /// Providing an explicit [strategy] overrides [maxSize] for the strategy
  /// logic (but [maxSize] is still valid for the default strategy).
  ///
  /// **[validateOnAcquire]** *(optional, default: `false`)*
  /// When `true` and [T] implements [Poolable], the pool calls
  /// [Poolable.isValid] before returning each acquired object. Objects that
  /// return `false` are discarded and replaced. Adds a small overhead per
  /// acquisition — only enable when objects wrap external resources that
  /// can become invalid (sockets, file handles, tokens).
  ///
  /// **[resetOnRelease]** *(optional, default: `true`)*
  /// When `true` and [T] implements [Poolable], the pool calls
  /// [Poolable.onRelease] automatically on every [release]. Set to `false`
  /// only if you manage state reset manually.
  ObjectPool({
    required T Function() factory,
    int initialSize = 10,
    int? maxSize,
    PoolOverflowStrategy<T>? strategy,
    bool validateOnAcquire = false,
    bool resetOnRelease = true,
  })  : assert(initialSize >= 0, 'initialSize must be >= 0'),
        assert(
          maxSize == null || maxSize >= initialSize,
          'maxSize ($maxSize) must be >= initialSize ($initialSize)',
        ),
        _factory = factory,
        _strategy = strategy ?? ExpandStrategy<T>(maxSize: maxSize),
        _validateOnAcquire = validateOnAcquire,
        _resetOnRelease = resetOnRelease,
        _entries = [],
        _entryMap = HashMap.identity(),
        _createdAt = DateTime.now() {
    _preallocate(initialSize);
  }

  // ─── Public API — Acquire ───────────────────────────────────────────────────

  /// Acquires an object from the pool.
  ///
  /// Returns an available object immediately, or `null` if the pool is
  /// exhausted **and** the configured [PoolOverflowStrategy] cannot
  /// provide one.
  ///
  /// **Time complexity:** O(1) amortised.
  ///
  /// **Side effects:**
  /// - Increments [PoolMetrics.totalAcquired].
  /// - Increments [PoolMetrics.activeCount].
  /// - Updates [PoolMetrics.peakActiveCount] if a new peak is reached.
  /// - If [T] implements [Poolable], calls [Poolable.onAcquire] on the
  ///   returned object.
  ///
  /// > Do **not** use the object after calling [release] — it may have
  /// > been given to another caller immediately.
  ///
  /// ## Example
  ///
  /// ```dart
  /// final p = pool.acquire();
  /// if (p == null) return; // pool exhausted
  /// p.init(x: 0, y: 0);
  /// // ... use p ...
  /// pool.release(p);
  /// ```
  T? acquire() {
    PoolEntry<T>? entry = _popFreeEntry();

    if (entry == null) {
      // Free list is empty — ask the strategy for help.
      _exhaustionCount++;
      entry = _strategy.onPoolExhausted(_entries, _factory);

      if (entry == null) {
        // Strategy couldn't help either — return null to caller.
        return null;
      }

      // Strategy may have created new entries and appended them to
      // _entries. Register any unregistered entries in the identity map.
      for (final e in _entries) {
        if (!_entryMap.containsKey(e.object)) {
          _entryMap[e.object] = e;
          _expansionCount++;
        }
      }
    }

    // ── Mark as in-use and update metadata ──────────────────────────────
    entry.inUse = true;
    entry.reuseCount++;
    entry.lastAcquiredAt = DateTime.now();

    _totalAcquired++;
    _activeCount++;
    if (_activeCount > _peakActiveCount) {
      _peakActiveCount = _activeCount;
    }

    // ── Poolable lifecycle hook ─────────────────────────────────────────
    if (entry.object is Poolable) {
      final poolable = entry.object as Poolable;

      if (_validateOnAcquire && !poolable.isValid) {
        // Object is stale — discard it and create a brand-new one.
        _removeEntry(entry);
        _activeCount--; // We un-counted above; new object is created below.

        final newObj = _factory();
        final newEntry = PoolEntry<T>(
          object: newObj,
          inUse: true,
          reuseCount: 1,
          lastAcquiredAt: DateTime.now(),
        );
        _entries.add(newEntry);
        _entryMap[newObj] = newEntry;
        _expansionCount++;
        _activeCount++;

        if (newObj is Poolable) (newObj as Poolable).onAcquire();
        return newObj;
      }

      // If this entry was forcibly reclaimed by ReplaceStrategy, the strategy
      // already called onRelease().  We must NOT call onAcquire() here because
      // that would immediately undo the cleanup that onRelease() performed,
      // making the release invisible to observers / test assertions.
      // For all other entries (fresh from free list) we call onAcquire() as usual.
      if (entry.wasReclaimed) {
        entry.wasReclaimed = false; // reset for the next reclaim cycle
      } else {
        poolable.onAcquire();
      }
    }

    return entry.object;
  }

  /// Acquires an object from the pool, throwing [PoolExhaustedException]
  /// instead of returning `null` when no object is available.
  ///
  /// Use this variant in code paths where pool exhaustion represents a
  /// **programming error** (e.g., you sized the pool exactly to peak load
  /// and exhaustion indicates a missing [release] call elsewhere).
  ///
  /// **Throws:** [PoolExhaustedException]
  ///
  /// ## Example
  ///
  /// ```dart
  /// // This pool is exactly sized — exhaustion is always a bug.
  /// final conn = connectionPool.acquireOrThrow();
  /// ```
  T acquireOrThrow() {
    final obj = acquire();
    if (obj == null) {
      throw PoolExhaustedException(
        poolType: T,
        poolSize: _entries.length,
        activeCount: _activeCount,
      );
    }
    return obj;
  }

  // ─── Public API — Release ───────────────────────────────────────────────────

  /// Returns [object] to the pool so it can be reused by future callers.
  ///
  /// **Time complexity:** O(1).
  ///
  /// **Throws:**
  /// - [PoolInvalidReleaseException] if [object] was not obtained from
  ///   this pool instance.
  /// - [PoolInvalidReleaseException] if [object] has already been
  ///   released (double-release detection).
  ///
  /// **Side effects:**
  /// - Decrements [PoolMetrics.activeCount].
  /// - Increments [PoolMetrics.totalReleased].
  /// - If [T] implements [Poolable] and [resetOnRelease] is `true`,
  ///   calls [Poolable.onRelease] on the object.
  ///
  /// > After calling [release], treat [object] as if it no longer exists.
  /// > Assigning `object = null` after release is strongly recommended.
  ///
  /// ## Example
  ///
  /// ```dart
  /// final p = pool.acquire()!;
  /// p.init(x: 5.0, y: 10.0);
  /// // ... use p ...
  /// pool.release(p);
  /// // p is now invalid — do not use it.
  /// ```
  void release(T object) {
    final entry = _entryMap[object];

    if (entry == null) {
      throw PoolInvalidReleaseException(
        'Object $object (type: $T) does not belong to this pool. '
        'Only release objects obtained via acquire() from this pool instance.',
      );
    }

    if (!entry.inUse) {
      throw PoolInvalidReleaseException(
        'Double-release detected: $object (type: $T) was already returned '
        'to the pool. This is a bug — check your acquire/release pairing.',
      );
    }

    // ── Poolable lifecycle hook ─────────────────────────────────────────
    if (_resetOnRelease && object is Poolable) {
      (object as Poolable).onRelease();
    }

    // ── Return to free list (LIFO — most-recently-released is next) ─────
    entry.inUse = false;
    entry.nextFree = _freeListHead;
    _freeListHead = entry;

    _totalReleased++;
    _activeCount--;
  }

  /// Releases [object] back to the pool if it is not `null`.
  ///
  /// Equivalent to:
  /// ```dart
  /// if (object != null) pool.release(object);
  /// ```
  ///
  /// Convenient in code where the result of [acquire] may be `null`.
  void releaseIfNotNull(T? object) {
    if (object != null) release(object);
  }

  // ─── Public API — Scoped Acquire (RAII) ─────────────────────────────────────

  /// Acquires an object, executes [action] with it, then **automatically
  /// releases** it — even if [action] throws an exception.
  ///
  /// This is the **recommended** way to use a pool because it guarantees
  /// that every acquire is paired with a release, preventing pool leaks.
  ///
  /// Returns the value returned by [action], or `null` if the pool was
  /// exhausted (and [action] was never called).
  ///
  /// **Throws:** Re-throws any exception raised by [action] (after
  /// releasing the object).
  ///
  /// ## Example
  ///
  /// ```dart
  /// final bounds = pool.use((particle) {
  ///   particle.init(x: 10.0, y: 20.0);
  ///   return particle.computeBoundingBox();
  /// });
  /// ```
  R? use<R>(R Function(T object) action) {
    final obj = acquire();
    if (obj == null) return null;
    try {
      return action(obj);
    } finally {
      release(obj);
    }
  }

  /// Async variant of [use].
  ///
  /// Acquires an object, awaits [action], then releases the object —
  /// even if the [Future] completes with an error.
  ///
  /// Returns the result of the awaited [action], or `null` if the pool
  /// was exhausted.
  ///
  /// ## Example
  ///
  /// ```dart
  /// final rows = await dbPool.useAsync((conn) async {
  ///   return conn.query('SELECT * FROM users WHERE active = 1');
  /// });
  /// ```
  Future<R?> useAsync<R>(Future<R> Function(T object) action) async {
    final obj = acquire();
    if (obj == null) return null;
    try {
      return await action(obj);
    } finally {
      release(obj);
    }
  }

  // ─── Public API — Lifecycle Management ──────────────────────────────────────

  /// Ensures the pool contains at least [count] objects in total.
  ///
  /// If the pool already has [count] or more objects, this is a **no-op**.
  /// If the pool has fewer, new objects are created via the factory and
  /// added to the free list.
  ///
  /// Call this during application startup or before a known burst of
  /// activity (e.g., level loading in a game) to front-load all
  /// allocations into a non-latency-sensitive moment.
  ///
  /// ## Example
  ///
  /// ```dart
  /// // During game level load — guarantee 500 particles are ready.
  /// particlePool.prewarm(500);
  /// ```
  void prewarm(int count) {
    assert(count >= 0, 'count must be >= 0');
    final needed = count - _entries.length;
    if (needed > 0) _preallocate(needed);
  }

  /// Removes all currently **available** (not-in-use) objects from the pool,
  /// freeing their memory.
  ///
  /// Objects that are currently checked out are **not** affected.
  /// After [drain], [availableCount] equals `0` and [size] equals
  /// [activeCount].
  ///
  /// Call [drain] after a peak activity period has ended and you want to
  /// reclaim memory (e.g., after a particle explosion dies down, or after
  /// a level ends).
  ///
  /// Future [acquire] calls will re-trigger the overflow strategy
  /// (typically creating new objects via [ExpandStrategy]).
  ///
  /// ## Example
  ///
  /// ```dart
  /// // After game level ends — free idle particle objects.
  /// particlePool.drain();
  /// ```
  void drain() {
    _entries.removeWhere((entry) {
      if (entry.inUse) return false;
      _entryMap.remove(entry.object);
      return true;
    });
    // Free list now contains dangling pointers — rebuild it.
    _rebuildFreeList();
  }

  /// Disposes this pool and releases all associated resources.
  ///
  /// If [T] implements [Poolable], calls [Poolable.onRelease] on every
  /// **in-use** object before disposal (to ensure proper cleanup).
  ///
  /// After [dispose] is called, the pool must not be used. Any further
  /// calls to [acquire], [release], or other methods will operate on
  /// empty internal structures (safe but meaningless).
  ///
  /// ## Example
  ///
  /// ```dart
  /// @override
  /// void dispose() {
  ///   particlePool.dispose(); // clean up before widget is destroyed
  ///   super.dispose();
  /// }
  /// ```
  void dispose() {
    // Give in-use Poolable objects a chance to clean up.
    for (final entry in _entries) {
      if (entry.inUse && entry.object is Poolable) {
        (entry.object as Poolable).onRelease();
      }
    }
    _entries.clear();
    _entryMap.clear();
    _freeListHead = null;
    _activeCount = 0;
  }

  // ─── Public API — Inspection ─────────────────────────────────────────────────

  /// An immutable snapshot of pool performance metrics.
  ///
  /// Cheap to access — all counters are maintained incrementally.
  PoolMetrics get metrics => PoolMetrics(
        totalAcquired: _totalAcquired,
        totalReleased: _totalReleased,
        exhaustionCount: _exhaustionCount,
        expansionCount: _expansionCount,
        activeCount: _activeCount,
        totalSize: _entries.length,
        peakActiveCount: _peakActiveCount,
        createdAt: _createdAt,
      );

  /// Total number of objects in the pool (in-use + available).
  int get size => _entries.length;

  /// Number of objects currently checked out by callers.
  int get activeCount => _activeCount;

  /// Number of objects currently available for acquisition.
  int get availableCount => _entries.length - _activeCount;

  /// Whether at least one object is immediately available.
  ///
  /// When `false`, the next [acquire] call will invoke the overflow strategy.
  bool get hasAvailable => _freeListHead != null;

  /// A read-only view of all currently active (in-use) objects.
  ///
  /// Iterates [_entries] — use sparingly; this is O(n).
  ///
  /// Intended for debugging and diagnostics, not hot-path use.
  @visibleForTesting
  Iterable<T> get activeObjects =>
      _entries.where((e) => e.inUse).map((e) => e.object);

  @override
  String toString() =>
      'ObjectPool<$T>(size: ${_entries.length}, active: $_activeCount, '
      'available: $availableCount)';

  // ─── Private Helpers ─────────────────────────────────────────────────────────

  /// Allocates [count] new objects via the factory and inserts them at the
  /// front of the free list (LIFO order for cache-friendliness).
  void _preallocate(int count) {
    for (var i = 0; i < count; i++) {
      final obj = _factory();
      final entry = PoolEntry<T>(object: obj);

      // Insert at head of free list.
      entry.nextFree = _freeListHead;
      _freeListHead = entry;

      _entries.add(entry);
      _entryMap[obj] = entry;
    }
  }

  /// Pops and returns the entry at the head of the free list, or `null`.
  PoolEntry<T>? _popFreeEntry() {
    final head = _freeListHead;
    if (head == null) return null;
    _freeListHead = head.nextFree;
    head.nextFree = null;
    return head;
  }

  /// Removes an entry from both [_entries] and [_entryMap].
  void _removeEntry(PoolEntry<T> entry) {
    _entries.remove(entry);
    _entryMap.remove(entry.object);
  }

  /// Rebuilds the free list from scratch by scanning [_entries].
  ///
  /// Called after [drain] invalidates the existing free-list pointers.
  /// O(n) but only invoked on infrequent lifecycle operations.
  void _rebuildFreeList() {
    _freeListHead = null;
    for (final entry in _entries) {
      if (!entry.inUse) {
        entry.nextFree = _freeListHead;
        _freeListHead = entry;
      }
    }
  }
}
