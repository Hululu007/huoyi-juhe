import 'package:fqapp/models/book_comment.dart';
import 'package:fqapp/models/chapter_ideas.dart';
import 'package:fqapp/services/reader_preferences.dart';
import 'package:fqapp/widgets/reader/reader_ideas_sheet.dart';
import 'package:fqapp/widgets/reader/reader_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

ChapterIdeas _ideas() => ChapterIdeas.fromPayload(const {
  'code': 0,
  'data': {
    'data': {
      '0': {
        'count': 12,
        'infos': [
          {'comment_id': 'a1'},
        ],
      },
    },
  },
});

/// Pumps the panel with the composer bar enabled, the way the reader opens it.
Future<void> _pumpSheet(
  WidgetTester tester, {
  required ReaderThemePreset preset,
  String body = '第一段的段评',
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: ReaderIdeasSheet(
          ideas: _ideas(),
          preset: preset,
          onCompose: () {},
          loadComments: (_, _) async => BookCommentPage(
            comments: [BookComment(id: 'a1', text: body)],
            totalCount: 12,
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

BoxDecoration _decoration(WidgetTester tester, String key) =>
    tester.widget<Container>(find.byKey(Key(key))).decoration! as BoxDecoration;

/// Every colour the publish bar paints, keyed by the official slot it feeds.
Map<String, Color?> _barColors(WidgetTester tester) {
  final bar = _decoration(tester, 'reader-ideas-composer-bar');
  return {
    'bar': bar.color,
    'divider': (bar.border! as Border).top.color,
    'field': _decoration(tester, 'reader-ideas-composer-field').color,
    'hint': tester
        .widget<Text>(find.byKey(const Key('reader-ideas-composer-hint')))
        .style
        ?.color,
    'icon': tester
        .widget<Icon>(find.byKey(const Key('reader-ideas-composer-icon')))
        .color,
  };
}

/// The `@昵称` span the comment body rendered, if any.
TextSpan? _mentionSpan(WidgetTester tester) {
  for (final rich in tester.widgetList<RichText>(find.byType(RichText))) {
    TextSpan? hit;
    rich.text.visitChildren((span) {
      if (span is TextSpan && (span.text ?? '').startsWith('@')) {
        hit = span;
        return false;
      }
      return true;
    });
    if (hit != null) return hit;
  }
  return null;
}

void main() {
  group('段评发布条取色', () {
    testWidgets('浅色主题：五个位各自取自主题', (tester) async {
      await _pumpSheet(tester, preset: ReaderThemePreset.light);
      final preset = ReaderThemePreset.light;
      final colors = _barColors(tester);

      expect(colors['bar'], preset.paraCommentBarColor);
      expect(colors['divider'], preset.paraCommentDividerColor);
      expect(colors['field'], preset.paraCommentFieldColor);
      expect(colors['hint'], preset.paraCommentHintColor);
      expect(colors['icon'], preset.paraCommentIconColor);
      // 旧实现把非夜间输入框底色写死成 0xFFF2F2F2，这里守住不再回头。
      expect(colors['field'], isNot(const Color(0xFFF2F2F2)));
      expect(colors['hint'], isNot(const Color(0xFF999999)));
    });

    testWidgets('墨水屏主题：同一批位跟着换，且与浅色确实不同', (tester) async {
      await _pumpSheet(tester, preset: ReaderThemePreset.light);
      final light = _barColors(tester);

      await _pumpSheet(tester, preset: ReaderThemePreset.eink);
      final eink = _barColors(tester);
      final einkPreset = ReaderThemePreset.eink;

      expect(eink['bar'], einkPreset.paraCommentBarColor);
      expect(eink['divider'], einkPreset.paraCommentDividerColor);
      expect(eink['field'], einkPreset.paraCommentFieldColor);
      expect(eink['hint'], einkPreset.paraCommentHintColor);
      expect(eink['icon'], einkPreset.paraCommentIconColor);

      for (final slot in light.keys) {
        expect(eink[slot], isNot(light[slot]), reason: '$slot 未随主题变化');
      }
    });
  });

  group('段评正文与 @提及', () {
    testWidgets('正文取 paraCommentTextColor', (tester) async {
      await _pumpSheet(tester, preset: ReaderThemePreset.parchment);

      final body = tester.widget<Text>(find.text('第一段的段评'));
      expect(
        body.style?.color,
        ReaderThemePreset.parchment.paraCommentTextColor,
      );
    });

    testWidgets('@提及渲染用 mention 位，两套主题各自生效', (tester) async {
      await _pumpSheet(
        tester,
        preset: ReaderThemePreset.light,
        body: '@书友 这段写得真好',
      );
      final lightSpan = _mentionSpan(tester);
      expect(lightSpan?.text, '@书友');
      expect(
        lightSpan?.style?.color,
        ReaderThemePreset.light.paraCommentMentionColor,
      );

      await _pumpSheet(
        tester,
        preset: ReaderThemePreset.eink,
        body: '@书友 这段写得真好',
      );
      final einkSpan = _mentionSpan(tester);
      expect(
        einkSpan?.style?.color,
        ReaderThemePreset.eink.paraCommentMentionColor,
      );
      expect(einkSpan?.style?.color, isNot(lightSpan?.style?.color));
    });

    testWidgets('没有 @ 的正文保持普通 Text，不被当成提及', (tester) async {
      await _pumpSheet(tester, preset: ReaderThemePreset.light, body: '没有提及');

      expect(find.text('没有提及'), findsOneWidget);
      expect(_mentionSpan(tester), isNull);
    });
  });
}
