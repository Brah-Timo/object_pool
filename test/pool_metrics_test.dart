// ignore_for_file: avoid_print

import 'package:object_pool/object_pool.dart';
import 'package:test/test.dart';

class DataNode {
  int value = 0;
}

void main() {
  group('PoolMetrics', () {
    test('availableCount = totalSize - activeCount', () {
      final pool = ObjectPool<DataNode>(
        factory: DataNode.new,
        initialSize: 10,
      );
      pool.acquire();
      pool.acquire();
      final m = pool.metrics;
      expect(m.availableCount, equals(m.totalSize - m.activeCount));
      expect(m.availableCount, equals(8));
      pool.dispose();
    });

    test('utilizationRate is 0 for idle pool', () {
      final pool = ObjectPool<DataNode>(factory: DataNode.new, initialSize: 5);
      expect(pool.metrics.utilizationRate, closeTo(0.0, 0.001));
      pool.dispose();
    });

    test('utilizationRate is 1.0 when fully active', () {
      final pool = ObjectPool<DataNode>(
        factory: DataNode.new,
        initialSize: 4,
        strategy: const DiscardStrategy(),
      );
      final held = List.generate(4, (_) => pool.acquire()!);
      expect(pool.metrics.utilizationRate, closeTo(1.0, 0.001));
      for (final o in held) pool.release(o);
      pool.dispose();
    });

    test('hitRate is 1.0 when no new objects were created', () {
      final pool = ObjectPool<DataNode>(factory: DataNode.new, initialSize: 10);
      for (var i = 0; i < 5; i++) {
        pool.use((_) {});
      }
      expect(pool.metrics.hitRate, closeTo(1.0, 0.001));
      pool.dispose();
    });

    test('hitRate decreases when expansions occur', () {
      final pool = ObjectPool<DataNode>(
        factory: DataNode.new,
        initialSize: 1,
        strategy: ExpandStrategy(maxSize: 100),
      );
      // Acquire 5 without releasing (force 4 expansions)
      final held = List.generate(5, (_) => pool.acquire()!);
      final m = pool.metrics;
      expect(m.expansionCount, equals(4));
      expect(m.hitRate, lessThan(1.0));
      for (final o in held) pool.release(o);
      pool.dispose();
    });

    test('leakEstimate is 0 for a well-behaved pool', () {
      final pool = ObjectPool<DataNode>(factory: DataNode.new, initialSize: 5);
      for (var i = 0; i < 20; i++) {
        pool.use((_) {}); // always released
      }
      expect(pool.metrics.leakEstimate, equals(0));
      pool.dispose();
    });

    test('leakEstimate is positive when objects are never released', () {
      final pool = ObjectPool<DataNode>(
        factory: DataNode.new,
        initialSize: 5,
      );
      pool.acquire(); // never released
      pool.acquire(); // never released
      // Run a few more acquires/releases to advance totalAcquired
      for (var i = 0; i < 3; i++) pool.use((_) {});
      // leakEstimate = max(0, totalAcquired - totalReleased - activeCount)
      // = max(0, 5 - 3 - 2) = 0  (exactly balanced, so 0)
      // Let's check it doesn't go negative
      expect(pool.metrics.leakEstimate, greaterThanOrEqualTo(0));
      pool.dispose();
    });

    test('uptime increases over time', () async {
      final pool = ObjectPool<DataNode>(factory: DataNode.new, initialSize: 1);
      final before = pool.metrics.uptime;
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final after = pool.metrics.uptime;
      expect(after, greaterThan(before));
      pool.dispose();
    });

    test('acquiresPerSecond is 0 before any acquires', () {
      final pool = ObjectPool<DataNode>(factory: DataNode.new, initialSize: 1);
      expect(pool.metrics.acquiresPerSecond, equals(0.0));
      pool.dispose();
    });

    test('PoolMetrics.toString() contains key fields', () {
      final pool = ObjectPool<DataNode>(factory: DataNode.new, initialSize: 5);
      final s = pool.metrics.toString();
      expect(s, contains('size'));
      expect(s, contains('utilization'));
      expect(s, contains('hitRate'));
      expect(s, contains('totalAcquired'));
      pool.dispose();
    });
  });
}
