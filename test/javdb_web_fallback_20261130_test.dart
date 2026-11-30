// JavDB 网页路兜底（2026-11-30 同步火蚁修法）：接口搜索现
// 要登录、jar 版内置账号已被封（搜索回 JWTVerificationError、
// 开会话回「帳號已被禁用」），凡走搜索定位的补全链恒失败。
// 本组验证：
// - 网页作品页纯解析（演员库侧 javdb_api.dart 与详情侧
//   actress_javdb_api.dart 两套同形产出）对真页夹具的产出；
// - 剧照补图（actressJavdbStillsSupplement）接口路断链时落
//   网页路补上剧照、两路全灭保持空且失败有落盘日志（注入
//   sink 截获）；
// - 详情补充（actressJavdbSupplement）接口路断链时落网页路
//   补演员/剧照/评分/标签，磁力保持空（接口路专属不冒充）；
//   接口路健康时仍走接口路、网页路不触发；
// - 片库详情补全（fillFilmDetailByCode）经补充函数同享兜底。
//
// 夹具是 2026-11-30 晚本机经代理实拉的 javdb.pw 真页
// （NNOD-001 搜索页与作品页），与火蚁侧同批实拉件一致。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import '../lib/actress/actress_javdb_api.dart';
import '../lib/actress/actress_online_detail.dart';
import '../lib/actress/javdb_api.dart' as javdb_a;
import '../lib/services/film_detail_fill.dart';

String _fixture(String name) =>
    File('test/fixtures/$name').readAsStringSync();

String get _searchHtml => _fixture('javdb_web_search_nnod001.html');
String get _movieHtml => _fixture('javdb_web_movie_nnod001.html');

/// 接口路断链时的统一回信：搜索接口现要登录的真信封。
String get _jwtEnvelope => jsonEncode({
  'success': 0,
  'action': 'JWTVerificationError',
  'message': '請登錄帳號',
  'data': null,
});

/// 演员库侧客户端（javdb_api.dart）：API 地址一律回 JWT 信
/// 封，网页镜像回真页夹具。
javdb_a.JavdbApiClient _clientA({bool webAlive = true}) {
  return javdb_a.JavdbApiClient(
    fetch: (url) async {
      if (url.contains('/api/')) return _jwtEnvelope;
      if (!webAlive) return '<html><body>down</body></html>';
      if (url.contains('/search?')) return _searchHtml;
      if (url.contains('/v/')) return _movieHtml;
      return '';
    },
  );
}

/// 详情侧客户端（actress_javdb_api.dart）：同上分发。
JavdbApiClient _clientB({bool webAlive = true}) {
  return JavdbApiClient(
    fetch: (url) async {
      if (url.contains('/api/')) return _jwtEnvelope;
      if (!webAlive) return '<html><body>down</body></html>';
      if (url.contains('/search?')) return _searchHtml;
      if (url.contains('/v/')) return _movieHtml;
      return '';
    },
  );
}

void main() {
  group('网页作品页解析（两套客户端同形产出）', () {
    test('演员库侧解析器：演员/剧照/封面/评分/标签/片商发行', () {
      final extra = javdb_a.javdbParseMoviePageHtml(_movieHtml);
      expect(extra.actors.map((a) => a.name), ['波多野结衣', '柏木纯吉']);
      expect(extra.stills, hasLength(21));
      expect(extra.stills.every((u) => u.contains('_l_')), isTrue);
      expect(extra.poster, contains('/covers/'));
      expect(extra.score, '4.35');
      expect(extra.scoreCount, 0, reason: '网页无评分人数，不编、留 0');
      expect(extra.tags, containsAll(['女教师', '巨乳', '单体作品']));
      expect(extra.extraInfo, contains(('制作商', 'JET映像')));
      expect(extra.extraInfo, contains(('发行商', '别馆')));
      expect(extra.originTitle, isNotEmpty);
      expect(extra.originTitle, isNot(contains('JavDB')));
      expect(extra.originTitle, isNot(startsWith('NNOD-001')));
    });

    test('详情侧解析器：同页同产出', () {
      final extra = javdbParseMoviePageHtml(_movieHtml);
      expect(extra.actors.map((a) => a.name), ['波多野结衣', '柏木纯吉']);
      expect(extra.stills, hasLength(21));
      expect(extra.poster, contains('/covers/'));
      expect(extra.score, '4.35');
      expect(extra.scoreCount, 0);
      expect(extra.extraInfo, contains(('制作商', 'JET映像')));
    });

    test('空页/坏页回空（两套解析器）', () {
      expect(javdb_a.javdbParseMoviePageHtml('').actors, isEmpty);
      expect(javdb_a.javdbParseMoviePageHtml('<html>x</html>').stills, isEmpty);
      expect(javdbParseMoviePageHtml('').actors, isEmpty);
      expect(javdbParseMoviePageHtml('<html>x</html>').stills, isEmpty);
    });
  });

  group('演员库侧网页路客户端', () {
    test('searchMovieOnWeb 番号等价命中、异番号回 null', () async {
      final client = _clientA();
      final hit = await client.searchMovieOnWeb('NNOD-001');
      expect(hit, isNotNull);
      expect(hit!.id, 'yxY4Gg');
      expect(hit.number, 'NNOD-001');
      expect(await client.searchMovieOnWeb('XXXX-999'), isNull);
    });

    test('movieExtraOnWeb 与解析器同产出', () async {
      final extra = await _clientA().movieExtraOnWeb('yxY4Gg');
      expect(extra.stills, hasLength(21));
      expect(extra.actors.map((a) => a.name), contains('波多野结衣'));
    });
  });

  group('剧照补图兜底（actressJavdbStillsSupplement）', () {
    final logs = <String>[];
    setUp(() {
      logs.clear();
      javdb_a.javdbEnrichLogSink = logs.add;
    });
    tearDown(() => javdb_a.javdbEnrichLogSink = null);

    test('接口路 JWT 断链 → 落网页路补上 21 张、接口失败有日志', () async {
      final stills = await actressJavdbStillsSupplement(
        current: const [],
        code: 'NNOD-001',
        client: _clientA(),
      );
      expect(stills, hasLength(21));
      expect(logs.any((l) => l.startsWith('stills api code=NNOD-001')), isTrue);
    });

    test('三路全灭保持空、JavDB 两路失败各记一条日志', () async {
      final stills = await actressJavdbStillsSupplement(
        current: const [],
        code: 'NNOD-001',
        client: _clientA(webAlive: false),
        // 集成对账（20261130+3）：合入 1wk 批后本函数尾部多了
        // 1wk 剧照补位一路，此用例验的是全灭保持空，故注入空实现
        // 让三路全灭；1wk 补位本身由 magnet_web_sources 等测试覆盖。
        onewkStills: (_) async => const [],
      );
      expect(stills, isEmpty);
      expect(logs.any((l) => l.startsWith('stills api code=NNOD-001')), isTrue);
      expect(logs.any((l) => l.startsWith('stills web code=NNOD-001')), isTrue);
    });

    test('已有剧照不发请求、原样返回', () async {
      final stills = await actressJavdbStillsSupplement(
        current: const ['https://x/own.jpg'],
        code: 'NNOD-001',
        client: _clientA(),
      );
      expect(stills, ['https://x/own.jpg']);
      expect(logs, isEmpty);
    });
  });

  group('详情补充兜底（actressJavdbSupplement）', () {
    final logs = <String>[];
    setUp(() {
      logs.clear();
      javdbEnrichLogSink = logs.add;
    });
    tearDown(() => javdbEnrichLogSink = null);

    test('接口路 JWT 断链 → 网页路补演员/剧照/评分，磁力保持空', () async {
      final result = await actressJavdbSupplement(
        code: 'NNOD-001',
        client: _clientB(),
      );
      expect(result, isNotNull);
      expect(result!.movie.number, 'NNOD-001');
      expect(result.extra.actors.map((a) => a.name), ['波多野结衣', '柏木纯吉']);
      expect(result.extra.stills, hasLength(21));
      expect(result.extra.score, '4.35');
      expect(result.extra.poster, contains('/covers/'));
      expect(result.magnets, isEmpty, reason: '磁力是接口路专属，网页路不冒充');
      expect(
        logs.any((l) => l.startsWith('supplement api code=NNOD-001')),
        isTrue,
      );
    });

    test('两路全灭回 null、两路失败各记一条日志', () async {
      final result = await actressJavdbSupplement(
        code: 'NNOD-001',
        client: _clientB(webAlive: false),
      );
      expect(result, isNull);
      expect(
        logs.any((l) => l.startsWith('supplement api code=NNOD-001')),
        isTrue,
      );
      expect(
        logs.any((l) => l.startsWith('supplement web code=NNOD-001')),
        isTrue,
      );
    });

    test('接口路健康时走接口路（网页路不触发、磁力照常回）', () async {
      final client = JavdbApiClient(
        fetch: (url) async {
          if (url.contains('api/v2/search')) {
            return jsonEncode({
              'success': 1,
              'data': {
                'movies': [
                  {
                    'id': 'apiId1',
                    'number': 'NNOD-001',
                    'title': '接口标题',
                    'cover_url': 'https://x/cover.jpg',
                    'score': '4.0',
                    'preview_images': [
                      {'large_url': 'https://x/s1.jpg'},
                    ],
                  },
                ],
              },
            });
          }
          if (url.contains('api/v4/movies')) {
            return jsonEncode({
              'success': 1,
              'data': {
                'movie': {
                  'actors': [
                    {'id': 'a1', 'name': '接口演员'},
                  ],
                  'preview_images': [
                    {'large_url': 'https://x/s1.jpg'},
                  ],
                  'score': '4.0',
                },
              },
            });
          }
          if (url.contains('/magnets')) {
            return jsonEncode({
              'success': 1,
              'data': {
                'magnets': [
                  {
                    'hash': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
                    'name': 'NNOD-001 磁力',
                    'size': 1024,
                    'hd': true,
                  },
                ],
              },
            });
          }
          // 网页镜像被打到就是误触发：抛错让网页路回空、结果
          // 断言（非空+接口演员+磁力 1 条）随之失败，不静默。
          throw StateError('web should not be consulted: $url');
        },
      );
      final result = await actressJavdbSupplement(
        code: 'NNOD-001',
        client: client,
      );
      expect(result, isNotNull);
      expect(result!.extra.actors.single.name, '接口演员');
      expect(result.magnets, hasLength(1));
      expect(logs, isEmpty);
    });
  });

  group('片库详情补全同享兜底（fillFilmDetailByCode）', () {
    test('接口断链时经补充函数落网页路：演员/剧照/封面/评分/制作商', () async {
      final fill = await fillFilmDetailByCode(
        code: 'NNOD-001',
        javdbClient: _clientB(),
        dbHandle: (request) async => {'ok': false},
      );
      expect(fill.cast.map((c) => c.name), ['波多野结衣', '柏木纯吉']);
      expect(fill.stills, hasLength(21));
      expect(fill.cover, contains('/covers/'));
      expect(fill.score, '4.35');
      expect(fill.maker, 'JET映像');
      expect(fill.tags, contains('女教师'));
    });
  });
}
