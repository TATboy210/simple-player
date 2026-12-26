/// 测试用 YUV4MPEG2 (4:2:0) 灰阶视频素材生成夹具（[y4mSample]）。
///
/// 仓库内不含多方向/带标记的测试视频，且目标环境不依赖外部 `ffmpeg`。
/// libmpv 原生支持 YUV4MPEG2（`.y4m`）解码，用纯 Dart 即可生成确定性、
/// 无编解码器外部依赖的视频样本。工具与无窗口解码测试复用同一生成器。
library;

import 'dart:io';
import 'dart:typed_data';

/// 在 [dir] 下生成名为 [name] 的 YUV4MPEG2（4:2:0 灰阶）视频文件。
///
/// - [width] 与 [height] 必须为正偶数（满足 YUV 4:2:0 色度半采样要求）。
/// - [frames] 为帧数，[fps] 为每秒帧数，两者必须为正。
/// - [edgeMarkers] 为 `true` 时给四边涂不同亮度的边条，便于实机辨认方向与裁切。
/// - [centerCross] 为 `true` 时在画面中心绘制亮色十字线，便于辨认居中与缩放。
/// - [letterbox] 在左右各留 1/8 黑边，让 16:9 画框内有 4:3 内容。
/// - [subtitleBand] 在底边内侧画亮带，用来与播放器另绘的字幕对照。
///
/// 在 [dir] 下同步新建视频和同名 UTF-8 字幕，拒绝覆盖现有文件。
File y4mSample(
  Directory dir,
  String name, {
  required int width,
  required int height,
  int frames = 8,
  int fps = 25,
  bool edgeMarkers = false,
  bool centerCross = false,
  bool letterbox = false,
  bool subtitleBand = false,
}) {
  if (!name.endsWith('.y4m') || name.contains(RegExp(r'[/\\:]'))) {
    throw ArgumentError.value(name, 'name', 'expected a .y4m file name');
  }
  if (width < 2 || width.isEven == false) {
    throw ArgumentError.value(width, 'width', 'must be an even integer >= 2');
  }
  if (height < 2 || height.isEven == false) {
    throw ArgumentError.value(height, 'height', 'must be an even integer >= 2');
  }
  if (frames < 1) {
    throw ArgumentError.value(frames, 'frames', 'must be >= 1');
  }
  if (fps < 1) {
    throw ArgumentError.value(fps, 'fps', 'must be >= 1');
  }

  final path = dir.uri.resolveUri(Uri(pathSegments: [name])).toFilePath();
  final file = File(path)..createSync(exclusive: true);
  final subtitle = File('${path.substring(0, path.length - 4)}.srt')
    ..createSync(exclusive: true);
  final frame = _grayFrame(width, height);
  _drawBands(frame, width, height, edgeMarkers, letterbox, subtitleBand);
  if (centerCross) {
    _drawCross(frame, width, height);
  }

  _writeFrames(file, frame, width, height, frames, fps);
  final end = _srtTime((frames * 1000 / fps).ceil());
  subtitle.writeAsStringSync('1\n00:00:00,000 --> $end\n底部 BOTTOM\n\n');
  return file;
}

/// 逐帧写入，生成大样本时只在内存保留一帧。
void _writeFrames(
  File file,
  Uint8List frame,
  int width,
  int height,
  int frames,
  int fps,
) {
  final out = file.openSync(mode: FileMode.write);
  try {
    out.writeStringSync(
      'YUV4MPEG2 W$width H$height F$fps:1 Ip A1:1 C420mpeg2\n',
    );
    for (var f = 0; f < frames; f++) {
      out.writeStringSync('FRAME\n');
      out.writeFromSync(frame);
    }
  } finally {
    out.closeSync();
  }
}

/// SRT 时码以毫秒为单位，向上取整覆盖最后一帧。
String _srtTime(int ms) {
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(ms ~/ 3600000)}:${two(ms ~/ 60000 % 60)}:'
      '${two(ms ~/ 1000 % 60)},${(ms % 1000).toString().padLeft(3, '0')}';
}

/// 4:2:0 的两个色度平面共占半个亮度平面，128 表示无色。
Uint8List _grayFrame(int width, int height) {
  final size = width * height;
  return Uint8List(size * 3 ~/ 2)
    ..fillRange(0, size, 40)
    ..fillRange(size, size * 3 ~/ 2, 128);
}

/// 标记外框覆盖黑边的最外沿，让裁切左右黑边时仍能辨认方向。
void _drawBands(
  Uint8List frame,
  int width,
  int height,
  bool edgeMarkers,
  bool letterbox,
  bool subtitleBand,
) {
  final shortSide = width < height ? width : height;
  final band = shortSide < 32 ? 2 : shortSide ~/ 16;
  final inset = letterbox ? width ~/ 8 : 0;
  final bottom = height - (edgeMarkers ? band : 0);
  for (var y = 0; y < height; y++) {
    final start = y * width;
    final end = start + width;
    if (letterbox) {
      frame.fillRange(start, start + inset, 16);
      frame.fillRange(end - inset, end, 16);
    }
    if (subtitleBand && y < bottom && y >= bottom - (band + 1) ~/ 2) {
      frame.fillRange(start + inset, end - inset, 235);
    }
    if (!edgeMarkers) continue;
    // 从上边顺时针，亮度严格递减。
    if (y < band || y >= bottom) {
      frame.fillRange(start, end, y < band ? 235 : 180);
    } else {
      frame.fillRange(start, start + band, 100);
      frame.fillRange(end - band, end, 210);
    }
  }
}

/// 十字两臂等长，缩放失真时可直接对比。
void _drawCross(Uint8List frame, int width, int height) {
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
