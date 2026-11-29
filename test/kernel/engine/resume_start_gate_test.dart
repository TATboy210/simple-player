// ResumeStartGate 纯逻辑单测 — 无 libmpv，覆盖 start 属性的生命周期状态机。
//
// 关键约束（见门闩文档）：未到达 start-file 之前的 playback-restart / end-file
// 不得清除起播位置；只有 start-file 之后的 playback-restart 或 end-file 才可清除。

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/engine/resume_start_gate.dart';

void main() {
  group('ResumeStartGate', () {
    test('初始为 idle，不需要清除', () {
      final gate = ResumeStartGate();
      expect(gate.isActive, isFalse);
      expect(gate.consumeSettled(), isFalse);
    });

    test('arm(active: false) 不进入待清除状态', () {
      final gate = ResumeStartGate()..arm(active: false);
      expect(gate.isActive, isFalse);
    });

    test('完整生命周期：arm → start-file → playback-restart 时才清除一次', () {
      final gate = ResumeStartGate()..arm(active: true);
      gate.onStartFile();
      expect(gate.isActive, isTrue);

      expect(gate.consumeSettled(), isTrue, reason: 'seek 落定后须清除');
      expect(gate.isActive, isFalse);
      expect(gate.consumeSettled(), isFalse, reason: '只清除一次');
    });

    test('armed 阶段的旧文件 end-file / playback-restart 不得清除起播位置', () {
      final gate = ResumeStartGate()..arm(active: true);
      // 切换时旧文件的结束事件先于新文件的 start-file 到达
      expect(gate.consumeSettled(), isFalse);
      expect(gate.isActive, isTrue, reason: '仍等待目标文件 start-file');
    });

    test('idle 时到达的 start-file（loadfile append 自动起播）被忽略', () {
      final gate = ResumeStartGate();
      gate.onStartFile();
      expect(gate.isActive, isFalse);
      gate.arm(active: true);
      // 此时 start-file 尚未对应本次装载，arm 后仍处于 armed
      expect(gate.consumeSettled(), isFalse);
    });

    test('装载失败（start-file 后直接 end-file）也会清除残留 start', () {
      final gate = ResumeStartGate()..arm(active: true);
      gate.onStartFile();
      expect(
        gate.consumeSettled(),
        isTrue,
        reason: '无 playback-restart 时 end-file 兜底清除',
      );
      expect(gate.isActive, isFalse);
    });

    test('重新 arm 覆盖未完成的上一次起播位置', () {
      final gate = ResumeStartGate()..arm(active: true);
      gate.onStartFile();
      gate.arm(active: true);
      expect(gate.isActive, isTrue);
      gate.onStartFile();
      expect(gate.consumeSettled(), isTrue);
    });

    test('arm(active: false) 取消已有的待清除状态', () {
      final gate = ResumeStartGate()..arm(active: true);
      gate.onStartFile();
      gate.arm(active: false);
      expect(gate.isActive, isFalse);
      expect(gate.consumeSettled(), isFalse);
    });
  });
}
