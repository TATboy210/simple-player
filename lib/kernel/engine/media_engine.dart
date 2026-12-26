import 'engine_state_view.dart';
import 'playback_control.dart';
import 'queue_control.dart';
import 'track_control.dart';
import 'subtitle_config.dart';
import 'video_effect_control.dart';
import 'renderer_control.dart';
import 'volume_control.dart';

/// 未确认 seek 意图查询能力 — 断点续播取「用户最新意图」用 (可选能力).
///
/// mpv 的 time-pos 回流天然滞后于用户拖动（精确 seek 需解码到目标帧）,
/// 「拖到中段 → 立刻关窗」时镜像仍是拖动前的旧值。[MpvKitEngine] 实现
/// 本能力：[seekTo](PlaybackControl) 记录意图, 以下任一情况清除：位置回流
/// 落入目标附近的容差（确认）、换片（start-file）、seek 失败。意图非 null
/// 期间即「镜像尚未确认」。回流始终未确认时意图有信任窗口, 超龄后
/// [lastSeekTargetMs] 回落为 null（断点照常取镜像）。
///
/// Capability interface — [PlaylistCoordinator] 的退出落盘与换曲落盘经
/// switch 模式匹配取用, 未实现的 fake 引擎不受影响。
abstract interface class SeekIntent {
  /// 未确认且未超龄的最后一次 seek 目标位置（ms）; null = 无可用意图
  /// （已回流确认 / seek 失败 / 已换片 / 超龄）。
  int? get lastSeekTargetMs;
}

/// 播放引擎组合接口 — 服务层统一依赖类型.
///
/// Composite engine interface — unified dependency type for service layer.
///
/// Aggregates [EngineStateView] (read-only state) with 7 control ISP
/// interfaces (8 `implements` total) into a single type. Service layer
/// (PlaybackController, PlaylistCoordinator, etc.)
/// accesses both state and control through this interface without
/// depending on concrete [MpvKitEngine].
///
/// Architecture:
///   - UI layer → EngineStateView (read-only state)
///   - Service layer → MediaEngine (state + control)
///   - MpvKitEngine implements MediaEngine (concrete implementation)
///
/// Design rationale: the legacy EngineState mixin mixed state and control
/// methods. After ISP decomposition, the service layer needs both — this
/// composite type bridges the gap without coupling to MpvKitEngine.
abstract class MediaEngine
    implements
        EngineStateView,
        PlaybackControl,
        QueueControl,
        TrackControl,
        SubtitleConfig,
        VideoEffectControl,
        RendererControl,
        VolumeControl {}
