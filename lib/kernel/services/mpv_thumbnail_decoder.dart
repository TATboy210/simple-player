import 'dart:typed_data';

import 'package:mpv_kit_video/mpv_kit_video.dart'
    show MpvThumbnailCompat, ThumbnailFormat;

import 'thumbnail_identity.dart';
import 'thumbnail_provider.dart';

/// 使用独立的无窗口 mpv 解帧，不改变正在播放的视频和进度。
final class MpvThumbnailDecoder implements ThumbnailProvider {
  const MpvThumbnailDecoder({this.fallback});

  final ThumbnailProvider? fallback;

  @override
  Future<Uint8List?> generateThumbnail(String filePath) async {
    // 仅在 Service 缓存未命中时创建。请求结束即释放内部缓存和解码器，
    // 使显式重试能重新读取文件，并让 Service 的并发限制覆盖完整生命周期。
    final decoder = MpvThumbnailCompat();
    try {
      final bytes = await decoder.thumbnailData(
        video: filePath,
        format: ThumbnailFormat.jpeg,
        maxWidth: ThumbnailSpec.maxWidth,
        maxHeight: ThumbnailSpec.maxHeight,
        timeMs: ThumbnailSpec.timeMs,
        quality: ThumbnailSpec.jpegQuality,
      );
      if (bytes != null) return bytes;
    } finally {
      await decoder.dispose();
    }
    return fallback?.generateThumbnail(filePath);
  }
}
