// MpvKitEngine 断点起播位置 headless 测试 — 真实 libmpv (vo=null/ao=null).
//
// 覆盖 openPlaylist / jumpTo 的 startPositionMs：目标条目从断点起播（加载时经
// mpv `start` 读取，而非装载后 seek），且一次性——之后切到其他条目不残留。
@Tags(['native'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/engine/media_state.dart';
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
    // 区分性约定: 60s 素材 + 30s 断点, 断言「首个有效位置」≥ 29s。从头播时
    // 首个有效位置只有几十毫秒 — 旧用例 (8s 素材 / 3s 断点 / ±1s 容差) 从头
    // 播 2.5s 也满足, 是假绿; 装载后立刻 play() 被重载的缺陷正是这样漏网的.
    test('openPlaylist 的 startPositionMs 让目标条目从断点起播（装载后 play）', () async {
      final files = [
        wavFile(tmp, 'rs0.wav', ms: 60000).path,
        wavFile(tmp, 'rs1.wav', ms: 60000).path,
      ];

      final result = await engine.openPlaylist(
        files,
        startIndex: 1,
        startPositionMs: 30000,
      );
      expect(result, isA<OpenSuccess>());
      engine.play();

      final first = await untilValue(engine.position, (ms) => ms > 0);
      expect(first, greaterThanOrEqualTo(29000));
    });

    test('openPlaylist 单条目队列续播 — 重启后首次续播的最常见形态', () async {
      final file = wavFile(tmp, 'rs_solo.wav', ms: 60000).path;
      final result = await engine.openPlaylist([file], startPositionMs: 30000);
      expect(result, isA<OpenSuccess>());
      engine.play();

      final first = await untilValue(engine.position, (ms) => ms > 0);
      expect(first, greaterThanOrEqualTo(29000));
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

  group('lastSeekTargetMs — 未确认 seek 意图生命周期 (断点续播取材)', () {
    test('seekTo 同步记录意图（未确认窗口可见），回流确认后清除', () async {
      final files = [wavFile(tmp, 's0.wav', ms: 8000).path];
      await engine.openPlaylist(files);
      engine.play();
      await untilValue(engine.position, (ms) => ms > 500);
      expect(engine.lastSeekTargetMs, isNull);

      // mpv 的 seek 命令阻塞到落定 — await 返回时回流多半已确认。
      // 未确认窗口 = 意图写入 → 回流确认之间; 同步断言捕获它 (拖动后
      // 立刻关窗的断点落盘正是读这段窗口)。
      final seekDone = engine.seekTo(6000);
      expect(engine.lastSeekTargetMs, 6000);
      await seekDone;

      // 确认后清除 (此后镜像即真相, 断点照常取镜像)。
      await untilValue(engine.position, (ms) => ms >= 5500);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(engine.lastSeekTargetMs, isNull);
    });

    test('换片（start-file）清除残留意图', () async {
      final files = [
        wavFile(tmp, 'f0.wav', ms: 8000).path,
        wavFile(tmp, 'f1.wav', ms: 8000).path,
      ];
      await engine.openPlaylist(files);
      engine.play();
      await untilValue(engine.position, (ms) => ms > 500);

      // seek 在途时立即换片 — start-file 必须作废上一文件的意图。
      final seekDone = engine.seekTo(6000);
      expect(engine.lastSeekTargetMs, 6000);
      expect(await engine.jumpTo(1), isTrue);
      // seek 可能被换片打断 — seekTo 内部自捕异常, 完成态不影响断言。
      unawaited(seekDone);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(engine.lastSeekTargetMs, isNull);
    });
  });

  group('seekTo 在完成态是空操作', () {
    test('播完换曲间隙的 seekTo 不写镜像、不留意图、不下发命令', () async {
      final files = [wavFile(tmp, 'eof0.wav', ms: 600).path];
      // completed 只是 end-file 到下一次 start-file 之间的瞬态 (loopAll 下
      // mpv 随即重播同一文件) — 同步段内挂监听, 在通知回调里当场尝试
      // seek 才能确定性地命中它。
      final hit = Completer<void>();
      var positionBeforeSeek = -1;
      var positionAfterSeek = -1;
      var intentAfterSeek = -1;
      void attempt() {
        if (engine.state.value != MediaState.completed) return;
        engine.state.removeListener(attempt);
        positionBeforeSeek = engine.position.value;
        unawaited(engine.seekTo(300));
        // 乐观写镜像与记意图都在 seekTo 的首个 await 之前 — 同步可读。
        positionAfterSeek = engine.position.value;
        intentAfterSeek = engine.lastSeekTargetMs ?? -1;
        hit.complete();
      }

      engine.state.addListener(attempt);
      expect(await engine.openPlaylist(files), isA<OpenSuccess>());
      engine.play();
      await hit.future.timeout(const Duration(seconds: 10));
      // 命令若已下发, 给它一个落定或报错的窗口再读 lastError。
      await Future<void>.delayed(const Duration(milliseconds: 300));

      expect(positionAfterSeek, positionBeforeSeek);
      expect(intentAfterSeek, -1);
      expect(engine.lastError.value, isNull);
    });
  });

  group('未确认 seek 意图的超龄作废', () {
    test('意图超过窗口后不再报告 — 残留意图不得覆盖真实位置', () async {
      var now = DateTime(2026, 12, 26, 12);
      // setUp 建的引擎走真实时钟 — 换成可控时钟的实例 (tearDown 释放后者)。
      engine.dispose();
      engine = MpvKitEngine(
        playerOptions: const {'vo': 'null', 'ao': 'null'},
        seekIntentClock: () => now,
      );
      final files = [wavFile(tmp, 'age0.wav', ms: 8000).path];
      expect(await engine.openPlaylist(files), isA<OpenSuccess>());
      engine.play();
      await untilValue(engine.position, (ms) => ms > 500);

      // 同步段内推进时钟 (回流尚未到达): 窗口 (10s) 内的意图照常可读, 越过
      // 窗口即作废 — 之后即使从未被回流确认, 也不会被当成最新位置落盘。
      final seekDone = engine.seekTo(6000);
      expect(engine.lastSeekTargetMs, 6000);
      now = now.add(const Duration(seconds: 9));
      expect(engine.lastSeekTargetMs, 6000);
      now = now.add(const Duration(seconds: 2));
      expect(engine.lastSeekTargetMs, isNull);
      await seekDone;
    });
  });
}
