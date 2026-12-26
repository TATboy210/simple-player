import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/l10n/app_localizations_zh.dart';

void main() {
  group('AppLocalizations', () {
    test('中文区分未验证的比例、解码方式与去隔行实际状态', () {
      final AppLocalizations l10n = AppLocalizationsZh();
      expect(l10n.aspectFillUnverified, '拉伸与裁剪填充尚未在实机验证，暂不可用。');
      expect(l10n.aspectModeUnverified('拉伸'), '拉伸（未验证）');
      expect(l10n.hwdecActual('软件解码'), '实际解码：软件解码');
      expect(l10n.hwdecSoftware, '软件解码');
      expect(l10n.decodeStatusNone, '暂无视频');
      expect(l10n.hwdecFallbackHint, '已开启硬件解码，但当前视频使用软件解码。');
      expect(l10n.deinterlaceStatus('生效中'), '去隔行：生效中');
      expect(l10n.deinterlaceActiveWord, '生效中');
      expect(l10n.deinterlaceInactiveWord, '未生效');
      expect(l10n.deinterlaceMismatchHint, '去隔行已开启，但当前未生效。');
    });
  });
}
