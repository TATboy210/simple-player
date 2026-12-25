/// 「音频」分区内容 — 空壳页（音频页保留，所有者 2026-12-25 决定）。
///
/// 字幕延迟与音频延迟功能已整体移除（01-04）：内容区暂无行，分区保持
/// 可达，`rowsFocusNode` / `scrollController` 两个行焦点挂点原样保留，
/// 供后续内容回填时复用面板接线。
///
/// 键盘契约（与 General 同模式的面板接线保持不变）：内容层 Focus 挂
/// [rowsFocusNode] — ↑↓/Enter/Space 返回 handled（无行可动的 no-op，
/// 内容层继续吞键、焦点不漏回面板层）；其余键 ignored（← 冒泡面板
/// 返回 tag 层）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../theme/tokens.dart';

/// 「音频」分区内容 — 空壳页（无内容行）。
class AudioSettingsContent extends StatelessWidget {
  const AudioSettingsContent({
    super.key,
    this.rowsFocusNode,
    this.scrollController,
  });

  /// 由当前设置 route 拥有，不跨 route 共享附着。
  final ScrollController? scrollController;

  /// 行导航焦点节点 — 面板注入（↑↓/Enter 消费者）；null 时不挂键盘
  /// 导航（直 pump 测试退路）.
  final FocusNode? rowsFocusNode;

  /// 纵轴按键 — 空页 no-op：↑↓/Enter/Space 返回 handled（内容层继续
  /// 吞键、焦点不漏回面板层）；其余键 ignored（← 冒泡给面板返回 tag 层）.
  KeyEventResult _handleRowsKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter ||
        key == LogicalKeyboardKey.space) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: rowsFocusNode,
      onKeyEvent: _handleRowsKeyEvent,
      child: Padding(
        padding: const EdgeInsets.all(Tokens.spLg),
        child: SingleChildScrollView(
          controller: scrollController,
          child: const Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [],
          ),
        ),
      ),
    );
  }
}
