import 'package:fake_async/fake_async.dart';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/mode_controller.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_mode.dart';

import '../../../helpers/fake_native_window.dart';

/// 窗口模式控制（契约 4）的行为锁定：
/// 「意图立即提交，原生状态在下一几何边沿现查校准」。
void main() {
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeNativeWindow window;
  late ModeController controller;

  setUp(() {
    window = FakeNativeWindow();
    controller = ModeController(
      mode: ValueNotifier(WindowMode.windowed),
      window: () => window,
    );
  });

  group('ModeController.setMode', () {
    test('windowed → maximize：意图提交 + 原生命令下发', () async {
      await controller.setMode(WindowMode.maximized);
      expect(controller.mode.value, WindowMode.maximized);
      expect(window.calls, contains('maximize'));
      expect(window.isMaximized, isTrue);
    });

    test('同模式重复提交是 no-op — 不重复下发原生命令', () async {
      await controller.setMode(WindowMode.windowed);
      expect(window.calls, isEmpty);
    });

    test('fullscreen：意图先置 + 模式先写，再执行原生全屏（同步落定）', () async {
      await controller.setMode(WindowMode.fullscreen);
      expect(controller.fullscreenIntent, isTrue);
      expect(controller.mode.value, WindowMode.fullscreen);
      // 契约：DWM 框架抑制先于原生全屏（见下方专门用例）。
      expect(window.calls, ['frameSuppressed=true', 'fullScreen=true']);
      expect(window.isFullScreen, isTrue);
    });

    test('fullscreen 中重复进入全屏是 no-op', () async {
      await controller.setMode(WindowMode.fullscreen);
      window.calls.clear();
      await controller.setMode(WindowMode.fullscreen);
      expect(window.calls, isEmpty);
    });

    test('退出全屏到 windowed：先写意图 false，再关原生全屏', () async {
      await controller.setMode(WindowMode.fullscreen);
      window.calls.clear();
      await controller.setMode(WindowMode.windowed);
      expect(controller.fullscreenIntent, isFalse);
      expect(controller.mode.value, WindowMode.windowed);
      // 契约：原生全屏还原后才恢复 DWM 框架（见下方专门用例）。
      expect(window.calls, ['fullScreen=false', 'frameSuppressed=false']);
    });

    test('退出全屏到 windowed 但宿主实际是最大化 — 落回 maximized', () async {
      await controller.setMode(WindowMode.fullscreen);
      // 原生在进入前是最大化：退出全屏后宿主恢复最大化形态。
      window.maximized = true;
      await controller.setMode(WindowMode.windowed);
      expect(controller.mode.value, WindowMode.maximized);
    });

    // 全屏边缘缝隙根因：DWM 在全屏窗口四边画的非客户边框线（2026-11-27 实测）。
    // 抑制必须先于原生全屏（否则进入瞬间仍露出边框），恢复必须后于退出全屏。
    test('fullscreen 进入：先抑制 DWM 框架，再执行原生全屏', () async {
      await controller.setMode(WindowMode.fullscreen);
      expect(window.calls, ['frameSuppressed=true', 'fullScreen=true']);
    });

    test('fullscreen 退出：原生全屏还原后再恢复 DWM 框架', () async {
      await controller.setMode(WindowMode.fullscreen);
      window.calls.clear();
      await controller.setMode(WindowMode.windowed);
      expect(window.calls.first, 'fullScreen=false');
      expect(window.calls, contains('frameSuppressed=false'));
      expect(
        window.calls.indexOf('frameSuppressed=false'),
        greaterThan(window.calls.indexOf('fullScreen=false')),
      );
    });

    test('fullscreen 中重复进入不重复抑制', () async {
      await controller.setMode(WindowMode.fullscreen);
      window.calls.clear();
      await controller.setMode(WindowMode.fullscreen);
      expect(window.calls, isEmpty);
    });

    test('maximize → unmaximize：命令即返，模式意图值立即更新', () async {
      await controller.setMode(WindowMode.maximized);
      window.calls.clear();
      await controller.setMode(WindowMode.windowed);
      expect(controller.mode.value, WindowMode.windowed);
      expect(window.calls, ['unmaximize']);
    });

    test('窗口未绑定（init 前降级）— setMode 静默无效，不抛', () async {
      final detached = ModeController(
        mode: ValueNotifier(WindowMode.windowed),
        window: () => null,
      );
      await detached.setMode(WindowMode.maximized);
      expect(detached.mode.value, WindowMode.windowed);
      expect(detached.fullscreenIntent, isFalse);
    });
  });

  group('ModeController.setMode 全屏意图残留兜底（FS-01④）', () {
    // 异常落定路径：全屏中崩溃/直接关窗后，校准回写把 mode notifier 写回
    // windowed，但 :50 置位的全屏意图未走正常退出清抑制路径 — 残留的
    // suppressed=true 会让后续窗口化形态缺 DWM 边框。windowed 路径兜底
    // 恢复（调查报告 §7.4 生命周期兜底口径）。
    test('全屏意图残留进入 windowed — 兜底恢复 suppressed=false', () async {
      await controller.setMode(WindowMode.fullscreen);
      // 异常落定：抑制已发出（意图残留），模式被直接写回 windowed。
      controller.mode.value = WindowMode.windowed;
      await controller.setMode(WindowMode.windowed);
      expect(window.calls.last, 'frameSuppressed=false');
    });

    test('全屏意图残留时 windowed→maximized — 兜底恢复先于 maximize 下发', () async {
      await controller.setMode(WindowMode.fullscreen);
      controller.mode.value = WindowMode.windowed;
      window.calls.clear();
      await controller.setMode(WindowMode.maximized);
      expect(window.calls, contains('frameSuppressed=false'));
      expect(
        window.calls.indexOf('frameSuppressed=false'),
        lessThan(window.calls.indexOf('maximize')),
      );
    });

    test('无残留时 windowed→windowed 早退不发任何端口调用', () async {
      await controller.setMode(WindowMode.windowed);
      expect(window.calls, isEmpty);
    });
  });

  group('ModeController.syncFromNative（几何边沿现查校准）', () {
    test('引擎指标说最大化 → 校准为 maximized', () {
      window.completeMaximize();
      controller.syncFromNative(revealed: true);
      expect(controller.mode.value, WindowMode.maximized);
    });

    test('引擎指标说 windowed → 校准为 windowed', () async {
      await controller.setMode(WindowMode.maximized);
      window.completeUnmaximize();
      controller.syncFromNative(revealed: true);
      expect(controller.mode.value, WindowMode.windowed);
    });

    test('外部改动（Win+↑/Snap）在下一个几何边沿被校准', () async {
      // 用户经系统快捷键最大化 — Dart 侧只有模式意图是 windowed。
      expect(controller.mode.value, WindowMode.windowed);
      window.completeMaximize(); // 原生形态已变，无命令发出
      expect(window.calls, isNot(contains('maximize')));
      controller.syncFromNative(revealed: true);
      expect(controller.mode.value, WindowMode.maximized);
    });

    test('全屏意图期间校准让位 — 原生中间态不把 fullscreen 冲成 windowed', () async {
      await controller.setMode(WindowMode.fullscreen);
      // 全屏的原生形态不是最大化：现查 isMaximized=false，但意图让位。
      window.maximized = false;
      controller.syncFromNative(revealed: true);
      expect(controller.mode.value, WindowMode.fullscreen);
      expect(controller.fullscreenIntent, isTrue);
    });

    test('reveal 前不校准（隐藏态几何恢复引发的边沿）', () {
      window.completeMaximize();
      controller.syncFromNative(revealed: false);
      expect(controller.mode.value, WindowMode.windowed);
    });

    test('窗口未绑定 — 静默返回', () {
      final detached = ModeController(
        mode: ValueNotifier(WindowMode.windowed),
        window: () => null,
      );
      detached.syncFromNative(revealed: true);
      expect(detached.mode.value, WindowMode.windowed);
    });
  });

  group('ModeController.syncFromNative 校准节流（D2 冷却窗）', () {
    test('突发合并：连续 tick < 冷却窗读仅首沿 1 次；尾沿补读 + 新窗首沿再读', () {
      fakeAsync((async) {
        final controller = ModeController(
          mode: ValueNotifier(WindowMode.windowed),
          window: () => window,
        );
        window.completeMaximize();
        controller.syncFromNative(revealed: true); // 首沿即读
        expect(window.maximizedReads, 1);
        expect(controller.mode.value, WindowMode.maximized);
        for (var i = 0; i < 40; i++) {
          async.elapse(const Duration(milliseconds: 2)); // 40×2ms=80ms < 120ms
          controller.syncFromNative(revealed: true); // 冷却内置脏
        }
        expect(window.maximizedReads, 1); // 突发期零额外读
        async.elapse(const Duration(milliseconds: 120)); // 尾沿：脏 → 补读
        expect(window.maximizedReads, 2);
        controller.syncFromNative(revealed: true); // 新冷却窗首沿
        expect(window.maximizedReads, 3);
      });
    });

    test('外部模式改动落在冷却窗内（Win+↑）— 尾沿补读收敛，限频率不限边沿', () {
      fakeAsync((async) {
        final controller = ModeController(
          mode: ValueNotifier(WindowMode.windowed),
          window: () => window,
        );
        controller.syncFromNative(revealed: true); // 首沿（windowed）
        expect(window.maximizedReads, 1);
        controller.syncFromNative(revealed: true); // 冷却内 tick → 置脏
        window.completeMaximize(); // Win+↑：原生翻转，无新 tick
        async.elapse(const Duration(milliseconds: 120)); // 尾沿补读
        expect(controller.mode.value, WindowMode.maximized);
        expect(window.maximizedReads, 2);
      });
    });

    test('冷却置脏 120ms 内进全屏 — 尾沿到期不读 FFI 且不冲掉 fullscreen', () {
      fakeAsync((async) {
        final controller = ModeController(
          mode: ValueNotifier(WindowMode.windowed),
          window: () => window,
        );
        controller.syncFromNative(revealed: true); // 首沿（windowed）读 1 次
        expect(window.maximizedReads, 1);
        window.completeUnmaximize();
        controller.syncFromNative(revealed: true); // 冷却内置脏（几何边沿）
        expect(window.maximizedReads, 1);
        async.elapse(const Duration(milliseconds: 60)); // 冷却窗尚未到期
        // 置脏窗内进全屏（F 键路径）：意图先置、mode=fullscreen。
        controller.setMode(WindowMode.fullscreen);
        expect(controller.fullscreenIntent, isTrue);
        expect(controller.mode.value, WindowMode.fullscreen);
        async.elapse(const Duration(milliseconds: 120)); // 尾沿到期
        // 契约 4 尾沿补全：尾沿回调不得绕过入口守卫读 isMaximized，
        // 更不得把 fullscreen 冲回 windowed（标题栏弹出 + 意图残留）。
        expect(window.maximizedReads, 1, reason: '尾沿回调不得读 isMaximized');
        expect(
          controller.mode.value,
          WindowMode.fullscreen,
          reason: '尾沿校准不得把 fullscreen 冲回 windowed',
        );
        expect(
          controller.fullscreenIntent,
          isTrue,
          reason: '校准让位 = 整体让位 — 尾沿不得触碰意图/模式',
        );
      });
    });

    test('全屏意图/全屏中早退 — 不读不耗冷却窗；退出后首个边沿立即校准', () {
      fakeAsync((async) {
        final controller = ModeController(
          mode: ValueNotifier(WindowMode.windowed),
          window: () => window,
        );
        controller.syncFromNative(revealed: true); // 首沿（windowed，启动冷却）
        final readsAfterFirst = window.maximizedReads;
        // 全屏态：早退发生在节流簿记之前 — 不读、不置脏、不耗窗
        controller.mode.value = WindowMode.fullscreen;
        controller.syncFromNative(revealed: true);
        expect(window.maximizedReads, readsAfterFirst);
        async.elapse(const Duration(milliseconds: 120)); // 首沿冷却尾沿：无脏 → 无读
        expect(window.maximizedReads, readsAfterFirst);
        // 退出全屏后，Win+↑ 的首个几何边沿立即校准（无遗留冷却延迟）
        controller.mode.value = WindowMode.windowed;
        window.completeMaximize();
        controller.syncFromNative(revealed: true);
        expect(controller.mode.value, WindowMode.maximized);
        expect(window.maximizedReads, readsAfterFirst + 1);
      });
    });

    test('window null / 未亮窗早退 — 零读', () {
      fakeAsync((async) {
        final detached = ModeController(
          mode: ValueNotifier(WindowMode.windowed),
          window: () => null,
        );
        detached.syncFromNative(revealed: true);
        controller.syncFromNative(revealed: false);
        expect(window.maximizedReads, 0);
      });
    });

    test('dispose 取消冷却 Timer — 无悬空补读回调', () {
      fakeAsync((async) {
        final controller = ModeController(
          mode: ValueNotifier(WindowMode.windowed),
          window: () => window,
        );
        controller.syncFromNative(revealed: true); // 首沿读 + 启动冷却
        expect(window.maximizedReads, 1);
        controller.dispose();
        async.elapse(const Duration(milliseconds: 120));
        expect(window.maximizedReads, 1); // Timer 已取消，无尾沿补读
      });
    });
  });

  group('ModeController.setMode 五时刻通知（G6 seam）', () {
    // 通知序 = 既有语句序的邻位镜像（intent/uiSwap/suppress/snap/calibrate）。
    // 既有契约 4 用例零修改全绿 = 零重排的机器证明；本组锁定通知自身的
    // (moment, target) 序列口径（07-01-PLAN Task 2 behavior 节）。
    late List<(String, WindowMode)> moments;
    late ModeController controller;

    setUp(() {
      moments = <(String, WindowMode)>[];
      controller = ModeController(
        mode: ValueNotifier(WindowMode.windowed),
        window: () => window,
        onTransitionMoment: (moment, target) => moments.add((moment, target)),
      );
    });

    test(
      '全屏进：intent → suppress → snap → uiSwap，target 恒 fullscreen（F14 新序）',
      () async {
        await controller.setMode(WindowMode.fullscreen);

        expect(moments, <(String, WindowMode)>[
          (ModeController.momentIntent, WindowMode.fullscreen),
          (ModeController.momentSuppress, WindowMode.fullscreen),
          (ModeController.momentSnap, WindowMode.fullscreen),
          (ModeController.momentUiSwap, WindowMode.fullscreen),
        ]);
      },
    );

    test('全屏出（宿主非最大化）：snap → suppress → uiSwap，无 calibrate（F15 新序）', () async {
      await controller.setMode(WindowMode.fullscreen);
      moments.clear();
      window.maximized = false;

      await controller.setMode(WindowMode.windowed);

      expect(moments, <(String, WindowMode)>[
        (ModeController.momentSnap, WindowMode.windowed),
        (ModeController.momentSuppress, WindowMode.windowed),
        (ModeController.momentUiSwap, WindowMode.windowed),
      ]);
    });

    test(
      '全屏出落回最大化：snap → suppress → uiSwap → calibrate（target=maximized，F15 新序）',
      () async {
        await controller.setMode(WindowMode.fullscreen);
        moments.clear();
        // 原生在进入前是最大化：退出全屏后宿主恢复最大化形态（校准回写）。
        window.maximized = true;

        await controller.setMode(WindowMode.windowed);

        expect(moments, <(String, WindowMode)>[
          (ModeController.momentSnap, WindowMode.windowed),
          (ModeController.momentSuppress, WindowMode.windowed),
          (ModeController.momentUiSwap, WindowMode.windowed),
          (ModeController.momentCalibrate, WindowMode.maximized),
        ]);
      },
    );

    test('windowed → maximize：uiSwap + snap（原生命令下发时刻）', () async {
      await controller.setMode(WindowMode.maximized);

      expect(moments, <(String, WindowMode)>[
        (ModeController.momentUiSwap, WindowMode.maximized),
        (ModeController.momentSnap, WindowMode.maximized),
      ]);
    });

    test(
      'maximize → unmaximize（restore）：uiSwap + snap，无 suppress 无 calibrate',
      () async {
        await controller.setMode(WindowMode.maximized);
        moments.clear();

        await controller.setMode(WindowMode.windowed);

        expect(moments, <(String, WindowMode)>[
          (ModeController.momentUiSwap, WindowMode.windowed),
          (ModeController.momentSnap, WindowMode.windowed),
        ]);
      },
    );

    test('无残留早退与 fullscreen 中重复进入 — 零通知', () async {
      await controller.setMode(WindowMode.windowed); // 同模式早退
      await controller.setMode(WindowMode.fullscreen);
      moments.clear();
      await controller.setMode(WindowMode.fullscreen); // 全屏中重复进入早退

      expect(moments, isEmpty);
    });

    test('seam=null 默认构造 — 零开销直通，行为与既有测试完全一致', () async {
      final silent = ModeController(
        mode: ValueNotifier(WindowMode.windowed),
        window: () => window, // 未接 seam（现网构造点形态）
      );

      await silent.setMode(WindowMode.fullscreen);
      expect(silent.mode.value, WindowMode.fullscreen);
      await silent.setMode(WindowMode.windowed);
      expect(silent.mode.value, WindowMode.windowed);
    });

    test('syncFromNative 现查校准 — calibrate 通知 target 随 isMaximized', () {
      window.completeMaximize();
      controller.syncFromNative(revealed: true); // 冷却新窗首沿即读
      expect(moments, <(String, WindowMode)>[
        (ModeController.momentCalibrate, WindowMode.maximized),
      ]);

      moments.clear();
      controller.dispose(); // 撤冷却 Timer — 第二次调用走新窗首沿语义
      window.completeUnmaximize();
      controller.syncFromNative(revealed: true);
      expect(moments, <(String, WindowMode)>[
        (ModeController.momentCalibrate, WindowMode.windowed),
      ]);
    });
  });

  group('ModeController.setMode 进入序重组（F14 swap-after-snap）', () {
    // F14（FE-TRANS-01 进入侧）：mode 提交（UI 壳换出）移到几何 snap 之后
    // ——消除「全屏 UI 渲染在窗口化几何上」帧族（FE-BASELINE D 维 enter
    // uiSwapToSnap median 215000us 病灶窗）。意图先落（契约 4 校准让位锚）
    // 与「suppress 先于 isFullScreen」（防边框帧）两条 v1.0 实证成果在
    // 重组后保持原相对序；退出侧与 maximize/unmaximize 路径不属本组。
    test('swap-after-snap 交错标记序：suppress → fullScreen → modeListener（UI 壳提交严格后于几何 snap）', () async {
      final mode = ValueNotifier(WindowMode.windowed);
      // mode 监听器把提交标记追加进 window.calls 同一张流水——三方
      // （DWM 抑制 / 原生全屏 / mode 提交）在单一列表里交错定序。
      mode.addListener(
        () => window.calls.add('modeListener(${mode.value.name})'),
      );
      final controller = ModeController(mode: mode, window: () => window);

      await controller.setMode(WindowMode.fullscreen);

      expect(window.calls, <String>[
        'frameSuppressed=true',
        'fullScreen=true',
        'modeListener(fullscreen)',
      ]);
      // 保序契约（与交错序等价的位置断言）：suppress 先于 isFullScreen
      // （防边框帧取舍不变），mode 提交殿后（swap-after-snap）。
      expect(
        window.calls.indexOf('frameSuppressed=true'),
        lessThan(window.calls.indexOf('fullScreen=true')),
      );
      expect(
        window.calls.indexOf('fullScreen=true'),
        lessThan(window.calls.indexOf('modeListener(fullscreen)')),
      );
    });

    test('意图置位先于一切原生命令 — 首个原生命令观察点意图已为 true', () async {
      late final ModeController controller;
      final probe = _IntentProbeWindow(() => controller.fullscreenIntent);
      controller = ModeController(
        mode: ValueNotifier(WindowMode.windowed),
        window: () => probe,
      );

      await controller.setMode(WindowMode.fullscreen);

      expect(
        probe.intentAtFirstNativeCommand,
        isTrue,
        reason: '契约 4 校准让位锚：意图落点必须先于首个原生命令',
      );
    });
  });

  group('ModeController.setMode 退出序重组（F15 swap-after-restore）', () {
    // F15（FE-TRANS-01 退出侧）：mode 提交（UI 壳换出）移到原生还原
    // （isFullScreen=false 同步阻塞还原窗，FE-BASELINE D 维 exit uiSwapToSnap
    // median 124142us 病灶窗）与 DWM 框架恢复之后——对称 F14 进入侧，消除
    // 「窗口化 UI 壳渲染在全屏几何上」帧族。v1.0 顺序契约（isFullScreen=false
    // 先于 frameSuppressed=false）与残留兜底 a/b/c 恢复点在重组后保持原相对
    // 序；maximize/unmaximize 路径提交位原样不动（组外既有用例锁定）。
    test('swap-after-restore 交错标记序：fullScreen=false → frameSuppressed=false → modeListener（UI 壳提交严格后于几何还原与框架恢复）', () async {
      final mode = ValueNotifier(WindowMode.fullscreen);
      // mode 监听器把提交标记追加进 window.calls 同一张流水——三方
      // （原生还原 / DWM 框架恢复 / mode 提交）在单一列表里交错定序。
      mode.addListener(
        () => window.calls.add('modeListener(${mode.value.name})'),
      );
      final controller = ModeController(mode: mode, window: () => window);

      await controller.setMode(WindowMode.windowed);

      expect(window.calls, <String>[
        'fullScreen=false',
        'frameSuppressed=false',
        'modeListener(windowed)',
      ]);
      // 保序契约（v1.0 行为锁）：isFullScreen=false 严格先于
      // frameSuppressed=false；UI 壳提交殿后（swap-after-restore）。
      expect(
        window.calls.indexOf('fullScreen=false'),
        lessThan(window.calls.indexOf('frameSuppressed=false')),
      );
      expect(
        window.calls.indexOf('frameSuppressed=false'),
        lessThan(window.calls.indexOf('modeListener(windowed)')),
      );
    });

    test(
      'calibrate 回写仍在提交之后 — modeListener 先见 windowed 提交再落回 maximized',
      () async {
        final mode = ValueNotifier(WindowMode.fullscreen);
        final sequence = <String>[];
        mode.addListener(
          () => sequence.add('modeListener(${mode.value.name})'),
        );
        final controller = ModeController(
          mode: mode,
          window: () => window,
          onTransitionMoment: (moment, target) =>
              sequence.add('notify($moment,${target.name})'),
        );

        await controller.setMode(WindowMode.fullscreen);
        sequence.clear();
        // 原生在进入前是最大化：退出全屏后宿主恢复最大化形态。
        window.maximized = true;

        await controller.setMode(WindowMode.windowed);

        expect(mode.value, WindowMode.maximized);
        // 提交（windowed）先于校准回写（maximized）；uiSwap 通知先于
        // calibrate 通知——退出族「提交 → 回写」邻位序行为锁。
        expect(
          sequence.indexOf('modeListener(windowed)'),
          lessThan(sequence.indexOf('modeListener(maximized)')),
        );
        expect(
          sequence.indexOf('notify(uiSwap,windowed)'),
          lessThan(sequence.indexOf('notify(calibrate,maximized)')),
        );
      },
    );
  });
}

/// 意图观察探针 — 在首个原生命令（DWM 抑制）下发时刻记录全屏意图标志。
class _IntentProbeWindow extends FakeNativeWindow {
  _IntentProbeWindow(this.intentProbe);

  final bool Function() intentProbe;
  bool? intentAtFirstNativeCommand;

  @override
  void setFullscreenFrameSuppressed(bool suppressed) {
    intentAtFirstNativeCommand ??= intentProbe();
    super.setFullscreenFrameSuppressed(suppressed);
  }
}
