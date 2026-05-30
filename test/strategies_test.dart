// ignore_for_file: avoid_print

import 'package:object_pool/object_pool.dart';
import 'package:test/test.dart';

// ─── Fixtures ────────────────────────────────────────────────────────────────

class Widget {
  int id;
  DateTime? acquiredAt;
  Widget(this.id);
}

class PoolableWidget implements Poolable {
  int id;
  bool cleaned = false;
  PoolableWidget(this.id);

  @override
  void onAcquire() => cleaned = false;

  @override
  void onRelease() => cleaned = true;

  @override
  bool get isValid => true;
}

// ─── Tests ───────────────────────────────────────────────────────────────────

void main() {
  // ── ExpandStrategy ────────────────────────────────────────────────────────
  group('ExpandStrategy', () {
    test('grows pool by 1 when exhausted (default increment)', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 2,
        strategy: ExpandStrategy(maxSize: 100),
      );
      pool.acquire();
      pool.acquire();
      expect(pool.size, equals(2));
      expect(pool.availableCount, equals(0));

      final third = pool.acquire(); // triggers expansion
      expect(third, isNotNull);
      expect(pool.size, equals(3));
      pool.dispose();
    });

    test('grows by growthIncrement when exhausted', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 2,
        strategy: ExpandStrategy(maxSize: 50, growthIncrement: 5),
      );
      pool.acquire();
      pool.acquire();

      final extra = pool.acquire(); // triggers expansion of 5
      expect(extra, isNotNull);
      // 2 already acquired + 5 new = 7 total
      // But 2 in-use + 4 available from the batch (1 was immediately acquired)
      expect(pool.size, equals(7));
      pool.dispose();
    });

    test('respects maxSize — returns null when capped', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 2,
        strategy: ExpandStrategy(maxSize: 3),
      );
      pool.acquire();
      pool.acquire();
      final third = pool.acquire(); // expands to 3
      expect(third, isNotNull);
      expect(pool.size, equals(3));

      final fourth = pool.acquire(); // maxSize hit
      expect(fourth, isNull);
      pool.dispose();
    });

    test('unlimited growth when maxSize is null', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 1,
        strategy: const ExpandStrategy(),
      );
      final objs = <Widget>[];
      for (var i = 0; i < 100; i++) {
        final obj = pool.acquire();
        expect(obj, isNotNull, reason: 'Should grow without limit');
        objs.add(obj!);
      }
      expect(pool.size, greaterThanOrEqualTo(100));
      for (final o in objs) pool.release(o);
      pool.dispose();
    });

    test('expansionCount increments correctly', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 2,
        strategy: ExpandStrategy(maxSize: 10, growthIncrement: 1),
      );
      pool.acquire();
      pool.acquire();
      pool.acquire(); // +1 expansion
      pool.acquire(); // +1 expansion
      expect(pool.metrics.expansionCount, equals(2));
      pool.dispose();
    });
  });

  // ── DiscardStrategy ───────────────────────────────────────────────────────
  group('DiscardStrategy', () {
    test('returns null when pool is exhausted', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 2,
        strategy: const DiscardStrategy(),
      );
      pool.acquire();
      pool.acquire();
      expect(pool.acquire(), isNull);
      pool.dispose();
    });

    test('pool size never grows', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 3,
        strategy: const DiscardStrategy(),
      );
      for (var i = 0; i < 10; i++) pool.acquire(); // many requests
      expect(pool.size, equals(3),
          reason: 'DiscardStrategy must not grow the pool');
      pool.dispose();
    });

    test('exhaustionCount increments per dropped request', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 1,
        strategy: const DiscardStrategy(),
      );
      pool.acquire(); // exhaust
      pool.acquire(); // drop
      pool.acquire(); // drop
      pool.acquire(); // drop
      expect(pool.metrics.exhaustionCount, equals(3));
      pool.dispose();
    });

    test('pool works normally after objects are released', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 2,
        strategy: const DiscardStrategy(),
      );
      final a = pool.acquire()!;
      final b = pool.acquire()!;
      expect(pool.acquire(), isNull); // exhausted

      pool.release(a);
      final c = pool.acquire(); // available again
      expect(c, isNotNull);
      pool.release(b);
      pool.release(c!);
      pool.dispose();
    });
  });

  // ── ReplaceStrategy ───────────────────────────────────────────────────────
  group('ReplaceStrategy', () {
    test('reclaims oldest in-use object when pool exhausted', () async {
      final pool = ObjectPool<PoolableWidget>(
        factory: () => PoolableWidget(0),
        initialSize: 3,
        maxSize: 3,
        strategy: const ReplaceStrategy(),
      );

      final a = pool.acquire()!;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final b = pool.acquire()!;
      await Future<void>.delayed(const Duration(milliseconds: 2));
      final c = pool.acquire()!;

      // Pool full — next acquire should reclaim 'a' (oldest)
      final d = pool.acquire()!;

      // 'd' should be the same object reference as 'a' (reclaimed)
      expect(identical(d, a), isTrue,
          reason: 'ReplaceStrategy should reclaim the oldest in-use object');

      pool.release(b);
      pool.release(c);
      pool.release(d);
      pool.dispose();
    });

    test('calls onRelease on forcibly reclaimed Poolable', () async {
      final pool = ObjectPool<PoolableWidget>(
        factory: () => PoolableWidget(0),
        initialSize: 1,
        maxSize: 1,
        strategy: const ReplaceStrategy(),
      );

      final first = pool.acquire()!;
      first.cleaned = false;

      // Exhaust and reclaim
      final second = pool.acquire()!;

      expect(first.cleaned, isTrue,
          reason: 'onRelease should have been called on reclaimed object');
      expect(identical(first, second), isTrue);
      pool.release(second);
      pool.dispose();
    });

    test('pool never returns null with ReplaceStrategy (non-empty pool)', () {
      final pool = ObjectPool<Widget>(
        factory: () => Widget(0),
        initialSize: 5,
        maxSize: 5,
        strategy: const ReplaceStrategy(),
      );
      // Exhaust the pool completely
      final held = List.generate(5, (_) => pool.acquire()!);
      expect(held, hasLength(5));

      // Keep acquiring — ReplaceStrategy must always succeed
      for (var i = 0; i < 20; i++) {
        final obj = pool.acquire();
        expect(obj, isNotNull,
            reason: 'ReplaceStrategy should never return null '
                'when the pool is non-empty');
      }
      pool.dispose();
    });
  });
}
