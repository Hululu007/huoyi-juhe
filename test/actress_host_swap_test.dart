// 换域名（「更换播放源码链接」）验收（2026-12-05 对齐批，口
// 径与鸿蒙影视优化批 18 例对齐）：
// 1. authority 匹配纯函数：字面/带端口/userinfo/无路径/大写/
//    带空格/一字段多处/路径含串不命中——只换 authority 段。
// 2. 目标锁定纯逻辑：清单里有 who's 老域名它就是唯一可换源，
//    没有回 null、不拿别家顶上。
// 3. 真库夹具 A（丽影六列、7 个别家域名＋who's 老域名横跨播
//    放/封面/头像/分类封面，含大写与带空格变体）：盘点计数对
//    平；换后只有 v-proxy 被换、其余域名逐字不变；按列报数
//    对平；备份落点存在且与原库逐字一致；点名别家域名被拒、
//    零写入。
// 4. 夹具 B：老域名只在封面列的行，换后封面换、播放不动。
// 5. 夹具 C：无 v-proxy 库 → noLegacy、零写入（文件逐字不
//    变）、不产生备份。
// 6. 对话框：无老域名明示「不用换」且替换钮不可点；有老域名
//    清单标可换/不换，换完结果按列报数、窗不关、清单就地刷
//    新到不用换态。
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:sqflite/sqflite.dart';

import 'package:fqapp/actress/actress_host_swap.dart';
import 'package:fqapp/actress/actress_host_swap_dialog.dart';

import 'actress_magnet_library_test.dart' show FfiDatabase;

Future<Database> _ffiOpener(String dbPath, {required bool readOnly}) async =>
    FfiDatabase.open(dbPath);

Future<Directory> _tempDir(String label) =>
    Directory.systemTemp.createTemp('hostswap_${label}_');

Future<String> _makeDb(
  Directory dir,
  String name,
  List<String> statements,
) async {
  final dbPath = path.join(dir.path, name);
  final db = await FfiDatabase.open(dbPath);
  try {
    for (final sql in statements) {
      await db.execute(sql);
    }
  } finally {
    await db.close();
  }
  return dbPath;
}

Future<List<Map<String, Object?>>> _dump(
  String dbPath,
  String table,
  String orderBy,
) async {
  final db = await FfiDatabase.open(dbPath);
  try {
    return await db.rawQuery('SELECT * FROM "$table" ORDER BY $orderBy');
  } finally {
    await db.close();
  }
}

/// 丽影六列多域名夹具：who's 老域名 9 条（播放 5＋封面 2＋头
/// 像 2，含大写/带空格变体与一字段多集），别家 7 个播放域名
/// 各 1 条＋封面/头像/分类封面别家各 1 条，外加一条「路径里
/// 含老域名串、authority 是别家」的防误伤行。
List<String> _fixtureA() => [
  'CREATE TABLE videos (vod_id INTEGER PRIMARY KEY, title TEXT, '
      'pic_url TEXT, m3u8_url TEXT, vod_play_url TEXT)',
  'CREATE TABLE actresses (id INTEGER PRIMARY KEY, name TEXT, avatar TEXT)',
  'CREATE TABLE video_actress (vod_id INTEGER, actress_id INTEGER)',
  'CREATE TABLE video_category (vod_id INTEGER, main_category TEXT)',
  'CREATE TABLE index_categories (id INTEGER PRIMARY KEY, name TEXT, '
      'cover_image TEXT)',
  "INSERT INTO videos VALUES (1, '片一', "
      "'https://v-proxy.imgcaches.cc/c/1.jpg', "
      "'https://v-proxy.imgcaches.cc/a/1.m3u8', "
      "'https://v-proxy.imgcaches.cc/a/1.mp4')",
  "INSERT INTO videos VALUES (2, '片二', "
      "'https://pic.onlycdn.net/x.jpg', "
      "'https://V-PROXY.IMGCACHES.CC/b/2.m3u8', '')",
  "INSERT INTO videos VALUES (3, '片三', '', "
      "'https://v-proxy.imgcaches.cc /c/3.m3u8', '')",
  "INSERT INTO videos VALUES (4, '片四', '', '', "
      "'第1集\$https://v-proxy.imgcaches.cc/d/4.m3u8"
      "#第2集\$https://cdn.other.net/d/4b.m3u8')",
  "INSERT INTO videos VALUES (5, '片五', '', "
      "'https://cdn.other.net/v-proxy.imgcaches.cc/5.m3u8', '')",
  "INSERT INTO videos VALUES (6, '外一', '', "
      "'https://v3-2.lbv3lb2025.com/v/6.m3u8', '')",
  "INSERT INTO videos VALUES (7, '外二', '', "
      "'https://cdn.swcdn88.com:5278/v/7.m3u8', '')",
  "INSERT INTO videos VALUES (8, '外三', '', "
      "'https://kjbwhcnao.com/v/8.m3u8', '')",
  "INSERT INTO videos VALUES (9, '外四', '', "
      "'https://vostrely.com/v/9.m3u8', '')",
  "INSERT INTO videos VALUES (10, '外五', '', "
      "'https://www.lbbf9.com/v/10.m3u8', '')",
  "INSERT INTO videos VALUES (11, '外六', '', "
      "'https://jkhabkrqjbj.com/v/11.m3u8', '')",
  "INSERT INTO videos VALUES (12, '外七', '', "
      "'https://v.didiv26.com/v/12.m3u8', '')",
  "INSERT INTO actresses VALUES (1, '甲', "
      "'https://v-proxy.imgcaches.cc/av/1.jpg')",
  "INSERT INTO actresses VALUES (2, '乙', "
      "'https://V-PROXY.IMGCACHES.CC/av/2.jpg')",
  "INSERT INTO actresses VALUES (3, '丙', "
      "'https://streamfastpro.net/av/3.jpg')",
  "INSERT INTO index_categories VALUES (1, '分类一', "
      "'https://v-proxy.imgcaches.cc/cat/1.jpg')",
  "INSERT INTO index_categories VALUES (2, '分类二', "
      "'https://eemmhh01.net/cat/2.jpg')",
];

void main() {
  group('authority 匹配纯函数', () {
    (String, int) swap(String v) => swapAuthorityInUrlText(
      v,
      fromAuthority: whosLegacyPlayHost,
      toHost: whosCurrentPlayHost,
    );

    test('字面形态：只换 authority，路径参数不动', () {
      final (out, hits) = swap(
        'https://v-proxy.imgcaches.cc/a/b.m3u8?token=v-proxy.imgcaches.cc',
      );
      expect(hits, 1);
      expect(
        out,
        'https://v.hersav.me/a/b.m3u8?token=v-proxy.imgcaches.cc',
      );
    });

    test('带端口：整段 authority 换掉，老端口不保留', () {
      // 盘点/替换的单位是完整 authority（host:port）：源带端口
      // 时按带端口的 authority 认，命中后整段换成不带端口的
      // 新域名（老端口是老源站的、不保留）——与对照成品口径
      // 一致（其夹具里带端口的是别家 cdn.swcdn88.com:5278）。
      final (out, hits) = swapAuthorityInUrlText(
        'https://v-proxy.imgcaches.cc:8080/a.m3u8',
        fromAuthority: 'v-proxy.imgcaches.cc:8080',
        toHost: whosCurrentPlayHost,
      );
      expect(hits, 1);
      expect(out, 'https://v.hersav.me/a.m3u8');
      // 裸域名口径不误认带端口的别家 authority。
      final (out2, hits2) = swap('https://cdn.swcdn88.com:5278/a.m3u8');
      expect(hits2, 0);
      expect(out2, 'https://cdn.swcdn88.com:5278/a.m3u8');
    });

    test('userinfo 保留，只换后半', () {
      final (out, hits) = swap('https://user:pw@v-proxy.imgcaches.cc/a');
      expect(hits, 1);
      expect(out, 'https://user:pw@v.hersav.me/a');
    });

    test('无路径只参数也换', () {
      final (out, hits) = swap('https://v-proxy.imgcaches.cc?x=1');
      expect(hits, 1);
      expect(out, 'https://v.hersav.me?x=1');
    });

    test('大写 host、域名后带空格都命中', () {
      expect(swap('https://V-PROXY.IMGCACHES.CC/a').$1, 'https://v.hersav.me/a');
      expect(
        swap('https://v-proxy.imgcaches.cc /a').$1,
        'https://v.hersav.me/a',
      );
    });

    test('一字段多处：只换老域名那处，别家逐字不动', () {
      final (out, hits) = swap(
        '第1集\$https://v-proxy.imgcaches.cc/d/4.m3u8'
        '#第2集\$https://cdn.other.net/d/4b.m3u8',
      );
      expect(hits, 1);
      expect(
        out,
        '第1集\$https://v.hersav.me/d/4.m3u8'
        '#第2集\$https://cdn.other.net/d/4b.m3u8',
      );
    });

    test('路径里含老域名串、authority 是别家：不命中逐字不变', () {
      const v = 'https://cdn.other.net/v-proxy.imgcaches.cc/5.m3u8';
      final (out, hits) = swap(v);
      expect(hits, 0);
      expect(out, v);
    });

    test('目标锁定：有老域名它是唯一源、没有回 null', () {
      expect(
        hostSwapSourceOf(const [
          (host: 'cdn.other.net', count: 3),
          (host: whosLegacyPlayHost, count: 2),
        ]),
        whosLegacyPlayHost,
      );
      expect(
        hostSwapSourceOf(const [(host: 'cdn.other.net', count: 3)]),
        isNull,
      );
    });
  });

  group('真库夹具', () {
    test('夹具A：多域名库只换 v-proxy、按列报数、备份逐字一致', () async {
      final dir = await _tempDir('a');
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = await _makeDb(dir, 'a.db', _fixtureA());
      final backupDir = Directory(path.join(dir.path, 'backups'));
      final beforeBytes = await File(dbPath).readAsBytes();
      final videosBefore = await _dump(dbPath, 'videos', 'vod_id');

      // 盘点：老域名 9 条，别家域名都在清单里。
      final readDb = await FfiDatabase.open(dbPath);
      late List<HostSwapStat> stats;
      try {
        final columns = await discoverHostSwapColumns(readDb);
        stats = await inventoryHostSwap(readDb, columns);
      } finally {
        await readDb.close();
      }
      final byHost = {for (final s in stats) s.host: s.count};
      expect(byHost[whosLegacyPlayHost], 9, reason: '盘点：$byHost');
      expect(byHost['cdn.swcdn88.com:5278'], 1);
      // 盘点按每字段第一处 authority 归属（与对照成品同口径）：
      // r4 多集字段第一处是 v-proxy、整行记在它名下，cdn.other
      // .net 只剩 r5 的 1 条（替换时字段内每一处都会查，不漏）。
      expect(byHost['cdn.other.net'], 1);
      expect(hostSwapSourceOf(stats), whosLegacyPlayHost);

      final result = await rewriteWhosHostInDbFile(
        dbPath,
        toHost: whosCurrentPlayHost,
        opener: _ffiOpener,
        backupDirResolver: () async => backupDir,
      );
      expect(result.error, isNull);
      expect(result.rowsChanged, 9);
      expect(result.rowsByColumn[hostSwapRolePlay], 5);
      expect(result.rowsByColumn[hostSwapRoleCover], 2);
      expect(result.rowsByColumn[hostSwapRoleAvatar], 2);

      // 备份：存在且与改前原库逐字一致。
      expect(result.backupPath, isNotNull);
      expect(await File(result.backupPath!).readAsBytes(), beforeBytes);

      // 换后：老域名行落新域名，其余逐字不变。
      final videosAfter = await _dump(dbPath, 'videos', 'vod_id');
      String cell(List<Map<String, Object?>> rows, int id, String col) =>
          rows.firstWhere((r) => r['vod_id'] == id)[col]?.toString() ?? '';
      expect(cell(videosAfter, 1, 'm3u8_url'), 'https://v.hersav.me/a/1.m3u8');
      expect(cell(videosAfter, 1, 'vod_play_url'), 'https://v.hersav.me/a/1.mp4');
      expect(cell(videosAfter, 1, 'pic_url'), 'https://v.hersav.me/c/1.jpg');
      expect(cell(videosAfter, 2, 'm3u8_url'), 'https://v.hersav.me/b/2.m3u8');
      expect(cell(videosAfter, 3, 'm3u8_url'), 'https://v.hersav.me/c/3.m3u8');
      expect(
        cell(videosAfter, 4, 'vod_play_url'),
        '第1集\$https://v.hersav.me/d/4.m3u8'
        '#第2集\$https://cdn.other.net/d/4b.m3u8',
      );
      // 防误伤行与别家 7 行逐字不变。
      for (final id in [5, 6, 7, 8, 9, 10, 11, 12]) {
        expect(
          cell(videosAfter, id, 'm3u8_url'),
          cell(videosBefore, id, 'm3u8_url'),
          reason: 'vod_id=$id 不该动',
        );
      }
      final actresses = await _dump(dbPath, 'actresses', 'id');
      expect(actresses[0]['avatar'], 'https://v.hersav.me/av/1.jpg');
      expect(actresses[1]['avatar'], 'https://v.hersav.me/av/2.jpg');
      expect(actresses[2]['avatar'], 'https://streamfastpro.net/av/3.jpg');
      final cats = await _dump(dbPath, 'index_categories', 'id');
      expect(cats[0]['cover_image'], 'https://v.hersav.me/cat/1.jpg');
      expect(cats[1]['cover_image'], 'https://eemmhh01.net/cat/2.jpg');

      // 换完再盘点：老域名清零。
      final readDb2 = await FfiDatabase.open(dbPath);
      try {
        final columns = await discoverHostSwapColumns(readDb2);
        final stats2 = await inventoryHostSwap(readDb2, columns);
        expect(hostSwapSourceOf(stats2), isNull);
      } finally {
        await readDb2.close();
      }
    });

    test('夹具A2：点名别家域名被拒、零写入', () async {
      final dir = await _tempDir('a2');
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = await _makeDb(dir, 'a2.db', _fixtureA());
      final beforeBytes = await File(dbPath).readAsBytes();
      final result = await rewriteWhosHostInDbFile(
        dbPath,
        toHost: whosCurrentPlayHost,
        fromHost: 'v3-2.lbv3lb2025.com',
        opener: _ffiOpener,
        backupDirResolver: () async => Directory(path.join(dir.path, 'bk')),
      );
      expect(result.error, contains('只换 who'));
      expect(result.rowsChanged, 0);
      expect(await File(dbPath).readAsBytes(), beforeBytes);
    });

    test('夹具B：老域名只在封面，播放不动', () async {
      final dir = await _tempDir('b');
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = await _makeDb(dir, 'b.db', [
        'CREATE TABLE videos (vod_id INTEGER PRIMARY KEY, title TEXT, '
            'pic_url TEXT, m3u8_url TEXT, vod_play_url TEXT)',
        "INSERT INTO videos VALUES (1, '片', "
            "'https://v-proxy.imgcaches.cc/p/1.jpg', "
            "'https://cdn.other.net/p/1.m3u8', '')",
      ]);
      final result = await rewriteWhosHostInDbFile(
        dbPath,
        toHost: whosCurrentPlayHost,
        opener: _ffiOpener,
        backupDirResolver: () async => Directory(path.join(dir.path, 'bk')),
      );
      expect(result.error, isNull);
      expect(result.rowsChanged, 1);
      expect(result.rowsByColumn[hostSwapRoleCover], 1);
      expect(result.rowsByColumn[hostSwapRolePlay], isNull);
      final rows = await _dump(dbPath, 'videos', 'vod_id');
      expect(rows.single['pic_url'], 'https://v.hersav.me/p/1.jpg');
      expect(rows.single['m3u8_url'], 'https://cdn.other.net/p/1.m3u8');
    });

    test('夹具C：无 v-proxy → 不用换、零写入、无备份', () async {
      final dir = await _tempDir('c');
      addTearDown(() => dir.delete(recursive: true));
      final dbPath = await _makeDb(dir, 'c.db', [
        'CREATE TABLE videos (vod_id INTEGER PRIMARY KEY, title TEXT, '
            'pic_url TEXT, m3u8_url TEXT, vod_play_url TEXT)',
        "INSERT INTO videos VALUES (1, '片', "
            "'https://pic.onlycdn.net/p.jpg', "
            "'https://cdn.other.net/p.m3u8', '')",
      ]);
      final beforeBytes = await File(dbPath).readAsBytes();
      final backupDir = Directory(path.join(dir.path, 'bk'));
      final result = await rewriteWhosHostInDbFile(
        dbPath,
        toHost: whosCurrentPlayHost,
        opener: _ffiOpener,
        backupDirResolver: () async => backupDir,
      );
      expect(result.noLegacy, isTrue);
      expect(result.rowsChanged, 0);
      expect(result.backupPath, isNull);
      expect(await File(dbPath).readAsBytes(), beforeBytes);
      expect(await backupDir.exists(), isFalse);
    });
  });

  group('对话框', () {
    // 等待口径照 actress_local_db_page_test 的 _until：runAsync
    // 只包一截真实延迟放行真 IO，pump/点按一律在假时钟区做
    // （整段包进 runAsync 会挂死）。
    Future<void> until(
      WidgetTester tester,
      bool Function() ready, {
      int rounds = 60,
    }) async {
      for (var i = 0; i < rounds; i++) {
        if (ready()) return;
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 100)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    Future<void> openDialog(
      WidgetTester tester, {
      required String dbPath,
      required Directory backupDir,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showHostSwapDialog(
                  context,
                  dbPath: dbPath,
                  libraryName: '测试库',
                  opener: _ffiOpener,
                  backupDirResolver: () async => backupDir,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pump();
    }

    testWidgets('无老域名：明示不用换、替换钮不可点', (tester) async {
      late Directory dir;
      late String dbPath;
      await tester.runAsync(() async {
        dir = await _tempDir('dlg_c');
        dbPath = await _makeDb(dir, 'c.db', [
          'CREATE TABLE videos (vod_id INTEGER PRIMARY KEY, title TEXT, '
              'pic_url TEXT, m3u8_url TEXT, vod_play_url TEXT)',
          "INSERT INTO videos VALUES (1, '片', '', "
              "'https://cdn.other.net/p.m3u8', '')",
        ]);
      });
      addTearDown(() => dir.delete(recursive: true));
      await openDialog(
        tester,
        dbPath: dbPath,
        backupDir: Directory(path.join(dir.path, 'bk')),
      );
      await until(
        tester,
        () => find.textContaining('不用换').evaluate().isNotEmpty,
      );
      expect(find.textContaining('不用换'), findsWidgets);
      final button = tester.widget<TextButton>(
        find.widgetWithText(TextButton, '批量替换'),
      );
      expect(button.onPressed, isNull);
    });

    testWidgets('有老域名：清单标记、换完按列报数、窗不关清单刷新', (
      tester,
    ) async {
      late Directory dir;
      late String dbPath;
      await tester.runAsync(() async {
        dir = await _tempDir('dlg_a');
        dbPath = await _makeDb(dir, 'a.db', _fixtureA());
      });
      addTearDown(() => dir.delete(recursive: true));
      await openDialog(
        tester,
        dbPath: dbPath,
        backupDir: Directory(path.join(dir.path, 'bk')),
      );
      await until(
        tester,
        () => find.textContaining('可换').evaluate().isNotEmpty,
      );
      expect(find.textContaining('可换'), findsWidgets);
      expect(find.textContaining('不换'), findsWidgets);
      await tester.tap(find.widgetWithText(TextButton, '批量替换'));
      await until(
        tester,
        () => find.textContaining('已换 9 条').evaluate().isNotEmpty,
      );
      expect(find.textContaining('已换 9 条'), findsOneWidget);
      expect(find.textContaining('播放 5 条'), findsOneWidget);
      expect(find.textContaining('封面 2 条'), findsOneWidget);
      expect(find.textContaining('头像 2 条'), findsOneWidget);
      // 窗还在、清单已刷新到不用换态。
      expect(find.textContaining('更换播放源码链接'), findsOneWidget);
      expect(find.textContaining('不用换'), findsWidgets);
    });
  });
}
