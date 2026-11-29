/// 全屏进/出边沿跟踪与会话类判定 — 探针与 metrics 共享的单点分类器（G2）。
///
/// 判定树自 video_texture_resize_probe._sessionKind 单点提取；两个消费方
/// （[VideoTextureResizeProbe] / ResizeFrameMetrics）以同一语义喂入模式边沿，
/// 会话类输出逐字同源。提取后探针既有 sessionKind 用例零断言变化为验收线。
///
/// 判定按"会话起点前最近的全屏事件"（实机时序：mode 提交与原生 resize
/// 会话先后不定——进入常为脉冲先于提交；且"最大化→全屏→退出"路径退出会话内
/// mode 会经 windowed→maximized 再迁移，单靠迁移方向会误分类为 drag+settle，
/// 故按"会话起点前最近的全屏事件"补判）。
library;

import '../window_bridge/window_bridge.dart';

/// 全屏会话类分类器 — 持有最近一次进入/离开全屏的单调时刻并输出会话类。
///
/// 时间由消费方喂入（[notifyModeChanged] 的 `at` 与 [classify] 的
/// `sessionStart`），本类不自持时钟 — 纯决策对象，可注入任意单调时刻源。
final class FullscreenSessionKindResolver {
  /// 创建分类器。
  FullscreenSessionKindResolver();

  /// 全屏事件与会话起点的最大关联窗口 — 超过则视为无关的普通 resize。
  static const Duration fullscreenEventWindow = Duration(seconds: 3);

  Duration? _lastEnteredFullscreenAt;
  Duration? _lastLeftFullscreenAt;

  /// 模式边沿喂入 — previous→current 迁移跨越全屏边界时记录单调时刻。
  ///
  /// [previous]/[current] 为迁移前后的窗口模式（未注入模式源时传 null，
  /// 边沿恒不触发）；[at] 为迁移发生的单调时刻。
  void notifyModeChanged(
    WindowMode? previous,
    WindowMode? current,
    Duration at,
  ) {
    if (previous != WindowMode.fullscreen && current == WindowMode.fullscreen) {
      _lastEnteredFullscreenAt = at;
    }
    if (previous == WindowMode.fullscreen && current != WindowMode.fullscreen) {
      _lastLeftFullscreenAt = at;
    }
  }

  /// 按会话起点前最近的全屏事件分类（判定树与提取源逐字等价）：
  /// - 会话起点=fullscreen 且终点=fullscreen：最近事件是"进入"→ fullscreen-enter
  ///   （提交先于脉冲的进入），否则 fullscreen-resize（全屏中再 resize）
  /// - 会话起点=fullscreen 且终点≠fullscreen：fullscreen-exit
  /// - 会话终点=fullscreen：fullscreen-enter（脉冲先于提交的进入）
  /// - 会话起点前 3s 内刚离开全屏：fullscreen-exit（含最大化进入的退出）
  /// - 其余：drag+settle；未注入 windowMode（start/end 为 null）时退化为
  ///   'drag+settle'
  String classify(WindowMode? start, WindowMode? end, Duration sessionStart) {
    if (start == null || end == null) return 'drag+settle';
    if (start == WindowMode.fullscreen && end == WindowMode.fullscreen) {
      final entered = _lastEnteredFullscreenAt;
      final left = _lastLeftFullscreenAt;
      if (entered != null &&
          sessionStart - entered < fullscreenEventWindow &&
          (left == null || entered > left)) {
        return 'fullscreen-enter';
      }
      return 'fullscreen-resize';
    }
    if (start == WindowMode.fullscreen) return 'fullscreen-exit';
    if (end == WindowMode.fullscreen) return 'fullscreen-enter';
    final left = _lastLeftFullscreenAt;
    if (left != null && sessionStart - left < fullscreenEventWindow) {
      return 'fullscreen-exit';
    }
    return 'drag+settle';
  }
}
