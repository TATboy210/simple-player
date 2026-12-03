// ignore_for_file: avoid-dynamic
import 'package:flutter_test/flutter_test.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:simple_player_flutter/features/player/drop_target_adapters.dart';

/// NativeapiDropTargetSession 事件注入单测 — 12-nativeapi-capabilities 12-01
/// Task 1（TDD）。na.DropTarget*Event 为纯 Dart const 类，构造零 native 依赖；
/// forTest 会话（borrowed(0) 空目标 + 无真实监听）使 dispose 全程零 native
/// 调用，测试完全密封。
///
/// 事件→过滤→回调接线（handleEvent）是生产 addListener lambda 的同一函数
/// ——seam 级测试驱动，真手 explorer 拖放归 12-03 UAT（合成注入拖放死路
/// 历史纪律）。
void main() {
  // ── const 事件构造辅助（windowId/position 不消费，任意定值） ──

  na.DropTargetEnteredEvent entered() => const na.DropTargetEnteredEvent(
    windowId: 7,
    position: na.Point(x: 1, y: 2),
  );

  na.DropTargetMovedEvent moved() => const na.DropTargetMovedEvent(
    windowId: 7,
    position: na.Point(x: 3, y: 4),
  );

  na.DropTargetExitedEvent exited() => const na.DropTargetExitedEvent(
    windowId: 7,
    position: na.Point(x: 5, y: 6),
  );

  na.DropTargetDroppedEvent dropped(List<String> filePaths) =>
      na.DropTargetDroppedEvent(
        windowId: 7,
        position: const na.Point(x: 7, y: 8),
        filePaths: filePaths,
        text: null,
      );

  group('NativeapiDropTargetSession.handleEvent（事件注入 seam）', () {
    late List<bool> hover;
    late List<List<String>> droppedCalls;
    late NativeapiDropTargetSession session;

    setUp(() {
      hover = [];
      droppedCalls = [];
      session = NativeapiDropTargetSession.forTest(
        onHoverChanged: hover.add,
        onFilesDropped: droppedCalls.add,
      );
    });

    test('Test 1: Dropped(白名单 .mp4) → onFilesDropped 收到该路径；'
        'Entered→Dropped hover 序列正确', () {
      session.handleEvent(entered());
      session.handleEvent(dropped(['C:/videos/a.mp4']));

      // 白名单路径透传（PathValidator.validate == null 过滤在适配器内完成）
      expect(droppedCalls, [
        ['C:/videos/a.mp4'],
      ]);
      // Entered → true；Dropped → 复位 false（drop 即离场 hover 复位——
      // 0.9 回退时代同语义，12-03 退役后此为唯一路径）
      expect(hover, [true, false]);
    });

    test('Test 2: 混合白名单/非白名单 → 只透传白名单子集；全非白名单 → 不回调', () {
      session.handleEvent(
        dropped(['C:/videos/a.mp4', 'C:/notes/readme.txt', 'C:/videos/b.mkv']),
      );
      // 白名单子集（.txt 被拒），顺序保持
      expect(droppedCalls, [
        ['C:/videos/a.mp4', 'C:/videos/b.mkv'],
      ]);

      // 全非白名单 → 不回调（T-12-01：非白名单路径不透传不播不报错卡）
      session.handleEvent(dropped(['C:/notes/readme.txt', 'C:/tools/app.exe']));
      expect(droppedCalls, hasLength(1));
    });

    test('Test 3: Entered/Moved/Exited → hover 语义 true/true/false；'
        'Moved 幂等不产生重复回调（防抖）', () {
      session.handleEvent(entered());
      expect(hover, [true]);

      // Moved 语义仍 hover=true，但已 hover → 幂等门吞掉重复回调
      session.handleEvent(moved());
      expect(hover, [true]);

      session.handleEvent(exited());
      expect(hover, [true, false]);
    });

    test('Test 4: 空 filePaths 的 Dropped → 不回调 onFilesDropped', () {
      session.handleEvent(dropped([]));
      expect(droppedCalls, isEmpty);
    });
  });

  group('NativeapiDropTargetAdapter.filterValidPaths（白名单单一校验门）', () {
    test('白名单子集过滤：顺序保持、全部通过/全部拒绝/空表', () {
      expect(
        NativeapiDropTargetAdapter.filterValidPaths([
          'C:/a.mp4',
          'C:/b.txt',
          'C:/c.mkv',
        ]),
        ['C:/a.mp4', 'C:/c.mkv'],
      );
      expect(
        NativeapiDropTargetAdapter.filterValidPaths(['C:/x.exe']),
        isEmpty,
      );
      expect(NativeapiDropTargetAdapter.filterValidPaths([]), isEmpty);
    });
  });
}
