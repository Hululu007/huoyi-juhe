import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/media_item.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/bytevc2_transcode.dart';
import 'package:fqapp/services/episode_source_cache.dart';

Chapter _chapter(String id) => Chapter(itemId: id, title: id, volumeName: '');

/// Minimal MP4-looking bytes: a 24-byte `ftyp` box, which is all the
/// service's field check (and the stub transcoder below) ever looks at.
List<int> _mp4Bytes() => [
  0, 0, 0, 24, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d, // ftypisom
  0, 0, 0, 0, 0x69, 0x73, 0x6f, 0x6d, 0x61, 0x76, 0x63, 0x31,
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('fanrenxiuxian/bytevc2verify');
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory tempRoot;
  late HttpServer server;
  var availableCalls = 0;
  var transcodeCalls = 0;
  String? lastKeyHex;
  String? lastInput;

  EpisodeSource bytevc2Source(String url, {String keyHex = 'abcd'}) =>
      EpisodeSource(url, keyHex, const [], true, const [], const {}, '', false,
          bytevc2Codec);

  setUpAll(() async {
    // The test binding swaps in an HttpClient that answers 400 to
    // everything; the pipeline under test downloads for real (from the
    // loopback server below), so restore the platform client.
    HttpOverrides.global = null;
    tempRoot = await Directory.systemTemp.createTemp('bytevc2-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) {
      if (request.uri.path == '/bad.mp4') {
        request.response.statusCode = 500;
      } else {
        request.response.add(_mp4Bytes());
      }
      request.response.close();
    });
    messenger.setMockMethodCallHandler(pathChannel, (call) async {
      if (call.method == 'getTemporaryDirectory') return tempRoot.path;
      return null;
    });
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'available':
          availableCalls++;
          return true;
        case 'transcode':
          transcodeCalls++;
          final args = call.arguments as Map;
          lastKeyHex = args['keyHex'] as String?;
          lastInput = args['input'] as String?;
          final output = args['output'] as String;
          // Force overlap so the concurrency test really races two calls.
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await File(output).writeAsBytes(_mp4Bytes());
          return output;
        default:
          return null;
      }
    });
  });

  tearDownAll(() async {
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(pathChannel, null);
    await server.close(force: true);
    await tempRoot.delete(recursive: true);
  });

  String url(String path) => 'http://127.0.0.1:${server.port}$path';

  test('non-bytevc2 sources pass through untouched', () async {
    final source = EpisodeSource(url('/episode.mp4'), 'abcd');
    final result = await Bytevc2TranscodeService.playable(
      _chapter('plain'),
      source,
    );
    expect(identical(result, source), isTrue);
    expect(availableCalls, 0);
    expect(transcodeCalls, 0);
  });

  test('bytevc2 source is downloaded, transcoded and played from file',
      () async {
    final result = await Bytevc2TranscodeService.playable(
      _chapter('ep1'),
      bytevc2Source(url('/episode.mp4')),
    );
    expect(result.url, startsWith('file://'));
    expect(result.url, endsWith('ep1.h264.mp4'));
    expect(result.keyHex, '');
    expect(result.codec, '');
    expect(result.vertical, isTrue);
    expect(transcodeCalls, 1);
    expect(lastKeyHex, 'abcd');
    expect(lastInput, endsWith('ep1.bytevc2.mp4'));
    final dir = Directory('${tempRoot.path}/bytevc2');
    expect(await File('${dir.path}/ep1.h264.mp4').exists(), isTrue);
    // The encrypted download is removed once the transcode succeeded.
    expect(await File('${dir.path}/ep1.bytevc2.mp4').exists(), isFalse);
  });

  test('a finished transcode is reused, not redone', () async {
    final before = transcodeCalls;
    final result = await Bytevc2TranscodeService.playable(
      _chapter('ep1'),
      bytevc2Source(url('/episode.mp4')),
    );
    expect(result.url, endsWith('ep1.h264.mp4'));
    expect(transcodeCalls, before);
  });

  test('concurrent requests for one episode share one transcode', () async {
    final before = transcodeCalls;
    final results = await Future.wait([
      Bytevc2TranscodeService.playable(
        _chapter('ep2'),
        bytevc2Source(url('/episode.mp4')),
      ),
      Bytevc2TranscodeService.playable(
        _chapter('ep2'),
        bytevc2Source(url('/episode.mp4')),
      ),
    ]);
    expect(results[0].url, results[1].url);
    expect(transcodeCalls, before + 1);
  });

  test('a failed download leaves no partial files behind', () async {
    await expectLater(
      Bytevc2TranscodeService.playable(
        _chapter('ep3'),
        bytevc2Source(url('/bad.mp4')),
      ),
      throwsA(
        isA<ApiException>().having(
          (e) => e.message,
          'message',
          contains('片源下载失败(500)'),
        ),
      ),
    );
    final dir = Directory('${tempRoot.path}/bytevc2');
    expect(await File('${dir.path}/ep3.h264.mp4').exists(), isFalse);
    expect(await File('${dir.path}/ep3.bytevc2.mp4').exists(), isFalse);
  });

  group('EpisodeSource codec contract', () {
    test('fromResponse reads the codec marker', () {
      final source = EpisodeSource.fromResponse({
        'video_url': 'https://example.invalid/v.mp4',
        'key_hex': 'aa',
        'codec': 'bytevc2',
      });
      expect(source.codec, bytevc2Codec);
      final plain = EpisodeSource.fromResponse({
        'video_url': 'https://example.invalid/v.mp4',
      });
      expect(plain.codec, '');
    });

    test('withVariant and withSubs keep the codec', () {
      final source = EpisodeSource.fromResponse({
        'video_url': 'https://example.invalid/v.mp4',
        'codec': 'bytevc2',
        'variants': [
          {'name': '720P', 'url': 'https://example.invalid/v720.mp4'},
        ],
      });
      expect(source.withVariant(source.variants.single).codec, bytevc2Codec);
      expect(source.withSubs(const []).codec, bytevc2Codec);
    });
  });
}
