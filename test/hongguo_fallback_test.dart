import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/hongguo_fallback.dart';

void main() {
  group('剧名归一', () {
    test('去掉全角括号注释与营销后缀', () {
      expect(
        normalizeDramaTitle('闪婚老公是首富（全集）短剧版'),
        '闪婚老公是首富',
      );
      expect(normalizeDramaTitle('【高清】重生之我在古代当皇帝 完整版'), '重生之我在古代当皇帝');
    });

    test('去掉集号后缀（播放页标题常带集号）', () {
      expect(normalizeDramaTitle('闪婚老公是首富 第12集'), '闪婚老公是首富');
      expect(normalizeDramaTitle('重生之我在古代当皇帝 EP08'), '重生之我在古代当皇帝');
    });

    test('兜底命中记在剧上，换一集也认', () {
      expect(hongguoProvenFor('重生之我在古代当皇帝'), isFalse);
      markHongguoProven('重生之我在古代当皇帝 第3集');
      expect(hongguoProvenFor('重生之我在古代当皇帝'), isTrue);
      expect(hongguoProvenFor('总裁夫人马甲掉了'), isFalse);
    });

    test('只留文字与数字', () {
      expect(normalizeDramaTitle('Long Love 星辰 - 2024'), 'longlove星辰2024');
    });
  });

  group('剧名相似度', () {
    test('完全一致为 1', () {
      expect(titleSimilarity('闪婚老公是首富', '闪婚老公是首富'), 1);
    });

    test('加后缀仍算同一部', () {
      expect(
        titleSimilarity('闪婚老公是首富', '闪婚老公是首富短剧版'),
        greaterThan(HongguoFallback.titleThreshold),
      );
    });

    test('不同剧不过线（不串台）', () {
      expect(
        titleSimilarity('闪婚老公是首富', '重生之我在古代当皇帝'),
        lessThan(HongguoFallback.titleThreshold),
      );
      expect(
        titleSimilarity('总裁夫人马甲掉了', '都市神医下山'),
        lessThan(HongguoFallback.titleThreshold),
      );
    });

    test('空串视为不匹配', () {
      expect(titleSimilarity('', '任何剧名'), 0);
      expect(titleSimilarity('任何剧名', '   '), 0);
    });
  });
}
