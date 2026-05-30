# Performance Guide — object_pool

How to size, tune, and measure your object pool.

---

## Why Object Pools Improve Performance

Dart's garbage collector works by periodically scanning the heap for unreachable objects. Short-lived objects — created in one frame and discarded in the next — create **GC pressure**: the GC must visit, mark, and collect them frequently, causing brief pauses that manifest as "jank" in Flutter UIs.

Object pools eliminate this by keeping objects alive in the **Old Generation** (tenured heap). Once pre-allocated, pool objects are never collected and never trigger minor GC runs. The per-frame cost of `acquire()` + `release()` is a single linked-list pointer swap — O(1) with no heap allocation.

```
Without pool: 1000 objects/frame × 60fps = 60,000 heap allocations/sec
              → GC pauses every few seconds (visible jank)

With pool:    1000 acquire() calls/frame  ← no heap allocation
              + 1000 release() calls/frame ← no heap deallocation
              → GC never runs for pooled objects
```

---

## Sizing the Pool

### Step 1 — Start with a Guess

Set `initialSize` to a rough estimate of peak concurrency:

```dart
final pool = ObjectPool<Bullet>(
  factory: Bullet.new,
  initialSize: 100,  // rough guess: 100 simultaneous bullets
);
```

### Step 2 — Measure with `PoolMetrics`

After running your app under real load, check:

```dart
final m = pool.metrics;
print('Peak active: ${m.peakActiveCount}');
print('Expansions:  ${m.expansionCount}');
print('Utilization: ${(m.utilizationRate * 100).toStringAsFixed(1)}%');
print('Hit rate:    ${(m.hitRate * 100).toStringAsFixed(1)}%');
```

### Step 3 — Tune

| Metric | What it means | Action |
|--------|--------------|--------|
| `peakActiveCount` high | Pool was close to (or over) capacity | Increase `initialSize` to `peakActiveCount × 1.25` |
| `expansionCount` > 0 | Pool grew during use | Set `initialSize ≥ peakActiveCount` |
| `exhaustionCount` > 0 | Strategy was invoked | Check strategy choice; consider larger pool |
| `utilizationRate` < 10% | Pool is mostly idle | Reduce `initialSize` to save memory |
| `hitRate` < 95% | Many misses | Increase `initialSize` or switch strategy |

### Rule of Thumb

```
Ideal initialSize = peakActiveCount × 1.25
```

The 25% headroom ensures the pool stays in "fast path" (free list pop) even during burst periods without triggering expansion.

---

## Prewarm Before Peak Activity

Use `prewarm(n)` to front-load all allocations into a non-latency-sensitive moment:

```dart
// During app startup or level loading screen:
void onLevelLoaded() {
  bulletPool.prewarm(500);   // allocate up-front
  particlePool.prewarm(1000);
  // Now all 1500 objects are in Old Generation — GC-invisible
}
```

`prewarm` is idempotent — if the pool already has enough objects, it's a no-op.

---

## Pool Sizing for Common Scenarios

### Game Particles

```dart
// 60fps, ~200 particles per frame, lifetime ~0.5s
// Peak concurrency = 200 × 0.5 × 60 = ~6000
final particlePool = ObjectPool<Particle>(
  factory: Particle.new,
  initialSize: 6000,
  maxSize: 8000,  // 33% headroom
);
```

### Sound Effect Channels

```dart
// Most audio engines support ≤ 32 simultaneous channels
final soundPool = ObjectPool<SoundChannel>(
  factory: SoundChannel.new,
  initialSize: 32,
  maxSize: 32,
  strategy: const ReplaceStrategy(), // oldest sound gets recycled
);
```

### HTTP Connection Pool

```dart
// Tune to expected concurrent request count
final connectionPool = ObjectPool<HttpConnection>(
  factory: () => HttpConnection(baseUrl: 'https://api.example.com'),
  initialSize: 5,
  strategy: ExpandStrategy(maxSize: 20),
  validateOnAcquire: true, // check connection is still alive
);
```

---

## Memory Considerations

### Object Size

Each pool entry uses: `object size + 3 pointers (nextFree, entry.object, _entryMap entry) + 2 booleans + DateTime + int`.

For small objects (< 100 bytes), the overhead is significant but usually acceptable. For large objects, the amortised overhead is negligible.

### Draining

After a burst of activity, call `drain()` to return idle objects to the GC:

```dart
// After game level ends
void onLevelEnd() {
  particlePool.drain(); // free idle particles back to GC
}
```

Drain is O(n) where n = pool size. Call it only when activity has measurably decreased, not on every frame.

---

## Benchmarking

Run the included benchmarks:

```bash
# Measure pool vs new allocation
dart run benchmark/pool_vs_new_benchmark.dart

# Measure GC pressure reduction
dart run benchmark/gc_pressure_benchmark.dart
```

Expected results (approximate, depends on hardware):

```
pool.acquire()   ~  10 ns  (O(1) pointer swap)
pool.release()   ~  10 ns  (O(1) push to free list)
new Object()     ~ 100 ns  (heap allocation, may trigger GC)
```

---

## Threading and Isolates

Object pools are **single-isolate safe**. Dart's concurrency model (cooperative multitasking within an isolate) means that async `await` points are the only places where another "task" can run. There is no true parallelism within a single isolate.

- ✅ Safe: all `async/await` code within one isolate
- ❌ Not supported: sharing a pool across isolates (Dart objects can't be shared anyway)

For multi-isolate workloads, create **one pool per isolate**.
