import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/player_tracks.dart';
import 'package:fqapp/services/subtitle_sub_convert.dart';

void main() {
  group('MicroDVD .sub 解析', () {
    test('帧率声明行生效，帧号换算成时间，斜体与换行标记转换', () {
      const text = '{1}{1}25.000\n'
          '{50}{100}第一句\n'
          '{125}{150}{y:i}斜体|换行\n';
      final cues = parseMicroDvdSub(text);
      expect(cues.length, 2);
      expect(cues[0].start, const Duration(seconds: 2));
      expect(cues[0].end, const Duration(seconds: 4));
      expect(cues[0].text, '第一句');
      expect(cues[1].text, '<i>斜体\n换行</i>');
    });

    test('无帧率声明时用缺省 25fps', () {
      final cues = parseMicroDvdSub('{25}{50}一句');
      expect(cues.single.start, const Duration(seconds: 1));
      expect(cues.single.end, const Duration(seconds: 2));
    });

    test('GBK 编码的台词能解出来（UTF-8 失败回落 GBK）', () {
      // 「中」GBK = D6 D0；整行 UTF-8 解码必然失败，走 GBK 路。
      final bytes = <int>[
        ...ascii.encode('{0}{25}'),
        0xD6, 0xD0,
        0x0A,
      ];
      final result = convertSubBytesToSrt(bytes);
      expect(result.ok, isTrue);
      expect(result.srt, contains('中'));
      expect(result.srt, contains('00:00:00,000 --> 00:00:01,000'));
    });
  });

  group('SubViewer .sub 解析', () {
    test('头块跳过，时间戳与 [br] 换行正确', () {
      const text = '[INFORMATION]\n'
          '[TITLE]测试\n'
          '[SUBTITLE]\n'
          '00:00:01.00,00:00:03.50\n'
          '第一行[br]第二行\n'
          '\n'
          '00:00:04.00,00:00:05.25\n'
          'Next line\n';
      final cues = parseSubViewerSub(text);
      expect(cues.length, 2);
      expect(cues[0].start, const Duration(seconds: 1));
      expect(cues[0].end, const Duration(milliseconds: 3500));
      expect(cues[0].text, '第一行\n第二行');
      expect(cues[1].start, const Duration(seconds: 4));
    });
  });

  group('判型与坏文件', () {
    test('VobSub 二进制头认得出，转换明确拒绝并给中文原因', () {
      final bytes = <int>[0x00, 0x00, 0x01, 0xBA, 0x44, 0x00, 0x04];
      expect(detectSubFileKind(bytes), SubFileKind.vobSub);
      final result = convertSubBytesToSrt(bytes);
      expect(result.ok, isFalse);
      expect(result.errorZh, contains('VobSub'));
    });

    test('认不出的内容给中文提示、不抛', () {
      final result = convertSubBytesToSrt(utf8.encode('随便一段文字\n第二行'));
      expect(result.ok, isFalse);
      expect(result.errorZh, unknownSubZh);
    });

    test('形状对但没有条目时给中文提示', () {
      final result = convertSubBytesToSrt(utf8.encode('{1}{1}25.000\n'));
      expect(result.ok, isFalse);
      expect(result.errorZh, emptySubZh);
    });
  });

  group('同名配对判定', () {
    test('同基名多格式都配，异名不配', () {
      final paired = pairedSubtitleFileNames('Movie.mp4', <String>[
        'Movie.sub',
        'Movie.srt',
        'Other.sub',
        'Movie.nfo',
      ]);
      expect(paired, <String>['Movie.sub', 'Movie.srt']);
    });

    test('带点号发布标签的片名：全名同名与语言后缀都配得上', () {
      const video = 'My.Movie.2024.WEB-DL.x264.mp4';
      final paired = pairedSubtitleFileNames(video, <String>[
        'My.Movie.2024.WEB-DL.x264.sub',
        'My.Movie.2024.WEB-DL.x264.zh.sub',
        'My.Movie.2024.WEB-DL.x264.简体.sub',
        'My.Movie.2024.WEB-DL.sub', // 少一段标签，不配
        'My.Movie.2024.WEB-DL.x264.en.srt',
      ]);
      expect(paired, <String>[
        'My.Movie.2024.WEB-DL.x264.sub',
        'My.Movie.2024.WEB-DL.x264.zh.sub',
        'My.Movie.2024.WEB-DL.x264.简体.sub',
        'My.Movie.2024.WEB-DL.x264.en.srt',
      ]);
      expect(pairedSubtitleLang('My.Movie.2024.WEB-DL.x264.简体.sub'), 'zh');
      expect(pairedSubtitleLang('My.Movie.2024.WEB-DL.x264.en.srt'), 'en');
      expect(pairedSubtitleLang('My.Movie.2024.WEB-DL.x264.sub'), '');
    });

    test('大小写不敏感', () {
      expect(
        pairedSubtitleFileNames('movie.mp4', <String>['MOVIE.SUB']),
        <String>['MOVIE.SUB'],
      );
    });
  });

  group('白名单放行 .sub', () {
    test('parseExternalSubtitles 不再丢弃 .sub 条目', () {
      final subs = parseExternalSubtitles(<Object?>[
        <String, dynamic>{'url': 'https://x/a.sub', 'name': '中文', 'lang': 'zh'},
      ]);
      expect(subs.length, 1);
      expect(subs.single.format, 'sub');
    });
  });

  group('起播前预处理（真实文件 IO）', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUp(() {
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        return Directory.systemTemp.path;
      });
    });

    test('本地视频同目录 MicroDVD .sub 自动配对并转成 SRT 挂载', () async {
      final dir = await Directory.systemTemp.createTemp('subpair');
      addTearDown(() => dir.delete(recursive: true));
      final video = File('${dir.path}/Clip.2024.WEB-DL.mp4');
      await video.writeAsBytes(<int>[0]);
      await File(
        '${dir.path}/Clip.2024.WEB-DL.sub',
      ).writeAsString('{1}{1}25.000\n{25}{50}配对字幕\n');
      final notes = <String>[];
      final subs = await prepareExternalSubtitles(
        const <ExternalSubtitle>[],
        videoUrl: Uri.file(video.path).toString(),
        onNote: notes.add,
      );
      expect(subs.length, 1);
      expect(subs.single.format, 'srt');
      expect(subs.single.url, startsWith('file://'));
      final converted = await File(
        Uri.parse(subs.single.url).toFilePath(),
      ).readAsString();
      expect(converted, contains('配对字幕'));
      expect(converted, contains('00:00:01,000 --> 00:00:02,000'));
    });

    test('同目录 VobSub 被跳过并给出中文原因，不崩不假挂', () async {
      final dir = await Directory.systemTemp.createTemp('subvob');
      addTearDown(() => dir.delete(recursive: true));
      final video = File('${dir.path}/Film.mkv');
      await video.writeAsBytes(<int>[0]);
      await File('${dir.path}/Film.sub').writeAsBytes(<int>[
        0x00, 0x00, 0x01, 0xBA, 0x44, 0x00,
      ]);
      await File('${dir.path}/Film.idx').writeAsString('# VobSub index');
      final notes = <String>[];
      final subs = await prepareExternalSubtitles(
        const <ExternalSubtitle>[],
        videoUrl: Uri.file(video.path).toString(),
        onNote: notes.add,
      );
      expect(subs, isEmpty);
      expect(notes.join(), contains('VobSub'));
    });

    test('远程视频不扫目录，普通格式原样透传', () async {
      final subs = await prepareExternalSubtitles(
        const <ExternalSubtitle>[
          ExternalSubtitle(url: 'https://x/a.srt', format: 'srt'),
        ],
        videoUrl: 'https://x/v.mp4',
      );
      expect(subs.length, 1);
      expect(subs.single.url, 'https://x/a.srt');
    });
  });
}
