@Tags(['native'])
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/services/mpv_thumbnail_decoder.dart';
import 'package:simple_player_flutter/kernel/services/thumbnail_disk_cache.dart';
import 'package:simple_player_flutter/kernel/services/thumbnail_identity.dart';
import 'package:simple_player_flutter/kernel/services/thumbnail_provider.dart';
import 'package:simple_player_flutter/kernel/services/thumbnail_service.dart';

import '../../helpers/bundled_libmpv.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadBundledLibmpvForTests);

  test('播放列表使用随包 mpv 生成限尺寸的 JPEG，命中缓存后仍可强制刷新', () async {
    final tmp = await Directory.systemTemp.createTemp('playlist_mpv');
    addTearDown(() async {
      ThumbnailService.reset();
      debugDefaultTargetPlatformOverride = null;
      await tmp.delete(recursive: true);
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    ThumbnailService.reset(
      diskCache: ThumbnailDiskCache(resolveDirectory: () async => tmp),
    );
    final video = await File('test/fixtures/tiny_valid.mp4')
        .copy('${tmp.path}/片段 #50%.mp4');
    final first = await ThumbnailService.getThumbnail(video.path);
    expect(first, isA<FileImage>());
    final bytes = await (first! as FileImage).file.readAsBytes();
    expect(bytes.take(2), [0xff, 0xd8]);
    final codec = await ui.instantiateImageCodec(bytes);
    addTearDown(codec.dispose);
    final frame = await codec.getNextFrame();
    addTearDown(frame.image.dispose);
    expect(frame.image.width, inInclusiveRange(1, ThumbnailSpec.maxWidth));
    expect(frame.image.height, inInclusiveRange(1, ThumbnailSpec.maxHeight));

    expect(await ThumbnailService.getThumbnail(video.path), same(first));
    ThumbnailService.clearCache();
    expect(await ThumbnailService.getThumbnail(video.path), isA<FileImage>());
    expect(ThumbnailService.metrics.diskHits, 1);
    expect(ThumbnailService.metrics.providerCalls, 1);
    expect(await ThumbnailService.retry(video.path), isA<MemoryImage>());
    expect(ThumbnailService.metrics.providerCalls, 2);
  });

  test('损坏的视频降级为占位或交给 Linux 的备用来源', () async {
    final path = File('test/fixtures/corrupted_header.mp4').absolute.path;
    expect(await const MpvThumbnailDecoder().generateThumbnail(path), isNull);
    final fallback = _Fallback();
    final decoder = MpvThumbnailDecoder(fallback: fallback);
    expect(await decoder.generateThumbnail(path), same(fallback.bytes));
    expect(fallback.path, path);
  });
}

final class _Fallback implements ThumbnailProvider {
  final bytes = Uint8List.fromList([1, 2, 3]);
  String? path;

  @override
  Future<Uint8List?> generateThumbnail(String filePath) async {
    path = filePath;
    return bytes;
  }
}
