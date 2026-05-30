// ignore_for_file: avoid_print

import 'package:object_pool/object_pool.dart';
import 'package:test/test.dart';

// ─── Test Fixtures ───────────────────────────────────────────────────────────

/// A simple non-Poolable object.
class SimpleObject {
  int value = 0;
  String label = '';

  @override
  String toString() => 'SimpleObject(value: $value, label: $label)';
}

/// A Poolable object that tracks lifecycle calls.
class TrackedObject implements Poolable {
  int value = 0;
  bool active = false;
  bool _valid = true;

  int acquireCallCount = 0;
  int releaseCallCount = 0;

  @override
  void onAcquire() {
    acquireCallCount++;
    active = true;
  }

  @override
  void onRelease() {
    releaseCallCount++;
    value = 0;
    active = false;
  }

  @override
  bool get isValid => _valid;

  void invalidate() => _valid = false;
}

/// Factory call counter.
int _factoryCallCount = 0;
SimpleObject _countingFactory() {
  _factoryCallCount++;
  return SimpleObject();
}

// ─── Tests ───────────────────────────────────────────────────────────────────

void main() {
  // ── Group 1: Initialization ───────────────────────────────────────────────
  group('ObjectPool — Initialization', () {
    test('pre-allocates correct number of objects', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 7,
      );
      expect(pool.size, equals(7));
      expect(pool.availableCount, equals(7));
      expect(pool.activeCount, equals(0));
      pool.dispose();
    });

    test('zero initialSize creates an empty pool', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 0,
      );
      expect(pool.size, equals(0));
      expect(pool.availableCount, equals(0));
      pool.dispose();
    });

    test('factory is called exactly initialSize times', () {
      _factoryCallCount = 0;
      final pool = ObjectPool<SimpleObject>(
        factory: _countingFactory,
        initialSize: 5,
      );
      expect(_factoryCallCount, equals(5));
      pool.dispose();
    });

    test('hasAvailable is true after initialization', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 3,
      );
      expect(pool.hasAvailable, isTrue);
      pool.dispose();
    });

    test('hasAvailable is false when empty', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 0,
        strategy: const DiscardStrategy(),
      );
      expect(pool.hasAvailable, isFalse);
      pool.dispose();
    });
  });

  // ── Group 2: Acquire ──────────────────────────────────────────────────────
  group('ObjectPool — Acquire', () {
    late ObjectPool<SimpleObject> pool;

    setUp(() => pool = ObjectPool<SimpleObject>(
          factory: () => SimpleObject(),
          initialSize: 5,
        ));
    tearDown(() => pool.dispose());

    test('acquire returns a non-null SimpleObject', () {
      final obj = pool.acquire();
      expect(obj, isNotNull);
      expect(obj, isA<SimpleObject>());
      pool.release(obj!);
    });

    test('acquire decrements availableCount by 1', () {
      pool.acquire();
      expect(pool.availableCount, equals(4));
    });

    test('acquire increments activeCount by 1', () {
      pool.acquire();
      expect(pool.activeCount, equals(1));
    });

    test('acquire all objects empties the free list', () {
      final objs = List.generate(5, (_) => pool.acquire()!);
      expect(pool.availableCount, equals(0));
      expect(pool.activeCount, equals(5));
      expect(pool.hasAvailable, isFalse);
      for (final o in objs) pool.release(o);
    });

    test('reuses the same object after release (LIFO)', () {
      final first = pool.acquire()!;
      pool.release(first);
      final second = pool.acquire()!;
      expect(identical(first, second), isTrue,
          reason: 'Free list is LIFO — last released should be next acquired');
      pool.release(second);
    });

    test('acquireOrThrow returns an object normally', () {
      expect(() => pool.acquireOrThrow(), returnsNormally);
      final obj = pool.acquireOrThrow();
      pool.release(obj);
    });

    test('acquireOrThrow throws PoolExhaustedException when pool exhausted '
        'with DiscardStrategy', () {
      final fixedPool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 1,
        strategy: const DiscardStrategy(),
      );
      fixedPool.acquire(); // exhaust
      expect(
        fixedPool.acquireOrThrow,
        throwsA(isA<PoolExhaustedException>()),
      );
      fixedPool.dispose();
    });

    test('metrics.totalAcquired increments on each acquire', () {
      pool.acquire();
      pool.acquire();
      expect(pool.metrics.totalAcquired, equals(2));
    });

    test('metrics.peakActiveCount tracks maximum concurrent usage', () {
      final o1 = pool.acquire()!;
      final o2 = pool.acquire()!;
      final o3 = pool.acquire()!;
      pool.release(o3);
      pool.release(o2);
      pool.release(o1);
      expect(pool.metrics.peakActiveCount, equals(3));
    });
  });

  // ── Group 3: Release ──────────────────────────────────────────────────────
  group('ObjectPool — Release', () {
    late ObjectPool<SimpleObject> pool;
    setUp(() => pool = ObjectPool<SimpleObject>(
          factory: () => SimpleObject(),
          initialSize: 5,
        ));
    tearDown(() => pool.dispose());

    test('release increments availableCount', () {
      final obj = pool.acquire()!;
      final before = pool.availableCount;
      pool.release(obj);
      expect(pool.availableCount, equals(before + 1));
    });

    test('release decrements activeCount', () {
      final obj = pool.acquire()!;
      pool.release(obj);
      expect(pool.activeCount, equals(0));
    });

    test('release increments metrics.totalReleased', () {
      final obj = pool.acquire()!;
      pool.release(obj);
      expect(pool.metrics.totalReleased, equals(1));
    });

    test('releaseIfNotNull does nothing for null', () {
      expect(() => pool.releaseIfNotNull(null), returnsNormally);
      expect(pool.activeCount, equals(0));
    });

    test('releaseIfNotNull releases a non-null object', () {
      final obj = pool.acquire()!;
      pool.releaseIfNotNull(obj);
      expect(pool.activeCount, equals(0));
    });

    test('releasing a foreign object throws PoolInvalidReleaseException', () {
      final foreign = SimpleObject();
      expect(
        () => pool.release(foreign),
        throwsA(isA<PoolInvalidReleaseException>()),
      );
    });

    test('double release throws PoolInvalidReleaseException', () {
      final obj = pool.acquire()!;
      pool.release(obj);
      expect(
        () => pool.release(obj),
        throwsA(isA<PoolInvalidReleaseException>()),
      );
    });
  });

  // ── Group 4: Poolable Lifecycle ───────────────────────────────────────────
  group('ObjectPool — Poolable Lifecycle', () {
    late ObjectPool<TrackedObject> pool;
    setUp(() => pool = ObjectPool<TrackedObject>(
          factory: TrackedObject.new,
          initialSize: 3,
        ));
    tearDown(() => pool.dispose());

    test('onAcquire is called when object is acquired', () {
      final obj = pool.acquire()!;
      expect(obj.acquireCallCount, equals(1));
      expect(obj.active, isTrue);
      pool.release(obj);
    });

    test('onRelease is called when object is released', () {
      final obj = pool.acquire()!;
      obj.value = 42;
      pool.release(obj);
      expect(obj.releaseCallCount, equals(1));
      expect(obj.value, equals(0));
      expect(obj.active, isFalse);
    });

    test('object state is clean on second acquisition', () {
      final obj = pool.acquire()!;
      obj.value = 999;
      pool.release(obj);

      final same = pool.acquire()!;
      expect(identical(obj, same), isTrue);
      expect(same.value, equals(0), reason: 'onRelease should have reset it');
      expect(same.acquireCallCount, equals(2));
      pool.release(same);
    });

    test('resetOnRelease: false skips onRelease call', () {
      final noResetPool = ObjectPool<TrackedObject>(
        factory: TrackedObject.new,
        initialSize: 2,
        resetOnRelease: false,
      );
      final obj = noResetPool.acquire()!;
      obj.value = 77;
      noResetPool.release(obj);
      expect(obj.releaseCallCount, equals(0));
      expect(obj.value, equals(77), reason: 'value not reset — expected');
      noResetPool.dispose();
    });

    test('validateOnAcquire: invalid object is replaced', () {
      final validatingPool = ObjectPool<TrackedObject>(
        factory: TrackedObject.new,
        initialSize: 1,
        validateOnAcquire: true,
      );

      // Acquire, mark invalid, release.
      final obj = validatingPool.acquire()!;
      obj.invalidate();
      validatingPool.release(obj);

      // Next acquire should replace it with a fresh object.
      final replacement = validatingPool.acquire()!;
      expect(replacement.isValid, isTrue);
      expect(identical(obj, replacement), isFalse,
          reason: 'Invalid object should have been discarded and replaced');

      validatingPool.release(replacement);
      validatingPool.dispose();
    });
  });

  // ── Group 5: use() / useAsync() ──────────────────────────────────────────
  group('ObjectPool — use() / useAsync()', () {
    late ObjectPool<SimpleObject> pool;
    setUp(() => pool = ObjectPool<SimpleObject>(
          factory: () => SimpleObject(),
          initialSize: 5,
        ));
    tearDown(() => pool.dispose());

    test('use() returns action result', () {
      final result = pool.use((obj) {
        obj.value = 42;
        return obj.value * 2;
      });
      expect(result, equals(84));
    });

    test('use() releases object after action', () {
      pool.use((obj) => obj.value = 1);
      expect(pool.activeCount, equals(0));
      expect(pool.availableCount, equals(5));
    });

    test('use() releases object even when action throws', () {
      expect(
        () => pool.use<void>((obj) => throw Exception('boom')),
        throwsException,
      );
      expect(pool.activeCount, equals(0),
          reason: 'Object must be released despite exception');
    });

    test('use() returns null when pool exhausted', () {
      final discardPool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 1,
        strategy: const DiscardStrategy(),
      );
      discardPool.acquire(); // exhaust pool
      final result = discardPool.use((obj) => 99);
      expect(result, isNull);
      discardPool.dispose();
    });

    test('useAsync() returns action result', () async {
      final result = await pool.useAsync((obj) async {
        await Future<void>.delayed(Duration.zero);
        obj.value = 7;
        return obj.value;
      });
      expect(result, equals(7));
    });

    test('useAsync() releases object after future completes', () async {
      await pool.useAsync((obj) async {
        await Future<void>.delayed(Duration.zero);
      });
      expect(pool.activeCount, equals(0));
    });

    test('useAsync() releases object when future throws', () async {
      await expectLater(
        pool.useAsync<void>(
          (obj) async => throw Exception('async boom'),
        ),
        throwsException,
      );
      expect(pool.activeCount, equals(0));
    });
  });

  // ── Group 6: prewarm() / drain() / dispose() ─────────────────────────────
  group('ObjectPool — prewarm() / drain() / dispose()', () {
    test('prewarm grows pool to target size', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 5,
      );
      pool.prewarm(20);
      expect(pool.size, equals(20));
      expect(pool.availableCount, equals(20));
      pool.dispose();
    });

    test('prewarm is a no-op when pool is already large enough', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 10,
      );
      pool.prewarm(5);
      expect(pool.size, equals(10));
      pool.dispose();
    });

    test('drain removes all available objects', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 10,
      );
      final kept = pool.acquire()!;
      pool.drain();
      expect(pool.availableCount, equals(0));
      expect(pool.activeCount, equals(1));
      pool.release(kept);
      pool.dispose();
    });

    test('drain leaves in-use objects untouched', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 5,
      );
      final held = List.generate(3, (_) => pool.acquire()!);
      pool.drain();
      expect(pool.activeCount, equals(3));
      for (final obj in held) pool.release(obj);
      pool.dispose();
    });

    test('pool is functional after drain + prewarm', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 5,
      );
      pool.drain();
      pool.prewarm(3);
      final obj = pool.acquire();
      expect(obj, isNotNull);
      pool.release(obj!);
      pool.dispose();
    });

    test('dispose clears internal state', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 5,
      );
      pool.dispose();
      expect(pool.size, equals(0));
      expect(pool.activeCount, equals(0));
      expect(pool.availableCount, equals(0));
    });

    test('dispose calls onRelease on in-use Poolable objects', () {
      final pool = ObjectPool<TrackedObject>(
        factory: TrackedObject.new,
        initialSize: 3,
      );
      final obj = pool.acquire()!;
      expect(obj.releaseCallCount, equals(0));
      pool.dispose();
      expect(obj.releaseCallCount, equals(1),
          reason: 'dispose() must call onRelease on in-use Poolable objects');
    });
  });

  // ── Group 7: Metrics ─────────────────────────────────────────────────────
  group('ObjectPool — Metrics', () {
    test('fresh pool has zero counters', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 5,
      );
      final m = pool.metrics;
      expect(m.totalAcquired, equals(0));
      expect(m.totalReleased, equals(0));
      expect(m.exhaustionCount, equals(0));
      expect(m.expansionCount, equals(0));
      expect(m.activeCount, equals(0));
      expect(m.peakActiveCount, equals(0));
      expect(m.totalSize, equals(5));
      pool.dispose();
    });

    test('utilizationRate is correct', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 10,
      );
      pool.acquire();
      pool.acquire();
      final m = pool.metrics;
      expect(m.utilizationRate, closeTo(0.2, 0.001));
      pool.dispose();
    });

    test('hitRate is 1.0 when no expansions occurred', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 10,
      );
      pool.use((_) {});
      pool.use((_) {});
      expect(pool.metrics.hitRate, closeTo(1.0, 0.001));
      pool.dispose();
    });

    test('exhaustionCount increments when DiscardStrategy drops request', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 1,
        strategy: const DiscardStrategy(),
      );
      pool.acquire(); // exhaust
      pool.acquire(); // dropped
      pool.acquire(); // dropped
      expect(pool.metrics.exhaustionCount, equals(2));
      pool.dispose();
    });
  });

  // ── Group 8: Edge Cases ───────────────────────────────────────────────────
  group('ObjectPool — Edge Cases', () {
    test('pool of one object can cycle acquire/release many times', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 1,
        strategy: const DiscardStrategy(),
      );
      for (var i = 0; i < 1000; i++) {
        final obj = pool.acquire()!;
        obj.value = i;
        pool.release(obj);
      }
      expect(pool.metrics.totalAcquired, equals(1000));
      expect(pool.metrics.totalReleased, equals(1000));
      pool.dispose();
    });

    test('multiple pools of the same type are independent', () {
      final poolA = ObjectPool<SimpleObject>(
          factory: () => SimpleObject(), initialSize: 3);
      final poolB = ObjectPool<SimpleObject>(
          factory: () => SimpleObject(), initialSize: 3);

      final fromA = poolA.acquire()!;
      expect(
        () => poolB.release(fromA),
        throwsA(isA<PoolInvalidReleaseException>()),
      );
      poolA.release(fromA);
      poolA.dispose();
      poolB.dispose();
    });

    test('toString includes type and counts', () {
      final pool = ObjectPool<SimpleObject>(
        factory: () => SimpleObject(),
        initialSize: 3,
      );
      final s = pool.toString();
      expect(s, contains('SimpleObject'));
      expect(s, contains('size: 3'));
      pool.dispose();
    });
  });
}
