/// 随包极光光团资源的容差漂移测试（v3.0 审计 002 / FE-START-01 补缺口）。
///
/// 契约：
/// 1. 随包字节 == 当前 token 的 GPU 配方渲染（预乘后最大通道差 ≤ 2）——
///    token（尺寸 / 颜色 / 不透明度 / 渐变与模糊配方）改动而资源未重生成即红；
/// 2. 默认调色板确实走资源路径 —— `ensureImages` 的 3 张图与随包 PNG 解码
///    逐字节相同（最大通道差 == 0）；改走 GPU 配方会出现实测的 1–2 偏差。
///
/// 两侧解码与取字节都用同一句 `toByteData(format: ui.ImageByteFormat.rawRgba)`
/// （引擎预乘形态），比较即同口径。容差 ±2/255 等于实测最大偏差（零余量）：
/// 实测 > 2 时必须停下上报，不得放宽容差。
library;

import 'dart:ui' as ui;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/ui/shared/entrance_choreographer.dart';

/// 解码一张随包 PNG（与生产 `_decodeAsset` 同形，保证两侧解码路径一致）。
Future<ui.Image> _decodeShipped(String key) async {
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

/// 两张同尺寸图的逐通道最大绝对差（预乘 RGBA 字节）。
Future<int> _maxChannelDelta(ui.Image a, ui.Image b) async {
  expect(a.width, b.width, reason: '宽度不一致');
  expect(a.height, b.height, reason: '高度不一致');
  final da = await a.toByteData(format: ui.ImageByteFormat.rawRgba);
  final db = await b.toByteData(format: ui.ImageByteFormat.rawRgba);
  expect(da, isNotNull, reason: 'a 的 rawRgba 字节为空');
  expect(db, isNotNull, reason: 'b 的 rawRgba 字节为空');
  expect(da!.lengthInBytes, db!.lengthInBytes, reason: '字节长度不一致');
  final ba = da.buffer.asUint8List(da.offsetInBytes, da.lengthInBytes);
  final bb = db.buffer.asUint8List(db.offsetInBytes, db.lengthInBytes);
  var maxDelta = 0;
  for (var i = 0; i < ba.length; i++) {
    final delta = ba[i] > bb[i] ? ba[i] - bb[i] : bb[i] - ba[i];
    if (delta > maxDelta) maxDelta = delta;
  }
  return maxDelta;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // KernelLogger.I 未初始化即抛 StateError（kernel_logger.dart）；缓存层失败
  // 分支经它落 WARN — 先例 entrance_choreography_test.dart。
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  setUp(EntranceChoreographer.I.resetForTesting);
  tearDown(EntranceChoreographer.I.resetForTesting);

  testWidgets('随包资源与当前 token 的 GPU 配方渲染一致（预乘后 ≤2/255）', (tester) async {
    await tester.runAsync(() async {
      final rendered = await EntranceChoreographer.renderBlobsOnGpu(
        EntranceChoreographer.defaultBlobColors,
        EntranceChoreographer.defaultBlobOpacities,
      );
      expect(rendered, hasLength(3));
      try {
        for (var i = 0; i < rendered.length; i++) {
          final shipped = await _decodeShipped('assets/aurora/blob-$i.png');
          try {
            final delta = await _maxChannelDelta(rendered[i], shipped);
            expect(
              delta,
              lessThanOrEqualTo(2),
              reason: 'blob-$i 超出容差（实测 $delta）——token 改动后须重生成资源',
            );
          } finally {
            shipped.dispose();
          }
        }
      } finally {
        // 渲染件不归进程缓存所有，用例结束前显式释放。
        for (final image in rendered) {
          image.dispose();
        }
      }
    });
  });

  testWidgets('默认调色板走资源路径（与随包 PNG 解码逐字节相同）', (tester) async {
    await tester.runAsync(() async {
      final images = await EntranceChoreographer.I.ensureImages(
        colors: EntranceChoreographer.defaultBlobColors,
        opacities: EntranceChoreographer.defaultBlobOpacities,
      );
      expect(images, hasLength(3));
      for (var i = 0; i < images.length; i++) {
        final shipped = await _decodeShipped('assets/aurora/blob-$i.png');
        try {
          final delta = await _maxChannelDelta(images[i], shipped);
          expect(delta, 0, reason: 'blob-$i 应走资源路径（实测偏差 $delta）');
        } finally {
          shipped.dispose();
        }
      }
    });
  });
}
