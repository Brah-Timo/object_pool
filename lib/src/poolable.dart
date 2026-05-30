/// An optional interface for objects managed by an [ObjectPool].
///
/// Implementing [Poolable] gives the pool the ability to automatically:
/// - Reset the object to a pristine state before handing it to a new
///   caller via [onAcquire].
/// - Perform cleanup (clear references, close handles) when the object
///   is returned via [onRelease].
/// - Validate that the object is still usable via [isValid]. Objects
///   that return `false` are discarded and replaced with a fresh factory
///   instance (requires `validateOnAcquire: true` in [ObjectPool]).
///
/// ## Implementation Guidelines
///
/// ### [onAcquire]
/// Called **immediately before** the object is returned to the caller.
/// The object's fields are in the state left by the *previous* [onRelease]
/// call (i.e., already reset). Use [onAcquire] to perform any setup that
/// must happen at the moment of acquisition, not before (e.g., recording
/// a timestamp, marking a flag).
///
/// ### [onRelease]
/// Called **immediately after** the object is returned to the pool.
/// This is the most important hook: clear every reference to other
/// objects (to prevent keeping them alive for the GC), reset all numeric
/// fields to safe defaults, and cancel any timers/subscriptions.
///
/// > **Rule of thumb:** After [onRelease], the object must look exactly
/// > as if it had just been created by the factory.
///
/// ### [isValid]
/// A fast, synchronous check. Return `false` only when the underlying
/// resource the object wraps has become permanently unusable (e.g., a
/// closed socket, an expired token). The pool will discard and replace
/// invalid objects when `validateOnAcquire: true`.
///
/// ## Example
///
/// ```dart
/// class Particle implements Poolable {
///   double x = 0, y = 0;
///   double velocityX = 0, velocityY = 0;
///   double lifetime = 0;
///   bool active = false;
///
///   void init({
///     required double x,
///     required double y,
///     required double vx,
///     required double vy,
///     required double life,
///   }) {
///     this.x = x; this.y = y;
///     velocityX = vx; velocityY = vy;
///     lifetime = life;
///   }
///
///   @override
///   void onAcquire() {
///     active = true; // mark as live when taken from pool
///   }
///
///   @override
///   void onRelease() {
///     // Reset everything so the next caller gets a clean slate
///     x = 0; y = 0;
///     velocityX = 0; velocityY = 0;
///     lifetime = 0;
///     active = false;
///   }
///
///   @override
///   bool get isValid => true; // Particles are always reusable
/// }
/// ```
///
/// ## Non-Poolable Objects
///
/// [Poolable] is **not required**. You can pool any Dart class. For
/// non-[Poolable] types you are responsible for resetting object state
/// before using it after acquisition.
abstract interface class Poolable {
  /// Called by the pool **before** returning this object to a caller
  /// via [ObjectPool.acquire] or [ObjectPool.acquireOrThrow].
  ///
  /// Use to: mark the object as active, record acquisition timestamp,
  /// initialise counters that must start fresh on every use.
  ///
  /// The object is already in its clean/reset state at this point
  /// (because [onRelease] was called when it was last returned).
  void onAcquire();

  /// Called by the pool **after** this object is returned via
  /// [ObjectPool.release].
  ///
  /// Use to:
  /// - **Null out object references** — critical to prevent the pool
  ///   from keeping otherwise-garbage objects alive (a common memory
  ///   leak pattern).
  /// - Reset all mutable fields to safe zero/default values.
  /// - Cancel timers, close streams, or remove listeners.
  ///
  /// After this method returns the object must be in a state
  /// equivalent to being freshly constructed.
  void onRelease();

  /// Whether this object is still valid and safe to reuse.
  ///
  /// Evaluated only when `validateOnAcquire: true` is passed to
  /// [ObjectPool]. If `false`, the pool discards this object and
  /// creates a fresh one via the factory.
  ///
  /// Keep this a fast, synchronous check — it is called on the hot path.
  ///
  /// Examples of when to return `false`:
  /// - A wrapped TCP socket has been disconnected.
  /// - An authentication token has expired.
  /// - An underlying native resource has been released.
  bool get isValid;
}
