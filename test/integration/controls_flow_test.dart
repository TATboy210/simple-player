import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';

import '../helpers/fake_engine.dart';
import '../helpers/fake_native_window.dart';
import '../helpers/window_service_test_kit.dart';

void main() {
  group('Controls flow', () {
    late FakeEngine engine;

    setUp(() {
      engine = FakeEngine();
      engine.configureMedia(durationMs: 60000);
    });

    tearDown(() {
      engine.dispose();
    });

    test('setVolume changes volume', () {
      engine.setVolume(0.5);
      expect(engine.volume.value, 0.5);
    });

    test('setVolume clamps to 0-1', () {
      engine.setVolume(1.5);
      expect(engine.volume.value, 1.0);

      engine.setVolume(-0.5);
      expect(engine.volume.value, 0.0);
    });

    test('setMute toggles mute state', () {
      engine.setMute(true);
      expect(engine.isMuted.value, true);

      engine.setMute(false);
      expect(engine.isMuted.value, false);
    });

    test('volume 0 sets muted', () {
      engine.setVolume(0);
      expect(engine.isMuted.value, true);
    });

    test('fullscreen toggle updates state', () async {
      // 陷阱 R2（INVENTORY §3.3）：真实现未绑定窗口时 setMode 静默 no-op 不写
      // mode——装配函数默认绑定 FakeNativeWindow（显式持有 native 以断言状态
      // 位），init() 即完成绑定（几何恢复走 mock persistence，零真实 FFI）。
      final native = FakeNativeWindow();
      final windowService = makeTestWindowService(nativeWindow: native);
      await windowService.init();

      await windowService.setMode(WindowMode.fullscreen);
      expect(windowService.mode.value.isFullscreen, true);
      // modeCallCount/lastModeValue 计数面（真实现无对应观察位——INVENTORY
      // §2.1 #1）→ 状态等价承接：意图落定经 mode notifier 值翻转运载 +
      // 原生全屏属性同步翻转（契约 4：意图立即提交）。
      expect(native.fullScreen, true);

      await windowService.setMode(WindowMode.windowed);
      expect(windowService.mode.value.isFullscreen, false);
      expect(native.fullScreen, false);

      windowService.dispose();
    });

    test('playback speed changes', () {
      engine.setPlaybackRate(2.0);
      expect(engine.playbackSpeed.value, 2.0);

      engine.setPlaybackRate(0.5);
      expect(engine.playbackSpeed.value, 0.5);
    });
  });
}
