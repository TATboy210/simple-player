/// 轨道偏好 — 当前播放会话中的音频/字幕轨道选择。
///
/// 仅由 [TrackPreferenceService] 在媒体打开后恢复，不跨会话持久化。
/// 索引-based（非语言匹配），跨文件可能不精确，但对大多数使用场景足够。
///
/// 设计决策：
/// - audioTrackIndex/subtitleTrackIndex 为 nullable — null 表示使用 demuxer 默认值
/// - subtitleTrackIndex 特殊值 -1 表示用户主动关闭字幕
///
/// Immutable data class. All fields are final; use [copyWith] to produce
/// modified instances.
///
/// - [audioTrackIndex] / [subtitleTrackIndex]: nullable — `null` defers to
///   the demuxer default. A value of `-1` on [subtitleTrackIndex] explicitly
///   disables subtitles.
class TrackPreferences {
  const TrackPreferences({this.audioTrackIndex, this.subtitleTrackIndex});

  /// 空偏好 — 使用所有默认值
  ///
  /// Default instance: all fields at their default values (`null`, `null`).
  static const empty = TrackPreferences();

  /// 用户选择的音频轨道索引。null = 使用 demuxer 默认
  ///
  /// Zero-based track index, or `null` to use the demuxer default.
  final int? audioTrackIndex;

  /// 用户选择的字幕轨道索引。null = 使用 demuxer 默认，-1 = 字幕关闭
  ///
  /// Zero-based track index, `null` for demuxer default, or `-1` to
  /// explicitly disable subtitles.
  final int? subtitleTrackIndex;

  /// 创建副本，可选覆盖字段
  ///
  /// 使用 sentinel 模式区分 "未提供" 和 "显式 null"，
  /// 允许调用方将 audioTrackIndex/subtitleTrackIndex 设为 null（恢复默认）。
  ///
  /// Returns a new [TrackPreferences] with the specified fields replaced.
  ///
  /// Uses a sentinel pattern so callers can pass `null` explicitly to
  /// reset [audioTrackIndex] or [subtitleTrackIndex] to their default
  /// (demuxer-decided) state. Omitted parameters retain their current value.
  TrackPreferences copyWith({
    Object? audioTrackIndex = _sentinel,
    Object? subtitleTrackIndex = _sentinel,
  }) {
    return TrackPreferences(
      audioTrackIndex: audioTrackIndex == _sentinel
          ? this.audioTrackIndex
          : audioTrackIndex as int?,
      subtitleTrackIndex: subtitleTrackIndex == _sentinel
          ? this.subtitleTrackIndex
          : subtitleTrackIndex as int?,
    );
  }

  static const _sentinel = Object();

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TrackPreferences &&
          audioTrackIndex == other.audioTrackIndex &&
          subtitleTrackIndex == other.subtitleTrackIndex;

  @override
  int get hashCode => Object.hash(audioTrackIndex, subtitleTrackIndex);

  @override
  String toString() =>
      'TrackPreferences(audio: $audioTrackIndex, subtitle: $subtitleTrackIndex)';
}
