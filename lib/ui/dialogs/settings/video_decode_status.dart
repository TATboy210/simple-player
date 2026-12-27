import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import 'video_setting_nav_row.dart';

/// 只展示当前解码器。偏好决定是否说明回退，不推断实际使用的解码器。
class HwdecActualStatus extends StatelessWidget {
  const HwdecActualStatus({
    super.key,
    required this.preferred,
    required this.current,
    required this.videoPresent,
  });

  final ValueListenable<bool> preferred;
  final ValueListenable<String?> current;
  final ValueListenable<bool> videoPresent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([preferred, current, videoPresent]),
    builder: (context, _) {
      final l10n = AppLocalizations.of(context);
      final decoder = current.value;
      final name = switch (decoder) {
        null when videoPresent.value => l10n.unknown,
        null => l10n.decodeStatusNone,
        'no' => l10n.hwdecSoftware,
        _ => decoder,
      };
      return _StatusNote(
        status: l10n.hwdecActual(name),
        hint: preferred.value && decoder == 'no'
            ? l10n.hwdecFallbackHint
            : null,
      );
    },
  );
}

/// 去隔行开关只表达偏好，滤镜生效与否以当前视频的回流为准。
class DeinterlaceActualStatus extends StatelessWidget {
  const DeinterlaceActualStatus({
    super.key,
    required this.preferred,
    required this.active,
    required this.videoPresent,
  });

  final ValueListenable<bool> preferred;
  final ValueListenable<bool?> active;
  final ValueListenable<bool> videoPresent;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([preferred, active, videoPresent]),
    builder: (context, _) {
      final l10n = AppLocalizations.of(context);
      final value = active.value;
      final state = switch (value) {
        null when videoPresent.value => l10n.unknown,
        null => l10n.decodeStatusNone,
        true => l10n.deinterlaceActiveWord,
        false => l10n.deinterlaceInactiveWord,
      };
      return _StatusNote(
        status: l10n.deinterlaceStatus(state),
        hint: preferred.value && value == false
            ? l10n.deinterlaceMismatchHint
            : null,
      );
    },
  );
}

/// 每个开关的状态和提示共用一个实时语义节点，避免分两次播报。
class _StatusNote extends StatelessWidget {
  const _StatusNote({required this.status, required this.hint});

  final String status;
  final String? hint;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    liveRegion: true,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        VideoSettingNote(text: status),
        if (hint case final text?) VideoSettingNote(text: text),
      ],
    ),
  );
}
