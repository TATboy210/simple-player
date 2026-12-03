// ignore_for_file: avoid-dynamic
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/features/player/taskbar_progress_controller.dart';
import 'package:simple_player_flutter/kernel/engine/engine_state.dart';
import 'package:simple_player_flutter/kernel/window_bridge/port/native_window.dart';

/// TaskbarProgressController 映射单测 — 12-nativeapi-capabilities 12-02
/// Task 3（TDD）。播放进度 → 任务栏进度命令映射（D-02 仅进度族）：
/// Phase 9 F4 整 % 分频纪律（同一 % 内多次 tick 零额外调用）+ 状态跃迁
/// 幂等 + duration<=0 防除零（T-12-05）+ clamp。零 native 依赖（Value-
/// Listenable 测试态驱动 + sink 记录面）。
void main() {
  late ValueNotifier<int> positionMs;
  late ValueNotifier<int> durationMs;
  late ValueNotifier<MediaState> mediaState;
  late List<({WindowTaskbarProgress state, double? value})> records;
  late TaskbarProgressController controller;

  setUp(() {
    positionMs = ValueNotifier<int>(0);
    durationMs = ValueNotifier<int>(1000);
    mediaState = ValueNotifier<MediaState>(MediaState.idle);
    records = <({WindowTaskbarProgress state, double? value})>[];
    controller = TaskbarProgressController(
      positionMs: positionMs,
      durationMs: durationMs,
      mediaState: mediaState,
      sink:
          ({
            required WindowTaskbarProgress state,
            double? value,
          }) => records.add((state: state, value: value)),
    );
  });

  tearDown(() {
    controller.dispose();
    positionMs.dispose();
    durationMs.dispose();
    mediaState.dispose();
  });

  group('TaskbarProgressController（播放进度 → 任务栏映射）', () {
    test('Test 1: 播放中 → normal + value=position/duration；整数 % 分频'
        '（同一 % 内多次 tick 零额外调用）', () {
      // idle → 零调用（初值快照不产生任务栏噪音）
      expect(records, isEmpty);

      mediaState.value = MediaState.playing;
      // 跃迁：setProgressState(normal) 一次 + 首个 %（0%）值一次
      expect(records, hasLength(2));
      expect(records[0].state, WindowTaskbarProgress.normal);
      expect(records[0].value, isNull);
      expect(records[1], (state: WindowTaskbarProgress.normal, value: 0.0));

      // 同一整数 % 内多次 tick（0.5%、0.9%）→ 零额外调用（F4 分频纪律）
      positionMs.value = 5;
      positionMs.value = 9;
      expect(records, hasLength(2));

      // 1% → 恰一次 setProgressValue
      positionMs.value = 10;
      expect(records, hasLength(3));
      expect(records.last, (state: WindowTaskbarProgress.normal, value: 0.01));

      // 50% → 恰一次
      positionMs.value = 500;
      expect(records, hasLength(4));
      expect(records.last, (state: WindowTaskbarProgress.normal, value: 0.5));
    });

    test('Test 2: 暂停 → setProgressState(paused) 一次（重复暂停幂等）；'
        '恢复 → normal', () {
      mediaState.value = MediaState.playing;
      positionMs.value = 500;
      final normalCalls = records.length;

      mediaState.value = MediaState.paused;
      // 跃迁：paused 状态一次 + 当前 % 值一次（暂停态任务栏保留进度值）
      expect(records, hasLength(normalCalls + 2));
      expect(records[normalCalls].state, WindowTaskbarProgress.paused);
      expect(records[normalCalls].value, isNull);
      final pausedCalls = records.length;

      // 重复暂停 → 幂等零新增（状态跃迁门 + ValueNotifier 同值不通知）
      mediaState.value = MediaState.paused;
      expect(records, hasLength(pausedCalls));

      // 恢复 → normal 状态一次 + 值一次
      mediaState.value = MediaState.playing;
      expect(records, hasLength(pausedCalls + 2));
      expect(
        records[pausedCalls].state,
        WindowTaskbarProgress.normal,
      );
    });

    test('Test 3: 播完/关闭 → setProgressState(none) 一次后不再发任何调用', () {
      mediaState.value = MediaState.playing;
      positionMs.value = 500;
      records.clear();

      mediaState.value = MediaState.completed;
      expect(records, [
        (state: WindowTaskbarProgress.none, value: null),
      ], reason: 'none 态恰一次（不留脏进度）');

      // none 态下 position/duration 继续 tick → 零额外调用
      positionMs.value = 600;
      durationMs.value = 2000;
      positionMs.value = 700;
      expect(records, hasLength(1));
    });

    test('Test 4: duration 未知/为 0 → 不发 value（防除零）仅状态', () {
      durationMs.value = 0;
      mediaState.value = MediaState.playing;

      expect(records, hasLength(1));
      expect(records.single, (
        state: WindowTaskbarProgress.normal,
        value: null,
      ), reason: 'duration<=0 只发状态命令，value 永不发（防除零/负值进 FFI）');

      // duration 到值后恢复 value 发送（当前 position=0 → 首发 0.0 一次）
      durationMs.value = 2000;
      expect(records, hasLength(2));
      expect(records.last.value, 0.0);

      positionMs.value = 500;
      expect(records, hasLength(3));
      expect(records.last.value, 0.25);
    });

    test('Test 5: clamp — position 越界（> duration / 负值）→ value 钳到 '
        '[0.0, 1.0]（T-12-05 mitigation）', () {
      mediaState.value = MediaState.playing;
      records.clear();

      positionMs.value = 1500; // 150% → clamp 1.0
      expect(records, hasLength(1));
      expect(records.single.value, 1.0);

      positionMs.value = -100; // 负值 → clamp 0.0（pct 100 → 0 跃变必发）
      expect(records, hasLength(2));
      expect(records.last.value, 0.0, reason: '负值钳 0.0（新 % 格 −10≠100 触发）');
    });

    test('Test 6: dispose → 后续 tick 零调用（监听摘除）', () {
      mediaState.value = MediaState.playing;
      records.clear();
      controller.dispose();

      positionMs.value = 500;
      mediaState.value = MediaState.paused;
      expect(records, isEmpty);
    });
  });
}
