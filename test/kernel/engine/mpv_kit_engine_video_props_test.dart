// MpvKitEngine 画面属性与回流钉值 headless 测试 — 真实随包 libmpv (vo=null/ao=null).
//
// 覆盖：
// 1. 六种比例模式写入后 video-aspect-override / keepaspect / panscan 三条属性读回一致；
// 2. 16:9 → 拉伸 → 裁剪填充 → 原始连续切换不留旧覆盖与铺满残留（翻转探针 C6 / D5）；
// 3. 设 4:3 后换片（横向 → 竖向 Y4M）三条比例属性保持；
// 4. deinterlace-active 与 hwdec-current 在无媒体、装载 Y4M 暂停、stop 回到无媒体
//    下的 observeProperty 推送类型与值（为 02-04 Task 1 桥接实现钉住事实）。
@Tags(['native'])
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/engine/media_state.dart';
import 'package:simple_player_flutter/kernel/engine/mpv_kit_engine.dart';
import 'package:simple_player_flutter/kernel/engine/open_result.dart';
import 'package:simple_player_flutter/kernel/models/aspect_ratio_mode.dart';

import '../../helpers/bundled_libmpv.dart';
import '../../helpers/native_engine_helpers.dart';
import '../../helpers/y4m_sample.dart';

void main() {
  late Directory tmp;
  late File landscape;
  late File portrait;
  late MpvKitEngine engine;

  Object? read(String name) => engine.player.mpv.tryGetProperty(name);

  // 取新订阅最先收到的三条通知，保留超时前已收集的事件。
  Future<List<Object?>> fresh(String name) async {
    final events = <Object?>[];
    final done = Completer<void>();
    final sub = engine.player.mpv
        .observeProperty(name)
        .take(3)
        .listen(
          events.add,
          onError: (Object error) => events.add(error),
          onDone: done.complete,
        );
    await done.future.timeout(
      const Duration(milliseconds: 600),
      onTimeout: () {},
    );
    await sub.cancel();
    return events;
  }

  /// 装载 [file]，等解码器就绪并暂停，保持属性可读。
  Future<void> openPaused(File file, {bool audioOnly = false}) async {
    expect(await engine.open(file.path), isA<OpenSuccess>());
    engine.play();
    await untilValue(engine.state, (s) => s == MediaState.playing);
    bool ready() =>
        read('path') == file.path &&
        (audioOnly
            ? read('audio-params/samplerate') == 8000
            : read('video-params/w') != null &&
                  engine.player.videoParams.value != null);
    for (var i = 0; i < 100 && !ready(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(ready(), isTrue);
    engine.pause();
    await untilValue(engine.state, (s) => s == MediaState.paused);
  }

  setUpAll(() {
    loadBundledLibmpvForTests();
    tmp = Directory.systemTemp.createTempSync('mpvkit_video_props');
    File sample(String name, int w, int h, int frames) => y4mSample(
      tmp,
      '${name}_${w}x$h.y4m',
      width: w,
      height: h,
      frames: frames,
      edgeMarkers: true,
      centerCross: true,
    );
    landscape = sample('landscape', 64, 48, 24);
    portrait = sample('portrait', 48, 64, 36);
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));
  setUp(
    () => engine = MpvKitEngine(
      playerOptions: const {'vo': 'null', 'ao': 'null'},
    ),
  );
  tearDown(() => engine.dispose());

  group('y4mSample 夹具', () {
    test('带边条、十字、黑边和字幕的样本解码为 64×48', () async {
      final file = y4mSample(
        tmp,
        'marked.y4m',
        width: 64,
        height: 48,
        frames: 24,
        fps: 2,
        edgeMarkers: true,
        centerCross: true,
        letterbox: true,
        subtitleBand: true,
      );
      await openPaused(file);
      expect(read('video-params/w'), 64);
      expect(read('video-params/h'), 48);
      final bytes = file.readAsBytesSync();
      final end = bytes.indexOf(0x0a);
      final start = end + '\nFRAME\n'.length;
      int y(int x, int row) => bytes[start + row * 64 + x];
      expect([y(32, 0), y(63, 24), y(32, 47), y(0, 24)], [235, 210, 180, 100]);
      expect([y(7, 24), y(8, 24), y(55, 24), y(56, 24)], [16, 40, 40, 16]);
      expect([y(32, 24), y(32, 44)], [220, 235]);
      expect(String.fromCharCodes(bytes.take(end)), contains(' F2:1 '));
      expect(
        File.fromUri(file.uri.resolve('marked.srt')).readAsStringSync(),
        '1\n00:00:00,000 --> 00:00:12,000\n底部 BOTTOM\n\n',
      );
    });

    test('生成合法 YUV4MPEG2 4:2:0 灰阶帧并支持边条与中心十字', () {
      final file = y4mSample(
        tmp,
        'fixture_check.y4m',
        width: 16,
        height: 12,
        frames: 2,
        edgeMarkers: true,
        centerCross: true,
      );
      final bytes = file.readAsBytesSync();
      final headerEnd = bytes.indexOf(0x0a);
      expect(
        String.fromCharCodes(bytes.sublist(0, headerEnd)),
        contains('W16 H12'),
      );

      // 首帧 Y 平面起始于 "FRAME\n" 之后。
      const ySize = 16 * 12;
      const uvSize = 8 * 6;
      const frameSize = ySize + uvSize * 2;
      expect(bytes.length, headerEnd + 1 + 2 * (6 + frameSize));

      final yStart = headerEnd + 1 + 6;
      // 顶边 235、底边 180、背景 40、中心十字 220 亮度各不相同。
      expect(bytes[yStart], 235);
      expect(bytes[yStart + 11 * 16], 180);
      expect(bytes[yStart + 4 * 16 + 3], 40);
      expect(bytes[yStart + 6 * 16 + 8], 220);
    });

    test('奇数尺寸或非正帧数抛出 ArgumentError', () {
      expect(
        () => y4mSample(tmp, 'odd.y4m', width: 15, height: 12),
        throwsArgumentError,
      );
      expect(
        () => y4mSample(tmp, 'zero.y4m', width: 16, height: 12, frames: 0),
        throwsArgumentError,
      );
    });
  });

  group('比例三属性读回、连续切换与换片保持', () {
    test('六种比例模式写入后三条属性读回与映射表一致', () async {
      await openPaused(landscape);

      final expectations = <(AspectRatioMode, double, bool, double)>[
        (AspectRatioMode.keepOriginal, -2.0, true, 0.0),
        (AspectRatioMode.ratio4_3, 4.0 / 3.0, true, 0.0),
        (AspectRatioMode.ratio16_9, 16.0 / 9.0, true, 0.0),
        (AspectRatioMode.ratio21_9, 21.0 / 9.0, true, 0.0),
        (AspectRatioMode.stretch, -2.0, false, 0.0),
        (AspectRatioMode.cropFill, -2.0, true, 1.0),
      ];

      for (final (mode, expectedOverride, expectedKeep, expectedPanscan)
          in expectations) {
        engine.setAspectRatio(mode.mdkValue);
        final override = read('video-aspect-override');
        expect(override, isA<double>(), reason: '${mode.name} 覆盖值应为 double');
        expect(
          override,
          closeTo(expectedOverride, 1e-6),
          reason: '${mode.name} video-aspect-override 读回不一致',
        );
        expect(
          read('keepaspect'),
          expectedKeep,
          reason: '${mode.name} keepaspect 读回不一致',
        );
        expect(
          read('panscan'),
          expectedPanscan,
          reason: '${mode.name} panscan 读回不一致',
        );
      }
      expect(engine.lastError.value, isNull);
    });

    test('拉伸读回：清旧 16:9 覆盖、keepaspect 为 false、panscan 为 0.0', () async {
      await openPaused(landscape);
      engine.setAspectRatio(AspectRatioMode.ratio16_9.mdkValue);
      expect(read('video-aspect-override'), closeTo(16.0 / 9.0, 1e-6));

      engine.setAspectRatio(AspectRatioMode.stretch.mdkValue);
      expect(read('video-aspect-override'), -2.0);
      expect(read('keepaspect'), isFalse);
      expect(read('panscan'), 0.0);
      expect(engine.lastError.value, isNull);
    });

    test('裁剪填充读回：清旧 16:9 覆盖、keepaspect 为 true、panscan 为 1.0', () async {
      await openPaused(landscape);
      engine.setAspectRatio(AspectRatioMode.ratio16_9.mdkValue);
      expect(read('video-aspect-override'), closeTo(16.0 / 9.0, 1e-6));

      engine.setAspectRatio(AspectRatioMode.cropFill.mdkValue);
      expect(read('video-aspect-override'), -2.0);
      expect(read('keepaspect'), isTrue);
      expect(read('panscan'), 1.0);
      expect(engine.lastError.value, isNull);
    });

    test('16:9 → 拉伸 → 裁剪填充 → 原始连续切换：每步三条一致且旧覆盖与铺满残留被清空', () async {
      await openPaused(landscape);

      engine.setAspectRatio(AspectRatioMode.ratio16_9.mdkValue);
      expect(read('video-aspect-override'), closeTo(16.0 / 9.0, 1e-6));
      expect(read('keepaspect'), isTrue);
      expect(read('panscan'), 0.0);

      engine.setAspectRatio(AspectRatioMode.stretch.mdkValue);
      expect(read('video-aspect-override'), -2.0);
      expect(read('keepaspect'), isFalse);
      expect(read('panscan'), 0.0);

      engine.setAspectRatio(AspectRatioMode.cropFill.mdkValue);
      expect(read('video-aspect-override'), -2.0);
      expect(read('keepaspect'), isTrue);
      expect(read('panscan'), 1.0);

      engine.setAspectRatio(AspectRatioMode.keepOriginal.mdkValue);
      expect(read('video-aspect-override'), -2.0);
      expect(read('keepaspect'), isTrue);
      expect(read('panscan'), 0.0);
      expect(engine.lastError.value, isNull);
    });

    test('设 4:3 后换到另一段 Y4M：装载完成后三条比例属性保持', () async {
      await openPaused(landscape);
      engine.setAspectRatio(AspectRatioMode.ratio4_3.mdkValue);
      expect(read('video-aspect-override'), closeTo(4.0 / 3.0, 1e-6));
      expect(read('keepaspect'), isTrue);
      expect(read('panscan'), 0.0);

      await openPaused(portrait);
      expect(read('video-aspect-override'), closeTo(4.0 / 3.0, 1e-6));
      expect(read('keepaspect'), isTrue);
      expect(read('panscan'), 0.0);
      expect(engine.lastError.value, isNull);
    });
  });

  group('属性不可用与可用值钉值（02-04 桥接依据）', () {
    test('无媒体、装载 Y4M 暂停、stop 回到无媒体三态的 observeProperty 精确类型与值', () async {
      // 状态 1：无媒体 — 两条属性均不可用，observeProperty 立即推送单个 null。
      final idleDeint = await fresh('deinterlace-active');
      final idleHwdec = await fresh('hwdec-current');
      expect(idleDeint, <Object?>[null]);
      expect(idleHwdec, <Object?>[null]);
      expect(read('deinterlace-active'), isNull);
      expect(read('hwdec-current'), isNull);
      expect(read('hwdec'), isA<List<Object?>>());

      // 状态 2：装载 Y4M 后暂停 — 贯穿装载订阅先收到初始 [null]，装载完成后
      // 推送确切类型与值；装载后新订阅直接推送确切类型与值。
      final acrossOpenDeint = <Object?>[];
      final acrossOpenHwdec = <Object?>[];
      final initialDeintReady = Completer<void>();
      final initialHwdecReady = Completer<void>();
      final subDeint = engine.player.mpv
          .observeProperty('deinterlace-active')
          .listen((Object? e) {
            if (acrossOpenDeint.length < 3) acrossOpenDeint.add(e);
            if (!initialDeintReady.isCompleted) initialDeintReady.complete();
          });
      final subHwdec = engine.player.mpv
          .observeProperty('hwdec-current')
          .listen((Object? e) {
            if (acrossOpenHwdec.length < 3) acrossOpenHwdec.add(e);
            if (!initialHwdecReady.isCompleted) initialHwdecReady.complete();
          });
      addTearDown(() async {
        await subDeint.cancel();
        await subHwdec.cancel();
      });

      await Future.wait([initialDeintReady.future, initialHwdecReady.future])
          .timeout(const Duration(seconds: 2));
      expect(acrossOpenDeint, <Object?>[null]);
      expect(acrossOpenHwdec, <Object?>[null]);

      await openPaused(landscape);
      for (
        var i = 0;
        i < 40 && (acrossOpenDeint.length < 2 || acrossOpenHwdec.length < 2);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      final pausedFreshDeint = await fresh('deinterlace-active');
      final pausedFreshHwdec = await fresh('hwdec-current');

      expect(acrossOpenDeint, <Object?>[null, false]);
      expect(pausedFreshDeint, <Object?>[false]);
      expect(read('deinterlace-active'), isFalse);

      expect(acrossOpenHwdec, <Object?>[null, 'no']);
      expect(pausedFreshHwdec, <Object?>['no']);
      expect(read('hwdec-current'), 'no');

      // 状态 3：stop 回到无媒体 — 已激活订阅与新订阅均推送 null（非 false 或空串）。
      final beforeStopDeintLen = acrossOpenDeint.length;
      final beforeStopHwdecLen = acrossOpenHwdec.length;
      await engine.stop();
      for (
        var i = 0;
        i < 40 &&
            (acrossOpenDeint.length <= beforeStopDeintLen ||
                acrossOpenHwdec.length <= beforeStopHwdecLen);
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }

      final afterStopDeintDelta = acrossOpenDeint.sublist(beforeStopDeintLen);
      final afterStopHwdecDelta = acrossOpenHwdec.sublist(beforeStopHwdecLen);
      final afterStopFreshDeint = await fresh('deinterlace-active');
      final afterStopFreshHwdec = await fresh('hwdec-current');

      expect(afterStopDeintDelta, <Object?>[null]);
      expect(afterStopFreshDeint, <Object?>[null]);
      expect(afterStopHwdecDelta, <Object?>[null]);
      expect(afterStopFreshHwdec, <Object?>[null]);
      expect(read('deinterlace-active'), isNull);
      expect(read('hwdec-current'), isNull);
    });
  });

  group('回流 notifier（hwdec-current / deinterlace-active）', () {
    test('装载 Y4M 暂停后 hwdecCurrent 为 no、deinterlaceActive 为 false', () async {
      await openPaused(landscape);
      expect(await untilValue(engine.hwdecCurrent, (v) => v == 'no'), 'no');
      expect(
        await untilValue(engine.deinterlaceActive, (v) => v == false),
        isFalse,
      );
    });

    test('暂停中切换硬解 6 次：hwdecCurrent 恒为 no、lastError 为空、保持 paused', () async {
      await openPaused(landscape);
      await untilValue(engine.hwdecCurrent, (v) => v == 'no');
      for (var i = 0; i < 6; i++) {
        engine.setHardwareDecoding(i.isEven);
        await Future<void>.delayed(const Duration(milliseconds: 250));
        expect(engine.hwdecCurrent.value, 'no', reason: '第 $i 次切换');
        expect(engine.lastError.value, isNull, reason: '第 $i 次切换');
        expect(engine.state.value, MediaState.paused, reason: '第 $i 次切换');
      }
    });

    test('切换去隔行 6 次：deinterlaceActive 每次跟随', () async {
      await openPaused(landscape);
      await untilValue(engine.deinterlaceActive, (v) => v == false);
      for (var i = 0; i < 6; i++) {
        final enable = i.isEven;
        engine.setDeinterlace(enable);
        expect(
          await untilValue(engine.deinterlaceActive, (v) => v == enable),
          enable,
          reason: '第 $i 次切换',
        );
      }
      expect(engine.lastError.value, isNull);
    });

    test('视频切纯音频再切回，新片回流与实际属性一致', () async {
      await openPaused(landscape);
      await untilValue(engine.hwdecCurrent, (v) => v == 'no');
      await untilValue(engine.deinterlaceActive, (v) => v == false);

      await openPaused(wavFile(tmp, 'silent.wav', ms: 4000), audioOnly: true);
      expect(read('video-params/w'), isNull);
      expect(read('hwdec-current'), isNull);
      expect(read('deinterlace-active'), isNull);
      await untilValue(engine.hwdecCurrent, (v) => v == null);
      await untilValue(engine.deinterlaceActive, (v) => v == null);
      expect(engine.videoPresent.value, isFalse);

      await openPaused(portrait);
      expect(read('video-params/w'), 48);
      await untilValue(engine.hwdecCurrent, (v) => v == 'no');
      await untilValue(engine.deinterlaceActive, (v) => v == false);
      expect(engine.videoPresent.value, isTrue);
      expect(engine.hwdecCurrent.value, read('hwdec-current'));
      expect(engine.deinterlaceActive.value, read('deinterlace-active'));
      expect(engine.lastError.value, isNull);
    });

    test('换片后两个回流值与偏好一致', () async {
      await openPaused(landscape);
      await untilValue(engine.hwdecCurrent, (v) => v == 'no');
      engine
        ..setHardwareDecoding(true)
        ..setDeinterlace(true);
      await untilValue(engine.deinterlaceActive, (v) => v == true);

      final decoders = <String?>[];
      final filters = <bool?>[];
      engine.hwdecCurrent.addListener(
        () => decoders.add(engine.hwdecCurrent.value),
      );
      engine.deinterlaceActive.addListener(
        () => filters.add(engine.deinterlaceActive.value),
      );
      await openPaused(portrait);
      expect(read('video-params/w'), 48);
      expect(decoders, contains(null));
      expect(filters, contains(null));
      expect(await untilValue(engine.hwdecCurrent, (v) => v == 'no'), 'no');
      expect(
        await untilValue(engine.deinterlaceActive, (v) => v == true),
        isTrue,
      );
      expect(engine.lastError.value, isNull);
    });

    test('无媒体与 stop 之后两个 notifier 仍为 null', () async {
      // 无媒体：观察流首包不可用、同步复读也不可用 → 两个 notifier 保持 null。
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(engine.hwdecCurrent.value, isNull);
      expect(engine.deinterlaceActive.value, isNull);

      await openPaused(landscape);
      expect(await untilValue(engine.hwdecCurrent, (v) => v == 'no'), 'no');
      expect(
        await untilValue(engine.deinterlaceActive, (v) => v == false),
        isFalse,
      );

      // stop 回到无媒体：属性真正不可用，回流写回 null（守住 02-03 钉值）。
      await engine.stop();
      expect(await untilValue(engine.hwdecCurrent, (v) => v == null), isNull);
      expect(
        await untilValue(engine.deinterlaceActive, (v) => v == null),
        isNull,
      );
    });

    test('切换硬解 6 次后 stop：两个 notifier 均为 null', () async {
      await openPaused(landscape);
      await untilValue(engine.hwdecCurrent, (v) => v == 'no');
      for (var i = 0; i < 6; i++) {
        engine.setHardwareDecoding(i.isEven);
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
      expect(engine.hwdecCurrent.value, 'no');

      // 切换过硬解后 mpv 不再为同一订阅推送「不可用」——媒体卸载时引擎主动清空
      // 两个回流值, 否则 notifier 会停在陈旧的 no（属性实际已不可用）。
      await engine.stop();
      expect(await untilValue(engine.hwdecCurrent, (v) => v == null), isNull);
      expect(
        await untilValue(engine.deinterlaceActive, (v) => v == null),
        isNull,
      );
    });

    test('dispose 后已释放：两个回流 notifier 的 addListener 抛 StateError', () async {
      await openPaused(landscape);
      engine.dispose();
      expect(
        () => engine.hwdecCurrent.addListener(() {}),
        throwsA(isA<StateError>()),
      );
      expect(
        () => engine.deinterlaceActive.addListener(() {}),
        throwsA(isA<StateError>()),
      );
    });
  });
}
