import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/player_history.dart';

import 'support/controlled_player.dart';

/// A departing page's last progress report can be issued from a zone that
/// is discarded immediately afterwards (in tests: a FakeAsync zone that is
/// never flushed again). The chain step registered there can never run, so
/// that one write may be lost — but it must not poison the chain: later
/// loads must not hang behind it and later saves must still land.
void main() {
  test(
    'a save issued from a discarded zone does not hang later loads',
    () async {
      final store = ControlledReaderStore();
      FakeAsync().run((_) {
        unawaited(
          PlayerHistory(store).save({
            'id': 'book',
            'episodeId': '7',
            'position': 42,
          }),
        );
        // The FakeAsync zone is discarded here without ever being flushed,
        // so the chain step registered in it can never execute.
      });
      // The load must return instead of waiting on the abandoned write
      // forever (the abandoned tick itself may be dropped).
      await PlayerHistory(store).load('book').timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw StateError('load hung behind an abandoned save'),
      );
      // And the chain is alive again for ordinary saves.
      await PlayerHistory(
        store,
      ).save({'id': 'book', 'episodeId': '8', 'position': 43});
      final entry = await PlayerHistory(store).load('book');
      expect(entry?['episodeId'], '8');
      expect(entry?['position'], 43);
    },
  );

  test(
    'an abandoned save in the middle of the chain does not block recovery',
    () async {
      final store = ControlledReaderStore();
      await PlayerHistory(
        store,
      ).save({'id': 'book', 'episodeId': '1', 'position': 10});
      FakeAsync().run((_) {
        unawaited(
          PlayerHistory(store).save({
            'id': 'book',
            'episodeId': '2',
            'position': 20,
          }, watchedSeconds: 3),
        );
      });
      final entry = await PlayerHistory(store).load('book').timeout(
        const Duration(seconds: 5),
        onTimeout: () =>
            throw StateError('load hung behind an abandoned save'),
      );
      // The healthy save before the abandoned one is still what loads see.
      expect(entry?['episodeId'], '1');
      expect(entry?['position'], 10);
      // A later save chains past the abandoned link and lands.
      await PlayerHistory(
        store,
      ).save({'id': 'book', 'episodeId': '3', 'position': 30});
      final recovered = await PlayerHistory(store).load('book');
      expect(recovered?['episodeId'], '3');
      expect(recovered?['position'], 30);
    },
  );
}
