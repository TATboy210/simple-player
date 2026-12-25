import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/keyboard_handler.dart';

/// 回调计数器 — 追踪 KeyboardHandler 各回调触发次数
class _CallbackTracker {
  int playPause = 0;
  int seekBackward = 0;
  int seekForward = 0;
  int volumeUp = 0;
  int volumeDown = 0;
  int toggleFullscreen = 0;
  int toggleMute = 0;
  int openFile = 0;
  int toggleSubtitle = 0;
  int exitFullscreen = 0;
  int showHelp = 0;
  int mediaPlayPause = 0;
  int togglePlaylist = 0;
  int playPrevious = 0;
  int playNext = 0;
}

/// 构建测试用 KeyboardHandler wrapper
///
/// Focus 节点通过 tester.binding.focusManager 获取，
/// autofocus=true 确保按键事件能被接收。
Widget _buildSubject(
  _CallbackTracker t, {
  Map<String, String> bindings = const {},
}) => MaterialApp(
  home: Scaffold(
    body: KeyboardHandler(
      customBindings: bindings,
      onPlayPause: () => t.playPause++,
      onSeekBackward: () => t.seekBackward++,
      onSeekForward: () => t.seekForward++,
      onVolumeUp: () => t.volumeUp++,
      onVolumeDown: () => t.volumeDown++,
      onToggleFullscreen: () => t.toggleFullscreen++,
      onToggleMute: () => t.toggleMute++,
      onOpenFile: () => t.openFile++,
      onToggleSubtitle: () => t.toggleSubtitle++,
      onExitFullscreen: () => t.exitFullscreen++,
      onShowHelp: () => t.showHelp++,
      onMediaPlayPause: () => t.mediaPlayPause++,
      onTogglePlaylist: () => t.togglePlaylist++,
      onPlayPrevious: () => t.playPrevious++,
      onPlayNext: () => t.playNext++,
      child: const SizedBox.expand(),
    ),
  ),
);

void main() {
  late _CallbackTracker tracker;

  setUp(() {
    tracker = _CallbackTracker();
  });

  group('KeyboardHandler key dispatch', () {
    testWidgets('space key triggers play/pause', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      expect(tracker.playPause, 1);
    });

    testWidgets('left arrow seeks backward', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      expect(tracker.seekBackward, 1);
      expect(tracker.seekForward, 0);
    });

    testWidgets('right arrow seeks forward', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      expect(tracker.seekForward, 1);
      expect(tracker.seekBackward, 0);
    });

    testWidgets('up arrow increases volume', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      expect(tracker.volumeUp, 1);
      expect(tracker.volumeDown, 0);
    });

    testWidgets('down arrow decreases volume', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowDown);
      expect(tracker.volumeDown, 1);
      expect(tracker.volumeUp, 0);
    });

    testWidgets('F key triggers fullscreen toggle', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
      expect(tracker.toggleFullscreen, 1);
    });

    testWidgets('M key toggles mute', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyM);
      expect(tracker.toggleMute, 1);
    });

    testWidgets('N/P/L keys dispatch queue navigation (v0.0.5)', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));

      // v0.0.5: 播放列表恢复 — N/P 步进队列, L 开关面板, 均由 handler 消费.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyN);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyP);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyL);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyL);

      expect(tracker.playNext, 1);
      expect(tracker.playPrevious, 1);
      expect(tracker.togglePlaylist, 1);
    });

    testWidgets('O key opens file picker', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyO);
      expect(tracker.openFile, 1);
    });

    testWidgets('S key toggles subtitle', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
      expect(tracker.toggleSubtitle, 1);
    });

    testWidgets('ESC key exits fullscreen', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.escape);
      expect(tracker.exitFullscreen, 1);
    });

    testWidgets('media play/pause triggers its callback', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));

      final handled = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.mediaPlayPause,
      );

      expect(handled, isTrue);
      expect(tracker.mediaPlayPause, 1);
    });

    testWidgets('media track keys remain unhandled in single-file mode', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));

      // 系统媒体上一首/下一首同样属于队列语义，不能被单文件播放器截获。
      final nextHandled = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.mediaTrackNext,
      );
      final previousHandled = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.mediaTrackPrevious,
      );

      expect(nextHandled, isFalse);
      expect(previousHandled, isFalse);
    });
  });

  group('KeyboardHandler key repeat (v0.0.12 V3)', () {
    // 现状:共享分发门禁 `event is! KeyDownEvent` 把 OS KeyRepeat 一并丢弃,
    // 长按 ←/→ 只 seek 一次。本组照 U6 菜单门禁先例(T-261009-fiw-01)锁定
    // 目标契约:仅 seek 键(←/→)放行 KeyRepeat;音量/激活键维持单击。
    testWidgets('held arrow-right keeps seeking (KeyDown + 2 repeats)', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));
      // 长按 →:KeyDown 之后 OS 以 KeyRepeatEvent 连发,期望 3 次前进 seek。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
      expect(tracker.seekForward, 3, reason: '长按连发 seek 是桌面播放器惯例');
      expect(tracker.seekBackward, 0);
    });

    testWidgets('held arrow-left keeps seeking (KeyDown + 2 repeats)', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
      expect(tracker.seekBackward, 3, reason: '长按连发 seek 是桌面播放器惯例');
      expect(tracker.seekForward, 0);
    });

    testWidgets('volume keys stay single-shot under key repeat', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowUp);
      expect(tracker.volumeUp, 1, reason: '音量键维持单击:仅 KeyDown 触达');
    });

    testWidgets('activation keys stay single-shot under key repeat', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.space);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      expect(tracker.playPause, 1, reason: '按住 Space 不得连发播放/暂停');
    });
  });

  group('KeyboardHandler shortcut definitions', () {
    test('shortcut definitions include queue navigation (v0.0.5)', () {
      final l10n = lookupAppLocalizations(const Locale('zh'));

      final definitions = shortcutDefinitions(l10n);
      final keyLabels = definitions.map(((String, String) item) => item.$1);
      final descriptions = definitions.map(((String, String) item) => item.$2);

      // v0.0.5: 播放列表恢复 — N/P/L 键位与描述进入帮助面板.
      expect(keyLabels, containsAll(['N', 'P', 'L']));
      expect(descriptions, contains(l10n.shortcutNext));
      expect(descriptions, contains(l10n.shortcutPrevious));
      expect(descriptions, contains(l10n.shortcutPlaylist));
    });

    test('shortcut definitions include F-key fullscreen entry', () {
      final l10n = lookupAppLocalizations(const Locale('zh'));

      final definitions = shortcutDefinitions(l10n);

      // F 键全屏切换已实装 (onToggleFullscreen) — 帮助面板单一数据源必须
      // 恰含一条 'F' 行且描述指向 shortcutFullscreen. 契约锁: 防条目被删
      // 后帮助面板缺行失实 (v0.0.11 T6).
      final fEntries = definitions
          .where(((String, String) item) => item.$1 == 'F')
          .toList();
      expect(fEntries, hasLength(1));
      expect(fEntries.single.$2, l10n.shortcutFullscreen);
    });
  });

  group('KeyboardHandler edge cases', () {
    testWidgets('unmatched key returns ignored', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      // KeyX has no binding — 应该不触发任何回调
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyX);
      expect(tracker.playPause, 0);
      expect(tracker.toggleFullscreen, 0);
      expect(tracker.toggleMute, 0);
    });

    testWidgets('KeyUpEvent is ignored (only KeyDown handled)', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      // 只发送 KeyUp — 应该不触发回调
      await tester.sendKeyUpEvent(LogicalKeyboardKey.space);
      expect(tracker.playPause, 0);
    });

    testWidgets('bracket keys bind nothing and are not swallowed', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));
      // 延迟功能移除后 [ / ] 无绑定 — 与其它未绑定键一致，不触发任何回调。
      final rightSwallowed = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.bracketRight,
      );
      final leftSwallowed = await tester.sendKeyDownEvent(
        LogicalKeyboardKey.bracketLeft,
      );
      expect(rightSwallowed, isFalse, reason: '] 不吞键（无匹配路径）');
      expect(leftSwallowed, isFalse, reason: '[ 不吞键（无匹配路径）');
      expect(tracker.playPause, 0);
      expect(tracker.toggleSubtitle, 0);
      expect(tracker.showHelp, 0);
    });

    // ── F1 help key ──

    testWidgets('F1 key triggers showHelp callback', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f1);
      expect(tracker.showHelp, 1);
    });

    // ── Null callback safety ──

    testWidgets('null callbacks do not crash on key press', (tester) async {
      // 所有回调为 null — 按键不应抛异常
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: KeyboardHandler(child: SizedBox.expand())),
        ),
      );
      // 发送多个不同按键 — 全部应安全忽略
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.f1);
      // 无异常 = 通过
    });

    // ── CustomBindings ──

    testWidgets('customBindings overrides default key mapping', (tester) async {
      // 将 playPause 绑定到 KeyA 而非 Space
      final bindings = {'playPause': LogicalKeyboardKey.keyA.keyId.toString()};
      await tester.pumpWidget(_buildSubject(tracker, bindings: bindings));

      // KeyA 应触发 playPause（自定义绑定）
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
      expect(tracker.playPause, 1);

      // Space 不再触发 playPause（被自定义绑定覆盖）
      await tester.sendKeyDownEvent(LogicalKeyboardKey.space);
      expect(tracker.playPause, 1); // 仍然1，未增加
    });

    testWidgets('customBindings partial — unmatched actions use default keys', (
      tester,
    ) async {
      // 只覆盖 playPause，其他动作保留默认按键
      final bindings = {'playPause': LogicalKeyboardKey.keyA.keyId.toString()};
      await tester.pumpWidget(_buildSubject(tracker, bindings: bindings));

      // seekForward 仍绑定默认的 ArrowRight
      await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
      expect(tracker.seekForward, 1);
    });

    // ── ? character via slash key ──

    testWidgets('? character via slash key triggers showHelp', (tester) async {
      await tester.pumpWidget(_buildSubject(tracker));
      // line 166: (key == LogicalKeyboardKey.slash && event.character == '?')
      // sendKeyDownEvent 默认 character=null，需要手动构造带 character 的事件
      await tester.sendKeyEvent(LogicalKeyboardKey.slash, character: '?');
      expect(tracker.showHelp, 1);
    });
  });

  // ── G-03-4：调试注入入口已移除（用后即撤，03-05 验证使命完成）──

  group('KeyboardHandler debug injection entry removed (G-03-4)', () {
    test('F1 help single source omits the debug injection entry', () {
      final l10n = lookupAppLocalizations(const Locale('zh'));

      final keyLabels = shortcutDefinitions(l10n)
          .map(((String, String) item) => item.$1);

      expect(keyLabels, isNot(contains('Ctrl+Shift+I')));
    });

    testWidgets('Ctrl+Shift+I combo press triggers no callback', (
      tester,
    ) async {
      await tester.pumpWidget(_buildSubject(tracker));

      // 组合键序列：control 按下 → shift 按下 → keyI 按下/抬起，随后按
      // 逆序释放修饰键，不留悬挂修饰态（HardwareKeyboard 全局状态）。
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.keyI);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);

      // 入口已移除：全部回调计数保持 0（RED 时现行注入分支会触碰未初始化
      // 的 ErrorReporterImpl.I 抛 StateError，本用例失败）。
      expect(tracker.playPause, 0);
      expect(tracker.showHelp, 0);
      expect(tracker.toggleMute, 0);
    });
  });
}
