import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/persistence/window_persistence.dart';
import 'package:simple_player_flutter/kernel/window_bridge/platform/platform_profile.dart';
import 'package:simple_player_flutter/kernel/models/window_geometry.dart';
import 'package:simple_player_flutter/kernel/window_bridge/port/native_window.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_mode.dart';

import '../../../helpers/fake_native_window.dart';
import '../../../helpers/window_service_test_kit.dart';

/// 持久化快照 key（与 WindowPersistence 内部一致，仅测试直读用）。
const _snapshotKey = 'windowSnapshot';

void main() {
  setUpAll(() {
    // 诊断单例测试惯例: 先复位再 init。
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeNativeWindow window;
  late SharedPreferences preferences;
  late List<int> exitCodes;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    window = FakeNativeWindow();
    exitCodes = <int>[];
  });

  /// 关门专线 seam 捕获位 — 测试用它模拟 runner 的 WM_CLOSE 通知。
  void Function()? hostClose;

  /// Win10 画像 — detect 测试 seam 注入（R3 删兼容参数后，Win10 行为经
  /// profile 显式进入；osVersion 闭包即 ARCHITECTURE §8 R3 行的测试姿势）。
  final win10Profile = WindowPlatformProfile.detect(
    operatingSystem: () => 'windows',
    osVersion: () => '"Windows 10 Pro" 10.0 (Build 19045)',
    environment: () => const <String, String>{},
  );

  /// Wayland 画像 — detect seam 推导（Linux + WAYLAND_DISPLAY → 定位语义
  /// 不可用，需 UI resize 热区），与旧 const 构造逐字段等价。
  final waylandProfile = WindowPlatformProfile.detect(
    operatingSystem: () => 'linux',
    environment: () => const <String, String>{'WAYLAND_DISPLAY': 'wayland-0'},
  );

  WindowService createService({WindowPlatformProfile? profile}) =>
      WindowService(
        persistence: WindowPersistence(preferences: preferences),
        bindWindow: () => window,
        exitOnClose: exitCodes.add,
        profile: profile ?? WindowPlatformProfile.fullSupport,
        installCloseNotifier: (callback) {
          hostClose = callback;
          return true;
        },
      );

  Map<String, dynamic> savedSnapshot() {
    final raw = preferences.getString(_snapshotKey);
    expect(raw, isNotNull, reason: 'a snapshot should have been persisted');
    return jsonDecode(raw!) as Map<String, dynamic>;
  }

  Future<void> seed(PersistedWindowState state) =>
      WindowPersistence(preferences: preferences).save(state);

  /// 初始化并亮窗 — 多数用例的公共前置。
  Future<WindowService> startedService({WindowPlatformProfile? profile}) async {
    final service = createService(profile: profile);
    await service.init();
    await service.reveal();
    return service;
  }

  /// 在 fakeAsync zone 内启动服务。事件订阅的回调运行在订阅时的 zone，
  /// 依赖假时钟的用例（防抖/超时）必须让 init 也发生在 fakeAsync 内，
  /// 否则服务里创建的 Timer 是真实计时器。
  WindowService startInZone(FakeAsync async, {WindowPlatformProfile? profile}) {
    late WindowService service;
    unawaited(() async {
      service = await startedService(profile: profile);
    }());
    async.flushMicrotasks();
    return service;
  }

  group('init', () {
    test('configures the frame before restoring geometry', () async {
      final service = createService();
      addTearDown(service.dispose);

      await service.init();

      expect(window.calls.first, 'hideTitleBar');
      expect(window.minimumSizeValue, minimumWindowSize);
      expect(window.shadowValue, isNull);
    });

    test(
      'drops the DWM frame before hiding the title bar on Windows 10',
      () async {
        final service = createService(profile: win10Profile);
        addTearDown(service.dispose);

        await service.init();

        expect(window.calls.take(2), ['hasShadow=false', 'hideTitleBar']);
      },
    );

    test('restores reachable persisted bounds and always-on-top', () async {
      await seed(
        const PersistedWindowState(
          size: Size(1000, 600),
          position: Offset(200, 150),
          alwaysOnTop: true,
          isMaximized: false,
        ),
      );
      final service = createService();
      addTearDown(service.dispose);

      await service.init();

      expect(window.boundsValue, const Rect.fromLTWH(200, 150, 1000, 600));
      expect(window.alwaysOnTop, isTrue);
      expect(service.isAlwaysOnTop.value, isTrue);
      expect(service.mode.value, WindowMode.windowed);
    });

    test(
      'centers when the persisted position is on an unplugged display',
      () async {
        await seed(
          const PersistedWindowState(
            size: Size(1000, 600),
            position: Offset(2500, 150),
            alwaysOnTop: false,
            isMaximized: false,
          ),
        );
        final service = createService();
        addTearDown(service.dispose);

        await service.init();

        expect(window.calls.any((c) => c.startsWith('bounds=')), isFalse);
        expect(
          window.calls,
          containsAllInOrder(['setSize=Size(1000.0, 600.0)', 'center']),
        );
      },
    );

    test(
      'keeps the persisted position when work areas are unavailable',
      () async {
        await seed(
          const PersistedWindowState(
            size: Size(1000, 600),
            position: Offset(2500, 150),
            alwaysOnTop: false,
            isMaximized: false,
          ),
        );
        window.workAreasError = Exception('no display info');
        final service = createService();
        addTearDown(service.dispose);

        await service.init();

        expect(window.boundsValue, const Rect.fromLTWH(2500, 150, 1000, 600));
      },
    );

    test('centers on first launch without a stored position', () async {
      final service = createService();
      addTearDown(service.dispose);

      await service.init();

      expect(
        window.calls,
        containsAllInOrder(['setSize=$defaultWindowSize', 'center']),
      );
    });

    test('restores the maximized state hidden, before reveal', () async {
      await seed(
        const PersistedWindowState(
          size: Size(1000, 600),
          position: Offset(200, 150),
          alwaysOnTop: false,
          isMaximized: true,
        ),
      );
      final service = createService();
      addTearDown(service.dispose);

      await service.init();

      expect(window.calls, contains('maximize'));
      expect(window.calls, isNot(contains('show')));
      expect(service.mode.value, WindowMode.maximized);
    });

    test('can be retried after a failed bind', () async {
      var attempts = 0;
      final service = WindowService(
        persistence: WindowPersistence(preferences: preferences),
        bindWindow: () {
          attempts++;
          if (attempts == 1) throw StateError('host window not found');
          return window;
        },
        exitOnClose: exitCodes.add,
        profile: WindowPlatformProfile.fullSupport,
      );
      addTearDown(service.dispose);

      await expectLater(service.init(), throwsStateError);
      await service.init();

      expect(attempts, 2);
    });
  });

  group('init lifecycle', () {
    test('a retry after a mid-init failure reuses the bound window', () async {
      var binds = 0;
      window.hideTitleBarError = StateError('frame update failed');
      final service = WindowService(
        persistence: WindowPersistence(preferences: preferences),
        bindWindow: () {
          binds++;
          return window;
        },
        exitOnClose: exitCodes.add,
        profile: WindowPlatformProfile.fullSupport,
      );
      addTearDown(service.dispose);

      await expectLater(service.init(), throwsStateError);
      window.hideTitleBarError = null;
      await service.init();
      await service.reveal();

      expect(binds, 1);
      // 阶段二（无事件流）语义：失败重试后的几何信号仍驱动模式，
      // 且 ValueNotifier 只在边沿通知 — 重复信号不产生第二次变化。
      window.completeMaximize();
      var changes = 0;
      service.mode.addListener(() => changes++);
      service.noteGeometryChanged();
      service.noteGeometryChanged();
      expect(changes, 1);
    });

    test('dispose during init does not touch the window afterwards', () async {
      final service = createService();

      final init = service.init();
      service.dispose();
      await init;

      expect(window.calls.any((c) => c.startsWith('bounds=')), isFalse);
      expect(window.calls.any((c) => c.startsWith('setSize=')), isFalse);
    });
  });

  group('reveal', () {
    test('shows then focuses the window', () async {
      final service = createService();
      addTearDown(service.dispose);
      await service.init();

      await service.reveal();

      expect(window.calls.skipWhile((c) => c != 'show').take(2), [
        'show',
        'focus',
      ]);
    });

    test('showDegraded is a no-op before the window is bound', () async {
      final service = createService();
      addTearDown(service.dispose);

      await service.showDegraded();

      expect(window.calls, isEmpty);
    });
  });

  group('mode', () {
    test('geometry signals drive mode from queried host state', () async {
      // 阶段二：模式不再由 maximize/restore 事件驱动，而是几何信号边沿现查。
      final service = await startedService();
      addTearDown(service.dispose);

      window.completeMaximize();
      service.noteGeometryChanged();
      expect(service.mode.value, WindowMode.maximized);

      window.completeUnmaximize();
      service.noteGeometryChanged();
      // D2 冷却窗：首沿已读，本边沿置脏 — 尾沿补读收敛（120ms 后）。
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(service.mode.value, WindowMode.windowed);
    });

    test(
      'restore keeps maximized when the window is still maximized',
      () async {
        final service = await startedService();
        addTearDown(service.dispose);
        window.completeMaximize();

        // 阶段二语义：恢复期尺寸变化 → 现查 isMaximized 校准（不再消费事件）。
        service.noteGeometryChanged();

        expect(service.mode.value, WindowMode.maximized);
      },
    );

    test('entering fullscreen sets the intent and the native flag', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      await service.setMode(WindowMode.fullscreen);

      expect(service.mode.value, WindowMode.fullscreen);
      expect(window.fullScreen, isTrue);
    });

    test(
      'native maximize during fullscreen does not downgrade the mode',
      () async {
        final service = await startedService();
        addTearDown(service.dispose);
        await service.setMode(WindowMode.fullscreen);

        window.completeMaximize();

        expect(service.mode.value, WindowMode.fullscreen);
      },
    );

    test('leaving fullscreen returns to windowed', () async {
      final service = await startedService();
      addTearDown(service.dispose);
      await service.setMode(WindowMode.fullscreen);

      await service.setMode(WindowMode.windowed);

      expect(window.fullScreen, isFalse);
      expect(service.mode.value, WindowMode.windowed);
    });

    test(
      'leaving fullscreen falls back to maximized when the host is maximized',
      () async {
        final service = await startedService();
        addTearDown(service.dispose);
        window.completeMaximize();
        await service.setMode(WindowMode.fullscreen);

        await service.setMode(WindowMode.windowed);

        expect(service.mode.value, WindowMode.maximized);
      },
    );

    test(
      'setMode(maximized) commits intent and issues the native command',
      () async {
        final service = await startedService();
        addTearDown(service.dispose);

        await service.setMode(WindowMode.maximized);

        // 契约 4：意图立即落定 + 命令即发（fake 即时翻转原生状态）。
        expect(service.mode.value, WindowMode.maximized);
        expect(window.calls, contains('maximize'));
        expect(window.maximized, isTrue);
      },
    );

    test('setMode completes in a microtask — no settle wait', () {
      fakeAsync((async) {
        final service = startInZone(async);

        var done = false;
        unawaited(() async {
          await service.setMode(WindowMode.maximized);
          done = true;
        }());
        async.flushMicrotasks();

        // 无事件流可等 — 一轮 microtask 即完成，不存在 1s 超时路径。
        expect(done, isTrue);
        expect(service.mode.value, WindowMode.maximized);
        service.dispose();
      });
    });

    test('minimize commands the native window', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      await service.minimize();

      expect(window.minimized, isTrue);
    });
  });

  group('resize session', () {
    test('debounces into one session and bumps the id per session', () {
      fakeAsync((async) {
        final service = startInZone(async);

        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 100));
        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 100));
        service.noteGeometryChanged();

        expect(service.isResizing.value, isTrue);
        expect(service.resizeSessionId.value, 1);

        async.elapse(const Duration(milliseconds: 499));
        expect(service.isResizing.value, isTrue);
        async.elapse(const Duration(milliseconds: 2));
        expect(service.isResizing.value, isFalse);

        service.noteGeometryChanged();
        expect(service.resizeSessionId.value, 2);
        async.elapse(const Duration(seconds: 1));
        service.dispose();
      });
    });

    // SharedPreferences 的内存缓存在 setString 时同步更新、写盘 Future 另行
    // 完成 — 持久化断言须在 fakeAsync 内读缓存（zone 外 await 落盘 Future
    // 会因续体困在假时钟里而永远不返回）。
    // 阶段一改：默认检测源 = 引擎指标（noteGeometryChanged），
    // 会话语义必须与旧事件源完全同构 — 下游（淡出/blur/落盘）无感知。
    test('noteGeometryChanged debounces into one session and bumps the id per session', () {
      fakeAsync((async) {
        final service = startInZone(async);

        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 100));
        service.noteGeometryChanged();

        expect(service.isResizing.value, isTrue);
        expect(service.resizeSessionId.value, 1);

        async.elapse(const Duration(milliseconds: 501));
        expect(service.isResizing.value, isFalse);
        service.dispose();
      });
    });

    test('noteGeometryChanged before reveal is ignored', () async {
      final service = createService();
      addTearDown(service.dispose);
      await service.init(); // 未 reveal

      service.noteGeometryChanged();

      expect(service.isResizing.value, isFalse);
      expect(service.resizeSessionId.value, 0);
    });

    test('geometry change calibrates mode from isMaximized without events', () {
      fakeAsync((async) {
        final service = startInZone(async);

        window.maximized = true;
        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 600));
        expect(service.mode.value, WindowMode.maximized);

        window.maximized = false;
        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 600));
        expect(service.mode.value, WindowMode.windowed);
        service.dispose();
      });
    });

    test('mode calibration keeps fullscreen while fullscreen is held', () {
      fakeAsync((async) {
        final service = startInZone(async);
        unawaited(service.setMode(WindowMode.fullscreen));
        async.flushMicrotasks();

        // 原生全屏的宿主常带 maximized 形态 — 校准不得把 fullscreen 冲掉。
        window.maximized = true;
        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 600));

        expect(service.mode.value, WindowMode.fullscreen);
        service.dispose();
      });
    });

    test('a settled resize persists the new geometry', () {
      fakeAsync((async) {
        final service = startInZone(async);
        window.boundsValue = const Rect.fromLTWH(50, 60, 1100, 650);

        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();

        final saved = savedSnapshot();
        expect(saved['width'], 1100);
        expect(saved['height'], 650);
        expect(saved['x'], 50);
        expect(saved['y'], 60);
        service.dispose();
      });
    });

    test('a resize during fullscreen settles without persisting', () {
      fakeAsync((async) {
        final service = startInZone(async);
        unawaited(service.setMode(WindowMode.fullscreen));
        async.flushMicrotasks();

        service.noteGeometryChanged();
        expect(service.isResizing.value, isTrue);
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(service.isResizing.value, isFalse);
        expect(preferences.getString(_snapshotKey), isNull);

        // 对照：退出全屏后同样的 resize 会落盘 — 证明上面的 null 不是落盘
        // 链路根本没跑。
        unawaited(service.setMode(WindowMode.windowed));
        async.flushMicrotasks();
        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();
        expect(preferences.getString(_snapshotKey), isNotNull);
        service.dispose();
      });
    });
  });

  group('persistence', () {
    test('maximizing does not overwrite the restore size', () async {
      final service = await startedService();
      addTearDown(service.dispose);
      window.boundsValue = const Rect.fromLTWH(70, 80, 1000, 600);
      service.noteGeometryChanged();

      // 最大化: bounds 变工作区 + isMaximized 翻真 — 几何信号到达时
      // 还原矩形已被上一次采样记住，采样守卫跳过工作区矩形。
      // D2 冷却窗：本边沿置脏，尾沿补读校准 mode 后再关窗落盘。
      window.maximized = true;
      window.boundsValue = window.workAreasValue.first;
      service.noteGeometryChanged();
      await Future<void>.delayed(const Duration(milliseconds: 130));
      await service.close();

      final saved = savedSnapshot();
      expect(saved['isMaximized'], isTrue);
      expect(saved['width'], 1000);
      expect(saved['height'], 600);
      expect(saved['x'], 70);
      expect(saved['y'], 80);
    });

    test('minimized off-screen coordinates are not recorded', () async {
      final service = await startedService();
      addTearDown(service.dispose);
      window.boundsValue = const Rect.fromLTWH(70, 80, 1000, 600);
      service.noteGeometryChanged();

      window.minimized = true;
      window.boundsValue = const Rect.fromLTWH(-32000, -32000, 160, 28);
      service.noteGeometryChanged();
      await service.close();

      expect(savedSnapshot()['x'], 70);
    });

    test('sizes below the minimum are clamped up when saving', () async {
      final service = await startedService();
      addTearDown(service.dispose);
      window.boundsValue = const Rect.fromLTWH(10, 10, 300, 200);
      service.noteGeometryChanged();

      await service.close();

      expect(savedSnapshot()['width'], minimumWindowSize.width);
      expect(savedSnapshot()['height'], minimumWindowSize.height);
    });

    test('toggling always-on-top persists the choice', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      await service.setAlwaysOnTop(true);
      await service.pendingPersist;

      expect(window.alwaysOnTop, isTrue);
      expect(savedSnapshot()['alwaysOnTop'], isTrue);
    });

    test(
      'always-on-top applies but does not persist while fullscreen',
      () async {
        final service = await startedService();
        addTearDown(service.dispose);
        await service.setMode(WindowMode.fullscreen);

        await service.setAlwaysOnTop(true);
        await service.pendingPersist;

        expect(window.alwaysOnTop, isTrue);
        expect(preferences.getString(_snapshotKey), isNull);
      },
    );

    test('fullscreen never persists geometry', () async {
      final service = await startedService();
      addTearDown(service.dispose);
      await service.setMode(WindowMode.fullscreen);

      await service.close();

      expect(preferences.getString(_snapshotKey), isNull);
    });
  });

  group('close sequence', () {
    test('runs hide, persist, listeners, then exits once', () async {
      final service = await startedService();
      // 在监听器里抓取此刻的状态：hide 已执行、快照已落盘、尚未 exit。
      final seen = <String, Object?>{};
      service.addClosingListener(() async {
        seen['hiddenFirst'] = window.calls.last == 'hide';
        seen['persisted'] = preferences.getString(_snapshotKey) != null;
        seen['exitedYet'] = exitCodes.isNotEmpty;
      });

      await service.close();

      expect(seen, {
        'hiddenFirst': true,
        'persisted': true,
        'exitedYet': false,
      });
      expect(exitCodes, [0]);
    });

    test('concurrent triggers share one execution', () async {
      final service = await startedService();
      var listenerRuns = 0;
      service.addClosingListener(() async => listenerRuns++);

      // ✕ 连点 + 外部关闭请求，全部发生在序列完成之前。
      final first = service.close();
      hostClose!();
      final second = service.close();
      await Future.wait([first, second]);

      expect(listenerRuns, 1);
      expect(exitCodes, [0]);
    });

    test('host WM_CLOSE notification runs the graceful sequence', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      expect(service.hostCloseBridgeInstalled, isTrue);
      hostClose!();
      await service.closeOperation;

      expect(exitCodes, [0]);
    });

    test(
      'bridge install failure falls back but leaves Dart close working',
      () async {
        final service = WindowService(
          persistence: WindowPersistence(preferences: preferences),
          bindWindow: () => window,
          exitOnClose: exitCodes.add,
          profile: WindowPlatformProfile.fullSupport,
          installCloseNotifier: (_) => false,
        );
        addTearDown(service.dispose);
        await service.init();
        await service.reveal();

        expect(service.hostCloseBridgeInstalled, isFalse);
        await service.close();
        expect(exitCodes, [0]);
      },
    );

    test('a failing listener does not block exit', () async {
      final service = await startedService();
      var secondRan = false;
      service.addClosingListener(() async => throw StateError('boom'));
      service.addClosingListener(() async => secondRan = true);

      await service.close();

      expect(secondRan, isTrue);
      expect(exitCodes, [0]);
    });

    test('a hung listener is abandoned after the step timeout', () {
      fakeAsync((async) {
        final service = startInZone(async);
        service.addClosingListener(() => Completer<void>().future);

        unawaited(service.close());
        async.flushMicrotasks();
        async.elapse(const Duration(milliseconds: 700));
        expect(exitCodes, isEmpty);

        async.elapse(const Duration(milliseconds: 200));
        async.flushMicrotasks();
        expect(exitCodes, [0]);
      });
    });

    test('removing a closing listener is idempotent', () async {
      final service = await startedService();
      var runs = 0;
      final remove = service.addClosingListener(() async => runs++);
      remove();
      remove();

      await service.close();

      expect(runs, 0);
    });
  });

  group('title bar actions', () {
    test('forward to the native window', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      await service.startDragging();
      service.titleBarDoubleClick();

      expect(window.calls.skipWhile((c) => c != 'startDragging'), [
        'startDragging',
        'titleBarDoubleClick',
      ]);
    });

    test('are no-ops after dispose', () async {
      final service = await startedService();
      service.dispose();
      window.calls.clear();

      await service.startDragging();
      service.titleBarDoubleClick();

      expect(window.calls, isEmpty);
    });
  });

  group('degraded mode (init never ran)', () {
    test('gestures and commands are silent no-ops', () async {
      final service = createService();
      addTearDown(service.dispose);

      await service.startDragging();
      service.titleBarDoubleClick();
      await service.minimize();
      await service.setMode(WindowMode.maximized);
      await service.setAlwaysOnTop(true);

      expect(window.calls, isEmpty);
    });

    test('close still persists nothing but exits', () async {
      final service = createService();

      await service.close();

      expect(exitCodes, [0]);
    });
  });

  group('content protection (CAP-01 三态转发)', () {
    test('绑定态: 注入三态原样穿透,每次调用恰转发一次', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      for (final outcome in ContentProtectionOutcome.values) {
        window.contentProtectionCallCount = 0;
        window.contentProtectionOutcome = outcome;
        expect(
          await service.setContentProtection(true),
          outcome,
          reason: '注入 $outcome 须原样穿透 facade(不加工不回声)',
        );
        expect(window.contentProtectionCallCount, 1);
      }
    });

    test('OFF 方向注入 failed → facade 返回 failed(观察位,不吞)', () async {
      final service = await startedService();
      addTearDown(service.dispose);
      window.contentProtectionOutcome = ContentProtectionOutcome.failed;

      expect(
        await service.setContentProtection(false),
        ContentProtectionOutcome.failed,
      );
      // OFF 请求如实到达底层 — 无同值去重拦截(重试语义)。
      expect(window.contentProtectionValue, isFalse);
    });

    test('未绑定(degraded mode): setContentProtection → failed,不静默', () async {
      final service = createService();
      addTearDown(service.dispose);

      expect(
        await service.setContentProtection(true),
        ContentProtectionOutcome.failed,
      );
      // 失败可见且底层从未被触碰 — startDragging 的静默 no-op 形态
      // 明令禁止复制到保护命令上。
      expect(window.calls, isEmpty);
    });

    test('disposed 后调用 → failed,底层不再被触碰', () async {
      final service = await startedService();
      service.dispose();

      expect(
        await service.setContentProtection(true),
        ContentProtectionOutcome.failed,
      );
      expect(window.contentProtectionCallCount, 0);
    });

    test('supported 门未 bind 恒 false(保守真值,可答不抛)', () {
      final service = createService();
      addTearDown(service.dispose);

      // 没有绑定窗口就没有 adapter 可问 — 保守 false(UI 隐藏整行),
      // 但 getter 可答,绝不抛 StateError。
      expect(service.isContentProtectionSupported, isFalse);
    });

    test('supported 门 bind 后穿透端口真值(fake 可翻)', () async {
      final service = await startedService();
      addTearDown(service.dispose);

      expect(service.isContentProtectionSupported, isTrue);
      window.contentProtectionSupportedValue = false;
      expect(service.isContentProtectionSupported, isFalse);
    });
  });

  test('dispose is idempotent and releases the native window', () async {
    final service = await startedService();

    service.dispose();
    service.dispose();

    expect(window.disposed, isTrue);
  });

  testWidgets('dispose 后帧尾滞留采样回调不触碰已释放 notifier/窗口', (tester) async {
    final probeWindow = FakeNativeWindow();
    final service = makeTestWindowService(nativeWindow: probeWindow);
    await service.init();
    await service.reveal();
    // 基线读计数（init 的 restore 返回 window.bounds 自带 1 次 bounds 读）：
    // 断言的是「dispose 后不再增长」，而非全期零读。
    final maximizedReadsBefore = probeWindow.maximizedReads;
    final boundsReadsBefore = probeWindow.boundsReads;

    // 同帧交错构造：build 内先 noteGeometryChanged（非 idle 相位 → 经
    // addPostFrameCallback 排帧尾采样，不可取消），再 dispose —— 滞留回调
    // 必在本帧尾触发。canTrack 闭包的 !_disposed 首项短路使它不再触碰已
    // 释放 mode/_native（旧行为读已释放 notifier 会抛，为判别性断言）。
    await tester.pumpWidget(
      _ProbeWidget(
        onBuild: () {
          service.noteGeometryChanged();
          service.dispose();
        },
      ),
    );

    expect(tester.takeException(), isNull);
    // 读计数不变：dispose 前的校准读恰 1 次（基线 +1），帧尾滞留采样零 FFI 读
    // （旧行为 sample() 会连读 isMaximized/isMinimized/bounds 并覆写 tracker）。
    expect(probeWindow.maximizedReads, maximizedReadsBefore + 1);
    expect(probeWindow.boundsReads, boundsReadsBefore);
  });

  group('wayland profile (positioning unsupported)', () {
    test('restore applies size only — no bounds write, no center', () async {
      await seed(
        const PersistedWindowState(
          size: Size(1000, 600),
          position: Offset(200, 150),
          alwaysOnTop: false,
          isMaximized: false,
        ),
      );
      final service = createService(profile: waylandProfile);
      addTearDown(service.dispose);

      await service.init();

      // Wayland 下 x/y 由 compositor 决定 — 只应用尺寸（契约见 CONTRACT.md）。
      expect(window.calls, contains('setSize=Size(1000.0, 600.0)'));
      expect(window.calls.any((call) => call.startsWith('bounds=')), isFalse);
      expect(window.calls, isNot(contains('center')));
    });

    test('session persist stores null position', () {
      fakeAsync((async) {
        final service = startInZone(async, profile: waylandProfile);

        service.noteGeometryChanged();
        async.elapse(const Duration(milliseconds: 600));
        async.flushMicrotasks();

        final saved = savedSnapshot();
        expect(saved['x'], isNull);
        expect(saved['y'], isNull);
        // 尺寸照常落盘 — 降级只影响定位，不影响几何记忆。
        expect(saved['width'], isNotNull);
        service.dispose();
      });
    });

    test('profile is exposed for UI hot-zone decisions', () async {
      final service = createService(profile: waylandProfile);
      addTearDown(service.dispose);

      expect(service.platformProfile.needsResizeHotZones, isTrue);
      expect(service.platformProfile.supportsWindowPositioning, isFalse);
    });
  });

  group('derived isFullscreen notifier (F1/F2)', () {
    test('初始同步: 构造及持久化恢复后与 mode 现值一致', () async {
      final fresh = makeTestWindowService();
      addTearDown(fresh.dispose);
      expect(fresh.mode.value, WindowMode.windowed);
      expect(fresh.isFullscreen.value, isFalse);

      // 持久化恢复 maximized 路径：mode 落 maximized，派生值跟随为 false 且不误通知。
      await seed(
        const PersistedWindowState(
          size: Size(1000, 600),
          position: Offset(200, 150),
          alwaysOnTop: false,
          isMaximized: true,
        ),
      );
      final restored = createService();
      addTearDown(restored.dispose);
      var notifications = 0;
      restored.isFullscreen.addListener(() => notifications++);

      await restored.init();

      expect(restored.mode.value, WindowMode.maximized);
      expect(restored.isFullscreen.value, isFalse);
      expect(notifications, 0);

      // 切入全屏后派生值同步翻 true。
      await restored.setMode(WindowMode.fullscreen);
      expect(restored.isFullscreen.value, isTrue);
      expect(notifications, 1);
    });

    test('全屏边沿恰通知一次，且同步先于 UI 侧 mode 监听者', () {
      final service = makeTestWindowService();
      addTearDown(service.dispose);
      final seenFullscreen = <bool>[];
      final modeListenerSawFullscreen = <bool>[];
      service.isFullscreen.addListener(() {
        seenFullscreen.add(service.isFullscreen.value);
      });
      service.mode.addListener(() {
        // UI 监听 mode 时，派生 isFullscreen 必须已是新值。
        modeListenerSawFullscreen.add(service.isFullscreen.value);
      });

      service.mode.value = WindowMode.fullscreen;
      expect(service.isFullscreen.value, isTrue);
      expect(seenFullscreen, [true]);
      expect(modeListenerSawFullscreen, [true]);

      service.mode.value = WindowMode.windowed;
      expect(service.isFullscreen.value, isFalse);
      expect(seenFullscreen, [true, false]);
      expect(modeListenerSawFullscreen, [true, false]);
    });

    test('distinct-until-changed: windowed↔maximized 反复翻转零通知', () {
      final service = makeTestWindowService();
      addTearDown(service.dispose);
      var modeCalls = 0;
      var fullscreenCalls = 0;
      service.mode.addListener(() => modeCalls++);
      service.isFullscreen.addListener(() => fullscreenCalls++);

      service.mode.value = WindowMode.maximized;
      service.mode.value = WindowMode.windowed;
      service.mode.value = WindowMode.maximized;
      service.mode.value = WindowMode.windowed;

      // 反向自证：mode 确实通知了 4 次，而派生层完整滤除。
      expect(modeCalls, 4);
      expect(fullscreenCalls, 0);
      expect(service.isFullscreen.value, isFalse);
    });

    test('maximized→fullscreen 跨边沿恰通知一次 true（回落恰一次 false）', () {
      final service = makeTestWindowService();
      addTearDown(service.dispose);
      final events = <bool>[];
      service.isFullscreen.addListener(
        () => events.add(service.isFullscreen.value),
      );

      service.mode.value = WindowMode.maximized;
      expect(events, isEmpty);

      service.mode.value = WindowMode.fullscreen;
      expect(events, [true]);
      expect(service.isFullscreen.value, isTrue);

      service.mode.value = WindowMode.maximized;
      expect(events, [true, false]);
      expect(service.isFullscreen.value, isFalse);
    });

    test('dispose 后对称摘除派生同步，mode 翻转不触碰派生回调', () async {
      final service = makeTestWindowService();
      await service.init();
      var fullscreenCalls = 0;
      service.isFullscreen.addListener(() => fullscreenCalls++);

      // 先证实释放前链路有效，防止空证。
      service.mode.value = WindowMode.fullscreen;
      expect(fullscreenCalls, 1);
      service.mode.value = WindowMode.windowed;
      expect(fullscreenCalls, 2);
      fullscreenCalls = 0;

      service.dispose();

      // 释放后 setMode 早退零通知。
      await service.setMode(WindowMode.fullscreen);
      expect(fullscreenCalls, 0);
      expect(service.isFullscreen.value, isFalse);

      // 释放后即使直写 mode，派生钩子已摘除：不触碰 isFullscreen（仅 mode 自身报 disposed）。
      expect(
        () => service.mode.value = WindowMode.fullscreen,
        throwsFlutterError,
      );
      expect(fullscreenCalls, 0);
      expect(service.isFullscreen.value, isFalse);
    });
  });
}

/// 探针 widget — build 内执行交错动作（C-03 帧时序构造：入队与 dispose
/// 同帧交叠，沿 testWidgets 帧调度验证滞留帧尾回调）。
class _ProbeWidget extends StatelessWidget {
  const _ProbeWidget({required this.onBuild});

  final VoidCallback onBuild;

  @override
  Widget build(BuildContext context) {
    onBuild();
    return const SizedBox.shrink();
  }
}
