import 'package:flutter_test/flutter_test.dart';
import 'package:fqapp/services/playback_fallback.dart';
import 'package:fqapp/services/playback_issue.dart';
import 'package:fqapp/services/player_load_diagnostics.dart';

// F1 首帧看门狗：源已拿到、播放器已建好却永远不出首帧时，不再
// 无限转圈。判定类、失败分类、用户文案、诊断白名单四处一起钉住。
void main() {
  group('首帧截止 FirstFrameDeadline', () {
    final t0 = DateTime(2026, 12, 2, 12, 0);

    test('默认截止 15 秒', () {
      expect(FirstFrameDeadline().timeout, const Duration(seconds: 15));
    });

    test('arm 后截止内未过期、到点过期', () {
      final deadline = FirstFrameDeadline();
      expect(deadline.pending, isFalse);
      expect(deadline.expired(t0), isFalse);
      deadline.arm(t0);
      expect(deadline.pending, isTrue);
      expect(deadline.expired(t0.add(const Duration(seconds: 14))), isFalse);
      expect(deadline.expired(t0.add(const Duration(seconds: 15))), isTrue);
      expect(deadline.expired(t0.add(const Duration(seconds: 60))), isTrue);
    });

    test('首帧到达 satisfy 后永不过期', () {
      final deadline = FirstFrameDeadline();
      deadline.arm(t0);
      deadline.satisfy();
      expect(deadline.pending, isFalse);
      expect(deadline.expired(t0.add(const Duration(minutes: 5))), isFalse);
    });

    test('disarm 后不挂起也不过期', () {
      final deadline = FirstFrameDeadline();
      deadline.arm(t0);
      deadline.disarm();
      expect(deadline.pending, isFalse);
      expect(deadline.expired(t0.add(const Duration(minutes: 5))), isFalse);
    });

    test('重新 arm 从新时刻起算', () {
      final deadline = FirstFrameDeadline();
      deadline.arm(t0);
      deadline.satisfy();
      final t1 = t0.add(const Duration(minutes: 1));
      deadline.arm(t1);
      expect(deadline.pending, isTrue);
      expect(deadline.expired(t1.add(const Duration(seconds: 14))), isFalse);
      expect(deadline.expired(t1.add(const Duration(seconds: 15))), isTrue);
    });
  });

  group('看门狗失败的定性', () {
    test('分类直判 stalledFirstFrame，不走文本关键词', () {
      expect(
        classifyPlaybackFailure(const FirstFrameTimeoutException()),
        PlaybackFailureKind.stalledFirstFrame,
      );
    });

    test('用户文案是「加载超时无画面」，不是取流失败也不是服务故障', () {
      final issue = PlaybackIssue.fromError(const FirstFrameTimeoutException());
      expect(issue, PlaybackIssue.stalledFirstFrame);
      expect(issue.title, contains('加载超时无画面'));
      expect(issue, isNot(PlaybackIssue.service));
      expect(issue, isNot(PlaybackIssue.timeout));
    });

    test('回退档位：全回退与仅播放器回退放行，仅解码与关不放行', () {
      const kind = PlaybackFailureKind.stalledFirstFrame;
      expect(PlaybackFallbackMode.all.allows(kind), isTrue);
      expect(PlaybackFallbackMode.playerOnly.allows(kind), isTrue);
      expect(PlaybackFallbackMode.decodeOnly.allows(kind), isFalse);
      expect(PlaybackFallbackMode.off.allows(kind), isFalse);
    });

    test('诊断样本保留 stalledFirstFrame 类别，不被白名单打成 other', () {
      final samples = <PlayerLoadSample>[];
      final diagnostics = PlayerLoadDiagnostics(report: samples.add);
      diagnostics
          .begin(attempt: 1, episode: 1, trigger: 'initial', appActive: true)
          .fail(errorCategory: PlaybackIssue.stalledFirstFrame.name);
      expect(samples.last.errorCategory, 'stalledFirstFrame');
      expect(samples.last.toJson()['errorCategory'], 'stalledFirstFrame');
    });
  });
}
