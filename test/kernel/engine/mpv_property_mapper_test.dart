/// MpvPropertyMapper 纯函数测试 (v0.0.6 Phase 4).
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/engine/mpv_property_mapper.dart';
import 'package:simple_player_flutter/kernel/engine/video_effect_type.dart';
import 'package:simple_player_flutter/kernel/models/aspect_ratio_mode.dart';

void main() {
  group('mapVideoEffect', () {
    test('0 = 中性 → mpv 0', () {
      final p = MpvPropertyMapper.mapVideoEffect(
        VideoEffectType.brightness,
        0.0,
      );
      expect(p.key, 'brightness');
      expect(p.value, '0');
    });

    test('边界 clamp — ±1 → ±100, 超界不越', () {
      expect(
        MpvPropertyMapper.mapVideoEffect(VideoEffectType.brightness, 1.0).value,
        '100',
      );
      expect(
        MpvPropertyMapper.mapVideoEffect(
          VideoEffectType.brightness,
          -1.0,
        ).value,
        '-100',
      );
      expect(
        MpvPropertyMapper.mapVideoEffect(VideoEffectType.contrast, 2.0).value,
        '100',
      );
      expect(
        MpvPropertyMapper.mapVideoEffect(
          VideoEffectType.saturation,
          -3.0,
        ).value,
        '-100',
      );
    });

    test('四键映射到对应 mpv 属性', () {
      expect(
        MpvPropertyMapper.mapVideoEffect(VideoEffectType.brightness, 0.5).key,
        'brightness',
      );
      expect(
        MpvPropertyMapper.mapVideoEffect(VideoEffectType.contrast, 0.5).key,
        'contrast',
      );
      expect(
        MpvPropertyMapper.mapVideoEffect(VideoEffectType.saturation, 0.5).key,
        'saturation',
      );
      expect(
        MpvPropertyMapper.mapVideoEffect(VideoEffectType.hue, 0.5).key,
        'hue',
      );
    });
  });

  group('mapRotation', () {
    test('四档角度 → video-rotate 字符串', () {
      expect(MpvPropertyMapper.mapRotation(0).value, '0');
      expect(MpvPropertyMapper.mapRotation(90).value, '90');
      expect(MpvPropertyMapper.mapRotation(180).value, '180');
      expect(MpvPropertyMapper.mapRotation(270).value, '270');
      expect(MpvPropertyMapper.mapRotation(0).key, 'video-rotate');
    });
  });

  group('mapDeinterlace / mapHardwareDecoding', () {
    test('布尔 → yes/no 与 auto/no', () {
      expect(MpvPropertyMapper.mapDeinterlace(true).value, 'yes');
      expect(MpvPropertyMapper.mapDeinterlace(false).value, 'no');
      expect(MpvPropertyMapper.mapDeinterlace(true).key, 'deinterlace');
      expect(MpvPropertyMapper.mapHardwareDecoding(true).value, 'auto');
      expect(MpvPropertyMapper.mapHardwareDecoding(false).value, 'no');
      expect(MpvPropertyMapper.mapHardwareDecoding(true).key, 'hwdec');
    });
  });

  group('mapAspectRatio', () {
    test('原始比例写齐三条有序属性且首条清除覆盖', () {
      final props = MpvPropertyMapper.mapAspectRatio(
        AspectRatioMode.keepOriginal.mdkValue,
      );
      expect(props, const [
        (key: 'video-aspect-override', value: 'no'),
        (key: 'keepaspect', value: 'yes'),
        (key: 'panscan', value: '0'),
      ]);
    });

    test('三种固定比例写齐三条有序属性且首条为对应比值', () {
      final cases = <(AspectRatioMode, String)>[
        (AspectRatioMode.ratio4_3, '4:3'),
        (AspectRatioMode.ratio16_9, '16:9'),
        (AspectRatioMode.ratio21_9, '21:9'),
      ];
      for (final (mode, ratio) in cases) {
        final props = MpvPropertyMapper.mapAspectRatio(mode.mdkValue);
        expect(props.first, (key: 'video-aspect-override', value: ratio));
        expect(props, [
          (key: 'video-aspect-override', value: ratio),
          (key: 'keepaspect', value: 'yes'),
          (key: 'panscan', value: '0'),
        ]);
      }
    });

    test('拉伸写齐三条有序属性：清覆盖、关 keepaspect、清 panscan', () {
      final props = MpvPropertyMapper.mapAspectRatio(
        AspectRatioMode.stretch.mdkValue,
      );
      expect(props, const [
        (key: 'video-aspect-override', value: 'no'),
        (key: 'keepaspect', value: 'no'),
        (key: 'panscan', value: '0'),
      ]);
    });

    test('裁剪填充写齐三条有序属性：清覆盖、开 keepaspect、panscan 设 1', () {
      final props = MpvPropertyMapper.mapAspectRatio(
        AspectRatioMode.cropFill.mdkValue,
      );
      expect(props, const [
        (key: 'video-aspect-override', value: 'no'),
        (key: 'keepaspect', value: 'yes'),
        (key: 'panscan', value: '1'),
      ]);
    });

    test('未知 mdk 常量防御返回空列表', () {
      expect(MpvPropertyMapper.mapAspectRatio(2.718281828), isEmpty);
    });
  });

  group('mapVolumeToMpv / mapVolumeFromMpv — 感知音量曲线 (v0.0.8.1)', () {
    test('边界幂等 — 0→0, 1→100 unity', () {
      expect(MpvPropertyMapper.mapVolumeToMpv(0.0), 0.0);
      expect(MpvPropertyMapper.mapVolumeToMpv(1.0), closeTo(100.0, 1e-9));
    });

    test('立方根反演 — 0.5 → ≈79.37 (感知半响度)', () {
      // mpv 软增益是立方 gain=(v/100)³: v=79.37 → gain=0.5.
      expect(MpvPropertyMapper.mapVolumeToMpv(0.5), closeTo(79.3701, 0.001));
    });

    test('超界 clamp — 负值/超 1 均不越界', () {
      expect(MpvPropertyMapper.mapVolumeToMpv(-0.5), 0.0);
      expect(MpvPropertyMapper.mapVolumeToMpv(1.5), closeTo(100.0, 1e-9));
    });

    test('round-trip 互逆 — setVolume 写入与回声反演回环恒等', () {
      for (final u in [0.1, 0.3, 0.5, 0.7, 0.9]) {
        final mpv = MpvPropertyMapper.mapVolumeToMpv(u);
        expect(
          MpvPropertyMapper.mapVolumeFromMpv(mpv),
          closeTo(u, 1e-6),
          reason: 'u=$u 回环应恒等',
        );
      }
    });

    test('mapVolumeFromMpv — 立方正演 + 输入 clamp + v=100 浮点安全', () {
      expect(MpvPropertyMapper.mapVolumeFromMpv(0.0), 0.0);
      // v=79.3701 → gain=(0.7937)³ ≈ 0.5.
      expect(MpvPropertyMapper.mapVolumeFromMpv(79.3701), closeTo(0.5, 1e-6));
      // v=100 立方后浮点可能微超 1.0 — clamp 保证.
      final v = MpvPropertyMapper.mapVolumeFromMpv(100.0);
      expect(v, lessThanOrEqualTo(1.0));
      // 外部异常值 (负数/超 100) 同样安全.
      expect(MpvPropertyMapper.mapVolumeFromMpv(-10.0), 0.0);
      expect(MpvPropertyMapper.mapVolumeFromMpv(250.0), lessThanOrEqualTo(1.0));
    });
  });

  group('mapMute — mpv 原生静音 (v0.0.8.1)', () {
    test('布尔 → yes/no, 键为 mute', () {
      expect(MpvPropertyMapper.mapMute(true).value, 'yes');
      expect(MpvPropertyMapper.mapMute(false).value, 'no');
      expect(MpvPropertyMapper.mapMute(true).key, 'mute');
    });
  });
}
