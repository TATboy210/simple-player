/// 视频页的行骨架：旋转、比例、去隔行、硬解行共用；02-06 起的说明行与状态行
/// 也放在本文件。
library;

import 'package:material_ui/material_ui.dart';

import '../../theme/tokens.dart';

/// 设置导航行骨架 — label + 右侧控件 (本地复刻 general 的 _SettingsRow,
/// 因后者为私有类; hover 高亮同 token).
class VideoSettingNavRow extends StatefulWidget {
  const VideoSettingNavRow({
    super.key,
    required this.label,
    required this.child,
    this.onTap,
  });

  final String label;
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<VideoSettingNavRow> createState() => _VideoSettingNavRowState();
}

class _VideoSettingNavRowState extends State<VideoSettingNavRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        onTap: widget.onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: Tokens.durationFast),
          padding: const EdgeInsets.symmetric(
            vertical: 3,
            horizontal: Tokens.spSm,
          ),
          decoration: BoxDecoration(
            color: _hovered ? Tokens.bgHover : Colors.transparent,
            borderRadius: BorderRadius.circular(Tokens.radiusSm),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  widget.label,
                  style: const TextStyle(
                    color: Tokens.textPrimary,
                    fontSize: Tokens.fontCaption,
                  ),
                ),
              ),
              widget.child,
            ],
          ),
        ),
      ),
    );
  }
}
