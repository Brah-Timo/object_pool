# Getting Started with `object_pool`

> A step-by-step guide for integrating the object pool into your Dart or Flutter project.

---

## Step 1 — Add the Dependency

```yaml
# pubspec.yaml
dependencies:
  object_pool: ^1.0.0
```

```bash
flutter pub get    # Flutter project
dart pub get       # Dart CLI / server project
```

---

## Step 2 — Identify Your Hot Objects

The pool is most beneficial for objects that are:

1. **Created and destroyed at high frequency** (hundreds per second or more).
2. **Short-lived** (live for only one frame, one request, or a brief period).
3. **Predictable peak concurrency** (you can estimate the max simultaneous count).

Common examples:
- Particle effects (bullets, sparks, explosions, smoke)
- Sound effect channels (limited simultaneous audio)
- Network connections (HTTP, WebSocket, database)
- Flutter animation objects (Tween, Matrix4, Rect)
- Event or message objects in high-frequency pipelines

---

## Step 3 — Implement `Poolable` (Recommended)

```dart
import 'package:object_pool/object_pool.dart';

class Bullet implements Poolable {
  // Mutable state
  double x = 0, y = 0;
  double speed = 0;
  int damage = 0;
  bool active = false;

  // Custom initialiser (called after acquire)
  void fire({
    required double x,
    required double y,
    required double speed,
    required int damage,
  }) {
    this.x = x;
    this.y = y;
    this.speed = speed;
    this.damage = damage;
  }

  // ── Poolable implementation ──────────────────────────────────────────────

  @override
  void onAcquire() {
    // Mark as active when taken from pool
    active = true;
  }

  @override
  void onRelease() {
    // ⚠ CRITICAL: Reset ALL state here.
    // After this, the object must look like it was just constructed.
    x = 0; y = 0; speed = 0; damage = 0; active = false;
  }

  @override
  bool get isValid => true; // Bullets are always reusable
}
```

**Why implement `Poolable`?**

Without `Poolable`, you must remember to reset state manually before each use.
With `Poolable`, the pool calls `onRelease` automatically, guaranteeing
every reuse starts with a clean object.

---

## Step 4 — Create the Pool

```dart
// Create once, typically as a static field or service locator entry.
final bulletPool = ObjectPool<Bullet>(
  factory: Bullet.new,   // how to create new instances
  initialSize: 100,      // pre-allocate 100 bullets at startup
  maxSize: 500,          // allow up to 500 in extreme cases
  // strategy defaults to ExpandStrategy(maxSize: 500)
);
```

**Sizing Guidelines:**

| `initialSize` | Set to: |
|---|---|
| Too low | Pool expands during gameplay → brief allocation spikes |
| Just right | `metrics.peakActiveCount` × 1.25 (25% headroom) |
| Too high | Wasted memory, longer startup time |

**Pro tip:** Start with a guess, run your app, check `pool.metrics.peakActiveCount`,
then set `initialSize` accordingly.

---

## Step 5 — Prewarm Before Peak Activity

```dart
// During loading screen, level start, or app initialization:
bulletPool.prewarm(500); // make sure 500 bullets are ready RIGHT NOW
```

This front-loads all memory allocation into a non-latency-sensitive moment
(loading screen) so no allocations happen during gameplay.

---

## Step 6 — Acquire and Release

### Option A: Manual (be careful not to forget release!)

```dart
void shoot(double x, double y) {
  final bullet = bulletPool.acquire();
  if (bullet == null) return; // pool exhausted — skip this bullet

  bullet.fire(x: x, y: y, speed: 20.0, damage: 10);
  activeBullets.add(bullet);
}

void update() {
  activeBullets.removeWhere((b) {
    b.x += b.speed;
    if (b.x > screenWidth) {
      bulletPool.release(b); // ← always release when done!
      return true;
    }
    return false;
  });
}
```

### Option B: Scoped `use()` — RECOMMENDED for non-persistent objects

```dart
// Object is automatically released after the block — even on exception
bulletPool.use((b) {
  b.fire(x: 100, y: 200, speed: 15.0, damage: 5);
  physics.simulate(b);
}); // ← released here, always
```

### Option C: Async `useAsync()` — for async operations

```dart
await connectionPool.useAsync((conn) async {
  final rows = await conn.query('SELECT * FROM events');
  processRows(rows);
}); // ← released after future completes (or throws)
```

---

## Step 7 — Monitor and Tune

```dart
// Log metrics periodically (e.g., every 60 frames or every 5 seconds)
void logPoolHealth() {
  final m = bulletPool.metrics;

  // 🟢 Healthy: utilization < 85%, hitRate > 95%
  if (m.utilizationRate > 0.85) {
    print('⚠ Pool ${(m.utilizationRate * 100).toStringAsFixed(0)}% full — '
          'consider increasing maxSize');
  }
  if (m.hitRate < 0.95) {
    print('⚠ Pool hit rate ${(m.hitRate * 100).toStringAsFixed(0)}% — '
          'consider increasing initialSize');
  }
  if (m.exhaustionCount > 0) {
    print('⚠ ${m.exhaustionCount} requests dropped — pool too small or '
          'objects not being released');
  }

  print('Pool: ${m.activeCount}/${m.totalSize} active, '
        '${m.acquiresPerSecond.toStringAsFixed(0)} acq/sec');
}
```

---

## Step 8 — Dispose When Done

Always dispose the pool when the owning object is destroyed:

```dart
class GameLevel {
  final bulletPool = ObjectPool<Bullet>(
    factory: Bullet.new,
    initialSize: 200,
  );

  // ... game logic ...

  void dispose() {
    bulletPool.dispose(); // releases all pre-allocated objects to GC
  }
}

// In Flutter widget:
@override
void dispose() {
  bulletPool.dispose();
  super.dispose();
}
```

---

## Common Pitfalls

### 1. Using an object after releasing it

```dart
// ❌ Bug: obj might be in use by another caller after release
final obj = pool.acquire()!;
pool.release(obj);
obj.x = 10; // undefined behavior!

// ✅ Fix: use scoped pattern, or null the reference
pool.use((obj) { obj.x = 10; }); // safest
// or:
final obj = pool.acquire()!;
obj.x = 10;
pool.release(obj);
// obj = null; // recommended to prevent accidental use
```

### 2. Not releasing inside error handlers

```dart
// ❌ If doWork() throws, obj is leaked — never returned to pool
final obj = pool.acquire()!;
doWork(obj); // throws Exception
pool.release(obj); // never reached!

// ✅ Fix: use try/finally or pool.use()
pool.use((obj) => doWork(obj));    // cleanest
// or:
final obj = pool.acquire()!;
try {
  doWork(obj);
} finally {
  pool.release(obj); // always runs
}
```

### 3. Holding references across async gaps

```dart
// ❌ Dangerous: 'obj' might be released by another path while you await
final obj = pool.acquire()!;
await Future.delayed(duration);
obj.doSomething(); // is obj still yours? maybe not!

// ✅ Fix: use useAsync() — the object is held for the full duration
await pool.useAsync((obj) async {
  await Future.delayed(duration);
  obj.doSomething(); // safe — obj is exclusively yours until this returns
});
```

---

## Next Steps

- See `example/particle_system_example.dart` for a full game-loop demo.
- See `example/connection_pool_example.dart` for a database connection pool.
- Run benchmarks: `dart run benchmark/gc_pressure_benchmark.dart`
- Read the full API at [pub.dev/documentation/object_pool](https://pub.dev/documentation/object_pool/latest/).
