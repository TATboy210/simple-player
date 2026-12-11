import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kReleaseMode, visibleForTesting;
import 'package:flutter/rendering.dart' show OffsetLayer, RenderView;
import 'package:material_ui/material_ui.dart';

import '../../kernel/diagnostics/kernel_logger.dart';
import '../theme/tokens.dart';
import 'entrance_choreographer.dart';

/// 启动锚点 + 生产专用外框入场缝 + 冷启动极光诊断（v3.0 审计 002 补缺口）。
///
/// 职责边界（三件事，互不相干）：
/// 1. [openGate] —— 组合根在 `runApp` 之前对默认调色板光团做**有界**等待
///    （上界 [gateTimeout]），超时或生成失败一律照常启动；
/// 2. [maybeWrapChrome] —— 标题栏 / 控制栏与居中内容共用同一个
///    `Tokens.durationFade` + `Curves.easeOut` 入场的**生产专用**包装；
/// 3. 三个只在非 Release 落盘的诊断事件（`aurora_gate` / `aurora_first_frame`
///    / `aurora_first_frame_pixels`），都不是 `startup_anchors` 的字段。
///
/// 入场编排仍是 bc0e9136 终稿（MR-6）：极光背景不参与淡入，Layer 0 第 0 帧
/// 即不透明呈现；外框淡入只作用于标题栏与控制栏两处接入点。
///
/// 测试纪律：进程单例带状态，[resetForTesting] 复位外框淡入门；[openGate] 的
/// [ready] 参数是测试缝（注入时只跑有界等待本身，不排首帧诊断回调）；`main()`
/// 不在 widget 测试进程内执行，生产接线由源码文本契约测试锁定。
final class StartupEntrance {
  StartupEntrance._();

  /// 进程级单例。
  static final StartupEntrance I = StartupEntrance._();

  /// 启动等待上界 —— **不是**动效时长（MR-1 只管动效数值）。
  ///
  /// 取值出自所有者 2026-12-05 裁决「runApp 前有界等待 ≤300 ms」与原型 24 轮
  /// 实测门耗时中位 96 ms（10–245 ms，`pooled-summary.json` 的 `per_arm.gate.B`）。
  static const Duration gateTimeout = Duration(milliseconds: 300);

  bool _chromeFadeEnabled = false;

  /// 外框淡入是否已置位 —— 生产由组合根 [openGate] 打开，测试默认关闭。
  bool get chromeFadeEnabled => _chromeFadeEnabled;

  /// 打开外框淡入（组合根经 [openGate] 调用）。
  void enableChromeFade() => _chromeFadeEnabled = true;

  /// 外框入场接入点 —— 关闭时**原样返回同一 child 实例**（widget 树零新增
  /// 节点，既有测试与 golden 逐字节不变）；开启时包一层 [ChromeEntranceFade]。
  Widget maybeWrapChrome(Widget child) =>
      _chromeFadeEnabled ? ChromeEntranceFade(child: child) : child;

  /// 控制栏入场接入点 —— **内容**包裹器（与 [maybeWrapChrome] 的整块包裹器并存，
  /// 不改既有行为）。
  ///
  /// 必须被消费方套在 `GlassBlurLayer` 的 child **之内**，使
  /// `BackdropFilter.grouped` 位于入场不透明度层**之外**、读回真实应用背景；
  /// 关闭时返回 `null`，消费方原样透传 content，widget 树零新增节点。标题栏仍用
  /// 既有的 [maybeWrapChrome]（标题栏无玻璃，不需要下沉）。
  ///
  /// 消费方是 `lib/ui/player/control_bar.dart` 自己 ——
  /// `lib/ui/player/controls_bar_layer.dart` 是冻结面，不得经它传参。
  ///
  /// 形态说明：计划原文写的是 `late final` 闭包字段，但 `flutter analyze
  /// --fatal-infos` 的 `prefer_function_declarations_over_variables` 判它为 info，
  /// 且本仓纪律不得用 `// ignore:` 掩盖，故改为函数声明——消费方是**立即调用**
  /// 包裹器（不存储、不比较），闭包 identity 并非承重，行为逐字等价。
  Widget _wrapChromeContent(Widget child) => ChromeEntranceFade(child: child);

  /// 控制栏入场接入点（见 [_wrapChromeContent]）—— 关闭时为 `null`。
  Widget Function(Widget child)? get chromeContentWrapper =>
      _chromeFadeEnabled ? _wrapChromeContent : null;

  /// 全量复位外框淡入门 —— 单测隔离（进程单例状态不跨用例泄漏）。
  @visibleForTesting
  void resetForTesting() => _chromeFadeEnabled = false;

  /// 生产组合根入口：置位外框淡入、排首帧诊断、有界等待默认调色板光团。
  ///
  /// 返回 `true` 表示光团在 `runApp` 之前已进进程级缓存；`false` 表示超时或
  /// 生成失败——两种情况都照常启动，不抛、不上错误卡、不阻断。
  ///
  /// [ready] 是测试缝：注入时只跑有界等待本身、不排首帧诊断回调（诊断回调只
  /// 服务生产冷启动取证）；生产调用省略该参数。
  Future<bool> openGate({Duration? timeout, Future<void>? ready}) {
    enableChromeFade();
    if (ready == null) {
      _scheduleFirstFrameDiagnostics();
    }
    return _awaitDefaultBlobs(timeout ?? gateTimeout, ready);
  }

  /// 有界等待默认光团就绪 —— 与 [EntranceChoreographer.arm] 的在途单飞是同一
  /// 条 Future（零额外生成）。失败/超时不抛、不上抛、不落 WARN：`arm()` 的
  /// onError 与 widget 的 onError 已就同一失败各自落日志，此处只决定是否继续等。
  Future<bool> _awaitDefaultBlobs(Duration timeout, Future<void>? ready) async {
    final stopwatch = Stopwatch()..start();
    final Future<void> target =
        ready ??
        EntranceChoreographer.I.ensureImages(
          colors: EntranceChoreographer.defaultBlobColors,
          opacities: EntranceChoreographer.defaultBlobOpacities,
        );
    var ok = false;
    try {
      await target.timeout(timeout);
      ok = true;
    } on Object {
      // 刻意 on Object（对 CLAUDE.md「不捕获 Error 子类型」通例的有理由偏离，与
      // entrance_choreographer 的在途闭包、main.dart 的 _traceAuroraPrewarm 同款）：
      // 缓存层把生成失败统一包成 StateError（Error 家族），收窄成 on Exception 会让
      // 失败逸出成未处理异步错误、重新上错误卡，而启动门的语义是「无论如何都要 runApp」。
    }
    if (!kReleaseMode) {
      KernelLogger.I.debug(
        'aurora_gate',
        context: <String, Object?>{
          'gateMs': stopwatch.elapsedMilliseconds,
          'ready': ok,
        },
      );
    }
    return ok;
  }

  /// 排首帧诊断 —— post-frame 回调在首帧 build/layout/paint 之后触发，故
  /// `blobsCached` 为真即证明首帧绘制时缓存已就绪（painter 在 paint 期读同一
  /// `cachedImages`）。Release 由编译期常量门零挂载。
  void _scheduleFirstFrameDiagnostics() {
    if (kReleaseMode) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final defaultKey = EntranceChoreographer.keyFor(
        EntranceChoreographer.defaultBlobColors,
        EntranceChoreographer.defaultBlobOpacities,
      );
      final cached = EntranceChoreographer.I.cachedImages(defaultKey);
      KernelLogger.I.debug(
        'aurora_first_frame',
        context: <String, Object?>{
          'blobsCached': cached != null,
          'imageCount': cached?.length ?? 0,
        },
      );
      if (Platform.environment['SIMPLER_PLAYER_AURORA_FIRST_FRAME_PROBE'] ==
          '1') {
        unawaited(_probeFirstFramePixels());
      }
    });
  }

  /// 首帧像素探针 —— 只落日志、不写文件、默认关闭。
  ///
  /// **扰动声明**：本探针经 `OffsetLayer.toImage` 强制一次栅格化，会扰动被测
  /// 时序，因此只用于像素结论、不得用于任何时序数字（时序证据一律取不开探针
  /// 的会话）；另需环境变量 `SIMPLER_PLAYER_AURORA_FIRST_FRAME_PROBE=1` 且
  /// 非 Release。探针失败不得影响应用。
  Future<void> _probeFirstFramePixels() async {
    try {
      final view =
          WidgetsBinding.instance.rootElement?.renderObject as RenderView?;
      // ignore: invalid_use_of_protected_member
      final layer = view?.layer;
      if (view == null || layer is! OffsetLayer) return;
      final image = await layer.toImage(Offset.zero & view.size);
      final width = image.width;
      final height = image.height;
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      if (bytes == null) return;

      // 三个比较通道在比较点由 token 现算（不留字面量——token 一改探针必须
      // 跟着改；`toARGB32()` 是本仓已在用的形态，见 entrance_choreographer）。
      final baseArgb = Tokens.bgBase.toARGB32();
      final baseR = (baseArgb >> 16) & 0xFF;
      final baseG = (baseArgb >> 8) & 0xFF;
      final baseB = baseArgb & 0xFF;

      final pixels = bytes.buffer.asUint8List();
      var baseDeviantPixels = 0;
      var titleBarBandBrightPixels = 0;
      for (var y = 0; y < height; y++) {
        for (var x = 0; x < width; x++) {
          final index = (y * width + x) * 4;
          final dr = (pixels[index] - baseR).abs();
          final dg = (pixels[index + 1] - baseG).abs();
          final db = (pixels[index + 2] - baseB).abs();
          // 任一通道偏离 > 2 即计为「非底色」像素（噪点层偏离 ~10 亦计入）。
          if (dr > 2 || dg > 2 || db > 2) baseDeviantPixels++;
          // 阈值 24 把噪点层 Tokens.noiseOverlay 的 ~10 偏离排除在外，只留
          // 标题栏文字/图标级别的高亮像素。
          if (y < Tokens.titleBarHeight && (dr > 24 || dg > 24 || db > 24)) {
            titleBarBandBrightPixels++;
          }
        }
      }
      final baseDeviantRatio = baseDeviantPixels / (width * height);
      KernelLogger.I.debug(
        'aurora_first_frame_pixels',
        context: <String, Object?>{
          'width': width,
          'height': height,
          'baseDeviantPixels': baseDeviantPixels,
          'baseDeviantRatio': baseDeviantRatio,
          'titleBarBandBrightPixels': titleBarBandBrightPixels,
          'hasBlobs': baseDeviantRatio > 0.05,
          'chromeAbsent': titleBarBandBrightPixels == 0,
        },
      );
    } on Object catch (error) {
      debugPrint('[startup-entrance] first-frame probe skipped: $error');
    }
  }
}

/// **生产专用**的外框入场包装 —— 只在 [StartupEntrance.chromeFadeEnabled] 为真
/// 时由 [StartupEntrance.maybeWrapChrome] 插入；关闭时 `maybeWrapChrome` 原样
/// 返回 child，widget 树零新增节点（既有测试与 golden 逐字节不变）。
///
/// 时长与曲线复用 `Tokens.durationFade` + `Curves.easeOut`，不新增 token；
/// 挂载即起、无门控延迟（与 `empty_state.dart` 的入场控制器同形）。
class ChromeEntranceFade extends StatefulWidget {
  const ChromeEntranceFade({super.key, required this.child});

  final Widget child;

  @override
  State<ChromeEntranceFade> createState() => _ChromeEntranceFadeState();
}

class _ChromeEntranceFadeState extends State<ChromeEntranceFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;
  late final CurvedAnimation _curve;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: Tokens.durationFade),
    );
    _curve = CurvedAnimation(parent: _controller, curve: Curves.easeOut);
    _controller.forward();
  }

  @override
  Widget build(BuildContext context) =>
      FadeTransition(opacity: _curve, child: widget.child);

  @override
  void dispose() {
    _curve.dispose();
    _controller.dispose();
    super.dispose();
  }
}
