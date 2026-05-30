# Testing — object_pool

How to write tests for code that uses `object_pool`.

---

## Setup

Add the test dependency:

```yaml
dev_dependencies:
  test: ^1.24.0
```

```bash
dart pub get
dart test
```

---

## Testing Pool Behaviour

### Basic Acquire / Release

```dart
import 'package:test/test.dart';
import 'package:object_pool/object_pool.dart';

class Counter {
  int value = 0;
}

void main() {
  test('pool returns pre-allocated object', () {
    final pool = ObjectPool<Counter>(
      factory: Counter.new,
      initialSize: 3,
    );

    final c = pool.acquire();
    expect(c, isNotNull);
    expect(pool.activeCount, equals(1));
    expect(pool.availableCount, equals(2));

    pool.release(c!);
    expect(pool.activeCount, equals(0));
    expect(pool.availableCount, equals(3));
    pool.dispose();
  });

  test('acquire returns null when DiscardStrategy pool is exhausted', () {
    final pool = ObjectPool<Counter>(
      factory: Counter.new,
      initialSize: 2,
      strategy: const DiscardStrategy(),
    );

    pool.acquire();
    pool.acquire();
    expect(pool.acquire(), isNull); // pool exhausted
    pool.dispose();
  });
}
```

---

## Testing `Poolable` Lifecycle

```dart
class Resettable implements Poolable {
  bool acquired = false;
  bool released = false;

  @override void onAcquire() => acquired = true;
  @override void onRelease() { released = true; acquired = false; }
  @override bool get isValid => true;
}

test('onAcquire is called when object is checked out', () {
  final pool = ObjectPool<Resettable>(
    factory: Resettable.new,
    initialSize: 1,
  );

  final obj = pool.acquire()!;
  expect(obj.acquired, isTrue);

  pool.release(obj);
  expect(obj.released, isTrue);
  expect(obj.acquired, isFalse);
  pool.dispose();
});
```

---

## Testing `ReplaceStrategy`

```dart
test('ReplaceStrategy reclaims oldest in-use object', () async {
  final pool = ObjectPool<Resettable>(
    factory: Resettable.new,
    initialSize: 3,
    maxSize: 3,
    strategy: const ReplaceStrategy(),
  );

  final a = pool.acquire()!;
  await Future<void>.delayed(const Duration(milliseconds: 2));
  final b = pool.acquire()!;
  await Future<void>.delayed(const Duration(milliseconds: 2));
  final c = pool.acquire()!;

  // 4th acquire triggers ReplaceStrategy — should reclaim 'a' (oldest)
  final d = pool.acquire()!;
  expect(identical(d, a), isTrue);

  pool.release(b);
  pool.release(c);
  pool.release(d);
  pool.dispose();
});

test('ReplaceStrategy calls onRelease on forcibly reclaimed Poolable', () {
  final pool = ObjectPool<Resettable>(
    factory: Resettable.new,
    initialSize: 1,
    maxSize: 1,
    strategy: const ReplaceStrategy(),
  );

  final first = pool.acquire()!;
  first.released = false; // ensure it starts false

  // Exhaust and trigger reclaim
  final second = pool.acquire()!;

  // onRelease should have been called on 'first'
  expect(first.released, isTrue,
      reason: 'onRelease must be called on the reclaimed object');
  expect(identical(first, second), isTrue);

  pool.release(second);
  pool.dispose();
});
```

---

## Testing `ExpandStrategy`

```dart
test('ExpandStrategy grows pool when exhausted', () {
  final pool = ObjectPool<Counter>(
    factory: Counter.new,
    initialSize: 2,
    strategy: ExpandStrategy(maxSize: 10),
  );

  pool.acquire();
  pool.acquire();
  final third = pool.acquire(); // triggers expansion
  expect(third, isNotNull);
  expect(pool.size, equals(3));
  pool.dispose();
});

test('ExpandStrategy respects maxSize', () {
  final pool = ObjectPool<Counter>(
    factory: Counter.new,
    initialSize: 2,
    strategy: ExpandStrategy(maxSize: 2),
  );

  pool.acquire();
  pool.acquire();
  expect(pool.acquire(), isNull); // capped
  pool.dispose();
});
```

---

## Testing Metrics

```dart
test('metrics track acquisitions and releases accurately', () {
  final pool = ObjectPool<Counter>(
    factory: Counter.new,
    initialSize: 3,
  );

  final a = pool.acquire()!;
  final b = pool.acquire()!;
  expect(pool.metrics.totalAcquired, equals(2));
  expect(pool.metrics.activeCount, equals(2));

  pool.release(a);
  expect(pool.metrics.totalReleased, equals(1));
  expect(pool.metrics.activeCount, equals(1));

  pool.release(b);
  expect(pool.metrics.activeCount, equals(0));
  pool.dispose();
});

test('peakActiveCount tracks highest concurrent use', () {
  final pool = ObjectPool<Counter>(
    factory: Counter.new,
    initialSize: 5,
  );

  final a = pool.acquire()!;
  final b = pool.acquire()!;
  final c = pool.acquire()!;
  expect(pool.metrics.peakActiveCount, equals(3));

  pool.release(a);
  pool.release(b);
  pool.release(c);
  expect(pool.metrics.peakActiveCount, equals(3)); // peak preserved
  pool.dispose();
});
```

---

## Testing Error Cases

```dart
test('release throws on double-release', () {
  final pool = ObjectPool<Counter>(
    factory: Counter.new,
    initialSize: 1,
  );
  final obj = pool.acquire()!;
  pool.release(obj);
  expect(() => pool.release(obj), throwsA(isA<PoolInvalidReleaseException>()));
  pool.dispose();
});

test('acquireOrThrow throws PoolExhaustedException when exhausted', () {
  final pool = ObjectPool<Counter>(
    factory: Counter.new,
    initialSize: 1,
    strategy: const DiscardStrategy(),
  );
  pool.acquire(); // exhaust
  expect(
    () => pool.acquireOrThrow(),
    throwsA(isA<PoolExhaustedException>()),
  );
  pool.dispose();
});
```

---

## Test Organisation Tips

- **Always call `pool.dispose()`** in `tearDown` or at the end of each test to prevent state leakage.
- **Test one concern per test** — separate size tests, lifecycle tests, and strategy tests.
- **Use `async` tests with `Future.delayed`** when testing `ReplaceStrategy` to ensure distinct `lastAcquiredAt` timestamps on all platforms.
- **Check `identical(a, b)`** (reference equality) when verifying that the pool returns the correct pre-existing object, not `==` which may call user-defined equality.
