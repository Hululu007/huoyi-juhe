import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/ugc_story.dart';

/// 番茄 UGC 短故事模型（2026-12-03 接入，上游 v1.0.207 移植）：
/// 信息流分页游标只认回包、详情可用性按官方截断/状态字段判。
void main() {
  group('UgcStoryPage.fromPayload', () {
    Map<String, dynamic> feedPayload({
      Object? cells = const [],
      Object? nextOffset = 20,
      Object? hasMore = true,
      Object? sessionId = 'sess-1',
    }) {
      return {
        'data': {
          'cell_view': {'cell_data': cells},
          'next_offset': nextOffset,
          'has_more': hasMore,
          'session_id': sessionId,
        },
      };
    }

    Map<String, dynamic> cell({
      required String postId,
      String bookId = '7001',
      String itemId = '9001',
      String title = '城里来的表哥',
      String coverUrl = 'https://img.example/cover.jpg',
      String coverUri = 'uri-fallback',
      String user = '阿梨',
      String content = '他站在村口，行李箱的轮子坏了一个。',
      String schema = 'dragon1967://post',
    }) {
      return {
        'mixed_data': {
          'post_data': {
            'post_id': postId,
            'relate_book_id': bookId,
            'relate_item_id': itemId,
            'title': title,
            'post_cover': {'web_url': coverUrl, 'web_uri': coverUri},
            'user_info': {'user_name': user},
            'pure_content': content,
            'schema': schema,
          },
        },
      };
    }

    test('parses cards and the server cursor verbatim', () {
      final page = UgcStoryPage.fromPayload(
        feedPayload(
          cells: [
            cell(postId: '101'),
            cell(postId: '102'),
          ],
        ),
      );
      expect(page.items, hasLength(2));
      final first = page.items.first;
      expect(first.postId, '101');
      expect(first.relatedBookId, '7001');
      expect(first.relatedChapterId, '9001');
      expect(first.title, '城里来的表哥');
      expect(first.cover, 'https://img.example/cover.jpg');
      expect(first.author, '阿梨');
      expect(first.summary, contains('行李箱'));
      expect(first.schema, 'dragon1967://post');
      expect(page.nextOffset, 20);
      expect(page.sessionId, 'sess-1');
      expect(page.hasMore, isTrue);
    });

    test('cover falls back to web_uri when web_url is empty', () {
      final page = UgcStoryPage.fromPayload(
        feedPayload(
          cells: [cell(postId: '101', coverUrl: '')],
          hasMore: false,
        ),
      );
      expect(page.items.single.cover, 'uri-fallback');
    });

    test('skips cells without post_data or a post id', () {
      final page = UgcStoryPage.fromPayload(
        feedPayload(
          cells: [
            {'mixed_data': <String, dynamic>{}},
            {'other': 1},
            cell(postId: ''),
            cell(postId: '103'),
          ],
          hasMore: false,
        ),
      );
      expect(page.items.map((e) => e.postId), ['103']);
    });

    test('a legal terminal page may have no cells', () {
      final page = UgcStoryPage.fromPayload(
        feedPayload(cells: const [], nextOffset: null, hasMore: false),
      );
      expect(page.items, isEmpty);
      expect(page.hasMore, isFalse);
      expect(page.nextOffset, isNull);
    });

    test('has_more without next_offset is a malformed page', () {
      expect(
        () => UgcStoryPage.fromPayload(
          feedPayload(cells: [cell(postId: '101')], nextOffset: null),
        ),
        throwsFormatException,
      );
    });

    test('missing data is a malformed page', () {
      expect(() => UgcStoryPage.fromPayload(const {}), throwsFormatException);
    });
  });

  group('UgcStoryDetail.fromPayload', () {
    Map<String, dynamic> detailPayload({
      Object? status = 1,
      Object? privacy = 0,
      Object? html = '<p>正文</p>',
      Object? truncateFlag = 0,
      Object? truncateWordNum = 0,
    }) {
      return {
        'data': {
          'post_id': '101',
          'title': '城里来的表哥',
          'relate_book_id': '7001',
          'relate_item_id': '9001',
          'html_content': html,
          'status': status,
          'ugc_privacy': privacy,
          'truncate_flag': truncateFlag,
          'truncate_word_num': truncateWordNum,
        },
      };
    }

    test('full body with open status is available and complete', () {
      final detail = UgcStoryDetail.fromPayload(detailPayload());
      expect(detail.availability, UgcStoryAvailability.available);
      expect(detail.isTruncated, isFalse);
      expect(detail.relatedBookId, '7001');
      expect(detail.relatedChapterId, '9001');
    });

    test('truncate flag marks the body as a preview', () {
      final detail = UgcStoryDetail.fromPayload(
        detailPayload(truncateFlag: 1, truncateWordNum: 812),
      );
      expect(detail.availability, UgcStoryAvailability.available);
      expect(detail.isTruncated, isTrue);
      expect(detail.truncatedWordCount, 812);
    });

    test('non-open status is unavailable even with a body', () {
      final detail = UgcStoryDetail.fromPayload(detailPayload(status: 2));
      expect(detail.availability, UgcStoryAvailability.unavailable);
    });

    test('restricted privacy with a body is restricted', () {
      final detail = UgcStoryDetail.fromPayload(detailPayload(privacy: 1));
      expect(detail.availability, UgcStoryAvailability.restricted);
    });

    test('empty body is unavailable', () {
      final detail = UgcStoryDetail.fromPayload(detailPayload(html: ''));
      expect(detail.availability, UgcStoryAvailability.unavailable);
    });
  });
}
