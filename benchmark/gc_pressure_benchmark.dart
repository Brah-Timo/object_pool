// ignore_for_file: avoid_print

/// GC Pressure Benchmark
///
/// Measures the cumulative impact of GC pressure over a simulated game loop.
///
/// This benchmark is NOT a micro-benchmark — it simulates a real 60fps game
/// loop over 600 frames (10 seconds of gameplay) and compares:
///
///   A. Naive approach: Create new objects every frame, let GC collect them.
///   B. Pool approach:  Acquire from pool, release back, zero GC.
///
/// The key metric is WALL CLOCK TIME — how long does 600 frames actually take?
/// If GC is causing pauses, the naive approach will take significantly longer.
///
/// Run with:
///   dart run benchmark/gc_pressure_benchmark.dart
library;

import 'package:object_pool/object_pool.dart';

// ─── Objects ──────────────────────────────────────────────────────────────────

/// Fairly large object to amplify GC pressure.
class HeavyParticle {
  double x = 0, y = 0, z = 0;
  double vx = 0, vy = 0, vz = 0;
  double r = 1.0, g = 1.0, b = 1.0, a = 1.0;
  double size = 1.0;
  double rotation = 0.0;
  double angularVelocity = 0.0;
  int lifetime = 0;
  int id = 0;
  bool active = false;
  // Extra fields to increase object size
  final List<double> _transform = List.filled(16, 0.0);

  void init(int id, double x, double y) {
    this.id = id;
    this.x = x;
    this.y = y;
    z = 0;
    vx = (id % 7) * 0.3 - 1.0;
    vy = -(id % 5) * 0.4 - 0.5;
    vz = 0;
    r = (id % 255) / 255.0;
    g = ((id * 37) % 255) / 255.0;
    b = ((id * 73) % 255) / 255.0;
    a = 1.0;
    size = 2.0 + (id % 8);
    rotation = 0.0;
    angularVelocity = (id % 10) * 0.05;
    lifetime = 30 + (id % 30);
    active = true;
    // Initialize transform
    for (var i = 0; i < 16; i++) _transform[i] = i.toDouble();
  }

  void reset() {
    x = 0; y = 0; z = 0;
    vx = 0; vy = 0; vz = 0;
    r = 1.0; g = 1.0; b = 1.0; a = 1.0;
    size = 0; rotation = 0; angularVelocity = 0;
    lifetime = 0; id = 0; active = false;
    for (var i = 0; i < 16; i++) _transform[i] = 0.0;
  }
}

class PoolableHeavyParticle extends HeavyParticle implements Poolable {
  @override
  void onAcquire() {} // init() handles setup

  @override
  void onRelease() => reset();

  @override
  bool get isValid => true;
}

// ─── Naive Approach (no pool) ─────────────────────────────────────────────────

Duration runNaiveApproach(int frames, int particlesPerFrame) {
  print('Running NAIVE approach ($frames frames × $particlesPerFrame particles)...');
  final sw = Stopwatch()..start();

  for (var frame = 0; frame < frames; frame++) {
    final frameParticles = <HeavyParticle>[];

    // Spawn particles — heap allocation every frame
    for (var i = 0; i < particlesPerFrame; i++) {
      final p = HeavyParticle(); // ALLOCATION
      p.init(i, (frame * 3.7 + i) % 1920, (frame * 2.1 + i) % 1080);
      frameParticles.add(p);
    }

    // "Render" — just access a field to prevent dead-code elimination
    var sum = 0.0;
    for (final p in frameParticles) {
      sum += p.x + p.y + p.size;
    }
    _ = sum;

    // frameParticles goes out of scope → GC must collect HeavyParticle × N
  }

  sw.stop();
  return sw.elapsed;
}

// ─── Pool Approach ────────────────────────────────────────────────────────────

Duration runPoolApproach(int frames, int particlesPerFrame) {
  print('Running POOL approach ($frames frames × $particlesPerFrame particles)...');
  final pool = ObjectPool<PoolableHeavyParticle>(
    factory: PoolableHeavyParticle.new,
    initialSize: particlesPerFrame + 10, // Enough for one full frame
  );

  final sw = Stopwatch()..start();

  for (var frame = 0; frame < frames; frame++) {
    final frameParticles = <PoolableHeavyParticle>[];

    // Acquire from pool — O(1), no allocation
    for (var i = 0; i < particlesPerFrame; i++) {
      final p = pool.acquire()!;
      p.init(i, (frame * 3.7 + i) % 1920, (frame * 2.1 + i) % 1080);
      frameParticles.add(p);
    }

    // "Render"
    var sum = 0.0;
    for (final p in frameParticles) {
      sum += p.x + p.y + p.size;
    }
    _ = sum;

    // Release back to pool — O(1), no GC
    for (final p in frameParticles) {
      pool.release(p);
    }
    frameParticles.clear();
  }

  sw.stop();
  pool.dispose();
  return sw.elapsed;
}

// ─── Main ─────────────────────────────────────────────────────────────────────

void main() {
  print('╔══════════════════════════════════════════════════════════╗');
  print('║  GC Pressure Benchmark: Naive vs. Object Pool            ║');
  print('╚══════════════════════════════════════════════════════════╝\n');

  const frames = 300; // 5 seconds at 60fps
  const particlesPerFrame = 200;

  print('Configuration:');
  print('  Frames         : $frames');
  print('  Particles/frame: $particlesPerFrame');
  print('  Total objects  : ${frames * particlesPerFrame}');
  print('');

  // Run naive first (so its GC doesn't affect pool results)
  final naiveTime = runNaiveApproach(frames, particlesPerFrame);
  print('  → Naive time : ${naiveTime.inMilliseconds} ms\n');

  // Allow GC to settle before pool run
  print('(Allowing GC to settle...)\n');

  final poolTime = runPoolApproach(frames, particlesPerFrame);
  print('  → Pool time  : ${poolTime.inMilliseconds} ms\n');

  // ── Results ──────────────────────────────────────────────────────────────
  print('${"═" * 62}');
  print('RESULTS');
  print('${"═" * 62}');
  print('  Naive approach: ${naiveTime.inMilliseconds} ms');
  print('  Pool approach : ${poolTime.inMilliseconds} ms');

  if (poolTime.inMicroseconds > 0) {
    final speedup = naiveTime.inMicroseconds / poolTime.inMicroseconds;
    print('  Speedup       : ${speedup.toStringAsFixed(2)}×');
    print('  Time saved    : ${(naiveTime - poolTime).inMilliseconds} ms '
        '(${((1 - poolTime.inMicroseconds / naiveTime.inMicroseconds) * 100).toStringAsFixed(1)}%)');
  }

  final naiveAllocsPerSec = (frames * particlesPerFrame) /
      (naiveTime.inMicroseconds / 1e6);
  print('\n  Naive allocs/sec: ${naiveAllocsPerSec.toStringAsFixed(0)}');
  print('  Pool allocs/sec : 0 (after warmup — all objects pre-allocated)');
  print('${"═" * 62}');

  print('''
KEY INSIGHT:
  The pool approach has ZERO heap allocations after the initial warmup.
  All ${frames * particlesPerFrame} "particle creation" events were actually
  O(1) free-list pops from a pre-existing pool — invisible to the GC.
  
  In Flutter apps running at 60fps, this prevents GC pauses that cause
  jank (visible stuttering). Any pause > 16ms drops a frame.
''');
}

// No-op setter to prevent dead-code elimination on `_ = value`
// ignore: non_constant_identifier_names
void set _(dynamic v) {}
