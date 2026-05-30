import '../pool_entry.dart';
import '../pool_strategy.dart';
import '../poolable.dart';

/// An overflow strategy that **forcibly reclaims** the oldest in-use object
/// when the pool is exhausted.
///
/// When all objects are checked out, [ReplaceStrategy] scans the active
/// entries to find the one that has been in use the longest (determined by
/// [PoolEntry.lastAcquiredAt]). That entry is forcibly released and
/// immediately re-acquired for the new caller.
///
/// If [T] implements [Poolable], [Poolable.onRelease] is called on the
/// forcibly reclaimed object before handing it back. This gives the object
/// a chance to clean up before being repurposed.
///
/// ## ⚠️ Important Warning
///
/// The original caller that checked out the forcibly-replaced object still
/// holds a reference to it. After replacement, that reference becomes
/// **stale** — the object now belongs to the new caller. The original
/// caller must either:
///
/// 1. Check a validity flag (`isActive`, `generation`, etc.) before using
///    the object after any `await` point.
/// 2. Use the pool only in single-threaded/synchronous contexts where
///    forced replacement is safe (e.g., sound effect channels).
///
/// ## When to Use
///
/// - **Sound effect channels** — the oldest sound is usually the least
///   audible; replacing it is acceptable.
/// - **Visual particle effects** — the oldest particle is farthest along
///   its lifecycle and nearly invisible; safe to reuse.
/// - **Screen-space decorations** — any system where "newest = most
///   important" and stale objects can be safely interrupted.
///
/// ## Example
///
/// ```dart
/// // Sound pool with at most 32 simultaneous effects.
/// // When all 32 are playing, the oldest is silently replaced.
/// final soundPool = ObjectPool<SoundChannel>(
///   factory: () => SoundChannel(),
///   initialSize: 32,
///   maxSize: 32,
///   strategy: const ReplaceStrategy(),
/// );
///
/// void playSoundEffect(String assetPath) {
///   final channel = soundPool.acquire()!; // ReplaceStrategy never returns null
///   channel.play(assetPath);
/// }
/// ```
final class ReplaceStrategy<T> implements PoolOverflowStrategy<T> {
  /// Creates a [ReplaceStrategy].
  const ReplaceStrategy();

  @override
  PoolEntry<T>? onPoolExhausted(
    List<PoolEntry<T>> allEntries,
    T Function() factory,
  ) {
    if (allEntries.isEmpty) return null;

    // ── Find the in-use entry that has been checked out the longest ───────
    //
    // We iterate in REVERSE insertion order so that when two entries share
    // the same `lastAcquiredAt` timestamp (possible on low-resolution
    // clocks such as Windows ~15 ms timer), the entry that was acquired
    // first is still chosen.  Entries are appended to `allEntries` during
    // pre-allocation in LIFO free-list order, meaning the entry that is
    // *popped first* (i.e. acquired first) sits at the *end* of the list.
    // Scanning from the end therefore naturally encounters the oldest
    // acquisition first, giving it priority even on equal timestamps.
    PoolEntry<T>? oldest;

    for (var i = allEntries.length - 1; i >= 0; i--) {
      final entry = allEntries[i];
      if (!entry.inUse) continue; // Already free — should not happen here.

      if (oldest == null) {
        oldest = entry;
        continue;
      }

      final entryTime = entry.lastAcquiredAt;
      final oldestTime = oldest.lastAcquiredAt;

      if (entryTime == null) {
        // Never acquired — treat as infinitely old.
        oldest = entry;
      } else if (oldestTime != null && entryTime.isBefore(oldestTime)) {
        oldest = entry;
      }
    }

    if (oldest == null) return null;

    // ── Forcibly release the oldest entry ─────────────────────────────────
    // Notify the object that it is being reclaimed (Poolable hook).
    if (oldest.object is Poolable) {
      (oldest.object as Poolable).onRelease();
    }

    // Mark as available so the pool's accounting is correct.
    // The pool's acquire() logic will immediately re-mark it as inUse.
    // Set wasReclaimed so acquire() knows to skip the onAcquire() call
    // (onRelease() was already called above; calling onAcquire() immediately
    // after would undo the release-time state reset visible to callers).
    oldest.inUse = false;
    oldest.wasReclaimed = true;

    return oldest;
  }
}
