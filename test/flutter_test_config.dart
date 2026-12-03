// flutter_test_config.dart — `flutter test` 每次运行前执行的全局测试装配。
import 'dart:async';

import 'package:cross_file_io/cross_file_io.dart';
// desktop_drop 0.9 的 FFI 传输层没有测试态导出，官方测试同样经 src/ 导入做存根
// （desktop_drop-0.9.2/test/drop_target_test.dart）
// ignore: implementation_imports
import 'package:desktop_drop/src/native_transport.dart';

/// 全局测试装配：desktop_drop 0.9 起 DropTarget 挂载走 FFI
/// （DynamicLibrary.open('desktop_drop_plugin.dll')），widget 测试环境没有该
/// 原生库，任何泵入 PlayerScreen/DropHandler 的测试都会在挂载时抛错
/// （0.8.x 的 MethodChannel 在测试里是静默 no-op，无此问题）。
/// 按官方测试姿势注入存根传输层，并注册 cross_file 平台实现；
/// 生产环境由 plugin registrant 的 dartPluginClass 自动完成，无需此步。
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  CrossFileIO.registerWith();
  NativeTransport.debugOverride = NativeTransport.testing();
  NativeTransport.debugOverride!.invokeHandler = (call) async => {
    'view': 0,
    'generation': 7,
  };
  await testMain();
}
