import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'watch_party_protocol.dart';
import 'watch_party_room_page.dart';

const Color _lBg = Color(0xFF140E26);
const Color _lField = Color(0xFF211739);
const Color _lAccent = Color(0xFF9B7BFF);
const Color _lText = Color(0xFFF2EEFF);
const Color _lMuted = Color(0xFF9A8FBB);

/// 建房 / 进房的结果：房间页只要这几样就能开张。
class WatchPartyLaunchResult {
  const WatchPartyLaunchResult({
    required this.roomId,
    required this.nickname,
    required this.isHost,
    this.password = '',
  });

  final String roomId;
  final String nickname;
  final bool isHost;
  final String password;
}

/// 「一起看」入口：先问你要开房还是进房，再推房间页。
///
/// 详情页和播放器上的按钮都走 [WatchPartyLaunchSheet.openRoom]，这样两处
/// 行为一致，剧集列表 / 取流接口也只需在调用点给一次。
class WatchPartyLaunchSheet extends StatefulWidget {
  const WatchPartyLaunchSheet({super.key});

  static Future<WatchPartyLaunchResult?> show(BuildContext context) {
    return showDialog<WatchPartyLaunchResult>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.66),
      builder: (_) => const WatchPartyLaunchSheet(),
    );
  }

  /// 完整流程：弹窗 → 房间页。`tracks` 是房主这部的剧集清单，`contentLoader`
  /// 是取流接口（房主用它把每一集解析成播放地址）。
  static Future<void> openRoom(
    BuildContext context, {
    required String seriesTitle,
    required String tab,
    required List<WatchPartyTrack> tracks,
    int startIndex = 0,
    Future<Map<String, dynamic>> Function(String itemId, String tab)?
    contentLoader,
  }) async {
    final result = await show(context);
    if (result == null || !context.mounted) return;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => WatchPartyRoomPage(
          roomId: result.roomId,
          nickname: result.nickname,
          isHost: result.isHost,
          password: result.password,
          tracks: tracks,
          startIndex: startIndex,
          seriesTitle: seriesTitle,
          tab: tab,
          contentLoader: contentLoader,
        ),
      ),
    );
  }

  @override
  State<WatchPartyLaunchSheet> createState() => _WatchPartyLaunchSheetState();
}

class _WatchPartyLaunchSheetState extends State<WatchPartyLaunchSheet> {
  static final Random _random = Random.secure();

  bool _join = false;
  late String _roomNo = _newRoomNo();
  late final TextEditingController _roomCtrl = TextEditingController();
  final TextEditingController _pwdCtrl = TextEditingController();
  final TextEditingController _nickCtrl = TextEditingController(
    text: '观众${_digits(4)}',
  );

  String _hint = '';

  static String _digits(int count) {
    final buffer = StringBuffer();
    for (int i = 0; i < count; i++) {
      buffer.write(_random.nextInt(10));
    }
    return buffer.toString();
  }

  static String _newRoomNo() {
    // 首位不给 0：纯数字房号看着像号码，去掉前导零更顺眼。
    return '${1 + _random.nextInt(9)}${_digits(5)}';
  }

  @override
  void dispose() {
    _roomCtrl.dispose();
    _pwdCtrl.dispose();
    _nickCtrl.dispose();
    super.dispose();
  }

  void _switchMode(bool join) {
    setState(() {
      _join = join;
      _hint = '';
    });
  }

  void _submit() {
    final nickname = _nickCtrl.text.trim();
    if (nickname.isEmpty) {
      setState(() => _hint = '先给自己起个名字');
      return;
    }
    final roomId = _join ? _roomCtrl.text.trim() : _roomNo;
    if (roomId.length < 4) {
      setState(() => _hint = '房号要填够位数');
      return;
    }
    Navigator.of(context).pop(
      WatchPartyLaunchResult(
        roomId: roomId,
        nickname: nickname,
        isHost: !_join,
        password: _join ? _pwdCtrl.text.trim() : '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.transparent,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24),
      child: Container(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
        decoration: BoxDecoration(
          color: _lBg,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.theater_comedy_rounded,
                  color: _lAccent,
                  size: 20,
                ),
                const SizedBox(width: 8),
                const Text(
                  '一起看',
                  style: TextStyle(
                    color: _lText,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const Spacer(),
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.close_rounded, color: _lMuted, size: 19),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              _join ? '输入房号和昵称，跟着房主的进度看' : '开一个房间，把你正在看的这集推给大家',
              style: const TextStyle(color: _lMuted, fontSize: 12),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                _modeChip('创建房间', !_join, () => _switchMode(false)),
                const SizedBox(width: 8),
                _modeChip('加入房间', _join, () => _switchMode(true)),
              ],
            ),
            const SizedBox(height: 14),
            if (_join) ...[
              _label('房号'),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('wp-room-input'),
                controller: _roomCtrl,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 8,
                style: const TextStyle(color: _lText, fontSize: 15),
                decoration: _field('6 位房号', counterText: ''),
              ),
              const SizedBox(height: 10),
              _label('密码（没有就留空）'),
              const SizedBox(height: 6),
              TextField(
                key: const ValueKey('wp-pwd-input'),
                controller: _pwdCtrl,
                obscureText: true,
                style: const TextStyle(color: _lText, fontSize: 15),
                decoration: _field('房间密码'),
              ),
            ] else ...[
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: _lField,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: [
                    const Text(
                      '房号',
                      style: TextStyle(color: _lMuted, fontSize: 12),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      _roomNo,
                      style: const TextStyle(
                        color: _lText,
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 3,
                      ),
                    ),
                    const Spacer(),
                    TextButton(
                      onPressed: () => setState(() => _roomNo = _newRoomNo()),
                      style: TextButton.styleFrom(
                        foregroundColor: _lAccent,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('换一个', style: TextStyle(fontSize: 12)),
                    ),
                    TextButton(
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: _roomNo));
                        setState(() => _hint = '房号已复制，发给朋友');
                      },
                      style: TextButton.styleFrom(
                        foregroundColor: _lAccent,
                        padding: const EdgeInsets.symmetric(horizontal: 8),
                        minimumSize: const Size(0, 30),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('复制', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 10),
            _label('你的昵称'),
            const SizedBox(height: 6),
            TextField(
              key: const ValueKey('wp-nick-input'),
              controller: _nickCtrl,
              maxLength: 12,
              style: const TextStyle(color: _lText, fontSize: 15),
              decoration: _field('昵称', counterText: ''),
            ),
            if (_hint.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                _hint,
                style: const TextStyle(color: _lAccent, fontSize: 12),
              ),
            ],
            const SizedBox(height: 14),
            SizedBox(
              height: 44,
              child: FilledButton(
                key: const ValueKey('wp-submit'),
                onPressed: _submit,
                style: FilledButton.styleFrom(
                  backgroundColor: _lAccent,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                child: Text(
                  _join ? '进入房间' : '开播建房间',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _label(String text) =>
      Text(text, style: const TextStyle(color: _lMuted, fontSize: 11));

  InputDecoration _field(String hint, {String? counterText}) {
    return InputDecoration(
      isDense: true,
      filled: true,
      fillColor: _lField,
      hintText: hint,
      hintStyle: const TextStyle(color: _lMuted, fontSize: 14),
      counterText: counterText,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: _lAccent, width: 1),
      ),
    );
  }

  Widget _modeChip(String text, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        decoration: BoxDecoration(
          color: active ? _lAccent : _lField,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Text(
          text,
          style: TextStyle(
            color: active ? Colors.white : _lMuted,
            fontSize: 13,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }
}
