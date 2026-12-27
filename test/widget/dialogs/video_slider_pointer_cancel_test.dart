import 'dart:ui' show PointerDeviceKind;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:simple_player_flutter/kernel/engine/video_effect_type.dart';
import 'package:simple_player_flutter/kernel/services/video_processing_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/video_settings_content.dart';
import 'package:simple_player_flutter/ui/shared/plain_slider.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

class _RecordingEngine extends FakeEngine {
  final brightness = <double>[];

  @override
  void setVideoEffect(VideoEffectType effect, double value) {
    if (effect == VideoEffectType.brightness) brightness.add(value);
    super.setVideoEffect(effect, value);
  }
}

void main() {
  // 从命中测试派发 PointerCancelEvent，覆盖手势竞技场和真实视频行，
  // 不直接调滑条回调。Windows 的 Esc 是否产生该事件仍需实机确认。
  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    for (final switched in [false, true]) {
      testWidgets('$kind 取消拖动，换片=$switched，仅提交当前片仍有效的末值', (tester) async {
        final engine = _RecordingEngine();
        addTearDown(engine.dispose);
        final video = VideoProcessingService(engine);
        addTearDown(video.dispose);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            localizationsDelegates: l10nDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            home: Scaffold(
              body: SizedBox(
                width: 400,
                height: 330,
                child: VideoSettingsContent(
                  videoProcessing: video,
                  queueRevision: engine.queueRevision,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        final first = find.byType(PlainSlider).first;
        final rect = tester.getRect(first);
        final drag = await tester.startGesture(
          rect.centerLeft + const Offset(1, 0),
          kind: kind,
        );
        await drag.moveTo(rect.center);
        await drag.moveTo(rect.centerRight - const Offset(1, 0));
        await tester.pump(const Duration(milliseconds: 49));
        expect(engine.brightness, [-1.0]);
        expect(tester.widget<PlainSlider>(first).valueListenable!.value, 1.0);
        if (switched) engine.queueRevision.value++;
        await drag.cancel();
        final expected = [-1.0, if (!switched) 1.0];
        expect(engine.brightness, expected);
        expect(video.state.value.brightness, expected.last);
        await tester.pump(const Duration(milliseconds: 150));
        expect(engine.brightness, expected);
        expect(
          tester.widget<PlainSlider>(first).valueListenable!.value,
          expected.last,
        );
      });
    }
  }
}
