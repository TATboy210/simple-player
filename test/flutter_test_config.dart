// flutter_test_config.dart — `flutter test` 每次运行前执行的全局测试装配。
//
// desktop_drop 时代的 NativeTransport FFI stub 与 CrossFileIO 注册已随依赖块
// 移除（2026-11-28，D-01/D-02）：桌面拖放后端切换为 nativeapi DropTarget
// （drop_target_adapters.dart），widget 测试经 DropHandler 的可空 dropSource
// 注入面 + FakeDropEventSource（test/helpers/fake_drop_event_source.dart）
// 驱动拖放行为，不再依赖任何原生传输层 stub / FFI。
import 'dart:async';

/// 全局测试装配 — 当前无全局注入项，透传 testMain。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  await testMain();
}
