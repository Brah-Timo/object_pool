/// Thrown by [ObjectPool.release] when an invalid release is detected.
///
/// An invalid release occurs in two scenarios:
///
/// 1. **Foreign object** — The object being released was not created by
///    this pool (i.e., it was created with `new T()` directly, or it
///    belongs to a different pool instance).
///
/// 2. **Double release** — The object has already been returned to the
///    pool and is in the available (free) state. Releasing it again would
///    corrupt the pool's free list and lead to the same object being
///    returned to two different callers simultaneously.
///
/// Both scenarios are **programming errors** (bugs in calling code) and
/// should never happen in correct programs. This exception exists to
/// surface them during development and testing rather than causing silent
/// data corruption.
///
/// ## How to Prevent
///
/// - Use [ObjectPool.use] or [ObjectPool.useAsync] for scoped
///   acquire/release — they guarantee correct pairing automatically.
/// - Nullify your local reference after calling [ObjectPool.release]:
///   ```dart
///   pool.release(obj);
///   obj = null; // prevents accidental double-release
///   ```
/// - Use [Poolable.onRelease] to set a flag (e.g., `active = false`)
///   and check it before releasing:
///   ```dart
///   if (particle.active) pool.release(particle);
///   ```
///
/// ## Example
///
/// ```dart
/// final obj = pool.acquire()!;
/// pool.release(obj);
///
/// // Bug: releasing again!
/// try {
///   pool.release(obj); // ← throws PoolInvalidReleaseException
/// } on PoolInvalidReleaseException catch (e) {
///   print(e); // → PoolInvalidReleaseException: Double-release detected...
/// }
/// ```
final class PoolInvalidReleaseException implements Exception {
  /// Human-readable description of why the release was rejected.
  final String message;

  /// Creates a [PoolInvalidReleaseException] with the given [message].
  const PoolInvalidReleaseException(this.message);

  @override
  String toString() => 'PoolInvalidReleaseException: $message';
}
