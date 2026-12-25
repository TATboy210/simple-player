import 'package:simple_player_flutter/kernel/engine/models/subtitle_track_info.dart';

/// 字幕配置接口
///
/// 包含字幕轨道管理与外部字幕加载。
/// 只包含控制方法；轨道表经 [EngineStateView.mediaInfo] 提供。
///
/// Contract:
/// - Control methods delegate to the underlying engine — no ValueNotifier mutation.
/// - Pure read members return safe defaults when the engine is disposed.
abstract class SubtitleConfig {
  /// 获取所有可用字幕轨道
  ///
  /// - Returns: snapshot of available subtitle tracks for the current media.
  /// - Pure read: no side effects.
  List<SubtitleTrackInfo> getSubtitleTracks();

  /// 切换到指定字幕轨道
  ///
  /// - `trackId`: target subtitle track index; out-of-range handled internally.
  /// - Side effect: updates the active subtitle track.
  /// - No-op when the engine is disposed.
  void switchSubtitleTrack(int trackId);

  /// 切换字幕开/关
  ///
  /// - Side effect: toggles subtitle between enabled (non-empty tracks) and disabled (empty).
  /// - No-op when the engine is disposed.
  void toggleSubtitle();

  /// 加载外部字幕文件
  ///
  /// - `path`: file system path to the external subtitle file.
  /// - Side effect: loads the subtitle file into the underlying engine.
  /// - No-op when the engine is disposed.
  void setExternalSubtitle(String path);

  /// 当前活跃字幕轨道索引列表（空 = 字幕关闭）
  ///
  /// - Returns: currently active subtitle track IDs; empty list when disposed or disabled.
  /// - Pure read: no side effects.
  List<int> get activeSubtitleTracks;
}
