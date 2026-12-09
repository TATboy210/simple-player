/// 离线重生成默认调色板极光光团 PNG 的工具（v3.0 审计 002 / FE-START-01 补缺口）。
///
/// (a) 运行方式：`flutter test --no-pub tool/aurora/generate_blob_assets_test.dart`。
/// (b) 本文件位于 `tool/` 下，默认全量 `flutter test` 的 glob（`test/**/*_test.dart`）
///     不会拾取它。
/// (c) 它**只写** `build/aurora_blob_regen/`（`build/` 已 gitignore），**不写**
///     随包发布目录（`assets` 下的 `aurora` 子目录）——发布字节是 app 后端渲染件；本工具跑在测试后端，输出与
///     发布件有 ≤2/255 的实测偏差，覆盖发布件会改变已验收的观感。
/// (d) token 改动后如何重生成并复核：先跑本工具，再跑
///     `test/widget/shared/aurora_blob_asset_drift_test.dart`，把
///     `build/aurora_blob_regen/blob-*.png` 与随包发布件的差异交所有者裁决
///     是否替换。
library;

import 'dart:io';

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/shared/entrance_choreographer.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('从当前 Tokens 重渲染 3 张默认调色板光团并写出 PNG', (tester) async {
    await tester.runAsync(() async {
      final images = await EntranceChoreographer.renderBlobsOnGpu(
        EntranceChoreographer.defaultBlobColors,
        EntranceChoreographer.defaultBlobOpacities,
      );
      expect(images, hasLength(3));
      final dir = Directory('build/aurora_blob_regen')
        ..createSync(recursive: true);
      try {
        for (var i = 0; i < images.length; i++) {
          final data = await images[i].toByteData(
            format: ui.ImageByteFormat.png,
          );
          expect(data, isNotNull, reason: 'blob-$i 的 PNG 字节为空');
          File('${dir.path}/blob-$i.png').writeAsBytesSync(
            data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          );
        }
      } finally {
        // 渲染件不归进程缓存所有，用例结束前显式释放。
        for (final image in images) {
          image.dispose();
        }
      }
    });
  });

  testWidgets('写出的 PNG 可被解码且尺寸等于 Tokens.auroraBlobImageSize', (tester) async {
    await tester.runAsync(() async {
      for (var i = 0; i < 3; i++) {
        final file = File('build/aurora_blob_regen/blob-$i.png');
        expect(file.existsSync(), isTrue, reason: 'blob-$i.png 未写出');
        final codec = await ui.instantiateImageCodec(file.readAsBytesSync());
        try {
          final frame = await codec.getNextFrame();
          try {
            expect(frame.image.width, Tokens.auroraBlobImageSize);
            expect(frame.image.height, Tokens.auroraBlobImageSize);
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      }
    });
  });
}
