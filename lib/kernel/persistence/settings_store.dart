/// 应用偏好持久化 — 播放/视频/音频/断点设置 (v0.0.6).
///
/// App settings persistence — playback/video/audio/resume preferences.
///
/// shared_preferences 存储 (WindowPersistence 同风格), **每 key 独立写**
/// — 无读改写竞态; 调用方 (AppSettingsService) 负责防抖.
/// 存储层按键合并尚未开始的写入，读取时逐字段容错。
library;

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../features/player/models/video_processing_state.dart';
import '../models/aspect_ratio_mode.dart';

/// 应用偏好快照 — 一次 load 的不可变结果.
///
/// 各字段缺省即默认值: 音量 1.0 / 非静音 / 倍速 1.0 / 记住断点开 /
/// 硬解开 / 无延迟 / 视频效果全零 / 防录屏关.
final class AppSettingsData {
  const AppSettingsData({
    this.volume = 1.0,
    this.isMuted = false,
    this.playbackRate = 1.0,
    this.resumeEnabled = true,
    this.hardwareDecoding = true,
    this.audioDelayMs = 0,
    this.subtitleDelayMs = 0,
    this.video = VideoProcessingState.defaults,
    this.contentProtection = false,
  });

  /// 音量 (0.0 ~ 1.0).
  final double volume;

  /// 静音.
  final bool isMuted;

  /// 播放倍速 (0.25 ~ 4.0).
  final double playbackRate;

  /// 断点续播总开关 (记住播放位置).
  final bool resumeEnabled;

  /// 硬件解码 (mpv hwdec auto/no).
  final bool hardwareDecoding;

  /// 音频延迟 (毫秒).
  final int audioDelayMs;

  /// 字幕延迟 (毫秒).
  final int subtitleDelayMs;

  /// 视频处理状态 (亮度/对比度/饱和度/色调/去隔行/旋转/宽高比).
  final VideoProcessingState video;

  /// 防录屏捕获开关 (默认关) — CAP-01: 缺失/损坏持久值一律钳回关,
  /// 保护状态不可被持久层伪造为开 (per-field 回退, T-2-04).
  final bool contentProtection;
}

/// 应用偏好存储，所有键共用一条写入队列。
final class AppSettingsStore {
  /// [_preferences] 可注入以隔离测试; 默认 shared_preferences 单例
  /// (WindowPersistence 同款私有初始化形参模式).
  AppSettingsStore({this._preferences});

  static const _volumeKey = 'settingsVolume';
  static const _mutedKey = 'settingsMuted';
  static const _rateKey = 'settingsPlaybackRate';
  static const _resumeKey = 'settingsResumeEnabled';
  static const _hwdecKey = 'settingsHardwareDecoding';
  static const _audioDelayKey = 'settingsAudioDelayMs';
  static const _subtitleDelayKey = 'settingsSubtitleDelayMs';
  static const _videoKey = 'settingsVideoProcessing';

  /// 防录屏捕获开关键 — settings* 前缀惯例. 键名
  /// 'settingsContentProtection' 一次定名, 不加别名/版本前缀
  /// (改名 = 用户偏好静默重置为默认关, 无迁移通道).
  static const _contentProtectionKey = 'settingsContentProtection';

  final SharedPreferences? _preferences;

  /// 读取快照 — 任一字段损坏/缺失回退该字段默认.
  ///
  /// 「错型的持久值不致抛出」靠的是下方逐键类型校验（`value is T`）与
  /// 范围钳制的构造，而不是方法末尾的 `on Exception`：本仓库固定的
  /// Dart 3.14.3 里 `Error` 不实现 `Exception`，错型读取抛出的 `TypeError`
  /// 会穿过它（PITFALLS P03）。`on Exception` 兜的只是存储后端自身抛出的
  /// 异常 —— 存储不可用视作无历史，整体回退默认.
  Future<AppSettingsData> load() async {
    try {
      final prefs = await _getPreferences();

      // Typed getters cast before returning. A mismatched key must not abort
      // restoration of the remaining preferences.
      T? read<T extends Object>(String key) {
        final value = prefs.get(key);
        return value is T ? value : null;
      }

      double bounded(String key, double min, double max) {
        final value = read<num>(key);
        if (value == null || !value.isFinite) return 1.0;
        return value.toDouble().clamp(min, max);
      }

      return AppSettingsData(
        volume: bounded(_volumeKey, 0.0, 1.0),
        isMuted: read<bool>(_mutedKey) ?? false,
        playbackRate: bounded(_rateKey, 0.25, 4.0),
        resumeEnabled: read<bool>(_resumeKey) ?? true,
        hardwareDecoding: read<bool>(_hwdecKey) ?? true,
        // Keyboard adjustments can exceed the panel's range and step.
        audioDelayMs: read<int>(_audioDelayKey) ?? 0,
        subtitleDelayMs: read<int>(_subtitleDelayKey) ?? 0,
        video: _parseVideo(read<String>(_videoKey)),
        contentProtection: read<bool>(_contentProtectionKey) ?? false,
      );
    } on Exception {
      // 存储不可用视作无历史 — 默认值不阻断启动.
      return const AppSettingsData();
    }
  }

  Future<void> saveVolume(double v) => _write(_volumeKey, v.clamp(0.0, 1.0));

  Future<void> saveMuted(bool v) => _write(_mutedKey, v);

  Future<void> savePlaybackRate(double v) =>
      _write(_rateKey, v.clamp(0.25, 4.0));

  Future<void> saveResumeEnabled(bool v) => _write(_resumeKey, v);

  Future<void> saveHardwareDecoding(bool v) => _write(_hwdecKey, v);

  Future<void> saveAudioDelayMs(int v) => _write(_audioDelayKey, v);

  Future<void> saveSubtitleDelayMs(int v) => _write(_subtitleDelayKey, v);

  /// 视频处理状态 — 序列化为单 key JSON blob (原子整体写).
  Future<void> saveVideo(VideoProcessingState v) => _write(
    _videoKey,
    jsonEncode({
      'brightness': v.brightness,
      'contrast': v.contrast,
      'saturation': v.saturation,
      'hue': v.hue,
      'deinterlaceEnabled': v.deinterlaceEnabled,
      'rotation': v.rotation,
      'aspectRatioMode': v.aspectRatioMode.name,
    }),
  );

  /// 防录屏捕获开关 — per-key 独立即时写 (低频, 调用方免防抖).
  Future<void> saveContentProtection(bool v) =>
      _write(_contentProtectionKey, v);

  // Windows writes the entire preferences file. Keep only the latest queued
  // value per key and never let a delayed write overtake its replacement.
  final _queued = <String, Object>{};
  final _failed = <String, Object>{};
  Future<void>? _writing;

  Future<void> _write(String key, Object value) {
    _failed.remove(key);
    _queued[key] = value;
    return _writing ??= _drain();
  }

  Future<void> _drain() async {
    try {
      while (_queued.isNotEmpty) {
        final key = _queued.keys.first;
        final value = _queued.remove(key)!;
        final saved = await _persist(key, value);
        if (!saved && !_queued.containsKey(key)) _failed[key] = value;
      }
    } finally {
      _writing = null;
    }
  }

  Future<bool> _persist(String key, Object value) async {
    try {
      final prefs = await _getPreferences();
      return await switch (value) {
        final double v => prefs.setDouble(key, v),
        final bool v => prefs.setBool(key, v),
        final int v => prefs.setInt(key, v),
        final String v => prefs.setString(key, v),
        // 未知类型按写失败处理，不打断队列：这里抛出的 `Error` 子类型
        // （如 ArgumentError）不会被下方的 `on Exception` 接住（Dart 3.14.3
        // 里 Error 不实现 Exception），逃逸会让 _drain 带异常结束、滞留值
        // 不再落盘而 flushForExit 仍报成功。
        _ => Future<bool>.value(false),
      };
    } on Exception {
      return false;
    }
  }

  /// Wait for outstanding writes, then retry failed keys once on normal exit.
  ///
  /// 并发调用共享同一次重试：后到的一路等先到的一路启动的重试落定后再
  /// 判定，不会在失败键尚未重试完时提前报告成功。
  Future<bool> flushForExit() async {
    await _writing;
    if (_failed.isNotEmpty) {
      _queued.addAll(_failed);
      _failed.clear();
      await (_writing ??= _drain());
    } else if (_writing != null) {
      // 并发调用：另一路已把失败键重新入队并启动重试，等它落定再判定。
      await _writing;
    }
    return _failed.isEmpty;
  }

  Future<SharedPreferences> _getPreferences() async {
    final prefs = _preferences;
    if (prefs != null) return prefs;
    return SharedPreferences.getInstance();
  }

  /// 视频状态 JSON 反序列化 — 逐字段容错, 未知/缺失回退默认.
  static VideoProcessingState _parseVideo(String? raw) {
    if (raw == null) return VideoProcessingState.defaults;
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return VideoProcessingState.defaults;
    }
    if (decoded is! Map<String, dynamic>) return VideoProcessingState.defaults;
    final modeName = decoded['aspectRatioMode'];
    final mode = AspectRatioMode.values.firstWhere(
      (m) => m.name == modeName,
      orElse: () => AspectRatioMode.keepOriginal,
    );
    return VideoProcessingState(
      brightness: _colorValue(decoded['brightness']),
      contrast: _colorValue(decoded['contrast']),
      saturation: _colorValue(decoded['saturation']),
      hue: _colorValue(decoded['hue']),
      deinterlaceEnabled: decoded['deinterlaceEnabled'] is bool
          ? decoded['deinterlaceEnabled'] as bool
          : false,
      rotation: switch (decoded['rotation']) {
        90 => 90,
        180 => 180,
        270 => 270,
        _ => 0,
      },
      aspectRatioMode: mode,
    );
  }

  static double _colorValue(Object? value) =>
      value is num && value >= -1 && value <= 1 ? value.toDouble() : 0.0;
}
