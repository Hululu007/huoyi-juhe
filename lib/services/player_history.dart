import 'dart:async';

import '../models/media_item.dart';
import 'library_store.dart';

/// Shares pending playback writes across page instances and the detail page's
/// resume action. Captured progress must finish saving before it is read again.
class PlayerHistory {
  static final _writes = Expando<Future<void>>('playback history writes');

  /// Upper bound on waiting for the previous write in the chain. A healthy
  /// step finishes in milliseconds. A step that never finishes was
  /// registered in a zone that has been discarded since (its continuations
  /// can never run again — e.g. a departing page's fire-and-forget progress
  /// report issued from a FakeAsync zone in tests); waiting for it forever
  /// would poison every later save and load for the rest of the session.
  /// Proceeding past it drops only that one abandoned write.
  static const _stuckWriteEscape = Duration(seconds: 1);

  final ReaderStore store;

  PlayerHistory(this.store);

  /// The future to chain behind: the pending write, raced against a
  /// root-zone escape timer. The timer lives in the root zone so it is
  /// driven by the event loop itself, independent of the lifetime of
  /// whatever zone the pending write was registered in. In healthy
  /// operation the write always wins the race and behavior is unchanged.
  Future<void> _chainHead() {
    final previous = _writes[store];
    if (previous == null) return Future<void>.value();
    return Future.any([
      previous,
      Zone.root.run(() => Future<void>.delayed(_stuckWriteEscape)),
    ]);
  }

  Future<Map<String, dynamic>?> load(String bookId) async {
    await _chainHead();
    return store.historyEntry(bookId);
  }

  Future<void> save(Map<String, dynamic> entry, {double watchedSeconds = 0}) {
    final guard = ReadingDataWriteGuard(store);
    final snapshot = Map<String, dynamic>.from(entry);
    final write = _chainHead()
        .then((_) async {
          if (guard.canWriteReadTime && watchedSeconds > 0) {
            try {
              await store.accumulateReadTime(
                snapshot['id'] as String,
                snapshot['kind'] == 'manju' ? 'manju' : 'video',
                watchedSeconds,
              );
            } catch (_) {
              // A statistics failure must not discard the resume position.
            }
          }
          if (!guard.canWriteHistory) return;
          await store.addHistory(snapshot);
        })
        .catchError((Object _) {});
    _writes[store] = write;
    return write;
  }
}

/// Prefer the stable episode identity; older entries only stored an index.
int? resumeEpisodeIndex(Map<String, dynamic>? saved, List<Chapter> episodes) {
  final id = saved?['episodeId'] ?? saved?['chapterId'];
  if (id is String && id.isNotEmpty) {
    final index = episodes.indexWhere((episode) => episode.itemId == id);
    return index < 0 ? null : index;
  }
  final index = saved?['episode'];
  if (index is! num ||
      !index.isFinite ||
      index != index.truncateToDouble() ||
      index < 0 ||
      index >= episodes.length) {
    return null;
  }
  return index.toInt();
}
