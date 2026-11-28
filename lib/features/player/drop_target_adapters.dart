import 'package:flutter/foundation.dart';
import 'package:nativeapi/nativeapi.dart' as na;

import '../../ui/player/drop_handler.dart';

/// nativeapi DropTarget 拖放事件源 — 桌面拖放后端适配器。
///
/// 本文件是 lib/ 第三处 sanctioned `package:nativeapi` import（与
/// native_file_dialog_adapters.dart 同目录同先例）；nativeapi 类型只住本文件，
/// UI 侧只见 [DropEventSource] 纯 Dart 事件抽象（04-01-PLAN key_links 注入链
/// PlayerFeature → PlayerScreen → DropHandler）。
///
/// 切换背景（D-01/D-02）：desktop_drop 移除后 file_picker 13.4.1 的 cross_file
/// 互斥自动消失；2026-11-22 实验失败三候选根因中的「RegisterDragDrop 每 HWND
/// 单一 IDropTarget 冲突（desktop_drop 先占）」随 desktop_drop 移除天然排除，
/// 剩余失败候选 = OleInitialize 失败 / 包装窗口 GetNativeObject 为 null
/// （实机验证收口归 04-01 Task 3，失败按 D-03 回退 + 三包对比取证）。
///
/// 降级纪律（CLAUDE.md 错误处理惯例）：isSupported() 为 false、
/// [na.WindowManager.instance.getCurrent] 为 null 或 [na.DropTarget.create]
/// 返回 null 时 debugPrint 记录并降级为「无拖放」——不崩溃、不重试风暴。
final class NativeapiDropEventSource implements DropEventSource {
  /// 生产构造（惰性创建：原生资源在首次 [start] 时才分配）。
  NativeapiDropEventSource();

  na.DropTarget? _target;
  na.ListenerId? _listenerId;

  /// 是否已 start（防重入：start 幂等，重复调用零副作用）。
  bool _started = false;

  @override
  void start({
    required void Function() onEnter,
    required void Function() onExit,
    required void Function(List<String> filePaths) onDropped,
  }) {
    if (_started) return;
    _started = true;

    // is*Supported() 守卫降级（沿用既有先例，D-09）：平台不支持 → 无拖放。
    if (!na.DropTarget.isSupported()) {
      debugPrint(
        'NativeapiDropEventSource: DropTarget not supported — 拖放降级为不可用',
      );
      return;
    }
    // 当前窗口未注册（启动早期 / 隐藏态）→ 降级为无拖放，不重试。
    final window = na.WindowManager.instance.getCurrent();
    if (window == null) {
      debugPrint('NativeapiDropEventSource: getCurrent() 为 null — 拖放降级为不可用');
      return;
    }
    // 原生创建失败 → 降级为无拖放。
    final target = na.DropTarget.create(window);
    if (target == null) {
      debugPrint(
        'NativeapiDropEventSource: DropTarget.create 返回 null — 拖放降级为不可用',
      );
      return;
    }
    _target = target;

    // 事件订阅：四型原生事件折叠为纯 Dart 三态——Entered/Moved → enter（Moved
    // 只维持悬停态，不重复回调语义）、Exited → exit、Dropped → dropped（filePaths
    // 直透，text 拖放天然为空列表被 DropHandler 的 PathValidator 过滤链丢弃）。
    // nativeapi 事件经 NativeCallable.listener 投递回注册 isolate——回调已在
    // UI isolate 上，DropHandler 内 setState 安全。
    _listenerId = target.addListener((na.DropTargetEvent event) {
      switch (event) {
        case na.DropTargetEnteredEvent():
        case na.DropTargetMovedEvent():
          onEnter();
        case na.DropTargetExitedEvent():
          onExit();
        case na.DropTargetDroppedEvent():
          onDropped(event.filePaths);
      }
    });
  }

  @override
  void stop() {
    // removeListener + dispose 生命周期成对（幂等；未 start 或已 stop 时零副作用）。
    final target = _target;
    if (target != null) {
      final listenerId = _listenerId;
      if (listenerId != null) target.removeListener(listenerId);
      target.dispose();
    }
    _target = null;
    _listenerId = null;
    _started = false;
  }

  /// 组合根收口（PlayerFeature.dispose 调用）——语义同 [stop]。
  ///
  /// 事件源由组合根持有（非 DropHandler 所有），故 dispose 不挂在 widget
  /// 生命周期上，由所有者显式调用。
  void dispose() => stop();
}
