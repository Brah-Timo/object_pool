# Overflow Strategies — object_pool

What happens when your pool runs out of objects.

---

## Overview

Every `ObjectPool` has an **overflow strategy** that determines what `acquire()` does when all objects are currently checked out (pool exhausted).

There are three built-in strategies:

| Strategy | Behaviour | Memory | Use case |
|----------|-----------|--------|----------|
| `ExpandStrategy` | Grows the pool | Unbounded (or capped) | General purpose — default |
| `DiscardStrategy` | Returns `null` | Fixed | Request dropping is acceptable |
| `ReplaceStrategy` | Reclaims oldest in-use | Fixed | "Newest wins" systems (audio, particles) |

---

## `ExpandStrategy`

### Behaviour

When exhausted, `ExpandStrategy` creates `growthIncrement` new objects via the factory and appends them to the pool. One of the new objects is returned to the caller immediately.

```
Before: pool=[A, B, C] all in-use, maxSize=null
acquire() → creates D
After:   pool=[A, B, C, D]   D is returned to caller
```

### Configuration

```dart
final pool = ObjectPool<Connection>(
  factory: () => Connection(),
  initialSize: 10,
  strategy: ExpandStrategy(
    maxSize: 100,         // cap; null = unlimited
    growthIncrement: 5,   // add 5 at a time (reduces allocation frequency)
  ),
);
```

### When `maxSize` Is Reached

Returns `null`. Your code must handle this:

```dart
final conn = pool.acquire();
if (conn == null) {
  // Pool at capacity — queue the request or throw
  throw PoolExhaustedException(...);
}
```

### Default Strategy

`ExpandStrategy` is the default when you don't pass a `strategy`:

```dart
// These are equivalent:
ObjectPool<T>(factory: f, maxSize: 50)
ObjectPool<T>(factory: f, strategy: ExpandStrategy(maxSize: 50))
```

---

## `DiscardStrategy`

### Behaviour

When exhausted, returns `null` immediately. Pool size never grows.

```
Before: pool=[A, B] all in-use, maxSize=2
acquire() → null   (request is dropped)
After:   pool=[A, B]   (unchanged)
```

### Use Cases

- **Sound effects** — better to silently drop a sound effect than allocate unboundedly.
- **Rate limiting** — drop excess requests when a maximum concurrency is reached.
- **Fixed-resource systems** — `initialSize` represents a hard physical limit.

### Configuration

```dart
final pool = ObjectPool<SoundChannel>(
  factory: () => SoundChannel(),
  initialSize: 32,
  strategy: const DiscardStrategy(),
);
```

### Handling Null

```dart
void playSoundEffect(String asset) {
  final channel = pool.acquire();
  if (channel == null) return; // silently skip this sound
  channel.play(asset);
}
```

### Metrics

`pool.metrics.exhaustionCount` counts the number of times the pool was exhausted. Useful for diagnosing whether your pool is appropriately sized.

---

## `ReplaceStrategy`

### Behaviour

When exhausted, scans all in-use entries to find the one that has been checked out the **longest** (smallest `lastAcquiredAt` timestamp). That entry is forcibly reclaimed:

1. `onRelease()` is called on the reclaimed object (if it implements `Poolable`).
2. The entry is marked available.
3. It is immediately re-acquired for the new caller.

```
Before: pool=[A(t=0), B(t=2), C(t=4)] all in-use
acquire() → A is oldest → reclaimed
After:   A is returned to new caller; original A-caller's reference is stale
```

### Configuration

```dart
final soundPool = ObjectPool<SoundChannel>(
  factory: () => SoundChannel(),
  initialSize: 32,
  maxSize: 32,
  strategy: const ReplaceStrategy(),
);
```

### Never Returns Null

For a non-empty pool, `ReplaceStrategy` always succeeds.

```dart
// With ReplaceStrategy, null is never returned (pool has objects)
final channel = soundPool.acquire()!; // Safe to force-unwrap
```

### Use Cases

**✅ Good fits:**

- **Sound effect channels** — oldest sound is usually the least audible; safe to interrupt.
- **Particle effects** — oldest particles are nearly invisible; reclaiming them is acceptable.
- **Screen decorations** — "newest = most important" policy.
- **Animation tween objects** — older animations lower priority than new user interactions.

**❌ Poor fits:**

- **Database connections** — an in-flight query being forcibly reclaimed corrupts the request.
- **File handles** — forcibly reclaiming an open handle can corrupt the file.
- Any system where in-flight operations **must not be interrupted**.

### ⚠️ Stale Reference Warning

The original caller that checked out the reclaimed object **still holds a reference to it**. After reclaim:

```dart
final channelA = pool.acquire()!; // t=0
channelA.play('explosion.wav');

// ... pool fills up ...

final channelB = pool.acquire()!; // ReplaceStrategy reclaims channelA
// channelB == channelA (same object reference!)

// channelA.isPlaying is now false — it was reset by onRelease
// Any use of channelA here operates on a shared, re-used object
```

**Safe patterns:**

1. **Set a stale flag** — give your object a `generation` counter or `isActive` flag. Check it before using the object across `await` points.

   ```dart
   class SoundChannel implements Poolable {
     int generation = 0;

     @override void onAcquire() => generation++;
     @override void onRelease() {}  // generation stays, so callers can detect reclaim
   }

   final ch = pool.acquire()!;
   final gen = ch.generation;
   await Future.delayed(duration);
   if (ch.generation != gen) return; // was reclaimed — abort
   ```

2. **Use `pool.use()`** — holds the object for the duration of the callback, preventing concurrent reclaim within a single isolate.

3. **Short-duration holds only** — use `ReplaceStrategy` only for objects held for a single synchronous frame or a very short async gap.

---

## Custom Strategy

Implement `PoolOverflowStrategy<T>` to define custom behaviour:

```dart
class PriorityReplaceStrategy<T> implements PoolOverflowStrategy<T> {
  const PriorityReplaceStrategy();

  @override
  PoolEntry<T>? onPoolExhausted(
    List<PoolEntry<T>> allEntries,
    T Function() factory,
  ) {
    // Find the lowest-priority in-use entry
    PoolEntry<T>? lowestPriority;
    for (final entry in allEntries) {
      if (!entry.inUse) continue;
      if (lowestPriority == null ||
          _priority(entry) < _priority(lowestPriority)) {
        lowestPriority = entry;
      }
    }
    if (lowestPriority == null) return null;

    if (lowestPriority.object is Poolable) {
      (lowestPriority.object as Poolable).onRelease();
    }
    lowestPriority.inUse = false;
    lowestPriority.wasReclaimed = true;
    return lowestPriority;
  }

  int _priority(PoolEntry<T> entry) => /* your priority logic */ 0;
}
```

### Strategy Contract

Your `onPoolExhausted` implementation must:

- Return an entry from `allEntries` (possibly with `inUse` set to `false`).
- Return `null` if no object can be provided.
- **Not** set `inUse = true` — `ObjectPool.acquire()` does this.
- Optionally call `factory()` to create new objects and append them to `allEntries`.
- Set `wasReclaimed = true` on forcibly reclaimed entries so `acquire()` skips `onAcquire()`.
