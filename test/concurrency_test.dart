// ignore_for_file: avoid_print

/// Concurrency tests for ObjectPool.
///
/// Dart is single-threaded within an isolate, so "concurrency" here
/// means interleaved async operations — Futures and async/await —
/// which is the real-world usage pattern for pools in Flutter apps
/// (e.g., connection pools, resource pools).
///
/// These tests verify that the pool remains consistent when multiple
/// async operations are interleaved in the same isolate.

import 'dart:async';

import 'package:object_pool/object_pool.dart';
import 'package:test/test.dart';

// ─── Fixtures ────────────────────────────────────────────────────────────────

class AsyncResource implements Poolable {
  int id;
  bool busy = false;
  List<String> log = [];

  AsyncResource(this.id);

  Future<String> process(String data) async {
    busy = true;
    log.add('process:$data');
    await Future<void>.delayed(const Duration(milliseconds: 1));
    busy = false;
    return 'result:$data';
  }

  @override
  void onAcquire() {
    busy = false;
    log.clear();
  }

  @override
  void onRelease() {
    busy = false;
    log.clear();
  }

  @override
  bool get isValid => true;
}

// ─── Tests ───────────────────────────────────────────────────────────────────

void main() {
  group('ObjectPool — Async Concurrency', () {
    test('multiple concurrent useAsync() calls complete correctly', () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 5,
      );

      // Launch 5 concurrent async operations
      final results = await Future.wait(
        List.generate(
          5,
          (i) => pool.useAsync((res) => res.process('item$i')),
        ),
      );

      // All should have returned non-null results
      expect(results, hasLength(5));
      for (final r in results) {
        expect(r, isNotNull);
        expect(r, startsWith('result:'));
      }

      // Pool should be fully idle after all complete
      expect(pool.activeCount, equals(0));
      expect(pool.availableCount, equals(5));
      pool.dispose();
    });

    test('pool stays consistent under rapid sequential async use', () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 3,
      );

      for (var i = 0; i < 50; i++) {
        await pool.useAsync((res) async {
          await Future<void>.delayed(Duration.zero);
          res.log.add('work');
        });
      }

      expect(pool.activeCount, equals(0));
      expect(pool.metrics.totalAcquired, equals(50));
      expect(pool.metrics.totalReleased, equals(50));
      pool.dispose();
    });

    test('pool correctly handles concurrent exhaustion with ExpandStrategy',
        () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 2,
        strategy: ExpandStrategy(maxSize: 20),
      );

      // Fire 10 concurrent tasks that each hold the resource briefly
      final futures = List.generate(10, (i) async {
        final res = pool.acquire()!;
        await Future<void>.delayed(const Duration(milliseconds: 1));
        pool.release(res);
        return i;
      });

      final results = await Future.wait(futures);
      expect(results, hasLength(10));
      expect(pool.activeCount, equals(0));
      // Pool should have expanded to handle peak concurrency
      expect(pool.metrics.expansionCount, greaterThan(0));
      pool.dispose();
    });

    test('pool correctly handles concurrent exhaustion with DiscardStrategy',
        () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 3,
        strategy: const DiscardStrategy(),
      );

      int served = 0;
      int dropped = 0;

      final futures = List.generate(10, (i) async {
        final res = pool.acquire();
        if (res == null) {
          dropped++;
          return;
        }
        await Future<void>.delayed(Duration.zero);
        pool.release(res);
        served++;
      });

      await Future.wait(futures);

      // All requests accounted for
      expect(served + dropped, equals(10));
      expect(pool.activeCount, equals(0));

      print('Async discard test: served=$served, dropped=$dropped');
      pool.dispose();
    });

    test('useAsync with exception does not leak objects', () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 5,
      );

      for (var i = 0; i < 10; i++) {
        await expectLater(
          pool.useAsync<void>((res) async {
            await Future<void>.delayed(Duration.zero);
            throw Exception('deliberate async error $i');
          }),
          throwsException,
        );
      }

      // All resources must be back in the pool — no leaks
      expect(pool.activeCount, equals(0));
      expect(pool.availableCount, equals(5));
      pool.dispose();
    });

    test('pool survives many rapid acquire/release cycles', () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 10,
      );

      const cycles = 500;
      for (var i = 0; i < cycles; i++) {
        final res = pool.acquire()!;
        pool.release(res);
      }

      expect(pool.metrics.totalAcquired, equals(cycles));
      expect(pool.metrics.totalReleased, equals(cycles));
      expect(pool.activeCount, equals(0));
      expect(pool.availableCount, equals(10));
      pool.dispose();
    });
  });

  group('ObjectPool — Mixed Sync/Async', () {
    test('sync and async operations on same pool are consistent', () async {
      final pool = ObjectPool<AsyncResource>(
        factory: () => AsyncResource(0),
        initialSize: 5,
      );

      // Interleave sync use() and async useAsync()
      pool.use((res) => res.log.add('sync'));

      await pool.useAsync((res) async {
        await Future<void>.delayed(Duration.zero);
        res.log.add('async');
      });

      pool.use((res) => res.log.add('sync2'));

      expect(pool.activeCount, equals(0));
      expect(pool.metrics.totalAcquired, equals(3));
      pool.dispose();
    });
  });
}
