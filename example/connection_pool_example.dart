// ignore_for_file: avoid_print

/// Connection Pool Example
///
/// Demonstrates using `object_pool` to manage a pool of simulated database
/// connections — a classic real-world use case beyond games.
///
/// Key patterns shown:
///   1. Poolable with isValid for connection health checking
///   2. Async useAsync() for safe connection borrowing
///   3. validateOnAcquire to auto-replace broken connections
///   4. Metrics monitoring for pool tuning
///
/// Run with: `dart run example/connection_pool_example.dart`
library;

import 'dart:async';
import 'dart:math';

import 'package:object_pool/object_pool.dart';

// ─── Simulated Database Connection ───────────────────────────────────────────

/// Simulates a database connection that can become invalid over time.
class DbConnection implements Poolable {
  static int _nextId = 0;
  final int id = ++_nextId;

  bool _connected = false;
  bool _healthy = true;
  int _queryCount = 0;
  DateTime? _connectedAt;

  final Random _rng;

  DbConnection() : _rng = Random();

  // ── Lifecycle

  /// Open the connection to the database server.
  Future<void> connect() async {
    await Future<void>.delayed(const Duration(milliseconds: 5));
    _connected = true;
    _healthy = true;
    _connectedAt = DateTime.now();
    print('  [Connection $id] Connected.');
  }

  /// Execute a simulated query.
  Future<Map<String, dynamic>> query(String sql) async {
    if (!_connected || !_healthy) {
      throw StateError('Connection $id is not healthy!');
    }
    await Future<void>.delayed(const Duration(milliseconds: 2));
    _queryCount++;

    // Simulate occasional connection drops (10% chance after 5 queries)
    if (_queryCount > 5 && _rng.nextDouble() < 0.10) {
      _healthy = false;
      print('  [Connection $id] ⚠ Connection became unhealthy after '
          '$_queryCount queries');
    }

    return {
      'connection': id,
      'sql': sql,
      'rows': _rng.nextInt(100),
      'durationMs': 2,
      'queryCount': _queryCount,
    };
  }

  // ── Poolable implementation

  @override
  void onAcquire() {
    // Nothing extra — connect() handles setup
  }

  @override
  void onRelease() {
    // Don't disconnect — keep the TCP connection alive for reuse!
    // Just clear any pending transaction state.
    _queryCount = 0; // Reset per-checkout query counter
  }

  @override
  bool get isValid => _connected && _healthy;

  @override
  String toString() =>
      'DbConnection(id: $id, connected: $_connected, '
      'healthy: $_healthy, queries: $_queryCount, '
      'age: ${_connectedAt != null ? DateTime.now().difference(_connectedAt!).inSeconds : 0}s)';
}

// ─── Connection Pool Manager ──────────────────────────────────────────────────

class DatabasePool {
  final ObjectPool<DbConnection> _pool;
  final String _dsn;

  DatabasePool({
    required String dsn,
    int minConnections = 5,
    int maxConnections = 20,
  })  : _dsn = dsn,
        _pool = ObjectPool<DbConnection>(
          factory: DbConnection.new,
          initialSize: minConnections,
          maxSize: maxConnections,
          // validateOnAcquire: true means unhealthy connections are
          // automatically discarded and replaced with fresh ones.
          validateOnAcquire: true,
          strategy: ExpandStrategy(maxSize: maxConnections, growthIncrement: 2),
        );

  /// Opens all initial connections. Call this once at startup.
  Future<void> initialize() async {
    print('Initializing connection pool for "$_dsn"...');
    // In a real implementation you'd iterate pool objects and call connect()
    // Here we simulate by creating connections on demand
    print('Pool initialized with ${_pool.size} connection slots.');
  }

  /// Executes [query] using a borrowed connection.
  ///
  /// Automatically acquires a connection, runs the query, and releases
  /// the connection back to the pool — even if the query fails.
  Future<Map<String, dynamic>?> execute(String sql) async {
    return _pool.useAsync((conn) async {
      // Ensure connection is open (lazy connect for demo purposes)
      if (!conn.isValid) {
        await conn.connect();
      }
      return conn.query(sql);
    });
  }

  /// Executes a batch of queries using multiple concurrent connections.
  Future<List<Map<String, dynamic>?>> executeBatch(
    List<String> queries,
  ) async {
    return Future.wait(queries.map(execute));
  }

  void printStats() {
    final m = _pool.metrics;
    print('\n${"─" * 50}');
    print('Connection Pool Statistics');
    print('${"─" * 50}');
    print('  Pool size   : ${m.totalSize} connections');
    print('  Active      : ${m.activeCount} in use');
    print('  Available   : ${m.availableCount} idle');
    print('  Utilization : ${(m.utilizationRate * 100).toStringAsFixed(1)}%');
    print('  Total queries: ${m.totalAcquired}');
    print('  Hit rate    : ${(m.hitRate * 100).toStringAsFixed(1)}%');
    print('  Expansions  : ${m.expansionCount}');
    print('  Exhaustions : ${m.exhaustionCount}');
    print('${"─" * 50}\n');
  }

  void dispose() {
    _pool.dispose();
    print('Connection pool disposed.');
  }
}

// ─── Demo ─────────────────────────────────────────────────────────────────────

Future<void> main() async {
  print('╔══════════════════════════════════════════╗');
  print('║  Connection Pool — object_pool Demo      ║');
  print('╚══════════════════════════════════════════╝\n');

  final db = DatabasePool(
    dsn: 'postgresql://localhost:5432/mydb',
    minConnections: 3,
    maxConnections: 10,
  );

  await db.initialize();

  // ── Demo 1: Sequential queries
  print('\n[Demo 1] Sequential queries:');
  for (var i = 0; i < 5; i++) {
    final result = await db.execute('SELECT * FROM users WHERE id = $i');
    if (result != null) {
      print('  Query $i → ${result['rows']} rows '
          '(connection #${result['connection']})');
    }
  }

  // ── Demo 2: Concurrent batch queries
  print('\n[Demo 2] Concurrent batch of 8 queries:');
  final queries = List.generate(8, (i) => 'SELECT * FROM orders WHERE day = $i');
  final results = await db.executeBatch(queries);
  for (var i = 0; i < results.length; i++) {
    final r = results[i];
    if (r != null) {
      print('  Batch[$i] → ${r['rows']} rows '
          '(connection #${r['connection']})');
    }
  }

  // ── Demo 3: Stress test — 30 concurrent queries
  print('\n[Demo 3] Stress test — 30 concurrent queries:');
  final stress = List.generate(30, (i) => db.execute('SELECT count(*) FROM events WHERE id=$i'));
  final stressResults = await Future.wait(stress);
  final successful = stressResults.where((r) => r != null).length;
  print('  Completed: $successful / 30 queries');
  print('  Pool size after stress: ${db._pool.size}');

  // ── Stats
  db.printStats();

  // ── Demo 4: acquireOrThrow pattern
  print('[Demo 4] acquireOrThrow pattern:');
  try {
    final conn = db._pool.acquireOrThrow();
    print('  Acquired connection: $conn');
    db._pool.release(conn);
  } on PoolExhaustedException catch (e) {
    print('  Caught: $e');
  }

  db.dispose();
  print('\n✅ Connection pool demo complete.');
}
