import 'package:flutter/foundation.dart';
import 'package:mpv_kit_video/mpv_kit_video.dart' show MpvException;

/// 解码状态仅对已装载的文件有效。属性观察通知不带文件标识，
/// 因此只用作刷新信号，绝不把迟到通知里的值写入新片。
final class VideoDecodeReadback {
  VideoDecodeReadback(this._read, {this.onDecoderChanged});

  final Object? Function(String) _read;
  final ValueChanged<String>? onDecoderChanged;
  final videoPresent = ValueNotifier(false);
  final hwdecCurrent = ValueNotifier<String?>(null);
  final deinterlaceActive = ValueNotifier<bool?>(null);
  bool _loaded = false;

  void clear() {
    _loaded = false;
    videoPresent.value = false;
    hwdecCurrent.value = null;
    deinterlaceActive.value = null;
  }

  void fileLoaded() {
    _loaded = true;
    refresh();
  }

  /// 装载、视频参数或解码属性变化时取样，不订阅帧或播放位置。
  void refresh() {
    if (!_loaded) return;
    final decoder = _property('hwdec-current');
    final actual = decoder is String && decoder.isNotEmpty ? decoder : null;
    final filter = _property('deinterlace-active');
    final active = filter is bool ? filter : null;
    videoPresent.value = actual != null || active != null || _hasVideoWidth();
    if (actual != null && actual != hwdecCurrent.value) {
      onDecoderChanged?.call(actual);
    }
    hwdecCurrent.value = actual;
    deinterlaceActive.value = active;
  }

  bool _hasVideoWidth() {
    final width = _property('video-params/w');
    return width is int && width > 0;
  }

  Object? _property(String name) {
    try {
      return _read(name);
    } on MpvException {
      // 单项读取失败只影响这一项展示，保留下一次观察通知。
      return null;
    }
  }

  void dispose() {
    videoPresent.dispose();
    hwdecCurrent.dispose();
    deinterlaceActive.dispose();
  }
}
