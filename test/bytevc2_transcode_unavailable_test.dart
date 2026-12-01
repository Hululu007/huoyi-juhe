import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/bytevc2_transcode.dart';
import 'package:fqapp/services/episode_source_cache.dart';

/// The no-transcoder world, kept in its own file: `available()` caches its
/// first answer on the service singleton for the whole process, so the two
/// worlds can never share one test process.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fanrenxiuxian/bytevc2verify');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'available') return false;
      return null;
    });
  });

  tearDownAll(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('bytevc2 without a transcoder keeps the core rejection verdict',
      () async {
    final source = EpisodeSource(
      'https://example.invalid/v.mp4',
      'abcd',
      const [],
      null,
      const [],
      const {},
      '',
      false,
      bytevc2Codec,
    );
    await expectLater(
      Bytevc2TranscodeService.playable(
        Chapter(itemId: 'epX', title: 'epX', volumeName: ''),
        source,
      ),
      throwsA(
        isA<ApiException>().having(
          (e) => e.message,
          'message',
          bytevc2UnsupportedError,
        ),
      ),
    );
  });

  test('normal sources still pass through without a transcoder', () async {
    final source = EpisodeSource('https://example.invalid/v.mp4', 'abcd');
    final result = await Bytevc2TranscodeService.playable(
      Chapter(itemId: 'epY', title: 'epY', volumeName: ''),
      source,
    );
    expect(identical(result, source), isTrue);
  });
}
