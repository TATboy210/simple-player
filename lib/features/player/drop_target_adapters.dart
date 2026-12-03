/// nativeapi DropTarget 拖放后端适配器 — D-01 重开后的默认拖放后端。
///
/// 【门①/GUARD-02 豁免理由链】本文件选址 lib/features/player/（kernel/
/// window_bridge 层之外）并非绕门：契约 1 的事件订阅扫描面本就限定
/// lib/kernel/window_bridge（window_gates.sh 门① 与守卫测试
/// nativeapi_event_subscription_guard_test.dart 同一扫描根），该门守护的是
/// **窗口几何事件契约家族**（Moved/Resized 跨语言热路径投递——边缘拖拽
/// 「内容追边框」主犯）。DropTarget 事件是 NativeCallable.listener 异步
/// post 家族（nativeapi drop_target.dart addListener 注释：delivered on
/// the registering isolate, including events from native UI threads），
/// 与几何事件家族无共享机制；门④白名单（12-nativeapi-capabilities D-01
/// 转正）已把本文件与 drop 组符号一并纳入 import/符号审计。豁免链与三包
/// 取证见 .planning/milestones/v1.0-phases/04-r0-r4/
/// 04-DROP-TARGET-COMPARISON.md §3.2。
///
/// 【#57 修复面（nativeapi/cnativeapi 0.6.3，drop_target_windows.cpp）】
/// 2026-11-22 实验失败的真根因已由上游修复：OLE 注册/注销经
/// RunOnOwningThread（:206）同步挪回 HWND 属主线程——旧版在无消息循环的
/// Dart isolate 线程 RegisterDragDrop，COM 把 explorer 的 DragEnter RPC
/// marshal 进未泵消息的 STA 套间导致拖拽源永久冻结。另采纳本项目建议：
/// IDropTargetHelper 激活门控 helper_active_（:128-146）、
/// DRAGDROP_E_ALREADYREGISTERED → RevokeDragDrop 重试（:356-358）、
/// Moved 事件 ~60Hz（16ms）节流（:277-281）。
///
/// 【残留面（12-03 D3 冻结专项已实机裁决——2026-12-03 UAT 全项 PASS）】
/// 上游未采纳建议①（子窗口注册——注册面仍为顶层 HWND，Register() :332
/// 注释明示 top-level window covers child windows）。本仓 DWM 手术窗口形态
/// （自绘 chrome + 隐藏原生标题栏）下 hover 冻结经真手 UAT D3 裁决：三位置
/// （窗口中央/边缘/自绘标题栏上方）各 ≥10s 悬停无冻结、explorer.exe 存活
/// 响应、解除无残留——残留面实机排除，回退后端随签核退役（12-03 D-04），
/// 本适配器为唯一拖放后端。
///
/// 线程口径：[NativeapiDropTargetAdapter.bind] 必须在主 isolate 调用
/// （DropHandler 于 StatefulWidget initState 实例化——命令式 API，
/// build 重建即重复 RegisterDragDrop 红线）；native 侧注册线程问题已由
/// RunOnOwningThread 在上游消化，Dart 侧正常 UI 线程调用即可。
library;

import 'dart:ffi' as ffi;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:nativeapi/nativeapi.dart' as na;

import '../../kernel/services/path_validator.dart';
import '../../kernel/window_bridge/platform/window_handle_locator.dart';

/// nativeapi DropTarget 绑定与路径过滤的静态组织（沿 NativeapiOpenDialog
/// 的 abstract final class 惯例；失败消息同款 StateError 形态）。
abstract final class NativeapiDropTargetAdapter {
  /// 绑定生产 runner 窗口 → 返回事件会话。
  ///
  /// 链路 = [WindowHandleLocator] 策略链定位 HWND（nativeapi_window.dart
  /// bind 同款：runner 导出符号主路径 + 平台 fallback 兜底）→
  /// na.Window.createWithNativeWindow 包装 → na.DropTarget.create →
  /// addListener 接线。任一环节失败抛 [StateError]（调用方
  /// DropHandler.initState 就地容纳 + debugPrint 存证——单后端下绑定失败
  /// 即拖放不可用，无回退分支）。
  ///
  /// [locateHandle] 为测试 seam（生产 null → 默认策略链）。
  static NativeapiDropTargetSession bind({
    required void Function(bool hovering) onHoverChanged,
    required void Function(List<String> paths) onFilesDropped,
    int? Function()? locateHandle,
  }) {
    final locate =
        locateHandle ??
        WindowHandleLocator(
          defaultHandleStrategies(managerFallback: _managerFallbackHandle),
        ).locate;
    final handle = locate();
    if (handle == null || handle == 0) {
      throw StateError('DropTargetAdapter: Flutter host window not found');
    }
    final window = na.Window.createWithNativeWindow(
      ffi.Pointer<ffi.Void>.fromAddress(handle),
    );
    if (window == null) {
      throw StateError(
        'DropTargetAdapter: Window.createWithNativeWindow returned null '
        '(hwnd=$handle)',
      );
    }
    final target = na.DropTarget.create(window);
    if (target == null) {
      // native 注册失败：先释放已建的包装窗口（不留孤儿 handle）再报错。
      window.dispose();
      throw StateError(
        'DropTargetAdapter: DropTarget.create returned null '
        '(native registration failed)',
      );
    }
    return NativeapiDropTargetSession._live(
      target,
      window,
      onHoverChanged,
      onFilesDropped,
    );
  }

  /// Dropped 事件载荷 → 白名单子集（PathValidator 单一校验门，零放宽红线：
  /// 非白名单路径不透传不播不报错卡——T-12-01 mitigation）。
  @visibleForTesting
  static List<String> filterValidPaths(List<String> filePaths) => [
    for (final path in filePaths)
      if (PathValidator.validate(path) == null) path,
  ];

  /// nativeapi WindowManager 兜底 — 返回窗口句柄地址（仅 mac/linux 策略
  /// 接入；与 nativeapi_window.dart 同款闭包，na 类型不出本文件语义面）。
  static int? _managerFallbackHandle() {
    final manager = na.WindowManager.instance;
    final window = manager.getCurrent() ?? manager.getAll().firstOrNull;
    return window?.nativeNumber;
  }
}

/// 一次绑定的 DropTarget 事件会话 — 事件接线 + hover 幂等 + 显式释放。
///
/// 事件投递：addListener 经 NativeCallable.listener 异步 post 回主 isolate
/// （生产在 [NativeapiDropTargetAdapter.bind] 内挂接 [handleEvent]）；
/// dispose 链 = removeListener → DropTarget.dispose → 包装 Window.dispose
/// （显式释放，不依赖 NativeFinalizer 时序——沿 dialog dispose finally 先例）。
final class NativeapiDropTargetSession {
  /// 生产构造 — 立即挂接真实监听（位置初始化形参，沿 NativeapiWindow._
  /// 惯例）。
  ///
  /// 参数序：target / window / onHoverChanged / onFilesDropped。
  NativeapiDropTargetSession._live(
    this._target,
    this._window,
    this._onHoverChanged,
    this._onFilesDropped,
  ) {
    // addListener 返回 ListenerId；lambda 即 [handleEvent] 本体（测试缝
    // 与生产共用同一条事件→过滤→回调接线）。
    _listenerId = _target.addListener(handleEvent);
  }

  /// 测试构造 — 零 native 调用：borrowed(0) 目标（dispose 对 handle=0
  /// 跳过）、无包装窗口、无真实监听；单测直接注入 const 事件对象驱动
  /// [handleEvent]（na.DropTarget*Event 均为纯 Dart 类）。
  @visibleForTesting
  factory NativeapiDropTargetSession.forTest({
    required void Function(bool hovering) onHoverChanged,
    required void Function(List<String> paths) onFilesDropped,
  }) => NativeapiDropTargetSession._inert(
    na.DropTarget.borrowed(0),
    null,
    null,
    onHoverChanged,
    onFilesDropped,
  );

  /// 参数序：target / window（可空，测试缝）/ listenerId（可空，测试缝）/
  /// onHoverChanged / onFilesDropped。
  NativeapiDropTargetSession._inert(
    this._target,
    this._window,
    this._listenerId,
    this._onHoverChanged,
    this._onFilesDropped,
  );

  final na.DropTarget _target;

  /// 包装窗口（测试缝为 null → dispose 跳过该步）。
  final na.Window? _window;

  /// addListener 返回的真实监听 id（测试缝为 null → dispose 跳过摘除）。
  na.ListenerId? _listenerId;

  final void Function(bool hovering) _onHoverChanged;
  final void Function(List<String> paths) _onFilesDropped;

  bool _hovering = false;
  bool _disposed = false;

  /// DropTarget 事件 → 语义接线（seam：生产 lambda 与单测注入共用）。
  ///
  /// - Entered/Moved → hover true；Exited → false（幂等门内仅跃迁回调）
  /// - Dropped → hover 复位 + filePaths 逐个过白名单，非空子集才回调
  /// - position/windowId 不消费（窗口几何契约零触碰）
  @visibleForTesting
  void handleEvent(na.DropTargetEvent event) {
    if (_disposed) return; // dispose 后仍可能在途的事件投递——防御性丢弃
    switch (event) {
      case na.DropTargetEnteredEvent():
        _setHovering(true);
      case na.DropTargetMovedEvent():
        // Moved 语义仍 hover=true；幂等门内已 hover 时不重复回调（防抖）。
        // 上游 16ms 节流管事件频率，本门管回调语义，双保险。
        _setHovering(true);
      case na.DropTargetExitedEvent():
        _setHovering(false);
      case na.DropTargetDroppedEvent(:final filePaths):
        // drop 即离场：hover 复位（0.9 回退时代同语义，唯一路径）；
        // 路径过滤在适配器内完成（DropHandler 不重复过滤），非空才回调。
        _setHovering(false);
        final validPaths = NativeapiDropTargetAdapter.filterValidPaths(
          filePaths,
        );
        if (validPaths.isNotEmpty) _onFilesDropped(validPaths);
    }
  }

  /// hover 状态跃迁才回调（幂等门）——Moved 重入/重复 Entered 不产生
  /// 重复回调，防 hover 抖动（上游 16ms 节流是事件频率层，本门是回调
  /// 语义层，双保险）。
  void _setHovering(bool hovering) {
    if (_hovering == hovering) return;
    _hovering = hovering;
    _onHoverChanged(hovering);
  }

  /// 显式释放监听与 native 句柄（幂等——重复调用 no-op）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final listenerId = _listenerId;
    if (listenerId != null) _target.removeListener(listenerId);
    // handle=0 为测试缝的 borrowed 空目标：跳过 native 释放（零 native 调用）。
    if (_target.nativeHandle != 0) _target.dispose();
    _window?.dispose();
  }
}
