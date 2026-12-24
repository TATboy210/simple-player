/// 应用偏好编排服务 — 持久化与引擎/服务之间的唯一读写通道 (v0.0.6).
///
/// App settings orchestration — the single read/write path between
/// persistence and engine/services.
///
/// 职责切分 (每层只做一件事):
/// - [AppSettingsStore] = 持久化 (有状态: 按键合并的串行写队列、失败表与
///   在途写 Future —— flushForExit 据此等待在途写入并把失败键重试一次)
/// - [MpvKitEngine] = 只执行, 不依赖存储; file-scoped mpv 属性自带
///   内存缓存 + 新文件装载后重放
/// - 本类 = 编排: 启动回放 → 变更防抖写回 → 断点开关持有
///
/// 架构位置: SettingsPanel (UI) → **AppSettingsService** → MediaEngine /
/// VideoProcessingService / AppSettingsStore
library;

import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../features/player/models/video_processing_state.dart';
import '../diagnostics/kernel_logger.dart';
import '../engine/engine_state.dart';
import '../persistence/settings_store.dart';
import '../window_bridge/window_bridge.dart';
import 'video_processing_service.dart';

/// re-export 便于 UI 侧单一 import (视频效果枚举随引擎 API 出现).
export '../engine/video_effect_type.dart' show VideoEffectType;
export '../persistence/settings_store.dart' show AppSettingsData;

/// 引擎音量/静音/倍速变更 → 落盘的防抖窗口 (默认值).
const _defaultEngineWriteDebounce = Duration(milliseconds: 300);

/// 视频状态变更 → 落盘的防抖窗口 (默认值, 拖动滑条高频).
const _defaultVideoWriteDebounce = Duration(milliseconds: 500);

final _log = KernelLogger.I;

/// 应用偏好编排服务.
class AppSettingsService {
  AppSettingsService({
    required this.engine,
    required this.videoProcessing,
    required this.store,
    this.windowService,
    this.onSubtitleDelayChanged,
    this.engineWriteDebounce = _defaultEngineWriteDebounce,
    this.videoWriteDebounce = _defaultVideoWriteDebounce,
  });

  final MediaEngine engine;
  final VideoProcessingService videoProcessing;
  final AppSettingsStore store;

  /// 字幕延迟的会话内镜像接收方（可选）。
  ///
  /// 换片时 [TrackPreferenceService.restoreAfterOpen] 会恢复会话内记录的
  /// 字幕延迟。本服务是面板、复位与快捷键共用的唯一写通道，每次改值都经
  /// 此回调同步会话内记录，换片后才不会被更早的值覆盖。null = 无会话内
  /// 轨道偏好（测试退路），行为与此前一致。
  final void Function(int ms)? onSubtitleDelayChanged;

  /// 窗口桥 — 防录屏 apply 通道 (D4: service dep + 显式时序). 生产组合根
  /// (PlayerServices) 在 WindowService.init() 之后才构造本服务, bridge-dep
  /// 启动重放天然晚于窗口绑定; null = 测试退路, 不应用、不宣称.
  final WindowService? windowService;

  /// 防抖窗口 — 可注入 (测试零窗口即事件循环下一轮落盘).
  final Duration engineWriteDebounce;
  final Duration videoWriteDebounce;

  bool _disposed = false;

  /// 回放中标志 — initialize 应用持久值时屏蔽监听器写回 (回声抑制).
  bool _restoring = false;

  // ─── 防抖定时器与待写值 ───

  Timer? volumeTimer;
  Timer? rateTimer;
  Timer? videoTimer;
  double? pendingVolume;
  bool? pendingMuted;
  double? pendingRate;
  VideoProcessingState? pendingVideo;

  /// 断点续播总开关 — coordinator 记录门控 + 面板显示门控共同消费.
  final ValueNotifier<bool> resumeEnabled = ValueNotifier(true);

  /// 硬解开关 — 设置 UI 消费 (ValueNotifier 体系).
  final ValueNotifier<bool> hardwareDecoding = ValueNotifier(true);

  /// 防录屏捕获开关 — CAP-01 默认关 (与 resumeEnabled 的默认开刻意不同:
  /// 保护状态默认不启用, 缺失/损坏持久值亦钳回关).
  final ValueNotifier<bool> contentProtection = ValueNotifier(false);

  /// 最近一次内容保护应用的真实结果 — null = 从未应用 (02-03 UI caption
  /// 数据源). 只写 facade [WindowService.setContentProtection] 的真实返回
  /// 值, 绝不写请求回声 — 「静默无保护态」威胁 (T-2-03) 的可观察面.
  final ValueNotifier<ContentProtectionOutcome?> contentProtectionOutcome =
      ValueNotifier(null);

  /// 音频延迟 (毫秒) — 当前生效值 (内存镜像, UI 读取).
  int _audioDelayMs = 0;

  /// 字幕延迟 (毫秒).
  int _subtitleDelayMs = 0;

  final ValueNotifier<int> _delayRevision = ValueNotifier(0);

  /// Read-only invalidation of authoritative delay mirrors for every mounted UI.
  /// Keyboard and panel setters publish the same revision, without duplicate state.
  ValueListenable<int> get delayRevision => _delayRevision;

  int get audioDelayMs => _audioDelayMs;
  int get subtitleDelayMs => _subtitleDelayMs;

  /// 初始化 — 载入持久值 → 回放到引擎/服务 → 挂变更监听.
  ///
  /// 回放顺序: 引擎标量 (音量/静音/倍速) → 视频状态 (loadFrom + 全量
  /// 重放, 引擎 file-scoped 缓存随之建立) → 硬解/双延迟.
  Future<void> initialize() async {
    final data = await store.load();
    if (_disposed) return;

    _restoring = true; // 回放期屏蔽写回监听 (回声抑制)
    try {
      resumeEnabled.value = data.resumeEnabled;
      hardwareDecoding.value = data.hardwareDecoding;
      // 防录屏回放读值走 _restoring 回声抑制 — 与 resumeEnabled 回放同形,
      // 绝不绕道 setter (二次落盘/二次应用).
      contentProtection.value = data.contentProtection;
      _audioDelayMs = data.audioDelayMs;
      _subtitleDelayMs = data.subtitleDelayMs;

      engine.setVolume(data.volume);
      if (data.isMuted) engine.setMute(true);
      engine.setPlaybackRate(data.playbackRate);

      videoProcessing.loadFrom(data.video);
      videoProcessing.reapplyAll();

      engine.setHardwareDecoding(data.hardwareDecoding);
      engine.setSubtitleDelay(_subtitleDelayMs);
      engine.setAudioDelay(_audioDelayMs);
      _delayRevision.value++;
    } finally {
      _restoring = false;
    }

    // 启动重放 apply — 持久化 true 时经桥应用一次并记录真实结果 (未绑定
    // → facade failed 如实上报); 持久化 false 跳过 (新窗口本就无保护,
    // 无需清除, 省一次启动 FFI).
    if (data.contentProtection) unawaited(_applyContentProtection(true));

    _attachListeners();
    _log.i(
      'AppSettingsService: restored preferences',
      context: {
        'volume': data.volume,
        'rate': data.playbackRate,
        'resumeEnabled': data.resumeEnabled,
      },
    );
  }

  // ============================================================
  // 设置入口 (UI 调用)
  // ============================================================

  /// 设置断点续播开关 — 立即落盘 (低频, 无需防抖).
  void setResumeEnabled(bool v) {
    if (_disposed) return;
    resumeEnabled.value = v;
    unawaited(store.saveResumeEnabled(v));
  }

  /// 设置防录屏捕获开关 — 立即落盘 (低频, 无需防抖).
  ///
  /// 同帧翻 notifier + fire-and-forget 落盘 + fire-and-forget 经桥下发
  /// (apply 真实结果回写见 [_applyContentProtection]).
  void setContentProtection(bool v) {
    if (_disposed) return;
    contentProtection.value = v;
    unawaited(store.saveContentProtection(v));
    unawaited(_applyContentProtection(v));
  }

  /// 防录屏 apply — 经 facade 命令通道下发并记录三态真实结果 (CAP-01).
  ///
  /// 「静默无保护态」威胁 (T-2-03) 的服务侧解: outcome notifier 只写
  /// facade 的真实返回值, 绝不写请求回声 — 未绑定/降级时 facade 返回
  /// failed 如实上报, UI caption 永不把无保护窗口宣称为 fullEffect.
  /// 桥为 null (测试退路) 时不应用、不宣称、notifier 不动.
  Future<void> _applyContentProtection(bool v) async {
    final bridge = windowService;
    if (bridge == null) {
      debugPrint('AppSettingsService: 防录屏 apply 无窗口桥依赖 — 不应用不宣称');
      return;
    }
    final outcome = await bridge.setContentProtection(v);
    // await 期间可能已 dispose — disposed notifier 写入在 debug 模式断言.
    if (_disposed) return;
    contentProtectionOutcome.value = outcome;
  }

  /// 设置音频延迟 (毫秒) — 引擎生效 + 落盘.
  void setAudioDelayMs(int ms) {
    if (_disposed) return;
    _audioDelayMs = ms;
    engine.setAudioDelay(ms);
    _delayRevision.value++;
    unawaited(store.saveAudioDelayMs(ms));
  }

  /// 设置字幕延迟 (毫秒) — 引擎生效 + 落盘 + 同步会话内轨道偏好。
  void setSubtitleDelayMs(int ms) {
    if (_disposed) return;
    _subtitleDelayMs = ms;
    engine.setSubtitleDelay(ms);
    onSubtitleDelayChanged?.call(ms);
    _delayRevision.value++;
    unawaited(store.saveSubtitleDelayMs(ms));
  }

  /// 设置硬解开关 — 引擎生效 + 落盘.
  void setHardwareDecoding(bool v) {
    if (_disposed) return;
    hardwareDecoding.value = v;
    engine.setHardwareDecoding(v);
    unawaited(store.saveHardwareDecoding(v));
  }

  // ============================================================
  // 变更监听 → 防抖写回
  // ============================================================

  /// 引擎/服务 notifier 监听挂载 — 回放完成后调用.
  ///
  /// UI 对引擎标量的任何变更 (音量滑条/倍速菜单/静音键) 经此自动持久化;
  /// 引擎不依赖存储, 持久化关注点完全在本层.
  void _attachListeners() {
    engine.volume.addListener(_onEngineVolume);
    engine.isMuted.addListener(_onEngineMuted);
    engine.playbackSpeed.addListener(_onEngineRate);
    videoProcessing.state.addListener(_onVideoState);
  }

  void _onEngineVolume() {
    if (_restoring || _disposed) return;
    pendingVolume = engine.volume.value;
    pendingMuted = engine.isMuted.value; // 同快照写, 音量/静音一致
    volumeTimer?.cancel();
    volumeTimer = Timer(engineWriteDebounce, () {
      final volume = pendingVolume;
      final muted = pendingMuted;
      if (volume == null) return;
      pendingVolume = null;
      unawaited(store.saveVolume(volume));
      if (muted != null) unawaited(store.saveMuted(muted));
    });
  }

  void _onEngineMuted() => _onEngineVolume(); // 同快照策略

  void _onEngineRate() {
    if (_restoring || _disposed) return;
    pendingRate = engine.playbackSpeed.value;
    rateTimer?.cancel();
    rateTimer = Timer(engineWriteDebounce, () {
      final rate = pendingRate;
      if (rate == null) return;
      pendingRate = null;
      unawaited(store.savePlaybackRate(rate));
    });
  }

  void _onVideoState() {
    if (_restoring || _disposed) return;
    pendingVideo = videoProcessing.state.value;
    videoTimer?.cancel();
    videoTimer = Timer(videoWriteDebounce, () {
      final video = pendingVideo;
      if (video == null) return;
      pendingVideo = null;
      unawaited(store.saveVideo(video));
    });
  }

  // ============================================================
  // 生命周期
  // ============================================================

  /// Normal window close terminates the process without waiting for dispose.
  Future<void> flushForExit() async {
    if (_disposed) return;
    _submitPending();
    if (!await store.flushForExit()) {
      _log.w('AppSettingsService: some preferences could not be saved');
    }
  }

  void _submitPending() {
    volumeTimer?.cancel();
    rateTimer?.cancel();
    videoTimer?.cancel();
    final volume = pendingVolume;
    final muted = pendingMuted;
    final rate = pendingRate;
    final video = pendingVideo;
    pendingVolume = null;
    pendingMuted = null;
    pendingRate = null;
    pendingVideo = null;
    if (volume != null) {
      unawaited(store.saveVolume(volume));
      if (muted != null) unawaited(store.saveMuted(muted));
    }
    if (rate != null) unawaited(store.savePlaybackRate(rate));
    if (video != null) unawaited(store.saveVideo(video));
  }

  /// 释放时保留未触发正常关窗的兜底提交。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    engine.volume.removeListener(_onEngineVolume);
    engine.isMuted.removeListener(_onEngineMuted);
    engine.playbackSpeed.removeListener(_onEngineRate);
    videoProcessing.state.removeListener(_onVideoState);
    _submitPending();
    resumeEnabled.dispose();
    hardwareDecoding.dispose();
    contentProtection.dispose();
    contentProtectionOutcome.dispose();
    _delayRevision.dispose();
  }
}
