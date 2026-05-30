// ignore_for_file: avoid_print

/// A complete, self-contained particle system that demonstrates exactly how
/// `object_pool` eliminates GC pressure in a game-like scenario.
///
/// In a real game engine (Flame, Flutter Canvas), you would integrate this
/// with your rendering pipeline. Here we simulate frames with a simple loop
/// and print text output to show the pool in action.
///
/// Run with: `dart run example/particle_system_example.dart`
library;

import 'dart:math';

import 'package:object_pool/object_pool.dart';

// ─── Particle ─────────────────────────────────────────────────────────────────

/// A single particle that implements [Poolable] for zero-cost pool integration.
class Particle implements Poolable {
  // ── Position
  double x = 0;
  double y = 0;

  // ── Velocity
  double velocityX = 0;
  double velocityY = 0;

  // ── Visual
  double alpha = 1.0; // 0.0 = invisible, 1.0 = fully opaque
  double size = 1.0;
  int colorR = 255, colorG = 255, colorB = 255;

  // ── Lifecycle
  int remainingFrames = 0;
  bool get isAlive => remainingFrames > 0;

  // ── Initialiser (called after acquire)
  void init({
    required double x,
    required double y,
    required double velocityX,
    required double velocityY,
    required int lifetime,
    int r = 255,
    int g = 255,
    int b = 255,
    double size = 4.0,
  }) {
    this.x = x;
    this.y = y;
    this.velocityX = velocityX;
    this.velocityY = velocityY;
    remainingFrames = lifetime;
    colorR = r;
    colorG = g;
    colorB = b;
    this.size = size;
    alpha = 1.0;
  }

  // ── Physics / Update
  /// Updates this particle for one frame.
  /// Returns `false` when the particle has expired (caller should release it).
  bool update({double gravity = 0.25}) {
    if (!isAlive) return false;
    x += velocityX;
    y += velocityY;
    velocityY += gravity;
    velocityX *= 0.99; // air resistance

    final lifeFraction = remainingFrames / 60.0;
    alpha = lifeFraction.clamp(0.0, 1.0);
    size = (size * 0.97).clamp(0.5, 32.0);

    remainingFrames--;
    return isAlive;
  }

  // ── Poolable lifecycle
  @override
  void onAcquire() {
    // Nothing — init() handles all setup
  }

  @override
  void onRelease() {
    x = 0;
    y = 0;
    velocityX = 0;
    velocityY = 0;
    alpha = 0;
    size = 0;
    remainingFrames = 0;
    colorR = 255;
    colorG = 255;
    colorB = 255;
  }

  @override
  bool get isValid => true;

  @override
  String toString() =>
      'Particle(${x.toStringAsFixed(0)},${y.toStringAsFixed(0)} '
      'α${alpha.toStringAsFixed(2)} f$remainingFrames)';
}

// ─── Particle System ──────────────────────────────────────────────────────────

class ParticleSystem {
  // The pool — owns all Particle objects for their entire lifetime
  final ObjectPool<Particle> _pool;

  // Currently active (alive) particles — just references, no ownership
  final List<Particle> _active = [];

  final Random _rng;
  final double gravity;

  int get activeCount => _active.length;
  int get poolSize => _pool.size;

  ParticleSystem({
    int maxParticles = 1000,
    this.gravity = 0.25,
    int? seed,
  })  : _rng = Random(seed ?? 42),
        _pool = ObjectPool<Particle>(
          factory: Particle.new,
          initialSize: maxParticles,
          maxSize: maxParticles,
          strategy: const DiscardStrategy(), // Drop when pool full
        );

  // ── Emit ──────────────────────────────────────────────────────────────────

  /// Spawns [count] particles at (x, y) in an explosive radial pattern.
  int emit({
    required double x,
    required double y,
    int count = 20,
    double minSpeed = 1.0,
    double maxSpeed = 6.0,
    int minLifetime = 20,
    int maxLifetime = 60,
    int r = 255,
    int g = 200,
    int b = 50,
  }) {
    int spawned = 0;
    for (var i = 0; i < count; i++) {
      final particle = _pool.acquire();
      if (particle == null) break; // Pool full — skip remaining

      final angle = _rng.nextDouble() * 2 * pi;
      final speed = minSpeed + _rng.nextDouble() * (maxSpeed - minSpeed);
      final lifetime = minLifetime + _rng.nextInt(maxLifetime - minLifetime + 1);

      particle.init(
        x: x,
        y: y,
        velocityX: cos(angle) * speed,
        velocityY: sin(angle) * speed - 2.0, // initial upward boost
        lifetime: lifetime,
        r: r,
        g: g,
        b: b,
        size: 2.0 + _rng.nextDouble() * 4.0,
      );

      _active.add(particle);
      spawned++;
    }
    return spawned;
  }

  // ── Update ────────────────────────────────────────────────────────────────

  /// Advances all active particles by one frame.
  /// Returns the number of particles that died this frame.
  int update() {
    int died = 0;
    for (var i = _active.length - 1; i >= 0; i--) {
      final particle = _active[i];
      final alive = particle.update(gravity: gravity);

      if (!alive) {
        // Return to pool — ZERO GC pressure
        _pool.release(particle);
        _active.removeAt(i);
        died++;
      }
    }
    return died;
  }

  // ── Diagnostics ───────────────────────────────────────────────────────────

  void printState(int frame) {
    final m = _pool.metrics;
    print('Frame $frame: active=${_active.length.toString().padLeft(4)} '
        '| pool: ${m.activeCount}/${m.totalSize} in-use '
        '| acquired: ${m.totalAcquired} '
        '| released: ${m.totalReleased} '
        '| exhausted: ${m.exhaustionCount}');
  }

  void printFinalReport() {
    print('\n${"─" * 60}');
    print('FINAL POOL METRICS');
    print('${"─" * 60}');
    print(_pool.metrics);
    print('${"─" * 60}');
  }

  void dispose() {
    // Release all still-active particles before disposing
    for (final p in List.of(_active)) {
      _pool.release(p);
    }
    _active.clear();
    _pool.dispose();
  }
}

// ─── Demo Simulation ──────────────────────────────────────────────────────────

void main() {
  print('╔══════════════════════════════════════════╗');
  print('║  Particle System — object_pool Demo      ║');
  print('║  Simulating 120 frames @ 60fps           ║');
  print('╚══════════════════════════════════════════╝\n');

  final system = ParticleSystem(maxParticles: 800, gravity: 0.3, seed: 12345);

  // Pre-warm during "level load"
  print('Pre-warming pool to 800 particles...');
  print('Pool ready.\n');

  const totalFrames = 120;

  for (var frame = 0; frame < totalFrames; frame++) {
    // ── Scheduled explosions
    if (frame == 0) {
      final n = system.emit(x: 400, y: 300, count: 100, r: 255, g: 80, b: 20);
      print('🔥 Frame $frame: Explosion 1 — spawned $n particles');
    }
    if (frame == 15) {
      final n = system.emit(x: 700, y: 200, count: 80, r: 50, g: 150, b: 255);
      print('💧 Frame $frame: Water burst — spawned $n particles');
    }
    if (frame == 30) {
      final n = system.emit(
          x: 200, y: 500, count: 120, r: 200, g: 255, b: 100, maxSpeed: 8.0);
      print('✨ Frame $frame: Mega spark — spawned $n particles');
    }
    if (frame == 50) {
      final n = system.emit(
          x: 600,
          y: 400,
          count: 150,
          r: 255,
          g: 215,
          b: 0,
          minLifetime: 40,
          maxLifetime: 80);
      print('🌟 Frame $frame: Gold burst — spawned $n particles');
    }
    if (frame == 80) {
      // Stress test — try to spawn more than pool allows
      final n = system.emit(x: 400, y: 300, count: 300, r: 255, g: 0, b: 120);
      print('💥 Frame $frame: Overflow test — requested 300, spawned $n');
    }

    // ── Update physics
    system.update();

    // ── Print state every 10 frames
    if (frame % 10 == 0) {
      system.printState(frame);
    }
  }

  system.printFinalReport();

  print('\n✅ Simulation complete.');
  print('Total frames: $totalFrames');
  print('Key insight: zero heap allocations after initial prewarm.');
  print('Every "new particle" was actually a pool.acquire() — O(1), no GC.\n');

  system.dispose();
}
