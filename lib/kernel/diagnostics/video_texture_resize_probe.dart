/// 拖窗期间 VideoController 纹理信号诊断，并联 [ResizeFrameMetrics]。
///
/// 探针在 Debug/Profile 模式观察 `rect` 与 `textureId`，输出固定结构的会话
/// 摘要。分类只陈述 Dart 侧可见信号，不据此推断 native 合成或纹理重建成本。
library;

import 'dart:ui' show Rect, Size;

import 'package:flutter/foundation.dart' show ValueListenable, kReleaseMode;

import '../window_bridge/window_bridge.dart';
import 'fullscreen_session_kind.dart';
import 'kernel_logger.dart';

/// 会话式视频纹理 resize 探针。
///
/// 默认在 Debug/Profile 启用、Release 禁用；测试可通过 [enabled] 和
/// [monotonicNow] 注入确定性策略。归因可用性以 textureId 信号在场为准
/// （textureId 是「纹理重建 vs 纯合成」的归因信号本体，research G3）；
/// textureId 缺失时仍输出会话摘要，但以 `probeUnavailable` 明确标记，
/// 避免误判为零 Dart 信号变化。rect 与 textureId 监听按信号独立挂载/
/// 摘除，生产形态（rect:null + textureId 在场）不再被 rect 缺失连坐。
final class VideoTextureResizeProbe {
  /// 创建探针，并同步接管构造时已经开始的 resize 会话。
  VideoTextureResizeProbe({
    required this._isResizing,
    required this._resizeSessionId,
    this._rect,
    this._textureId,
    this._windowSize,
    this._devicePixelRatio,
    this._windowMode,
    this._logger,
    Duration Function()? monotonicNow,
    this._enabled = !kReleaseMode,
  }) : _stopwatch = monotonicNow == null ? (Stopwatch()..start()) : null,
       _monotonicNow = monotonicNow {
    if (_enabled) {
      _isResizing.addListener(_onResizingChanged);
      _onResizingChanged();
      _mode = _windowMode?.value;
      _windowMode?.addListener(_onModeChanged);
    }
  }

  /// 首帧诊断日志的固定字段；修改字段时测试会显式提示 schema 变化。
  static const Set<String> firstFrameContextKeys = {
    'schemaVersion',
    'sourceResolution',
    'windowLogicalSize',
    'windowPhysicalSize',
    'devicePixelRatio',
    'renderedRect',
    'renderedPhysicalSize',
    'textureId',
    'firstFrameObserved',
    'classification',
  };

  /// resize 诊断日志的固定字段；修改字段时测试会显式提示 schema 变化。
  static const Set<String> contextKeys = {
    'schemaVersion',
    'sessionId',
    'sessionKind',
    'probeUnavailable',
    'classification',
    'durationUs',
    'rectChanges',
    'textureIdChanges',
    'rectAtStart',
    'rectAtEnd',
    'textureIdAtStart',
    'textureIdAtEnd',
    'rectTrail',
    'rectTrailOmitted',
    'textureIdTrail',
    'textureIdTrailOmitted',
    // 全屏三症状取证:会话跨越的窗口模式 — sessionKind 由此区分
    // fullscreen-enter/exit/resize,定位退出单帧异常时的 native 信号。
    'modeAtStart',
    'modeAtEnd',
  };

  static const int _trailHead = 8;
  static const int _trailTail = 4;
  static const int _trailLimit = _trailHead + _trailTail;

  final ValueListenable<bool> _isResizing;
  final ValueListenable<int> _resizeSessionId;
  final ValueListenable<Rect?>? _rect;
  final ValueListenable<int?>? _textureId;
  final ValueListenable<Size?>? _windowSize;
  final ValueListenable<double?>? _devicePixelRatio;

  /// 窗口模式观察源 — 用于把 resize 会话分类为全屏进入/退出(取证用)。
  final ValueListenable<WindowMode>? _windowMode;

  /// 当前窗口模式 — 用于检测全屏进入/退出迁移。
  WindowMode? _mode;

  /// 全屏边沿与会话类判定单点提取至共享分类器（G2）— 探针与
  /// ResizeFrameMetrics 以同一实例语义喂边沿、同源输出 sessionKind。
  final FullscreenSessionKindResolver _sessionKindResolver =
      FullscreenSessionKindResolver();
  final KernelLogger? _logger;
  final bool _enabled;
  final Stopwatch? _stopwatch;
  final Duration Function()? _monotonicNow;
  final List<Map<String, Object?>> _rectTrail = [];
  final List<Map<String, Object?>> _textureIdTrail = [];

  bool _sessionActive = false;
  bool _disposed = false;
  int _sessionId = 0;
  Duration _sessionStart = Duration.zero;
  Rect? _rectAtStart;
  int? _textureIdAtStart;

  /// 会话开始时的窗口模式 — 与会话结束时的 mode 组合出 sessionKind。
  WindowMode? _modeAtStart;
  Rect? _previousRect;
  int? _previousTextureId;
  int _rectChanges = 0;
  int _textureIdChanges = 0;
  int _rectTrailOmitted = 0;
  int _textureIdTrailOmitted = 0;

  /// 记录一次播放器启动后的首帧观测，并输出各层级可比对的尺寸。
  ///
  /// [sourceSize] 使用媒体元数据像素；窗口与渲染区域使用逻辑像素，再依据
  /// [devicePixelRatio] 计算物理像素。该方法只记录 Flutter 帧边界已到达的观测，
  /// 不声称已经读取 GPU 中的实际像素内容。
  void recordFirstFrame({required bool observed, Size? sourceSize}) {
    if (_disposed || !_enabled) return;

    final windowSize = _windowSize?.value;
    final dpr = _devicePixelRatio?.value;
    final renderedRect = _rect?.value;
    final validDpr = dpr != null && dpr.isFinite && dpr > 0 ? dpr : null;
    final context = <String, Object?>{
      'schemaVersion': 1,
      'sourceResolution': _sizeToContext(sourceSize),
      'windowLogicalSize': _sizeToContext(windowSize),
      'windowPhysicalSize': _scaledSizeToContext(windowSize, validDpr),
      'devicePixelRatio': validDpr,
      'renderedRect': _rectToContext(renderedRect),
      'renderedPhysicalSize': _scaledSizeToContext(
        renderedRect?.size,
        validDpr,
      ),
      'textureId': _textureId?.value,
      'firstFrameObserved': observed,
      'classification': _firstFrameClassification(
        observed: observed,
        sourceSize: sourceSize,
        windowSize: windowSize,
        dpr: validDpr,
        renderedRect: renderedRect,
      ),
    };
    (_logger ?? KernelLogger.I).debug(
      'video_texture_first_frame',
      context: context,
    );
  }

  /// textureId 信号在场即归因可用 — 它是「纹理重建 vs 纯合成」的归因
  /// 本体（research G3）；rect 是富化列，缺失不连坐归因可用性。
  bool get _isProbeAvailable => _textureId != null;

  Duration _now() =>
      _monotonicNow?.call() ?? _stopwatch?.elapsed ?? Duration.zero;

  void _onResizingChanged() {
    if (_disposed || !_enabled) return;
    if (_isResizing.value) {
      if (!_sessionActive) _startSession();
      return;
    }
    if (_sessionActive) _endSession();
  }

  void _onModeChanged() {
    if (_disposed || !_enabled) return;
    final previous = _mode;
    _mode = _windowMode?.value;
    // 全屏边沿喂入共享分类器 — 与 ResizeFrameMetrics 同源（G2）。
    _sessionKindResolver.notifyModeChanged(previous, _mode, _now());
  }

  void _startSession() {
    _resetSessionState();
    // 上升沿冻结关联 ID 与窗口模式，避免下一会话开始后污染本会话的摘要归属。
    _sessionId = _resizeSessionId.value;
    _modeAtStart = _windowMode?.value;
    _sessionStart = _now();
    _sessionActive = true;

    // 按信号独立挂载 — 生产形态 rect:null + textureId 在场时 textureId
    // 监听照常挂载（G3），不再因 rect 缺失整体早退连坐；rect-only 形态
    // （测试面）同款独立挂载 rect。
    final rect = _rect;
    final textureId = _textureId;
    if (textureId != null) {
      _textureIdAtStart = textureId.value;
      _previousTextureId = _textureIdAtStart;
      textureId.addListener(_onTextureIdChanged);
    }
    if (rect != null) {
      _rectAtStart = rect.value;
      _previousRect = _rectAtStart;
      rect.addListener(_onRectChanged);
    }
  }

  void _onRectChanged() {
    final rect = _rect;
    if (_disposed || !_sessionActive || rect == null) return;

    final next = rect.value;
    if (next == _previousRect) return;
    _previousRect = next;
    _rectChanges++;
    _appendBounded(_rectTrail, {
      'elapsedUs': _elapsedUs(),
      'rect': _rectToContext(next),
    }, onOmitted: () => _rectTrailOmitted++);
  }

  void _onTextureIdChanged() {
    final textureId = _textureId;
    if (_disposed || !_sessionActive || textureId == null) return;

    final next = textureId.value;
    final previous = _previousTextureId;
    if (next == previous) return;
    _previousTextureId = next;
    _textureIdChanges++;
    _appendBounded(_textureIdTrail, {
      'elapsedUs': _elapsedUs(),
      'previousId': previous,
      'nextId': next,
    }, onOmitted: () => _textureIdTrailOmitted++);
  }

  int _elapsedUs() => (_now() - _sessionStart).inMicroseconds;

  void _appendBounded(
    List<Map<String, Object?>> trail,
    Map<String, Object?> event, {
    required void Function() onOmitted,
  }) {
    if (trail.length == _trailLimit) {
      // 始终保留最早八项和最新四项，避免长会话无限放大日志。
      trail.removeAt(_trailHead);
      onOmitted();
    }
    trail.add(event);
  }

  void _endSession() {
    final probeUnavailable = !_isProbeAvailable;
    // 摘除与挂载按信号独立对称 — textureId 缺失（rect-only 形态）不再
    // 连坐跳过摘除；removeListener 对未挂载回调本就是安全 no-op。
    final rect = _rect;
    final textureId = _textureId;
    rect?.removeListener(_onRectChanged);
    textureId?.removeListener(_onTextureIdChanged);

    _sessionActive = false;
    final modeAtEnd = _windowMode?.value;
    final context = <String, Object?>{
      'schemaVersion': 1,
      'sessionId': _sessionId,
      'sessionKind': _sessionKind(),
      'probeUnavailable': probeUnavailable,
      'classification': probeUnavailable ? null : _classification(),
      'durationUs': _elapsedUs(),
      'rectChanges': _rectChanges,
      'textureIdChanges': _textureIdChanges,
      'rectAtStart': _rectToContext(_rectAtStart),
      // 在场信号照实输出（缺失 listenable 自然为 null）— 不再被
      // probeUnavailable 连坐置 null，键集逐字不变。
      'rectAtEnd': _rectToContext(rect?.value),
      'textureIdAtStart': _textureIdAtStart,
      'textureIdAtEnd': textureId?.value,
      'rectTrail': List.unmodifiableOf(_rectTrail),
      'rectTrailOmitted': _rectTrailOmitted,
      'textureIdTrail': List.unmodifiableOf(_textureIdTrail),
      'textureIdTrailOmitted': _textureIdTrailOmitted,
      'modeAtStart': _modeAtStart?.name,
      'modeAtEnd': modeAtEnd?.name,
    };

    // 先关闭会话并清除旧采样，再调用可重入的外部 logger。否则日志 sink 若同步
    // 开启下一次 resize，当前收尾返回后会错误清空新会话的快照与计数。
    _resetSessionState();
    (_logger ?? KernelLogger.I).debug(
      'video_texture_resize_probe',
      context: context,
    );
  }

  String _classification() {
    if (_textureIdChanges > 0) return 'texture-id-changed';
    if (_rectChanges > 0) return 'rect-only-changed';
    return 'no-dart-signal-change';
  }

  /// 全屏会话类判定委托共享分类器 — 判定树语义逐字等价迁移（G2 单点提取），
  /// 判定口径见 [FullscreenSessionKindResolver.classify]。
  String _sessionKind() => _sessionKindResolver.classify(
    _modeAtStart,
    _windowMode?.value,
    _sessionStart,
  );

  String _firstFrameClassification({
    required bool observed,
    required Size? sourceSize,
    required Size? windowSize,
    required double? dpr,
    required Rect? renderedRect,
  }) {
    if (!observed) return 'flutter-frame-not-observed';
    if (!_isValidSize(sourceSize)) {
      return 'source-metadata-missing';
    }
    if (_textureId?.value == null) {
      return 'texture-id-missing';
    }
    if (!_isValidSize(windowSize) || dpr == null) {
      return 'window-metrics-missing';
    }
    if (renderedRect == null || !_isValidSize(renderedRect.size)) {
      return 'rendered-rect-missing';
    }
    return 'first-frame-observed';
  }

  bool _isValidSize(Size? size) =>
      size != null &&
      size.width.isFinite &&
      size.height.isFinite &&
      size.width > 0 &&
      size.height > 0;

  Map<String, Object?>? _sizeToContext(Size? size) =>
      size == null ? null : {'width': size.width, 'height': size.height};

  Map<String, Object?>? _scaledSizeToContext(Size? size, double? dpr) {
    if (!_isValidSize(size) || dpr == null) return null;
    return _sizeToContext(Size(size!.width * dpr, size.height * dpr));
  }

  Map<String, Object?>? _rectToContext(Rect? rect) => rect == null
      ? null
      : {
          'left': rect.left,
          'top': rect.top,
          'right': rect.right,
          'bottom': rect.bottom,
          'width': rect.width,
          'height': rect.height,
        };

  void _resetSessionState() {
    _rectTrail.clear();
    _textureIdTrail.clear();
    _rectChanges = 0;
    _textureIdChanges = 0;
    _rectTrailOmitted = 0;
    _textureIdTrailOmitted = 0;
    _rectAtStart = null;
    _textureIdAtStart = null;
    _previousRect = null;
    _previousTextureId = null;
  }

  /// 移除所有 listener 并丢弃未结束的会话；重复调用安全。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_enabled) {
      if (_sessionActive) {
        // dispose 摘除与挂载按信号独立对称 — 挂了什么摘什么。
        _rect?.removeListener(_onRectChanged);
        _textureId?.removeListener(_onTextureIdChanged);
      }
      _isResizing.removeListener(_onResizingChanged);
      _windowMode?.removeListener(_onModeChanged);
    }
    _sessionActive = false;
    _stopwatch?.stop();
    _resetSessionState();
  }
}
