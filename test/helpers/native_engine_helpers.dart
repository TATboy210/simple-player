/// native 引擎测试共用素材/等待工具 — 真实 libmpv (vo=null/ao=null) 场景.
///
/// Shared helpers for `@Tags(['native'])` engine tests: a Dart-generated
/// silent PCM WAV (exactly seekable, no codec dependency) and a notifier
/// wait utility.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 写 [ms] 毫秒 8kHz 单声道 16-bit 静音 WAV.
File wavFile(Directory dir, String name, {int ms = 600}) {
  const rate = 8000;
  final data = rate * ms ~/ 1000 * 2;
  final b = ByteData(44 + data);
  void tag(int o, String s) {
    for (var i = 0; i < 4; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + data, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 1, Endian.little); // mono
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, data, Endian.little);
  return File('${dir.path}${Platform.pathSeparator}$name')
    ..writeAsBytesSync(b.buffer.asUint8List());
}

/// 等待 notifier 满足条件 (监听 + 周期复查双通道; 10s 超时).
///
/// 先查当前值; 然后同时挂监听与周期轮询——「状态过渡落在挂监听前的同步
/// 缝隙、且此后再无通知」的竞态由轮询通道兜底 (曾经的挂死根因, 2026-11-25
/// 修复): mpv 属性/事件驱动的 notifier 不保证过渡后必有新通知, 只靠监听
/// 会在负载下间歇性空等到 10s 超时。
Future<T> untilValue<T>(ValueListenable<T> n, bool Function(T) ok) {
  if (ok(n.value)) return Future.value(n.value);
  final c = Completer<T>();
  void check() {
    if (!c.isCompleted && ok(n.value)) c.complete(n.value);
  }

  void l() => check();
  n.addListener(l);
  // 轮询兜底: 每 100ms 重跑一次谓词, 任何已落定的状态最迟 100ms 内被察觉;
  // 满足路径仍以监听为主 (零延迟), 轮询只补缝隙.
  final poll = Timer.periodic(
    const Duration(milliseconds: 100),
    (_) => check(),
  );
  final timeout = Timer(const Duration(seconds: 10), () {
    if (!c.isCompleted) {
      c.completeError(
        TimeoutException(
          'untilValue: 条件 10s 内未满足',
          const Duration(seconds: 10),
        ),
      );
    }
  });
  return c.future.whenComplete(() {
    poll.cancel();
    timeout.cancel();
    n.removeListener(l);
  });
}
