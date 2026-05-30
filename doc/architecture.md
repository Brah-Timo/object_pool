# Architecture — object_pool

Internal design and data structures.

---

## Core Data Structure: Embedded Free List

The pool uses an **intrusive singly-linked list** (also called an embedded free list) to achieve O(1) acquire and release without allocating any auxiliary nodes.

```
_entries (List):  [Entry0] [Entry1] [Entry2] [Entry3]
                   inUse:T  inUse:F  inUse:T  inUse:F
                            │                  │
_freeListHead ──────────────┘                  │
                   Entry1.nextFree ─────────────┘
                   Entry3.nextFree = null
```

### `acquire()` — O(1)

```dart
// 1. Pop head of free list
final entry = _freeListHead;
_freeListHead = entry.nextFree;
entry.nextFree = null;

// 2. Mark in-use, update metadata
entry.inUse = true;
entry.lastAcquiredAt = DateTime.now();

// 3. Call lifecycle hook
if (entry.object is Poolable) (entry.object as Poolable).onAcquire();

return entry.object;
```

### `release()` — O(1)

```dart
// 1. Look up entry via identity map
final entry = _entryMap[object]; // HashMap.identity() → O(1)

// 2. Call lifecycle hook
if (object is Poolable) (object as Poolable).onRelease();

// 3. Push to head of free list
entry.inUse = false;
entry.nextFree = _freeListHead;
_freeListHead = entry;
```

---

## Identity Map

Each pooled object is tracked in a `HashMap.identity()`:

```dart
final Map<T, PoolEntry<T>> _entryMap = HashMap.identity();
```

Using **identity equality** (reference equality + `identityHashCode`) is critical because:

1. It avoids calling user-defined `==` / `hashCode` on `T`.
2. It guarantees O(1) lookup regardless of how `T` defines equality.
3. It correctly handles `T` types that override `==` (e.g., value objects).

---

## File Structure

```
lib/
├── object_pool.dart                 ← barrel export
└── src/
    ├── object_pool_base.dart        ← ObjectPool<T> main class
    ├── pool_entry.dart              ← PoolEntry<T> (internal node)
    ├── pool_metrics.dart            ← PoolMetrics (statistics snapshot)
    ├── pool_strategy.dart           ← PoolOverflowStrategy<T> interface
    ├── poolable.dart                ← Poolable interface
    ├── exceptions/
    │   ├── pool_exhausted_exception.dart
    │   └── pool_invalid_release_exception.dart
    └── strategies/
        ├── expand_strategy.dart     ← ExpandStrategy (default)
        ├── discard_strategy.dart    ← DiscardStrategy
        └── replace_strategy.dart   ← ReplaceStrategy
```

---

## `PoolEntry<T>` Fields

```dart
final class PoolEntry<T> {
  final T object;         // the pooled object (reference never changes)
  bool inUse;             // checked out vs. available
  DateTime? lastAcquiredAt;  // for ReplaceStrategy oldest-detection
  int reuseCount;         // how many times this entry has been acquired
  PoolEntry<T>? nextFree; // intrusive free-list link (null when inUse=true)
  bool wasReclaimed;      // set by ReplaceStrategy; tells acquire() to skip onAcquire
}
```

`object` is `final` — the reference never changes after construction. This is what keeps the pooled object in Dart's Old Generation: a stable reference means the GC never needs to move or collect it.

---

## `wasReclaimed` Flag

When `ReplaceStrategy` forcibly reclaims an in-use entry, it:

1. Calls `onRelease()` on the object.
2. Sets `entry.inUse = false`.
3. Sets `entry.wasReclaimed = true`.

Back in `acquire()`, after marking `inUse = true` again, the lifecycle section checks:

```dart
if (entry.wasReclaimed) {
  entry.wasReclaimed = false; // reset for next cycle
  // Skip onAcquire() — onRelease() was already called by the strategy.
  // Calling onAcquire() here would undo the cleanup that onRelease() performed.
} else {
  poolable.onAcquire();
}
```

This ensures the caller can observe the `onRelease` state (e.g., a `cleaned = true` flag) immediately after acquiring the reclaimed object.

---

## Strategy Interface

```dart
abstract interface class PoolOverflowStrategy<T> {
  PoolEntry<T>? onPoolExhausted(
    List<PoolEntry<T>> allEntries,
    T Function() factory,
  );
}
```

`allEntries` is the pool's live internal list — strategies can:
- Return an existing entry (after marking it available).
- Create new entries via `factory()`, append them to `allEntries`, and return one.
- Return `null` (no object available).

`ObjectPool.acquire()` processes whatever the strategy returns:
- Registers any new entries in `_entryMap`.
- Sets `entry.inUse = true`, updates metadata.
- Calls `onAcquire()` (unless `wasReclaimed` is set).

---

## Metrics Design

All metrics counters are maintained **incrementally** (no scanning needed):

```dart
int _totalAcquired;   // ++ in acquire()
int _totalReleased;   // ++ in release()
int _exhaustionCount; // ++ at start of overflow path in acquire()
int _expansionCount;  // ++ when new entries are registered from strategy
int _activeCount;     // ++ in acquire(), -- in release()
int _peakActiveCount; // updated in acquire() if activeCount > current peak
```

`pool.metrics` copies these atomically (single-isolate, so there's no concurrency concern) into an immutable `PoolMetrics` value object.

---

## Memory Layout

```
ObjectPool<Particle> in memory (initialSize=3):

  [ObjectPool]
    _factory ──────────────► () => Particle()
    _entries ──────────────► List<PoolEntry<Particle>> [3]
    _entryMap ─────────────► HashMap<Particle, PoolEntry<Particle>> {3}
    _freeListHead ─────────► PoolEntry(p3)
    _activeCount = 0

  List _entries:
    [0] PoolEntry{ object: p1, inUse:false, nextFree:→null }
    [1] PoolEntry{ object: p2, inUse:false, nextFree:→[0]  }
    [2] PoolEntry{ object: p3, inUse:false, nextFree:→[1]  }

  _freeListHead → [2] → [1] → [0] → null
```

After two acquires (LIFO — most-recently-added is first out):

```
  _freeListHead → [0] → null
  _activeCount = 2  (p3 and p2 are with callers)
  [1] PoolEntry{ object: p2, inUse:true, nextFree:null }
  [2] PoolEntry{ object: p3, inUse:true, nextFree:null }
```
