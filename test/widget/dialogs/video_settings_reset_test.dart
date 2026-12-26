// 视频页复位与失效锁 — 02-06（VID-03 / VID-02）。
//
// 装配照 video_settings_content_test.dart：SharedPreferences 桩、FakeEngine、
// VideoProcessingService、AppSettingsService、l10nDelegates；等待一律用定时
// pump，不 pumpAndSettle。
//
// 本文件按计划分三次长出来：Task 1 只放七个新文案的 getter 锁；Task 2 加单项
// 与整组复位、抢占待发值、读屏状态词；Task 3 加换片失效、切页与卸载提交。
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show Locale;
import 'package:simple_player_flutter/l10n/app_localizations.dart';

void main() {
  group('video reset strings', () {
    test(
      'the seven reset and state getters exist with the Chinese wording',
      () {
        // 八个语言都要有这七个 getter（模板缺键时生成物编译失败即红）。
        for (final code in const [
          'en',
          'es',
          'fr',
          'ja',
          'ko',
          'ms',
          'vi',
          'zh',
        ]) {
          final each = lookupAppLocalizations(Locale(code));
          expect(each.resetVideoField('x'), isNotEmpty, reason: code);
          expect(each.resetAllVideoSemantics, isNotEmpty, reason: code);
          expect(each.resetVideoNote, isNotEmpty, reason: code);
          expect(each.videoValueNeutral, isNotEmpty, reason: code);
          expect(each.videoValueAbove, isNotEmpty, reason: code);
          expect(each.videoValueBelow, isNotEmpty, reason: code);
          expect(each.videoValueSemantic('+37', 'x'), isNotEmpty, reason: code);
        }

        final l10n = lookupAppLocalizations(const Locale('zh'));
        expect(l10n.resetVideoField('亮度'), '重置亮度');
        expect(l10n.resetAllVideoSemantics, '重置亮度、对比度、饱和度、色相、旋转、比例与去隔行');
        expect(l10n.resetVideoNote, '重置画面不会更改硬件解码。');
        expect(l10n.videoValueNeutral, '中性');
        expect(l10n.videoValueAbove, '高于中性');
        expect(l10n.videoValueBelow, '低于中性');
        expect(l10n.videoValueSemantic('+37', '高于中性'), '+37，高于中性');
      },
    );
  });
}
