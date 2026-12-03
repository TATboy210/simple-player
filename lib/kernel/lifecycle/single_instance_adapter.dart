/// 单实例适配器 — 二次启动锁请求与参数路由（12-nativeapi-capabilities D-03）。
///
/// 【门①/GUARD-02 豁免理由链】选址 lib/kernel/lifecycle/（window_bridge 层
/// 之外）并非绕门：契约 1 的事件订阅扫描面本就限定 lib/kernel/window_bridge
/// （window_gates.sh 门① 与守卫测试 nativeapi_event_subscription_guard_test
/// 同一扫描根），该门守护的是**窗口几何事件契约家族**（Moved/Resized 跨语言
/// 热路径投递）。本文件订阅的是 ApplicationSecondInstanceEvent —
/// NativeCallable.listener 异步 post 家族（nativeapi application.dart
/// addListener 注释：delivered on the registering isolate, including events
/// from native UI threads），与几何事件家族无共享机制；native 侧仲裁与监听
/// 全在独立线程（cnativeapi single_instance_windows.h 实锚：:49
/// `\\.\pipe\NativeAPISingleInstance_<key>` 管道、:51 CreateMutexW 仲裁、
/// :90-91 `listener_thread_ = std::thread(ListenLoop)`——阻塞面全部不出
/// native）。门④白名单（12-02）已把本文件与 single-instance 组符号一并
/// 纳入 import/符号审计。豁免链纪律同 12-01 drop_target_adapters.dart 头
/// 注释。
///
/// 【锁语义】requestSingleInstanceLock 返回 true = 本实例持锁为主实例；
/// false = 已有主实例且本实例 arguments 已由 native SendToPrimary 转发
/// （single_instance_windows.h :59）——二次实例必须立即退出。exit-before-
/// reveal 不变量：runner 窗口创建即隐藏（main.cpp 头注释「窗口创建即隐藏，
/// CreateWindow 无 WS_VISIBLE」实锚），亮窗由 Dart 组合根在首帧栅格化后
/// 控制（v0.0.4 空白窗口修复）；exit(0) 在 reveal 之前完成，二次实例窗口
/// 永不显示。
library;

import 'dart:async' show FutureOr;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:nativeapi/nativeapi.dart' as na;

import '../services/path_validator.dart';

/// 二次启动路由判定结果 — sealed 二形态（D-03 裁决：白名单文件参数 →
/// 聚焦 + 入库链路播放；非白名单/无参数 → 仅聚焦）。
sealed class SecondInstanceRoute {
  const SecondInstanceRoute();
}

/// 仅聚焦 — 无参数或参数全非白名单（不入播、零错误噪音，T-12-04 accept）。
final class FocusOnlyRoute extends SecondInstanceRoute {
  const FocusOnlyRoute();
}

/// 白名单媒体参数子集 → 聚焦 + 投递 PlayerFeature 既有入库链路（拖入同
/// 语义；路径已在路由层过 PathValidator 单一校验门）。
final class PlayPathsRoute extends SecondInstanceRoute {
  const PlayPathsRoute(this.paths);

  /// 入选路径（原样顺序保持；不可变副本）。
  final List<String> paths;
}

/// 二次启动参数 → 路由判定（纯函数，FFI-free——单测直接驱动）。
///
/// 二次启动参数 → 路由判定（纯函数，FFI-free——单测直接驱动）。
///
/// 四形态过滤（D-03 / T-12-03 mitigation，R6 红线）：
/// 1. 空/空白项跳过；
/// 2. `-` 开头 flag 项跳过（runner 不产生，防第三方启动器注入）；
/// 3. `.exe`/`.dll` 结尾跳过 — 二次实例 argv[0] 是自身可执行文件路径
///    （生产 runner GetCommandLineArguments 已剥 argv[0]，utils.cpp
///    skip-first 循环实锚；此为防御保留——计划口径）；
/// 4. 其余逐个过 [PathValidator.validate] 单一校验门（validate == null 才
///    入选；URL 白名单与本地扩展名白名单同门，零放宽）。
/// 入选为空 → [FocusOnlyRoute]（仅聚焦、零错误噪音）；否则
/// [PlayPathsRoute]（入选子集，原样顺序）。
SecondInstanceRoute classifySecondInstanceArgs(List<String> rawArgs) {
  final paths = <String>[];
  for (final arg in rawArgs) {
    final trimmed = arg.trim();
    if (trimmed.isEmpty) continue;
    if (trimmed.startsWith('-')) continue;
    final lower = trimmed.toLowerCase();
    if (lower.endsWith('.exe') || lower.endsWith('.dll')) continue;
    if (PathValidator.validate(trimmed) != null) continue;
    paths.add(trimmed);
  }
  if (paths.isEmpty) return const FocusOnlyRoute();
  return PlayPathsRoute(List.unmodifiable(paths));
}

/// 二次启动事件 → 路由投递的单点桥（静态槽位）。
///
/// 时机竞态：second-instance 事件可能早于 PlayerFeature initState（甚至早
/// 于 runApp）——sink 缺席时入 pending 单槽（latest-wins，沿 Phase 10 F10
/// _PendingMediaCommand 惯例），注册即冲刷恰一次。路由层不等待不轮询。
abstract final class SecondInstanceRouteHub {
  static void Function(List<String> paths)? _sink;

  /// 早投递兜底单槽 — sink 注册前的最新一次 playPaths（latest-wins）。
  static List<String>? _pending;

  /// PlayerFeature 注册投递缝（initState）；注册即冲刷 pending（恰一次）。
  static void registerPlayPathsSink(void Function(List<String> paths) sink) {
    _sink = sink;
    final pending = _pending;
    if (pending == null) return;
    _pending = null;
    sink(pending);
  }

  /// PlayerFeature dispose 摘除（identity 比对 — 不误摘后注册者）。
  static void unregisterPlayPathsSink(void Function(List<String> paths) sink) {
    if (identical(_sink, sink)) _sink = null;
  }

  /// 会话路由投递 — sink 在场直投；缺席入 pending 单槽（latest-wins）。
  static void deliverPlayPaths(List<String> paths) {
    final sink = _sink;
    if (sink == null) {
      _pending = paths;
      return;
    }
    sink(paths);
  }

  /// 测试隔离复位 — 静态槽位跨测试泄漏防线（setUp/tearDown 成对调用）。
  @visibleForTesting
  static void resetForTest() {
    _sink = null;
    _pending = null;
  }
}

/// 单实例锁请求组织（沿 NativeapiDropTargetAdapter 的 abstract final class
/// 惯例；seam 沿 RunnerFileDialog.showDelegate 可替换函数引用先例）。
abstract final class SingleInstanceAdapter {
  /// Windows mutex/pipe key 源（single_instance_windows.h :49-51：
  /// `\\.\pipe\NativeAPISingleInstance_<identifier>` + 同名 mutex 仲裁）。
  /// Claude 自主域默认值 — 进程间仲裁键，与 app 包名一致即可，无用户可见
  /// 语义；跨版本保持稳定（同机新旧版本并存时仲裁一致性）。
  static const String lockIdentifier = 'simple-player';

  /// 锁请求 seam — @visibleForTesting 可替换（生产默认 nativeapi
  /// Application const 单例；单测注入 true/false 两形态驱动）。
  @visibleForTesting
  static bool Function(String identifier, List<String> arguments)
  requestLockDelegate = _defaultRequestLock;

  static bool _defaultRequestLock(String identifier, List<String> arguments) =>
      na.Application.instance.requestSingleInstanceLock(identifier, arguments);

  /// 启动早期锁请求 — true = 本实例持锁为主实例（继续 bootstrap）；
  /// false = 已有主实例、arguments 已由 native 转发（二次实例立即退出）。
  static bool requestLock({required List<String> arguments}) =>
      requestLockDelegate(lockIdentifier, arguments);

  /// 注册二次启动事件监听并返回会话（锁持有成功后组合根调用一次）。
  static SingleInstanceSession startSession({
    required void Function(SecondInstanceRoute route) onRoute,
  }) => SingleInstanceSession._live(onRoute);
}

/// 一次绑定的 Application 事件会话 — 事件接线 + 路由分发 + 显式释放。
///
/// 线程口径：native 侧监听在独立 std::thread ListenLoop（阻塞面不出
/// native）；事件经 NativeCallable.listener 异步 post 回主 isolate——
/// Dart 侧处理在主 isolate 正常 UI 语义，无特殊线程要求。
final class SingleInstanceSession {
  /// 生产构造 — 立即挂接真实监听（位置初始化形参，沿 NativeapiWindow._
  /// 惯例；addListener 在构造体而非初始化列表 — 实例方法 tear-off 不可入
  /// 字段初始化器，12-01 drop session 同款形态）。
  SingleInstanceSession._live(this._onRoute) : _disposed = false {
    _listenerId = na.Application.instance.addListener(handleEvent);
  }

  /// 测试构造 — 零 native 调用：无真实监听（listenerId null → dispose 跳过
  /// 摘除）；单测直接注入 const na.ApplicationSecondInstanceEvent（纯 Dart
  /// 事件对象）驱动 [handleEvent] — 12-01 forTest（borrowed(0) 空目标）
  /// 同款密封形态。
  @visibleForTesting
  factory SingleInstanceSession.forTest({
    required void Function(SecondInstanceRoute route) onRoute,
  }) => SingleInstanceSession._(onRoute, null);

  SingleInstanceSession._(
    this._onRoute,
    this._listenerId,
  ) : _disposed = false;

  final void Function(SecondInstanceRoute route) _onRoute;

  /// addListener 返回的真实监听 id（测试缝为 null → dispose 跳过摘除）。
  na.ListenerId? _listenerId;

  bool _disposed = false;

  /// Application 实例事件 → second-instance 分发（seam：生产 addListener
  /// lambda 与单测注入共用同一函数；`is` 判定不写穷举 switch — 0.6.3
  /// CHANGELOG breaking 注记只影响穷举 switch 消费者，本仓零消费面）。
  @visibleForTesting
  FutureOr<void> handleEvent(na.ApplicationEvent event) {
    if (_disposed) return null; // dispose 后仍在途的事件投递——防御性丢弃
    if (event is na.ApplicationSecondInstanceEvent) {
      handleSecondInstance(event.arguments, event.workingDirectory);
    }
    return null;
  }

  /// 二次启动参数 → 路由判定 → 回调（classify 细化见
  /// [classifySecondInstanceArgs]；workingDirectory 不消费 — D-03 语义面
  /// 只需参数）。
  @visibleForTesting
  void handleSecondInstance(List<String> arguments, String? workingDirectory) {
    if (_disposed) return;
    _onRoute(classifySecondInstanceArgs(arguments));
  }

  /// 显式释放监听（幂等 — 重复调用 no-op）。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final id = _listenerId;
    if (id != null) na.Application.instance.removeListener(id);
  }
}
