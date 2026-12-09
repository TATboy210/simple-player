import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:material_ui/material_ui.dart';

import '../../kernel/diagnostics/kernel_logger.dart';
import '../theme/tokens.dart';

/// 极光光团预热 + 进程级共享缓存（v3.0 审计 002 / FE-START-01）。
///
/// 职责边界：只做「图像预生成 + 跨实例共享」。入场编排是 bc0e9136 终稿
/// （用户已验收，MR-6），不在本类内——本类不引入任何 reveal / 淡入 / 错峰。
///
/// 根因：光团图像此前每实例惰性异步生成、零共享（`AuroraBackground.initState`
/// 触发 4 次 GPU `toImage` 往返，首帧 painter `images == null` 早退只画纯色底；
/// F10 壳→真源换订弃壳重建，post-ready 新实例从零再生成）。本类把生成延迟
/// 收归进程只付一次：[arm] 在组合根启动即异步预生成，图像归本类所有、跨壳 /
/// 真源双实例共享。默认调色板的光团以构建期预生成资源随包发布
/// （`assets/aurora/blob-{0,1,2}.png`，app 后端渲染件），启动期只做 CPU 解码
/// （`rootBundle.load` + `ui.instantiateImageCodec`），不再做 4 次 GPU `toImage`
/// 往返；非默认调色板保留运行期 GPU 配方 [renderBlobsOnGpu]（所有者 2026-12-05
/// 授权的磁盘缓存，见 STATE 决策日志）。
///
/// 测试纪律：进程单例带状态，[resetForTesting] 全量复位；未 [arm] 时
/// [ensureImages] 仍可被实例挂载直接调用（惰性单飞生成）；main.dart 不在
/// widget 测试进程内执行。
final class EntranceChoreographer {
  EntranceChoreographer._();

  /// 进程级单例。
  static final EntranceChoreographer I = EntranceChoreographer._();

  // ── 默认光团调色板 — 单一来源 (AuroraBackground 构造默认同源引用) ──

  /// 默认 3 光团颜色 (theme primary/accent/secondary 极光蓝组)。
  static const List<Color> defaultBlobColors = <Color>[
    Tokens.auroraBlue1,
    Tokens.auroraBlue2,
    Tokens.auroraBlue3,
  ];

  /// 默认 3 光团不透明度。
  ///
  /// 既有字面量自 AuroraBackground 构造默认搬到此单一来源 (非新增值；
  /// tokens.dart 无不透明度 token，本阶段不新增、不修改任何 token)。
  static const List<double> defaultBlobOpacities = <double>[0.08, 0.06, 0.05];

  // ── 状态 ──

  bool _armed = false;

  final Map<String, List<ui.Image>> _images = <String, List<ui.Image>>{};
  final Map<String, Future<List<ui.Image>>> _inflight =
      <String, Future<List<ui.Image>>>{};

  // ── 启动 (生产组合根调用) ──

  /// 组合根启动点 (main.dart, GlobalErrorHooks 安装后): 预生成默认调色板光团
  /// 图像 (fire-and-forget, 与 windowService.init 重叠)。重复调用幂等。生成失败
  /// 只留 warn — 实例挂载时 [ensureImages] 单飞键已清, 自然重试。
  void arm() {
    if (_armed) return;
    _armed = true;
    unawaited(
      ensureImages(
        colors: defaultBlobColors,
        opacities: defaultBlobOpacities,
      ).then(
        // ignore: no-empty-block
        (_) {},
        onError: (Object error) {
          // 参数类型刻意为 Object — 与 [ensureImages] 的包容性容纳同口径
          // (对 CLAUDE.md「不捕获 Error 子类型」通例的有理由偏离)：预热失败
          // 的类型不预设，Error 家族的失败同样只落 warn、不上错误卡、不阻断
          // 启动；实例挂载时在途键已清，自然重试。
          KernelLogger.I.w(
            '[entrance] blob prewarm failed (instances will retry)',
            context: <String, Object?>{'error': '$error'},
          );
        },
      ),
    );
  }

  // ── 光团图像缓存 (根因修复) ──

  /// 缓存键 — 尺寸 + 颜色 + 不透明度内容寻址 (const 列表跨实例同键)。
  static String keyFor(List<Color> colors, List<double> opacities) =>
      '${Tokens.auroraBlobImageSize}|'
      '${colors.map((Color c) => c.toARGB32()).join(',')}|'
      '${opacities.join(',')}';

  /// 取已就绪图像 (painter 每帧经此读取 — 缓存独占所有权, 无悬垂引用)。
  List<ui.Image>? cachedImages(String? key) =>
      key == null ? null : _images[key];

  /// 单飞生成/共享: 命中同键直接复用; 未命中则生成一次。失败清单飞键供重试,
  /// 背景停在纯色底 (调用方须自接错误 — arm 与实例挂载两处均落日志)。
  Future<List<ui.Image>> ensureImages({
    required List<Color> colors,
    required List<double> opacities,
  }) {
    final key = keyFor(colors, opacities);
    final ready = _images[key];
    if (ready != null) return Future<List<ui.Image>>.value(ready);
    final inflight = _inflight[key];
    if (inflight != null) return inflight;
    final singleFlight = Completer<List<ui.Image>>();
    _inflight[key] = singleFlight.future;
    unawaited(() async {
      try {
        final images = await _generateBlobImages(colors, opacities);
        _images[key] = images;
        _evictOverflow();
        singleFlight.complete(images);
      } on Object catch (error) {
        // 刻意 on Object (对 CLAUDE.md「不捕获 Error 子类型」通例的有理由
        // 偏离，与 [arm] 的 onError 同口径)：生成失败的类型不预设 — 空调色板
        // 即 colors[i] 越界的 RangeError，属 Error 家族而非 Exception；不分
        // Error 与 Exception，统一转成 StateError 交给全部合流方 (调用方只接
        // 一种失败形态，收窄会让失败逸出成未处理异步错误)。
        // 清单飞键 — Future 本体即 singleFlight.future，错误已经由
        // completeError 传给所有调用方，此处仅摘键供重试。
        // ignore: unawaited_futures
        _inflight.remove(key);
        singleFlight.completeError(
          StateError('aurora blob generation failed for key $key: $error'),
        );
      }
    }());
    return singleFlight.future;
  }

  /// 缓存上限 2 键 (本应用恒 1 键; 上限只为颜色热换场景兜底, LRU 按插入序)。
  static const _maxCacheEntries = 2;

  void _evictOverflow() {
    while (_images.length > _maxCacheEntries) {
      final oldest = _images.keys.first;
      final evicted = _images.remove(oldest);
      _inflight.remove(oldest);
      if (evicted != null) {
        for (final ui.Image image in evicted) {
          image.dispose();
        }
      }
    }
  }

  /// 取 3 张光团图像 — 默认调色板走随包资源（CPU 解码），其余走
  /// [renderBlobsOnGpu]（运行期 GPU 配方）。
  Future<List<ui.Image>> _generateBlobImages(
    List<Color> colors,
    List<double> opacities,
  ) async {
    if (_isDefaultPalette(colors, opacities)) return _loadDefaultBlobAssets();
    return renderBlobsOnGpu(colors, opacities);
  }

  /// 是否与默认调色板逐项相等（颜色 ARGB32 与不透明度，含长度）。
  static bool _isDefaultPalette(List<Color> colors, List<double> opacities) {
    if (colors.length != defaultBlobColors.length ||
        opacities.length != defaultBlobOpacities.length) {
      return false;
    }
    for (var i = 0; i < colors.length; i++) {
      if (colors[i].toARGB32() != defaultBlobColors[i].toARGB32() ||
          opacities[i] != defaultBlobOpacities[i]) {
        return false;
      }
    }
    return true;
  }

  /// 解码随包的 3 张默认调色板光团（CPU，不做 GPU 往返）。
  Future<List<ui.Image>> _loadDefaultBlobAssets() async {
    return Future.wait(<Future<ui.Image>>[
      for (var i = 0; i < defaultBlobColors.length; i++)
        _decodeAsset('assets/aurora/blob-$i.png'),
    ]);
  }

  /// 解码一张随包 PNG — `Codec` 用完即释放，图像由调用方持有。
  static Future<ui.Image> _decodeAsset(String key) async {
    final data = await rootBundle.load(key);
    final codec = await ui.instantiateImageCodec(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
    );
    try {
      return (await codec.getNextFrame()).image;
    } finally {
      codec.dispose();
    }
  }

  /// 预渲染 3 个着色+模糊光团 Image — 自 AuroraBackground._generateBlobImages
  /// 原样迁入 (一次 saveLayer 开销换运行期零 saveLayer 平移缩放)。
  ///
  /// 公开静态：生产非默认调色板、资源生成器（tool/aurora/generate_blob_assets_test.dart）
  /// 与漂移测试（test/widget/shared/aurora_blob_asset_drift_test.dart）三处共用同一
  /// 份配方，配方不在两处漂移。
  ///
  /// 已知预存弱点 (审计 002 边界内不修, 如实披露): 循环中途失败时未显式释放
  /// srcImage 与已生成的部分图像, 原生句柄待 GC 终结器回收。
  static Future<List<ui.Image>> renderBlobsOnGpu(
    List<Color> colors,
    List<double> opacities,
  ) async {
    const size = Tokens.auroraBlobImageSize;
    const refSigma = size * 0.6 * 0.3; // 46.08 (breathScale=1.0 参考值)

    // 1. 白色径向渐变源图
    final srcRecorder = ui.PictureRecorder();
    final srcCanvas = Canvas(srcRecorder);
    srcCanvas.drawCircle(
      const Offset(size / 2, size / 2),
      size / 2,
      Paint()
        ..shader = ui.Gradient.radial(
          const Offset(size / 2, size / 2),
          size / 2,
          [Tokens.auroraBlobCore, Tokens.auroraBlobEdge],
          [0.0, 1.0],
        ),
    );
    final srcPicture = srcRecorder.endRecording();
    final srcImage = await srcPicture.toImage(size, size);

    // 2. 每光团: 着色 + 模糊 → 预渲染 Image
    final images = <ui.Image>[];
    for (var i = 0; i < 3; i++) {
      final color = colors[i].withValues(alpha: opacities[i]);
      final recorder = ui.PictureRecorder();
      final canvas = Canvas(recorder);
      canvas.saveLayer(
        Rect.fromLTWH(0, 0, size.toDouble(), size.toDouble()),
        Paint()
          ..colorFilter = ui.ColorFilter.mode(color, ui.BlendMode.srcIn)
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: refSigma,
            sigmaY: refSigma,
          ),
      );
      canvas.drawImage(srcImage, Offset.zero, Paint());
      canvas.restore();
      final picture = recorder.endRecording();
      images.add(await picture.toImage(size, size));
    }
    srcImage.dispose();
    return images;
  }

  // ── 测试缝 ──

  /// 全量复位 — 单测隔离 (进程单例状态不跨用例泄漏)。
  @visibleForTesting
  void resetForTesting() {
    _armed = false;
    for (final List<ui.Image> images in _images.values) {
      for (final ui.Image image in images) {
        image.dispose();
      }
    }
    _images.clear();
    _inflight.clear();
  }
}
