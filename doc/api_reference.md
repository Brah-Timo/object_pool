# API Reference — object_pool

Complete reference for every public class and method.

---

## `ObjectPool<T>`

The main class. Generic over the pooled type `T`.

### Constructor

```dart
ObjectPool<T>({
  required T Function() factory,
  int initialSize = 10,
  int? maxSize,
  PoolOverflowStrategy<T>? strategy,
  bool validateOnAcquire = false,
  bool resetOnRelease = true,
})
```

| Parameter | Default | Description |
|-----------|---------|-------------|
| `factory` | — | Creates new `T` instances. Called `initialSize` times at construction and during pool expansion. |
| `initialSize` | `10` | Number of objects pre-allocated immediately. Set to expected peak concurrency. |
| `maxSize` | `null` (unlimited) | Hard upper bound. Passed to the default `ExpandStrategy`. Ignored when a custom `strategy` is supplied. |
| `strategy` | `ExpandStrategy(maxSize: maxSize)` | Overflow strategy invoked when all objects are checked out. |
| `validateOnAcquire` | `false` | When `true` and `T` implements `Poolable`, calls `isValid` before returning each object. Stale objects are replaced. |
| `resetOnRelease` | `true` | When `true` and `T` implements `Poolable`, calls `onRelease` automatically on every `release`. |

---

### Acquire

#### `T? acquire()`

Returns an available object, or `null` if the pool is exhausted and the strategy cannot provide one.

**Time complexity:** O(1) amortised.

```dart
final bullet = pool.acquire();
if (bullet == null) return; // pool exhausted
bullet.fire(x: 10, y: 20);
```

#### `T acquireOrThrow()`

Like `acquire()` but throws `PoolExhaustedException` instead of returning `null`.

```dart
final conn = connectionPool.acquireOrThrow();
```

---

### Release

#### `void release(T object)`

Returns `object` to the pool for reuse.

**Throws:**
- `PoolInvalidReleaseException` — if `object` doesn't belong to this pool.
- `PoolInvalidReleaseException` — double-release detected.

```dart
pool.release(bullet);
// Do not use bullet after this call.
```

#### `void releaseIfNotNull(T? object)`

Releases `object` only if it is non-null. No-op for `null`.

---

### Scoped Acquire (RAII)

#### `R? use<R>(R Function(T) action)`

Acquires an object, calls `action(obj)`, then **automatically releases** it — even if `action` throws.

```dart
pool.use((particle) {
  particle.init(x: 10, y: 20);
  render(particle);
}); // released here
```

#### `Future<R?> useAsync<R>(Future<R> Function(T) action)`

Async variant of `use`. Holds the object for the duration of the async operation.

```dart
await connectionPool.useAsync((conn) async {
  final rows = await conn.query('SELECT * FROM events');
  return rows;
});
```

---

### Lifecycle Management

#### `void prewarm(int count)`

Ensures at least `count` objects exist in the pool. Allocates new ones via `factory` if needed.

```dart
// Pre-warm before a known activity burst
bulletPool.prewarm(500);
```

#### `void drain()`

Removes all currently **available** (not-in-use) objects from the pool, freeing memory. Objects that are checked out are not affected. After `drain`, `availableCount == 0`.

```dart
// After a level ends — free idle particle objects
particlePool.drain();
```

#### `void dispose()`

Disposes the pool. Calls `onRelease` on every in-use `Poolable` object before clearing internal state. The pool must not be used after `dispose`.

```dart
@override
void dispose() {
  pool.dispose();
  super.dispose();
}
```

---

### Inspection

| Property | Type | Description |
|----------|------|-------------|
| `size` | `int` | Total objects in pool (in-use + available) |
| `activeCount` | `int` | Objects currently checked out |
| `availableCount` | `int` | Objects ready for immediate acquisition |
| `hasAvailable` | `bool` | `true` if at least one object is available |
| `metrics` | `PoolMetrics` | Snapshot of performance statistics |
| `activeObjects` | `Iterable<T>` | Currently in-use objects (for diagnostics) |

---

## `Poolable`

Interface for objects that participate in pool lifecycle.

```dart
abstract interface class Poolable {
  /// Called just before the object is handed to a new caller via [acquire].
  void onAcquire();

  /// Called just after the object is returned to the pool via [release].
  /// Also called by strategies that forcibly reclaim the object.
  void onRelease();

  /// Returns `false` if this object has become stale and should be discarded.
  /// Only consulted when [validateOnAcquire] is `true`.
  bool get isValid;
}
```

**Implementing `Poolable` is optional** but strongly recommended:

```dart
class Particle implements Poolable {
  double x = 0, y = 0;
  double lifetime = 0;
  bool active = false;

  @override
  void onAcquire() {
    active = true;
  }

  @override
  void onRelease() {
    // CRITICAL: reset all mutable state
    x = 0; y = 0; lifetime = 0; active = false;
  }

  @override
  bool get isValid => true;
}
```

---

## `PoolMetrics`

Immutable snapshot of pool performance statistics. Access via `pool.metrics`.

| Property | Type | Description |
|----------|------|-------------|
| `totalAcquired` | `int` | Total `acquire()` calls that returned an object |
| `totalReleased` | `int` | Total `release()` calls |
| `exhaustionCount` | `int` | Times pool was exhausted (strategy was invoked) |
| `expansionCount` | `int` | Times `ExpandStrategy` grew the pool |
| `activeCount` | `int` | Current in-use count |
| `totalSize` | `int` | Current total pool size |
| `peakActiveCount` | `int` | Highest `activeCount` ever recorded |
| `utilizationRate` | `double` | `activeCount / totalSize` (0.0–1.0) |
| `hitRate` | `double` | `(totalAcquired - exhaustionCount) / totalAcquired` |
| `acquiresPerSecond` | `double` | Average acquisition rate since pool creation |
| `createdAt` | `DateTime` | When the pool was created |

---

## Overflow Strategies

### `ExpandStrategy`

**Default strategy.** Grows the pool by creating new objects when exhausted.

```dart
ExpandStrategy({
  int? maxSize,         // null = unlimited
  int growthIncrement = 1,  // objects to add per expansion
})
```

- Returns `null` when `maxSize` is reached.
- Each expansion appends `growthIncrement` new objects to the pool.

### `DiscardStrategy`

Returns `null` when the pool is exhausted. Pool size never grows.

```dart
const DiscardStrategy()
```

Use when you prefer to drop requests rather than grow memory.

### `ReplaceStrategy`

Forcibly reclaims the **oldest in-use object** when the pool is exhausted. Never returns `null` for a non-empty pool.

```dart
const ReplaceStrategy()
```

If `T` implements `Poolable`, `onRelease()` is called on the reclaimed object before it is handed to the new caller.

> ⚠️ The original caller still holds a reference to the reclaimed object — that reference becomes stale. See `doc/strategies.md` for safe usage patterns.

---

## Exceptions

| Class | Thrown when |
|-------|------------|
| `PoolExhaustedException` | `acquireOrThrow()` and pool is exhausted |
| `PoolInvalidReleaseException` | Releasing an object that doesn't belong to this pool, or double-releasing |
