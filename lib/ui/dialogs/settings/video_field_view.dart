/// 按字段派生的只读视图 — 只在派生结果变化时通知监听者。
///
/// [VideoProcessingService.state] 以 20 Hz 级别更新；整页订阅它，每次亮度
/// 变化都会重建旋转、比例、去隔行。每行改订阅自己字段的视图后，别的字段
/// 的变化在「派生值相等不转发」处被挡住。
///
/// 派生值用 `==` 比较，[T] 必须有值相等语义，否则相等不通知失效。
/// 第一个监听者到来时才订阅来源，最后一个监听者离开时退订；[dispose]
/// 退订并清空监听者，持有它的页面释放时必须调用。
library;

import 'package:flutter/foundation.dart';

import '../../../features/player/models/video_processing_state.dart';

class VideoFieldView<T> extends ChangeNotifier implements ValueListenable<T> {
  /// 建立视图；[source] 是服务状态，[select] 取出本行关心的字段。
  VideoFieldView(this._source, this._select);

  final ValueListenable<VideoProcessingState> _source;
  final T Function(VideoProcessingState) _select;

  /// 订阅期间最近一次见到的派生值（订阅时取一次）。
  T? _last;
  bool _subscribed = false;

  @override
  T get value => _select(_source.value);

  @override
  void addListener(VoidCallback listener) {
    super.addListener(listener);
    if (!_subscribed) {
      _subscribed = true;
      _last = value;
      _source.addListener(_forward);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (_subscribed && !hasListeners) {
      _subscribed = false;
      _source.removeListener(_forward);
    }
  }

  /// 来源通知：派生值与上次相等就不转发。
  void _forward() {
    final next = _select(_source.value);
    if (next == _last) return;
    _last = next;
    notifyListeners();
  }

  @override
  void dispose() {
    if (_subscribed) {
      _subscribed = false;
      _source.removeListener(_forward);
    }
    super.dispose();
  }
}
