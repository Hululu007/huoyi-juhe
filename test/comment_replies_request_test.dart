import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/services/api_client.dart';
import 'package:fqapp/services/app_log.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Two suites share this file:
/// * the #503 paragraph-reply lookup (`paragraphCommentReplies` tries the
///   comment's own group, then book id, then chapter id);
/// * the #560 diagnostics on the shared `commentReplies` underneath it —
///   request/received/response/error stages are logged with counts only,
///   never reply bodies.
void main() {
  setUp(() => AppLog.instance.clear());

  List<String> replyLogs() => AppLog.instance.entries
      .where((entry) => entry.tag == 'comment-replies')
      .map((entry) => entry.message)
      .toList();

  test('段评回复使用评论组，旧列表缺组时也可按章节查找', () async {
    final groups = <String>[];
    final transport = MockClient((request) async {
      final query = request.url.queryParameters;
      expect(query['comment_source'], '503');
      expect(query['book_id'], 'book-1');
      final group = query['group_id']!;
      groups.add(group);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode({
            'code': 0,
            'data': {
              'data_list': [
                if (group != 'book-1')
                  {
                    'reply': {
                      'reply_id': 'reply-1',
                      'common': {
                        'content': {'text': '段评回复'},
                      },
                    },
                  },
              ],
            },
          }),
        ),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');
    final withGroup = await api.paragraphCommentReplies(
      'book-1',
      'chapter-1',
      const BookComment(id: 'comment-1', groupId: 'comment-group'),
    );
    expect(withGroup.replies.single.text, '段评回复');
    expect(groups, ['comment-group']);
    groups.clear();

    final fallback = await api.paragraphCommentReplies(
      'book-1',
      'chapter-1',
      const BookComment(id: 'comment-1'),
    );
    expect(fallback.replies.single.text, '段评回复');
    expect(groups, ['book-1', 'chapter-1']);
  });

  test('请求与结果按序号配对，记录条数不记录正文', () async {
    final requests = <Uri>[];
    final transport = MockClient((request) async {
      requests.add(request.url);
      return http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'reply_list': [],
            'comment_list_info': {'total': 0},
          },
        }),
        200,
      );
    });
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    final page = await api.commentReplies(
      'book-1',
      'comment-1',
      groupId: 'book-1',
    );
    expect(page.replies, isEmpty);

    final url = requests.single;
    expect(url.queryParameters['comment_source'], '501');
    expect(url.queryParameters['count'], '20');
    expect(url.queryParameters['book_id'], 'book-1');
    expect(url.queryParameters['group_id'], 'book-1');

    final logs = replyLogs();
    expect(logs, hasLength(3));
    expect(logs[0], contains('request=1 event=request'));
    expect(logs[0], contains('"comment_source":"501"'));
    expect(logs[1], contains('event=received comment=comment-1 http=200'));
    expect(logs.last, contains('http=200 code=0 raw=0 parsed=0 total=0'));
  });

  test('回复诊断区分上游条数和解析条数，不记录响应正文', () async {
    final transport = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'reply_list': [
              {
                'reply_id': 'r1',
                'Common': {
                  'content': {'text': 'private reply text'},
                },
              },
              {'unexpected': 'private malformed reply'},
            ],
            'comment_list_info': {'total': 2},
          },
        }),
        200,
      ),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    final page = await api.commentReplies('b', 'c', groupId: 'g');
    expect(page.replies.single.text, 'private reply text');
    final logs = replyLogs().join('\n');
    expect(logs, contains('http=200 code=0 raw=2 parsed=1 total=2'));
    expect(logs, isNot(contains('private')));
  });

  test('请求失败记 error 日志并原样抛出', () async {
    final transport = MockClient((_) async => http.Response('offline', 503));
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    await expectLater(
      api.commentReplies('b', 'c', groupId: 'g'),
      throwsA(isA<ApiException>()),
    );
    final logs = replyLogs();
    expect(logs.first, contains('event=request'));
    expect(logs, contains(contains('event=error comment=c http=503')));
  });

  test('段评走 503 命名空间，序号跨请求递增', () async {
    final transport = MockClient(
      (_) async => http.Response(
        jsonEncode({
          'code': 0,
          'data': {
            'reply_list': [],
            'comment_list_info': {'total': 0},
          },
        }),
        200,
      ),
    );
    addTearDown(transport.close);
    final api = ApiClient(client: transport, baseUrl: 'http://localhost:9000');

    await api.commentReplies('b', 'c', groupId: 'b', commentSource: 503);
    await api.commentReplies('b', 'c', groupId: 'b', commentSource: 503);
    final logs = replyLogs();
    final requests = logs
        .where((line) => line.contains('event=request'))
        .toList();
    expect(requests, hasLength(2));
    expect(requests[0], contains('request=1 event=request'));
    expect(requests[1], contains('request=2 event=request'));
    expect(
      logs.firstWhere((line) => line.contains('event=request')),
      contains('"comment_source":"503"'),
    );
  });
}
