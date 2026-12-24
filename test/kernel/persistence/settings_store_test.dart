/// AppSettingsStore 往返与容错测试 (v0.0.6 Phase 4).
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/features/player/models/video_processing_state.dart';
import 'package:simple_player_flutter/kernel/models/aspect_ratio_mode.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettingsStore', () {
    test('写入中保留同一键的末值，关闭等待所有键完成', () async {
      final prefs = _DelayedPreferences();
      final store = AppSettingsStore(preferences: prefs);
      final first = store.saveAudioDelayMs(50);
      await prefs.started.future;
      final mid = store.saveAudioDelayMs(100);
      final last = store.saveAudioDelayMs(150);
      final other = store.saveSubtitleDelayMs(-120);
      var finished = false;
      final closing = store.flushForExit().whenComplete(() => finished = true);
      await Future<void>.delayed(Duration.zero);
      expect(finished, isFalse);
      expect(prefs.values, isEmpty);

      prefs.release.complete();
      expect(await closing, isTrue);
      await Future.wait([first, mid, last, other]);
      expect(prefs.values, [50, 150, -120]);
      expect(await store.flushForExit(), isTrue);
      expect(prefs.values, hasLength(3));
    });

    test('写失败时关闭仅重试一次，后续新值优先', () async {
      final prefs = _DelayedPreferences()..fail = true;
      prefs.release.complete();
      final store = AppSettingsStore(preferences: prefs);
      await store.saveAudioDelayMs(50);
      expect(await store.flushForExit(), isFalse);
      expect(prefs.values, [50, 50]);
      prefs.fail = false;
      await store.saveAudioDelayMs(100);
      expect(await store.flushForExit(), isTrue);
      expect(prefs.values, [50, 50, 100]);
    });

    test('并发 flushForExit：失败键重试落定前两路都不得返回成功', () async {
      final prefs = _DelayedPreferences()..fail = true;
      prefs.release.complete();
      final store = AppSettingsStore(preferences: prefs);
      await store.saveAudioDelayMs(50);
      final results = await Future.wait([
        store.flushForExit(),
        store.flushForExit(),
      ]);
      expect(results, everyElement(isFalse));
      expect(prefs.values, [50, 50]); // 仍只重试一次
    });

    test('单项持久化抛异常后其他键继续保存，关闭重试失败的项', () async {
      final prefs = _DelayedPreferences()..throwOnce = true;
      prefs.release.complete();
      final store = AppSettingsStore(preferences: prefs);
      await store.saveAudioDelayMs(50);
      await store.saveSubtitleDelayMs(-100);
      expect(await store.flushForExit(), isTrue);
      expect(prefs.values, [50, -100, 50]);
    });

    test('默认值 — 无存储时返回全默认', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = AppSettingsStore();

      final data = await store.load();

      expect(data.volume, 1.0);
      expect(data.isMuted, isFalse);
      expect(data.playbackRate, 1.0);
      expect(data.resumeEnabled, isTrue);
      expect(data.hardwareDecoding, isTrue);
      expect(data.audioDelayMs, 0);
      expect(data.subtitleDelayMs, 0);
      expect(data.video, VideoProcessingState.defaults);
      expect(data.contentProtection, isFalse); // CAP-01 默认关
    });

    test('save → load 往返保真', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final store = AppSettingsStore();

      await store.saveVolume(0.4);
      await store.saveMuted(true);
      await store.savePlaybackRate(1.5);
      await store.saveResumeEnabled(false);
      await store.saveHardwareDecoding(false);
      await store.saveAudioDelayMs(200);
      await store.saveSubtitleDelayMs(-300);
      await store.saveContentProtection(true);
      await store.saveVideo(
        const VideoProcessingState(
          brightness: 0.2,
          contrast: -0.1,
          saturation: 0.3,
          hue: 0.4,
          deinterlaceEnabled: true,
          rotation: 90,
          aspectRatioMode: AspectRatioMode.ratio16_9,
        ),
      );

      final data = await store.load();

      expect(data.volume, 0.4);
      expect(data.isMuted, isTrue);
      expect(data.playbackRate, 1.5);
      expect(data.resumeEnabled, isFalse);
      expect(data.hardwareDecoding, isFalse);
      expect(data.audioDelayMs, 200);
      expect(data.subtitleDelayMs, -300);
      expect(data.video.brightness, 0.2);
      expect(data.video.contrast, -0.1);
      expect(data.video.saturation, 0.3);
      expect(data.video.hue, 0.4);
      expect(data.video.deinterlaceEnabled, isTrue);
      expect(data.video.rotation, 90);
      expect(data.video.aspectRatioMode, AspectRatioMode.ratio16_9);
      expect(data.contentProtection, isTrue);

      // 落盘直证 — 键值写 SharedPreferences 本体, 再存 false 覆盖
      // (T-2-04 round-trip pin: per-key 独立写, 无别名键).
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('settingsContentProtection'), isTrue);
      await store.saveContentProtection(false);
      expect(prefs.getBool('settingsContentProtection'), isFalse);
    });

    test('逐字段容错 — 损坏视频 JSON 回退默认, 其余字段保留', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVolume': 0.7,
        'settingsVideoProcessing': '{broken',
      });
      final store = AppSettingsStore();

      final data = await store.load();

      expect(data.volume, 0.7); // 好字段保留
      expect(data.video, VideoProcessingState.defaults); // 坏字段回退
    });

    test('损坏的类型只影响当前字段，不丢弃有效的 false 和延迟', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVolume': 'bad',
        'settingsMuted': 1,
        'settingsPlaybackRate': false,
        'settingsResumeEnabled': false,
        'settingsHardwareDecoding': 'false',
        'settingsAudioDelayMs': 120,
        'settingsSubtitleDelayMs': 1500,
        'settingsVideoProcessing': true,
        'settingsContentProtection': 'true',
      });

      final data = await AppSettingsStore().load();

      expect(data.volume, 1);
      expect(data.isMuted, isFalse);
      expect(data.playbackRate, 1);
      expect(data.resumeEnabled, isFalse);
      expect(data.hardwareDecoding, isTrue);
      expect(data.audioDelayMs, 120);
      expect(data.subtitleDelayMs, 1500);
      expect(data.video, VideoProcessingState.defaults);
      expect(data.contentProtection, isFalse);
    });

    test('延迟类型错误只回退该项，允许旧的整数音量和倍速', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVolume': 0,
        'settingsPlaybackRate': 2,
        'settingsAudioDelayMs': '500',
        'settingsSubtitleDelayMs': 0.5,
        'settingsResumeEnabled': 0,
        'settingsHardwareDecoding': false,
        'settingsContentProtection': true,
      });

      final data = await AppSettingsStore().load();

      expect(data.volume, 0);
      expect(data.playbackRate, 2);
      expect(data.audioDelayMs, 0);
      expect(data.subtitleDelayMs, 0);
      expect(data.resumeEnabled, isTrue);
      expect(data.hardwareDecoding, isFalse);
      expect(data.contentProtection, isTrue);
    });

    test('非有限数回退为默认值，保留同级合法字段', () async {
      for (final invalid in [double.nan, double.infinity, -double.infinity]) {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'settingsVolume': invalid,
          'settingsPlaybackRate': invalid,
          'settingsMuted': true,
          'settingsVideoProcessing': '{"hue":1e999,"saturation":-0.125}',
        });

        final data = await AppSettingsStore().load();

        expect(data.volume, 1);
        expect(data.playbackRate, 1);
        expect(data.isMuted, isTrue);
        expect(data.video.hue, 0);
        expect(data.video.saturation, -0.125);
      }
    });

    test('拒绝非法角度和超限调色值，合法字段不被重置或写回', () async {
      const raw =
          '{"brightness":3.5,"contrast":0.2,"saturation":-1.1,'
          '"hue":-1,"rotation":12,"aspectRatioMode":"future",'
          '"deinterlaceEnabled":true}';
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVideoProcessing': raw,
      });

      final data = await AppSettingsStore().load();

      expect(
        data.video,
        const VideoProcessingState(
          contrast: 0.2,
          hue: -1,
          deinterlaceEnabled: true,
        ),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('settingsVideoProcessing'), raw);
    });

    test('旋转角度不截断小数，兼容浮点形式的合法整角度', () async {
      for (final (input, expected) in [
        ('90.9', 0),
        ('90.0', 90),
        ('180', 180),
        ('270', 270),
        ('1e999', 0),
      ]) {
        SharedPreferences.setMockInitialValues(<String, Object>{
          'settingsVideoProcessing': '{"rotation":$input,"brightness":1}',
        });

        final data = await AppSettingsStore().load();

        expect(data.video.rotation, expected);
        expect(data.video.brightness, 1);
      }
    });

    test('越界值 clamp — 音量 5.0 → 1.0, 倍速 100 → 4.0', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'settingsVolume': 5.0,
        'settingsPlaybackRate': 100.0,
      });
      final store = AppSettingsStore();

      final data = await store.load();

      expect(data.volume, 1.0);
      expect(data.playbackRate, 4.0);
    });
  });
}

class _DelayedPreferences extends Fake implements SharedPreferences {
  final started = Completer<void>();
  final release = Completer<void>();
  final values = <int>[];
  bool fail = false;
  bool throwOnce = false;

  @override
  Future<bool> setInt(String key, int value) async {
    if (!started.isCompleted) started.complete();
    await release.future;
    values.add(value);
    if (throwOnce) {
      throwOnce = false;
      throw Exception('simulated plugin failure');
    }
    return !fail;
  }
}
