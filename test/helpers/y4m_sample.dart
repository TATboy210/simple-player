/// 测试用 YUV4MPEG2 (4:2:0) 灰阶视频素材生成夹具（[y4mSample]）。
///
/// 仓库内不含多方向/带标记的测试视频，且目标环境不依赖外部 `ffmpeg`。
/// libmpv 原生支持 YUV4MPEG2（`.y4m`）解码，用纯 Dart 即可生成确定性、
/// 无编解码器外部依赖的视频样本；后续 02-09 实机样本生成器复用 [y4mSample]。
library;

import 'dart:io';
import 'dart:typed_data';

/// 在 [dir] 下生成名为 [name] 的 YUV4MPEG2（4:2:0 灰阶）视频文件。
///
/// - [width] 与 [height] 必须为正偶数（满足 YUV 4:2:0 色度半采样要求）。
/// - [frames] 为帧数（默认 8 帧，25 fps），必须大于 0。
/// - [edgeMarkers] 为 `true` 时给四边涂不同亮度的边条，便于实机辨认方向与裁切。
/// - [centerCross] 为 `true` 时在画面中心绘制亮色十字线，便于辨认居中与缩放。
///
/// Side effect: 在 [dir] 下同步写入二进制文件并返回对应 [File]。
File y4mSample(
  Directory dir,
  String name, {
  required int width,
  required int height,
  int frames = 8,
  bool edgeMarkers = false,
  bool centerCross = false,
}) {
  if (width < 2 || width.isEven == false) {
    throw ArgumentError.value(width, 'width', 'must be an even integer >= 2');
  }
  if (height < 2 || height.isEven == false) {
    throw ArgumentError.value(height, 'height', 'must be an even integer >= 2');
  }
  if (frames < 1) {
    throw ArgumentError.value(frames, 'frames', 'must be >= 1');
  }

  final cw = width ~/ 2;
  final ch = height ~/ 2;
  final ySize = width * height;
  final uvSize = cw * ch;
  final frameSize = ySize + uvSize * 2;
  final frame = Uint8List(frameSize);

  // 预生成单帧灰阶 Y 平面（背景亮度 40），U/V 平面填 128（纯灰）。
  const bgLuma = 40;
  const chromaNeutral = 128;
  frame.fillRange(0, ySize, bgLuma);
  frame.fillRange(ySize, frameSize, chromaNeutral);

  if (edgeMarkers) {
    final band = (width < height ? width : height) ~/ 16;
    final thickness = band < 2 ? 2 : band;
    // 四边不同亮度：上 235、下 180、左 210、右 150，便于区分方向与黑边裁切。
    for (var y = 0; y < height; y++) {
      final rowOffset = y * width;
      for (var x = 0; x < width; x++) {
        if (y < thickness) {
          frame[rowOffset + x] = 235;
        } else if (y >= height - thickness) {
          frame[rowOffset + x] = 180;
        } else if (x < thickness) {
          frame[rowOffset + x] = 210;
        } else if (x >= width - thickness) {
          frame[rowOffset + x] = 150;
        }
      }
    }
  }

  if (centerCross) {
    final cx = width ~/ 2;
    final cy = height ~/ 2;
    final arm = (width < height ? width : height) ~/ 4;
    final armLen = arm < 2 ? 2 : arm;
    final thickBase = (width < height ? width : height) ~/ 32;
    final halfThick = thickBase < 1 ? 1 : thickBase;
    const crossLuma = 220;

    final xStart = (cx - armLen).clamp(0, width - 1);
    final xEnd = (cx + armLen).clamp(0, width - 1);
    for (
      var y = (cy - halfThick + 1).clamp(0, height - 1);
      y <= (cy + halfThick - 1).clamp(0, height - 1);
      y++
    ) {
      final rowOffset = y * width;
      for (var x = xStart; x <= xEnd; x++) {
        frame[rowOffset + x] = crossLuma;
      }
    }

    final yStart = (cy - armLen).clamp(0, height - 1);
    final yEnd = (cy + armLen).clamp(0, height - 1);
    for (var y = yStart; y <= yEnd; y++) {
      final rowOffset = y * width;
      for (
        var x = (cx - halfThick + 1).clamp(0, width - 1);
        x <= (cx + halfThick - 1).clamp(0, width - 1);
        x++
      ) {
        frame[rowOffset + x] = crossLuma;
      }
    }
  }

  final out = BytesBuilder(copy: false);
  out.add('YUV4MPEG2 W$width H$height F25 Ip A1:1 C420mpeg2\n'.codeUnits);
  for (var f = 0; f < frames; f++) {
    out.add('FRAME\n'.codeUnits);
    out.add(frame);
  }

  return File('${dir.path}${Platform.pathSeparator}$name')
    ..writeAsBytesSync(out.takeBytes());
}
