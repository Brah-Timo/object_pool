import 'package:meta/meta.dart';

/// Internal wrapper that associates a pooled object with its pool metadata.
///
/// This class is **not exported** and is an implementation detail of
/// [ObjectPool]. End users interact only with the unwrapped `T` objects.
///
/// ## Free-List Design
///
/// Available (not-in-use) entries are linked together as a singly-linked
/// list via the [nextFree] pointer. This technique—sometimes called an
/// "embedded free list" or "intrusive linked list"—achieves O(1) for both
/// acquire and release without allocating any additional list nodes.
///
/// When [inUse] is `true`, [nextFree] is `null` and meaningless.
/// When [inUse] is `false`, [nextFree] points to the next available entry
/// (or is `null` if this is the tail of the free list).
///
/// ## Why `final class`?
///
/// Dart 3 `final class` prevents external subclassing, ensuring that the
/// internal invariants of the pool cannot be broken by code outside this
/// library.
@internal
final class PoolEntry<T> {
  /// The actual object being pooled.
  ///
  /// This reference is set at construction time and **never changed**.
  /// The object itself is mutated by callers, but the reference stays
  /// stable — this is what keeps it in the GC's Old Generation.
  final T object;

  /// Whether this entry is currently checked out (in use by a caller).
  ///
  /// - `false` → entry is in the free list and available.
  /// - `true`  → entry is with a caller; must not be re-acquired.
  bool inUse;

  /// Wall-clock time when this entry was most recently acquired.
  ///
  /// Used by [ReplaceStrategy] to identify the stalest in-use entry.
  /// `null` until the first acquisition.
  DateTime? lastAcquiredAt;

  /// How many times this entry has been handed out to callers.
  ///
  /// Useful for debugging (e.g., finding entries that are never released)
  /// and for [PoolMetrics] heat-map diagnostics.
  int reuseCount;

  /// Intrusive free-list pointer.
  ///
  /// When [inUse] is `false`, this points to the next free entry, forming
  /// a singly-linked list that [ObjectPool] can pop from in O(1).
  /// The head of this list is stored in [ObjectPool._freeListHead].
  PoolEntry<T>? nextFree;

  /// Set to `true` by [ReplaceStrategy] when this entry has been forcibly
  /// reclaimed. [ObjectPool.acquire] checks this flag to skip the normal
  /// [Poolable.onAcquire] call (the entry was already released via
  /// [Poolable.onRelease] by the strategy).
  bool wasReclaimed = false;

  /// Creates a new pool entry wrapping [object].
  PoolEntry({
    required this.object,
    this.inUse = false,
    this.reuseCount = 0,
    this.nextFree,
    this.lastAcquiredAt,
  });

  @override
  String toString() =>
      'PoolEntry<$T>(inUse: $inUse, reuseCount: $reuseCount, '
      'lastAcquiredAt: $lastAcquiredAt)';
}
