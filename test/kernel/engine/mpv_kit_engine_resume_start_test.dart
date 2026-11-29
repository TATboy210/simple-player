// MpvKitEngine 断点起播位置 headless 测试 — 真实 libmpv (vo=null/ao=null).
//
// 覆盖 openPlaylist / jumpTo 的 startPositionMs：目标条目从断点起播（加载时经
// mpv `start` 读取，而非装载后 seek），且一次性——之后切到其他条目不残留。
@Tags(['native'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/engine/mpv_kit_engine.dart';
import 'package:simple_player_flutter/kernel/engine/open_result.dart';

import '../../helpers/bundled_libmpv.dart';
import '../../helpers/native_engine_helpers.dart';

void main() {
  late Directory tmp;
  late MpvKitEngine engine;

  setUpAll(() {
    loadBundledLibmpvForTests();
    tmp = Directory.systemTemp.createTempSync('mpvkit_resume_start');
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));
  setUp(
    () => engine = MpvKitEngine(
      playerOptions: const {'vo': 'null', 'ao': 'null'},
    ),
  );
  tearDown(() => engine.dispose());

  group('断点起播位置 (mpv start)', () {
    test('openPlaylist 的 startPositionMs 让目标条目从断点起播', () async {
      final files = [
        wavFile(tmp, 'r0.wav', ms: 8000).path,
        wavFile(tmp, 'r1.wav', ms: 8000).path,
      ];

      final result = await engine.openPlaylist(
        files,
        startIndex: 1,
        startPositionMs: 3000,
      );
      expect(result, isA<OpenSuccess>());
      engine.play();

      await untilValue(engine.position, (ms) => ms >= 2500);
      expect(engine.position.value, closeTo(3000, 1000));
    });

    test('jumpTo 的 startPositionMs 只作用于本次跳转，之后从头播放', () async {
      final files = [
        wavFile(tmp, 'j0.wav', ms: 8000).path,
        wavFile(tmp, 'j1.wav', ms: 8000).path,
      ];
      await engine.openPlaylist(files);
      engine.play();

      expect(await engine.jumpTo(1, startPositionMs: 3000), isTrue);
      await untilValue(engine.position, (ms) => ms >= 2500);

      // 无断点的普通跳转：起播位置必须已被清除，不能残留 3s
      expect(await engine.jumpTo(0), isTrue);
      await untilValue(engine.position, (ms) => ms >= 0 && ms < 1500);
    });
  });
}
