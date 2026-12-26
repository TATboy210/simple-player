import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/player/panel_workspace_layout.dart';
import 'package:simple_player_flutter/ui/playlist/playlist_panel.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

void main() {
  test('854 minimum gives center and reserved playlist 280', () {
    final layout = PanelWorkspaceLayout.calculate(const Size(854, 480));
    expect(layout.center.width, 280);
    expect(layout.left.width, 234);
    // 单源对齐锁: 播放列表宽度与工作区右列预留宽出自同一常量,
    // 任一侧改动不再分叉 (W5 双源魔法数消除的结构保证)。
    expect(PlaylistPanel.panelWidth, Tokens.workspaceTaskMinWidth);
    // 数学钉死右列预留: 794 可分配宽 (854 − margin 18×2 − gap 12×2)
    // 减 left/center 二者恰余 280 — 与播放列表槽位精确对齐。
    expect(
      794 - layout.left.width - layout.center.width,
      Tokens.workspaceTaskMinWidth,
    );
  });

  test('center keeps its middle third at wider sizes', () {
    for (final width in [1280.0, 1920.0, 2560.0]) {
      final layout = PanelWorkspaceLayout.calculate(Size(width, 720));
      final distributable = width - 36 - 24;
      // 中列恒为可分配宽的三分之一 (下限 280 之上), 不再吞并右列盈余。
      expect(layout.center.width, closeTo(distributable / 3, 0.001));
      // 左列拿剩余: 可分配宽扣除中列与右列播放列表预留 280。
      expect(layout.left.width, closeTo(distributable * 2 / 3 - 280, 0.001));
      // 不变式: 左 + 中 + 右列预留 280 = 可分配宽, 任一宽度都成立。
      expect(
        layout.left.width + layout.center.width + Tokens.workspaceTaskMinWidth,
        closeTo(distributable, 0.001),
      );
    }
  });

  test(
    'center clamps to the playlist-width floor when a third is too narrow',
    () {
      final layout = PanelWorkspaceLayout.calculate(const Size(870, 720));
      // 810 可分配宽 (870 − margin 18×2 − gap 12×2): 三分之一 270 不足下限 280,
      // 中列触底 280, 左列拿剩余 250, 不变式仍成立。
      expect(layout.center.width, 280);
      expect(layout.left.width, 250);
      expect(layout.left.width + layout.center.width + 280, 810);
    },
  );

  test('narrow and short fallback has nonnegative bounded rectangles', () {
    for (final size in [Size.zero, const Size(20, 10), const Size(300, 100)]) {
      final layout = PanelWorkspaceLayout.calculate(size);
      for (final rect in [layout.left, layout.center]) {
        expect(rect.width, greaterThanOrEqualTo(0));
        expect(rect.height, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(size.width));
        expect(rect.bottom, lessThanOrEqualTo(size.height));
      }
    }
  });
}
