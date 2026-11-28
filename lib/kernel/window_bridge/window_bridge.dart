import 'package:flutter/foundation.dart';

import 'port/native_window.dart';
import 'port/window_resize_edge.dart';

/// R1 barrel 化——UI 唯一入口的转出面（REFA-01）：边沿枚举整文件转出 +
/// 内容保护三态枚举 show 转出（只导出枚举，端口抽象类不泄入 barrel 命名空间）。
export 'port/window_resize_edge.dart';
export 'port/native_window.dart' show ContentProtectionOutcome;

/// 窗口模式：普通窗口、最大化或全屏。
enum WindowMode {
  /// 普通窗口。
  windowed,

  /// 最大化窗口。
  maximized,

  /// 原生全屏 (标题栏收起、视频铺满)。
  fullscreen;

  bool get isWindowed => this == WindowMode.windowed;
  bool get isMaximized => this == WindowMode.maximized;
  bool get isFullscreen => this == WindowMode.fullscreen;
}

/// 面向 UI 的窗口管理抽象，隐藏平台窗口库的具体实现。
///
/// 生产实现 [WindowService] 经 [NativeWindow] 端口调用 nativeapi。UI 层约定：一切窗口能力必须经本接口，禁止直接依赖
/// nativeapi；生命周期（init/reveal/dispose）归组合根，不在本接口内。
abstract interface class WindowBridge {
  /// 当前窗口模式（单一数据源，原生最大化/全屏事件均映射到此）。
  ValueListenable<WindowMode> get mode;

  /// 当前是否处于用户拖拽调整大小阶段。
  ValueListenable<bool> get isResizing;

  /// 当前 resize 会话的递增标识。
  ValueListenable<int> get resizeSessionId;

  /// 当前是否置顶。
  ValueListenable<bool> get isAlwaysOnTop;

  /// 是否需要 UI 挂边缘 resize 热区（契约见 CONTRACT.md 平台矩阵）：
  /// Linux frameless 无系统 resize 边缘 → true；Windows（sizing frame
  /// 保留）/macOS（hidden 保留 frame）→ false。
  bool get needsResizeHotZones;

  /// 内容保护 UI 隐藏门 — 当前平台能否真实把窗口从录屏/截屏画面排除
  /// （CAP-02：不支持 = UI 隐藏整行，绝不置灰）。可答不抛：绑定前/
  /// 降级模式下保守 false（三平台真值事实封在 adapter 的静态查询，
  /// 本接口零 nativeapi 形状）。
  bool get isContentProtectionSupported;

  /// 应用/清除内容保护 — 返回三态真实结果（CAP-01 如实上报；
  /// [ContentProtectionOutcome] 语义见端口枚举文档，类型来自端口文件，
  /// nativeapi 类型不出适配层）。异步命令语法对齐 [setAlwaysOnTop]；
  /// 无事件成员（契约 1）。未绑定/已销毁 → failed，绝不静默 no-op、
  /// 绝不冒充 fullEffect（UI-SPEC 重放 backstop 的 kernel 半边）。
  Future<ContentProtectionOutcome> setContentProtection(bool value);

  /// 切换窗口模式（普通 / 最大化 / 全屏）。
  ///
  /// 语义 =「意图立即提交，原生状态在下一几何边沿校准」（契约 4）：
  /// 命令为同步 FFI marshal，无事件流可等；外部改动（Win+↑/Snap）由
  /// 几何信号触发现查校准收敛。
  Future<void> setMode(WindowMode target);

  /// 设置窗口置顶状态。
  Future<void> setAlwaysOnTop(bool value);

  /// 最小化窗口。
  Future<void> minimize();

  /// 关闭窗口。
  Future<void> close();

  /// 订阅窗口关闭前的持久化窗口 (v0.0.6.2) — 通用能力, 不感知订阅者业务.
  ///
  /// 在 hide/窗口几何持久化之后、destroy/进程终止之前依次 await 各监听器;
  /// 单条超时兜底, 失败记日志后继续, 绝不阻塞退出. 返回移除函数 (幂等) —
  /// 持有者销毁前应调用以摘除监听.
  void Function() addClosingListener(Future<void> Function() listener);

  /// 开始拖动窗口（进入系统拖动循环，Aero Snap 由系统处理）。
  Future<void> startDragging();

  /// 从指定边缘进入系统 resize 循环 — 仅 frameless 无系统 resize 边缘的
  /// 平台（Linux）由 UI 热区消费；Windows/macOS 有系统边缘，UI 不调用。
  void startResizing(WindowResizeEdge edge);

  /// 执行系统标题栏双击动作（最大化/还原）。
  void titleBarDoubleClick();
}
