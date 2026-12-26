// SettingsTabAvailability 纯函数单测 — 分区可用性的唯一判定出处.
//
// 覆盖：注入了 videoProcessing 时四个分区都可用；无服务时 video 不可用且其余
// 三个可用；未知名字不可用；只给 settings 不给 videoProcessing 时 video 仍
// 不可用；sections 的顺序与面板分区枚举（general、video、audio、about）一致。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';
import 'package:simple_player_flutter/kernel/services/app_settings_service.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_panel.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/settings_tab_availability.dart';

import '../../../helpers/fake_engine.dart';

void main() {
  setUpAll(() {
    // AppSettingsService 走 KernelLogger（项目惯例）.
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late VideoProcessingService videoProcessing;
  late AppSettingsService settings;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    engine = FakeEngine();
    videoProcessing = VideoProcessingService(engine);
    settings = AppSettingsService(
      engine: engine,
      videoProcessing: videoProcessing,
      store: AppSettingsStore(),
    );
  });

  tearDown(() {
    settings.dispose();
    videoProcessing.dispose();
    engine.dispose();
  });

  group('SettingsTabAvailability', () {
    test('注入了 videoProcessing：四个分区都可用', () {
      final services = SettingsServicesBundle(videoProcessing: videoProcessing);
      for (final section in SettingsTabAvailability.sections) {
        expect(
          SettingsTabAvailability.isAvailable(section, services),
          isTrue,
          reason: '$section 应可用',
        );
      }
    });

    test('无服务时 video 不可用，其余三个可用', () {
      expect(SettingsTabAvailability.isAvailable('video', null), isFalse);
      expect(SettingsTabAvailability.isAvailable('general', null), isTrue);
      expect(SettingsTabAvailability.isAvailable('audio', null), isTrue);
      expect(SettingsTabAvailability.isAvailable('about', null), isTrue);
    });

    test('未知名字不可用', () {
      expect(SettingsTabAvailability.isAvailable('subtitle', null), isFalse);
      expect(
        SettingsTabAvailability.isAvailable(
          'subtitle',
          SettingsServicesBundle(videoProcessing: videoProcessing),
        ),
        isFalse,
      );
    });

    test('只给 settings 不给 videoProcessing 时 video 仍不可用', () {
      final services = SettingsServicesBundle(settings: settings);
      expect(SettingsTabAvailability.isAvailable('video', services), isFalse);
      expect(SettingsTabAvailability.isAvailable('audio', services), isTrue);
    });

    test('sections 的顺序与分区枚举一致', () {
      expect(SettingsTabAvailability.sections, <String>[
        'general',
        'video',
        'audio',
        'about',
      ]);
    });
  });
}
