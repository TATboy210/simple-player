import 'package:flutter_test/flutter_test.dart';
import 'package:mpv_kit_video/mpv_kit_video.dart';
import 'package:simple_player_flutter/kernel/engine/video_decode_readback.dart';

void main() {
  late Map<String, Object?> properties;
  late VideoDecodeReadback status;
  late int reads;

  setUp(() {
    properties = {
      'video-params/w': 64,
      'hwdec-current': 'no',
      'deinterlace-active': false,
    };
    reads = 0;
    status = VideoDecodeReadback((key) {
      reads++;
      final value = properties[key];
      if (value is MpvException) throw value;
      return value;
    });
    addTearDown(status.dispose);
  });

  test('迟到通知不能在换片中恢复旧值，新片就绪后只重读当前属性', () {
    status.fileLoaded();
    expect(status.hwdecCurrent.value, 'no');
    expect(status.deinterlaceActive.value, isFalse);
    status.clear();
    final atClear = reads;
    status.refresh();
    expect(reads, atClear);
    expect(status.videoPresent.value, isFalse);
    expect(status.hwdecCurrent.value, isNull);
    expect(status.deinterlaceActive.value, isNull);

    properties['hwdec-current'] = 'd3d11va';
    properties['deinterlace-active'] = true;
    status.fileLoaded();
    status.refresh();
    expect(status.hwdecCurrent.value, 'd3d11va');
    expect(status.deinterlaceActive.value, isTrue);
  });

  test('单个属性读取失败不影响另一项，无效值不等于关闭，后续能恢复', () {
    const failure = MpvException(-11, 'property error');
    properties['hwdec-current'] = failure;
    status.fileLoaded();
    expect(status.videoPresent.value, isTrue);
    expect(status.hwdecCurrent.value, isNull);
    expect(status.deinterlaceActive.value, isFalse);
    properties['hwdec-current'] = '';
    properties['deinterlace-active'] = failure;
    status.refresh();
    expect(status.videoPresent.value, isTrue);
    expect(status.hwdecCurrent.value, isNull);
    expect(status.deinterlaceActive.value, isNull);
    properties['hwdec-current'] = 'no';
    properties['deinterlace-active'] = 1;
    status.refresh();
    expect(status.hwdecCurrent.value, 'no');
    expect(status.deinterlaceActive.value, isNull);
  });
}
