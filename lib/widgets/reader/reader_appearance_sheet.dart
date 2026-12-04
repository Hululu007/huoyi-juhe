import 'package:flutter/material.dart';
import 'package:flutter_lucide/flutter_lucide.dart';

import '../../services/reader_device.dart';
import '../../services/reader_preferences.dart';
import 'reader_theme.dart';
import 'settings/reader_turn_settings.dart';
import 'settings/reader_font_picker_sheet.dart';
import 'settings/reader_more_settings_sheet.dart';
import 'settings/reader_settings_state.dart';
import 'settings/reader_settings_widgets.dart';

/// 打开阅读设置面板。
Future<void> showReaderSettingsSheet({
  required BuildContext context,
  required ReaderPreferences initialValue,
  required ValueChanged<ReaderPreferences> onChanged,
  required Future<ReaderFont?> Function() onPickFont,
  Future<ReaderBackgroundImage?> Function()? onPickBackgroundImage,
  Future<void> Function(String path)? onDeleteBackgroundImage,
  required bool deviceAvailable,
  required double? systemBrightness,
  required ValueChanged<double> onBrightness,
  required VoidCallback onBrightnessEnd,
  required VoidCallback onFollowSystem,
  required bool autoTurnActive,
  required VoidCallback? onAutoTurn,
  bool einkOverride = false,
  bool oledOverride = false,
  VoidCallback? onTextReplacement,
  VoidCallback? onListeningSource,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    clipBehavior: Clip.antiAlias,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (context) => ReaderAppearanceSheet(
      initialValue: initialValue,
      onChanged: onChanged,
      onPickFont: onPickFont,
      onPickBackgroundImage: onPickBackgroundImage,
      onDeleteBackgroundImage: onDeleteBackgroundImage,
      deviceAvailable: deviceAvailable,
      systemBrightness: systemBrightness,
      onBrightness: onBrightness,
      onBrightnessEnd: onBrightnessEnd,
      onFollowSystem: onFollowSystem,
      autoTurnActive: autoTurnActive,
      onAutoTurn: onAutoTurn,
      einkOverride: einkOverride,
      oledOverride: oledOverride,
      onTextReplacement: onTextReplacement,
      onListeningSource: onListeningSource,
    ),
  );
}

/// 阅读设置：亮度、字号、背景、翻页、间距一屏放下，重排版项收进「更多设置」。
class ReaderAppearanceSheet extends StatefulWidget {
  final ReaderPreferences initialValue;
  final ValueChanged<ReaderPreferences> onChanged;
  final Future<ReaderFont?> Function() onPickFont;
  final Future<ReaderBackgroundImage?> Function()? onPickBackgroundImage;
  final Future<void> Function(String path)? onDeleteBackgroundImage;

  /// 设备亮度可用时才显示亮度行。
  final bool deviceAvailable;
  final double? systemBrightness;
  final ValueChanged<double> onBrightness;
  final VoidCallback onBrightnessEnd;
  final VoidCallback onFollowSystem;

  final bool autoTurnActive;
  final VoidCallback? onAutoTurn;

  /// 全局墨水屏模式已开启时，阅读背景跟随全局，不由本面板的色块决定。
  final bool einkOverride;

  /// 全局 OLED 纯黑已开启：阅读背景强制夜间 + 纯黑画布，同样禁用色块。
  final bool oledOverride;

  final VoidCallback? onTextReplacement;
  final VoidCallback? onListeningSource;

  const ReaderAppearanceSheet({
    super.key,
    required this.initialValue,
    required this.onChanged,
    required this.onPickFont,
    this.onPickBackgroundImage,
    this.onDeleteBackgroundImage,
    required this.deviceAvailable,
    required this.systemBrightness,
    required this.onBrightness,
    required this.onBrightnessEnd,
    required this.onFollowSystem,
    required this.autoTurnActive,
    required this.onAutoTurn,
    this.einkOverride = false,
    this.oledOverride = false,
    this.onTextReplacement,
    this.onListeningSource,
  });

  @override
  State<ReaderAppearanceSheet> createState() => _ReaderAppearanceSheetState();
}

typedef _SpacingPreset = ({
  String label,
  String key,
  double lineHeight,
  double paragraphSpacing,
  double horizontalPadding,
  double verticalPadding,
});

class _ReaderAppearanceSheetState
    extends ReaderSettingsState<ReaderAppearanceSheet> {
  @override
  ReaderPreferences get initialPreferences => widget.initialValue;

  @override
  ValueChanged<ReaderPreferences> get onPreferencesChanged => widget.onChanged;

  static const _spacingPresets = <_SpacingPreset>[
    (
      label: '紧凑',
      key: 'reader-spacing-compact',
      lineHeight: 1.5,
      paragraphSpacing: 6,
      horizontalPadding: 12,
      verticalPadding: 8,
    ),
    (
      label: '标准',
      key: 'reader-spacing-standard',
      lineHeight: 1.8,
      paragraphSpacing: 12,
      horizontalPadding: 20,
      verticalPadding: 16,
    ),
    (
      label: '宽松',
      key: 'reader-spacing-loose',
      lineHeight: 2.1,
      paragraphSpacing: 20,
      horizontalPadding: 32,
      verticalPadding: 28,
    ),
  ];

  /// 面板显示用的预设：全局墨水屏 / OLED 纯黑开启时强制到对应预设，
  /// 与保存的预设分开，其它排版改动仍写保存的预设。
  ReaderThemePreset get _displayPreset {
    if (widget.einkOverride) return ReaderThemePreset.eink;
    if (widget.oledOverride) return ReaderThemePreset.dark;
    return value.themePreset;
  }

  bool get _backgroundLocked => widget.einkOverride || widget.oledOverride;

  double get _brightnessLevel => value.followSystemBrightness
      ? widget.systemBrightness ?? value.brightness
      : value.brightness;

  void _apply(ReaderPreferences Function(ReaderPreferences) change) =>
      commitPreferences(change(value));

  /// 拖动亮度：与内联面板一致，手动调整即退出「跟随系统」。
  void _setBrightness(double level) {
    setState(
      () => value = value.copyWith(
        brightness: level,
        followSystemBrightness: false,
      ),
    );
    widget.onBrightness(level);
  }

  /// 跟随系统由阅读页计算并应用设备亮度；面板只同步自身显示。
  void _toggleFollowSystem() {
    setState(
      () => value = value.copyWith(
        followSystemBrightness: !value.followSystemBrightness,
      ),
    );
    widget.onFollowSystem();
  }

  void _toggleAutoTurn() {
    Navigator.pop(context);
    widget.onAutoTurn?.call();
  }

  Future<void> _openFontPicker() async {
    final selection = await showReaderFontPicker(
      context: context,
      preset: _displayPreset,
      currentPath: value.fontPath,
      currentName: value.fontName,
      onPickFont: widget.onPickFont,
      currentBuiltinSerif: value.builtinSerifFont,
    );
    if (!mounted || selection == null) return;
    _apply(
      (current) =>
          current.copyWith(fontPath: selection.path, fontName: selection.name),
    );
  }

  Future<void> _openBackgroundImagePicker() async {
    flushPreferences();
    try {
      final image = await widget.onPickBackgroundImage?.call();
      if (!mounted || image == null) return;
      final oldPath = value.customImagePath;
      _apply(
        (current) => current.copyWith(
          customImagePath: image.path,
          useCustomImage: true,
          clearCustomBackground: true,
        ),
      );
      if (oldPath.isNotEmpty && oldPath != image.path) {
        await widget.onDeleteBackgroundImage?.call(oldPath);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.maybeOf(
          context,
        )?.showSnackBar(const SnackBar(content: Text('图片导入失败')));
      }
    }
  }

  Future<void> _deleteBackgroundImage() async {
    final path = value.customImagePath;
    _apply(
      (current) => current.copyWith(
        useCustomImage: false,
        clearCustomImagePath: true,
      ),
    );
    if (path.isNotEmpty) await widget.onDeleteBackgroundImage?.call(path);
  }

  Future<void> _openMore() async {
    final result = await showReaderMoreSettings(
      context: context,
      initialValue: value,
      einkOverride: widget.einkOverride,
      oledOverride: widget.oledOverride,
      backgroundLocked: _backgroundLocked,
      showListeningSource: widget.onListeningSource != null,
      onChanged: (next) {
        if (!mounted) return;
        // 子面板已经按 120ms 合并过，这里直接同步本地并转给阅读页。
        adoptPreferences(next);
        widget.onChanged(next.normalized());
      },
    );
    if (!mounted) return;
    if (result == ReaderMoreSettingsResult.textReplacement) {
      Navigator.pop(context);
      widget.onTextReplacement?.call();
    } else if (result == ReaderMoreSettingsResult.listeningSource) {
      Navigator.pop(context);
      widget.onListeningSource?.call();
    }
  }

  @override
  Widget build(BuildContext context) {
    final preset = _displayPreset;
    return ReaderSettingsSheetFrame(
      preset: preset,
      title: '阅读设置',
      closeTooltip: '关闭排版设置',
      scrollKey: const ValueKey('reader-appearance-scroll'),
      children: [
        if (widget.deviceAvailable) _brightnessRow(),
        _negativeBrightnessRow(),
        _fontSizeRow(),
        _backgroundRow(preset),
        if (value.useCustomImage && !_backgroundLocked) _customImageSettings(),
        if (_backgroundLocked) _backgroundLockNotice(preset),
        ReaderTurnSettings(value: value, onChanged: commitPreferences),
        _spacingRow(),
        const ReaderSettingsDivider(),
        _actionsRow(),
      ],
    );
  }

  Widget _brightnessRow() => ReaderSettingsRow(
    label: '亮度',
    child: LayoutBuilder(
      builder: (context, constraints) {
        final slider = Slider(
          key: const ValueKey('reader-brightness'),
          value: _brightnessLevel.clamp(0.02, 1),
          min: 0.02,
          max: 1,
          onChanged: _setBrightness,
          onChangeEnd: (_) => widget.onBrightnessEnd(),
          semanticFormatterCallback: (level) => '亮度 ${(level * 100).round()}%',
        );
        final follow = TextButton(
          key: const ValueKey('reader-follow-system'),
          style: TextButton.styleFrom(
            foregroundColor: value.followSystemBrightness
                ? _displayPreset.accentColor
                : _displayPreset.mutedTextColor,
          ),
          onPressed: _toggleFollowSystem,
          child: const Text('跟随系统', style: TextStyle(fontSize: 12)),
        );
        if (constraints.maxWidth < 220) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [slider, follow],
          );
        }
        return Row(
          children: [
            Expanded(child: slider),
            const SizedBox(width: 4),
            follow,
          ],
        );
      },
    ),
  );

  Widget _negativeBrightnessRow() => ReaderSettingsRow(
    label: '正文压暗',
    child: Slider(
      key: const ValueKey('reader-negative-brightness'),
      value: value.negativeBrightness,
      min: ReaderPreferences.minNegativeBrightness,
      max: ReaderPreferences.maxNegativeBrightness,
      divisions: 30,
      onChanged: (level) =>
          _apply((current) => current.copyWith(negativeBrightness: level)),
      semanticFormatterCallback: (level) => '正文压暗 ${(level * 100).round()}%',
    ),
  );

  Widget _fontSizeRow() => ReaderSettingsRow(
    label: '字号',
    child: _FontSizeStepper(
      value: value.fontSize,
      onChanged: (size) =>
          _apply((current) => current.copyWith(fontSize: size)),
    ),
  );

  Widget _backgroundRow(ReaderThemePreset preset) => ReaderSettingsRow(
    label: '背景',
    child: LayoutBuilder(
      builder: (context, constraints) {
        final count = ReaderThemePreset.values.length + 1;
        // 第 7 颗自定义图片圆钮加入后，窄屏大字号下可用宽只剩约 149dp：
        // 直径下限 24 时 7 颗共 168dp 会溢出 19dp；下限放宽到 16，
        // 直径随可用宽收缩（149dp 时约 17dp），窄屏不断行、不溢出。
        final diameter = (constraints.maxWidth / count - 4)
            .clamp(16.0, 38.0)
            .toDouble();
        return Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            for (final choice in ReaderThemePreset.values)
              _swatch(preset, choice, diameter),
            _customImageSwatch(preset, diameter),
          ],
        );
      },
    ),
  );

  Widget _backgroundLockNotice(ReaderThemePreset preset) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
    child: Text(
      widget.einkOverride ? '全局墨水屏模式已开启，背景跟随全局设置' : '全局 OLED 纯黑已开启，背景跟随全局设置',
      style: TextStyle(color: preset.mutedTextColor, fontSize: 12),
    ),
  );

  Widget _customImageSwatch(ReaderThemePreset preset, double diameter) {
    final selected = value.useCustomImage && !_backgroundLocked;
    return Semantics(
      selected: selected,
      button: true,
      label: '自定义图片阅读背景',
      child: InkWell(
        key: const ValueKey('reader-theme-customImage'),
        onTap: _backgroundLocked
            ? null
            : () async {
                if (value.customImagePath.isEmpty) {
                  await _openBackgroundImagePicker();
                } else {
                  _apply(
                    (current) => current.copyWith(
                      useCustomImage: true,
                      clearCustomBackground: true,
                    ),
                  );
                }
              },
        borderRadius: BorderRadius.circular(diameter / 2),
        child: Container(
          width: diameter,
          height: diameter,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: preset.fieldColor,
            border: Border.all(
              color: selected ? preset.accentColor : preset.borderColor,
              width: selected ? 1.3 : 0.5,
            ),
          ),
          child: Icon(LucideIcons.image, size: diameter * .52),
        ),
      ),
    );
  }

  Widget _customImageSettings() => Column(
    children: [
      ReaderSettingsRow(
        label: '遮罩浓度',
        child: Slider(
          key: const ValueKey('reader-custom-image-overlay-opacity'),
          value: value.customImageOverlayOpacity,
          min: 0,
          max: .8,
          divisions: 16,
          onChanged: (opacity) => _apply(
            (current) => current.copyWith(customImageOverlayOpacity: opacity),
          ),
          onChangeEnd: (_) => flushPreferences(),
          semanticFormatterCallback: (opacity) =>
              '遮罩浓度 ${(opacity * 100).round()}%',
        ),
      ),
      ReaderSettingsChipRow(
        children: [
          for (final mode in ReaderImageOverlayMode.values)
            ReaderSettingsChip(
              key: ValueKey('reader-image-overlay-${mode.name}'),
              label: _overlayModeLabel(mode),
              selected: value.customImageOverlayMode == mode,
              onTap: () =>
                  _apply((current) => current.copyWith(customImageOverlayMode: mode)),
            ),
        ],
      ),
      ReaderSettingsChipRow(
        children: [
          ReaderSettingsChip(
            key: const ValueKey('reader-image-text-dark'),
            label: '深色文字',
            selected: !value.customImageLightText,
            onTap: () =>
                _apply((current) => current.copyWith(customImageLightText: false)),
          ),
          ReaderSettingsChip(
            key: const ValueKey('reader-image-text-light'),
            label: '浅色文字',
            selected: value.customImageLightText,
            onTap: () =>
                _apply((current) => current.copyWith(customImageLightText: true)),
          ),
        ],
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: TextButton.icon(
                key: const ValueKey('reader-custom-image-replace'),
                onPressed: _openBackgroundImagePicker,
                icon: const Icon(LucideIcons.replace, size: 16),
                label: const Text('更换图片'),
              ),
            ),
            Expanded(
              child: TextButton.icon(
                key: const ValueKey('reader-custom-image-delete'),
                onPressed: _deleteBackgroundImage,
                icon: const Icon(LucideIcons.trash, size: 16),
                label: const Text('删除图片'),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  static String _overlayModeLabel(ReaderImageOverlayMode mode) =>
      switch (mode) {
        ReaderImageOverlayMode.followText => '跟随文字',
        ReaderImageOverlayMode.black => '黑色遮罩',
        ReaderImageOverlayMode.white => '白色遮罩',
      };

  Widget _spacingRow() => ReaderSettingsRow(
    label: '间距',
    child: ReaderSettingsChipRow(
      children: [
        for (final option in _spacingPresets)
          ReaderSettingsChip(
            key: ValueKey(option.key),
            label: option.label,
            selected: _matchesSpacing(option),
            onTap: () => _apply(
              (current) => current.copyWith(
                lineHeight: option.lineHeight,
                paragraphSpacing: option.paragraphSpacing,
                horizontalPadding: option.horizontalPadding,
                verticalPadding: option.verticalPadding,
              ),
            ),
          ),
      ],
    ),
  );

  /// 四个字段同时吻合才算命中预设；自定义值不显示任何选中项。
  bool _matchesSpacing(_SpacingPreset option) =>
      (value.lineHeight - option.lineHeight).abs() < 0.001 &&
      (value.paragraphSpacing - option.paragraphSpacing).abs() < 0.001 &&
      (value.horizontalPadding - option.horizontalPadding).abs() < 0.001 &&
      (value.verticalPadding - option.verticalPadding).abs() < 0.001;

  Widget _actionsRow() => Padding(
    padding: const EdgeInsets.fromLTRB(10, 2, 10, 4),
    child: Wrap(
      alignment: WrapAlignment.spaceEvenly,
      spacing: 4,
      runSpacing: 4,
      children: [
        _actionButton(
          key: const ValueKey('reader-auto-turn'),
          icon: widget.autoTurnActive
              ? LucideIcons.circle_pause
              : LucideIcons.circle_play,
          label: widget.autoTurnActive ? '停止自动翻页' : '自动翻页',
          onTap: _toggleAutoTurn,
        ),
        _actionButton(
          key: const ValueKey('reader-font-picker'),
          icon: LucideIcons.type,
          label: '字体',
          onTap: _openFontPicker,
        ),
        _actionButton(
          key: const ValueKey('reader-more-appearance'),
          icon: LucideIcons.sliders_horizontal,
          label: '更多设置',
          trailing: true,
          onTap: _openMore,
        ),
      ],
    ),
  );

  Widget _actionButton({
    required Key key,
    required IconData icon,
    required String label,
    required VoidCallback onTap,
    bool trailing = false,
  }) {
    final preset = _displayPreset;
    final text = Text(label, style: const TextStyle(fontSize: 13));
    final chevron = trailing
        ? Icon(
            LucideIcons.chevron_right,
            size: 16,
            color: preset.mutedTextColor,
          )
        : null;
    return TextButton(
      key: key,
      onPressed: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 18),
          const SizedBox(width: 4),
          text,
          if (chevron != null) ...[const SizedBox(width: 2), chevron],
        ],
      ),
    );
  }

  /// 背景色块：选中项加一圈强调色描边；全局模式接管时禁用点按。
  Widget _swatch(
    ReaderThemePreset preset,
    ReaderThemePreset choice,
    double diameter,
  ) {
    final selected =
        choice == preset && (_backgroundLocked || !value.useCustomImage);
    return Semantics(
      selected: selected,
      button: true,
      label: '${choice.label}阅读背景',
      child: InkWell(
        key: ValueKey('reader-theme-${choice.name}'),
        onTap: _backgroundLocked
            ? null
            : () => _apply(
                (current) => current.copyWith(
                  themePreset: choice,
                  clearCustomBackground: true,
                  useCustomImage: false,
                ),
              ),
        borderRadius: BorderRadius.circular(diameter / 2),
        child: Container(
          width: diameter,
          height: diameter,
          padding: const EdgeInsets.all(2),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? preset.accentColor : Colors.transparent,
              width: 1.3,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: choice.backgroundColor,
              border: Border.all(color: preset.borderColor, width: 0.5),
            ),
            alignment: Alignment.center,
            child: Text(
              '阅',
              style: TextStyle(
                color: choice.textColor,
                fontSize: diameter * 13 / 38,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 字号步进器：A− / 当前字号 / A+。
class _FontSizeStepper extends StatelessWidget {
  const _FontSizeStepper({required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final preset = ReaderSettingsTheme.of(context);
    // 官方 `rm4.e.k()/l()`：A−/A+ 在档位表上走一格（不是 ±1pt），
    // 到了首/末档就没有下一格，按钮自动置灰。
    final index = ReaderPreferences.fontSizeIndex(value);
    final previous = index > 0 ? ReaderPreferences.fontSizes[index - 1] : null;
    final next = index < ReaderPreferences.fontSizes.length - 1
        ? ReaderPreferences.fontSizes[index + 1]
        : null;
    Widget end({
      required String glyph,
      required double fontSize,
      required double? target,
      required String tooltip,
    }) {
      return Expanded(
        child: Tooltip(
          message: tooltip,
          child: InkWell(
            borderRadius: BorderRadius.circular(90),
            onTap: target == null ? null : () => onChanged(target),
            child: Container(
              constraints: const BoxConstraints(minHeight: 36),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: preset.fieldColor,
                borderRadius: BorderRadius.circular(90),
              ),
              child: Text(
                glyph,
                style: TextStyle(
                  color: preset.textColor,
                  fontSize: fontSize,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return SizedBox(
      key: const ValueKey('reader-font-size'),
      child: Row(
        children: [
          end(glyph: 'A−', fontSize: 14, target: previous, tooltip: '减小字号'),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Text(
              ReaderPreferences.snapFontSize(value).round().toString(),
              style: TextStyle(color: preset.accentColor, fontSize: 13),
            ),
          ),
          end(glyph: 'A+', fontSize: 20, target: next, tooltip: '增大字号'),
        ],
      ),
    );
  }
}
