/// makeTestWindowService() 测试基建（R4 笔 1，REFA-02）— 真实 [WindowService] +
/// [FakeNativeWindow] 端口假体的标准装配缝，从零新建（04-FAKE-INVENTORY §1：
/// test/helpers/ 下无现成等价物）。取代 FakeWindowService（D-07/D-08：1 实现
/// 1 fake 的接口是纯同步债——测试假体不再与接口同步演化）。
///
/// 观察面 = FakeNativeWindow.calls/状态位（经 [makeTestWindowService.nativeWindow]
/// 参数持有）+ WindowService 的 @visibleForTesting 观察位（pendingPersist /
/// closeOperation / closingListeners / hostCloseBridgeInstalled）。生命周期归
/// 测试组合根——装配函数不 init/reveal；需要「已绑定」语义的测试显式
/// `await service.init()`（陷阱 R2：未绑定时 setMode 静默 no-op 不写 mode；
/// 陷阱 R5：未绑定时 setContentProtection 恒 failed、supported 门恒 false）。
///
/// 陷阱对照（04-FAKE-INVENTORY §3.3）：
/// - R1 close 全序列：[makeTestWindowService.exitOnClose] 默认 no-op stub +
///   默认 mock persistence——任何触发真 close 的测试绝不会调 dart:io exit
///   杀死测试进程；断言走 closeOperation/pendingPersist 观察位。
/// - R2 setMode 未绑定 no-op：bindNative 默认 true，init() 即绑 FakeNativeWindow。
/// - R4 profile 平台漂移：profile 显式参数，缺省 fullSupport 常量——绝不缺省
///   走 WindowPlatformProfile.detect() 平台探测（CI 平台矩阵上结果不定）。
///
/// nativeapi 类型隔离红线（INVENTORY §6.5）：本文件只经端口文件装配
/// FakeNativeWindow（ContentProtectionOutcome 取自 port/native_window.dart），
/// 零 nativeapi 包/适配器依赖。
library;

import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/persistence/window_persistence.dart';
import 'package:simple_player_flutter/kernel/window_bridge/platform/platform_profile.dart';
import 'package:simple_player_flutter/kernel/window_bridge/port/native_window.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';

import 'fake_native_window.dart';

/// 装配真 [WindowService] + [FakeNativeWindow]（INVENTORY §7 最低参数面）。
///
/// 返回真 WindowService 实例（不向上转型）——dispose/pendingPersist/
/// closeOperation 等实现面成员对测试直接可见。
WindowService makeTestWindowService({
  /// 显式平台画像——缺省 fullSupport 常量（INVENTORY 风险 4：禁止缺省走
  /// detect() 平台探测，否则 Linux/Windows CI 上测试结果漂移）。
  WindowPlatformProfile profile = WindowPlatformProfile.fullSupport,

  /// 关窗序列末尾的退出函数——默认 no-op stub（陷阱 R1：真实现缺省
  /// dart:io exit，会把测试进程整个杀掉）。
  void Function(int code)? exitOnClose,

  /// 窗口几何持久化——默认经 SharedPreferences.setMockInitialValues 空表
  /// 构造真 WindowPersistence（INVENTORY「默认 mock」的仓内等价实现）。
  WindowPersistence? persistence,

  /// init() 时是否绑定 FakeNativeWindow（陷阱 R2：默认绑定，未绑定会让
  /// setMode 联动类断言静默失败——真实现未绑定窗口时静默 no-op）。
  /// false = 未绑定降级语义（setContentProtection 恒 failed），此时调用
  /// init() 会抛 StateError 而非静默触达生产 FFI bind。
  bool bindNative = true,

  /// 内容保护 supported 门旋钮——透传 FakeNativeWindow 同名旋钮
  /// （INVENTORY §2.2 #15：supported 门）。
  bool contentProtectionSupported = true,

  /// 内容保护三态注入——setContentProtection 原样返回（INVENTORY §2.1 #8）。
  ContentProtectionOutcome contentProtectionOutcome =
      ContentProtectionOutcome.fullEffect,

  /// 观察面出口——传入以持有 FakeNativeWindow 实例断言 calls/状态位
  /// （B/C 档断言的承接面）；缺省内部自建（纯注入占位用法无需观察）。
  /// 两内容保护旋钮恒生效：先应用于该实例，测试随后仍可直改其字段。
  FakeNativeWindow? nativeWindow,
}) {
  final native = nativeWindow ?? FakeNativeWindow();
  native
    ..contentProtectionSupportedValue = contentProtectionSupported
    ..contentProtectionOutcome = contentProtectionOutcome;
  return WindowService(
    persistence: persistence ?? _mockPersistence(),
    bindWindow: () => _bindSeam(native, bindNative),
    exitOnClose: exitOnClose ?? (_) {},
    profile: profile,
    // 测试零真实 FFI 红线（CONTRACT 测试 seam）：runner 关门专线不安装
    // （init 后 hostCloseBridgeInstalled=false，降级语义 = 无专线回调），
    // Dart 侧 close() 全序列照常可走。
    installCloseNotifier: (_) => false,
  );
}

/// mock SharedPreferences 支撑的真 WindowPersistence（INVENTORY §7「默认
/// mock」）——setMockInitialValues 空表 = 干净存储，落盘走内存 mock 通道。
WindowPersistence _mockPersistence() {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  return WindowPersistence();
}

/// 绑定缝 — 显式端口类型签名（[NativeWindow] 取自端口文件，ContentProtection
/// 三态同理；nativeapi 类型不出适配层，INVENTORY §6.5 红线。R4 笔 3 切断
/// 门面 re-export 链后，端口 import 成为载重项而非便利项）。
NativeWindow _bindSeam(FakeNativeWindow native, bool bindNative) {
  if (!bindNative) {
    // 陷阱 R2/R5 的显式降级语义：拒绝绑定而非静默触达生产 FFI bind
    // （CONTRACT 测试 seam：禁止在测试中触发真 FFI）。
    throw StateError(
      'makeTestWindowService(bindNative: false) — 窗口刻意未绑定，'
      'init() 不得调用',
    );
  }
  return native;
}
