import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/window_bridge/platform/platform_profile.dart';
import 'package:simple_player_flutter/kernel/window_bridge/port/native_window.dart';

import '../../../helpers/fake_native_window.dart';

/// 内容保护三态真值 pin(CAP-01)— 纯分类器 FFI-free 锁死 + fake 驱动的
/// 端口契约观察位。全部 CI 可跑,不触 FFI。
///
/// 五点分类边界(19040/19041/26100/0/null)是 CAP-01 的精度 backstop:
/// nativeapi 的 BOOL 真值不可信(pre-19041 Windows 的 BOOL true 实为
/// WDA_MONITOR 黑块降级,RESEARCH §0.6.2 源码核实),全效与否只认 build 号;
/// null/0/不可解析一律按 degraded 弱真相上报,绝不冒充 fullEffect。
void main() {
  group('classifyContentProtectionOnWindows(纯分类器)', () {
    test('build 19040 → degraded(pre-19041 WDA_MONITOR 黑块降级)', () {
      expect(
        classifyContentProtectionOnWindows(19040),
        ContentProtectionOutcome.degraded,
      );
    });

    test('build 19041 → fullEffect(Windows 10 2004 门槛,边界本身含入)', () {
      expect(
        classifyContentProtectionOnWindows(19041),
        ContentProtectionOutcome.fullEffect,
      );
    });

    test('build 26100 → fullEffect(Win11 现役 build 照常全效)', () {
      expect(
        classifyContentProtectionOnWindows(26100),
        ContentProtectionOutcome.fullEffect,
      );
    });

    test('build 0 → degraded(探针失败的保守弱真相)', () {
      expect(
        classifyContentProtectionOnWindows(0),
        ContentProtectionOutcome.degraded,
      );
    });

    test('null → degraded(未注入/不可解析,fail-safe 绝不冒充全效)', () {
      expect(
        classifyContentProtectionOnWindows(null),
        ContentProtectionOutcome.degraded,
      );
    });
  });

  group('WindowPlatformProfile.parseWindowsBuild', () {
    test('解析 operatingSystemVersion 标准形态', () {
      expect(
        WindowPlatformProfile.parseWindowsBuild(
          '"Windows 10 Pro" 10.0 (Build 19045)',
        ),
        19045,
      );
    });

    test('解析裸 Build 记号', () {
      expect(WindowPlatformProfile.parseWindowsBuild('Build 22000'), 22000);
    });

    test('无 build 记号 → null', () {
      expect(
        WindowPlatformProfile.parseWindowsBuild('no build token here'),
        isNull,
      );
    });

    test('空串 → null', () {
      expect(WindowPlatformProfile.parseWindowsBuild(''), isNull);
    });
  });

  group('FakeNativeWindow 内容保护端口契约(fake 驱动观察位)', () {
    test('calls 记录 contentProtection=<值> 条目,计数与末次请求态同步', () {
      final window = FakeNativeWindow();

      window.setContentProtection(true);
      window.setContentProtection(false);

      expect(window.contentProtectionCallCount, 2);
      expect(window.calls, contains('contentProtection=true'));
      expect(window.calls, contains('contentProtection=false'));
      // 末次请求态 = 最后一次的值,不是首值。
      expect(window.contentProtectionValue, isFalse);
    });

    test('supported 门可翻 false(Linux stub 形态的隐藏门驱动)', () {
      final window = FakeNativeWindow()
        ..contentProtectionSupportedValue = false;

      expect(window.isContentProtectionSupported, isFalse);
    });

    test('OFF 方向注入 failed → 端口如实返回 failed(不吞,不冒充)', () {
      final window = FakeNativeWindow()
        ..contentProtectionOutcome = ContentProtectionOutcome.failed;

      // 三态可注入原样穿透:OFF 方向的清除失败按弱真相如实回到调用方 —
      // checker 建议 3 的可测形态(adapter 内同语义路径由 Task 2 的
      // 未绑定/supported 门用例在 facade 层锁死)。
      expect(
        window.setContentProtection(false),
        ContentProtectionOutcome.failed,
      );
    });

    test('默认注入 fullEffect — 三态枚举经端口原样穿透', () {
      final window = FakeNativeWindow();

      expect(
        window.setContentProtection(true),
        ContentProtectionOutcome.fullEffect,
      );
    });
  });
}
