// ignore_for_file: avoid-dynamic
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/features/player/file_picker_coordinator.dart';
import 'package:simple_player_flutter/features/player/player_feature.dart';
import 'package:simple_player_flutter/kernel/diagnostics/clock.dart';
import 'package:simple_player_flutter/kernel/diagnostics/error_reporter.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/startup_timeline.dart';
import 'package:simple_player_flutter/kernel/lifecycle/single_instance_adapter.dart';
import 'package:simple_player_flutter/kernel/player_services.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';

import '../../../helpers/fake_engine.dart';
import '../../../helpers/fake_kernel_logger.dart';
import '../../../helpers/l10n_delegates.dart' show l10nDelegates;
import '../../../helpers/window_service_test_kit.dart';

/// SingleInstanceAdapter / SingleInstanceSession 单测 — 12-nativeapi-
/// capabilities 12-02 Task 1（TDD，tracer）。na.ApplicationSecondInstanceEvent
/// 为纯 Dart const 类，构造零 native 依赖；forTest 会话（无真实监听）使
/// dispose 全程零 native 调用，测试完全密封（12-01 drop_target_adapters_test
/// 同款 seam 级事件注入形态）。
///
/// 事件→分类→回调接线（handleEvent/handleSecondInstance）是生产 addListener
/// lambda 的同一函数——seam 级测试驱动；真机二次启动三形态 UAT 归 12-03
/// （合成注入死路历史纪律）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 生产默认 delegate 快照（main() 入口捕获，先于任何 override）
  final originalRequestLockDelegate = SingleInstanceAdapter.requestLockDelegate;

  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  setUp(() {
    SecondInstanceRouteHub.resetForTest();
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  group('SingleInstanceSession（事件注入 seam）', () {
    late List<SecondInstanceRoute> routes;
    late SingleInstanceSession session;

    setUp(() {
      routes = [];
      session = SingleInstanceSession.forTest(onRoute: routes.add);
    });

    test('Test 1: handleSecondInstance(白名单 .mp4) → 路由结果 = playPaths', () {
      session.handleSecondInstance(['C:/videos/a.mp4'], null);

      expect(routes, hasLength(1));
      final route = routes.single;
      expect(route, isA<PlayPathsRoute>());
      expect((route as PlayPathsRoute).paths, ['C:/videos/a.mp4']);
    });

    test('Test 2: handleSecondInstance([]) → 路由结果 = focusOnly', () {
      session.handleSecondInstance(<String>[], null);

      expect(routes, hasLength(1));
      expect(routes.single, isA<FocusOnlyRoute>());
    });

    test('Test 3: addListener 生产路径注入 seam — const second-instance 事件'
        '经 handleEvent 分发；其余 ApplicationEvent 族零消费', () {
      // const 纯 Dart 事件对象 — 零 native 依赖（12-01 forTest 同款）
      session.handleEvent(
        const na.ApplicationSecondInstanceEvent(
          arguments: ['C:/videos/a.mp4'],
          workingDirectory: null,
        ),
      );
      expect(routes, hasLength(1));
      expect(routes.single, isA<PlayPathsRoute>());

      // 其余事件族零消费（本仓只关心二次启动；is 判定不写穷举 switch）
      session.handleEvent(const na.ApplicationStartedEvent());
      session.handleEvent(const na.ApplicationExitingEvent(exitCode: 0));
      expect(routes, hasLength(1));
    });
  });

  group('SingleInstanceAdapter.requestLock（delegate seam）', () {
    tearDown(() {
      // 恢复生产默认（静态 seam 跨测试泄漏防线）
      SingleInstanceAdapter.requestLockDelegate = originalRequestLockDelegate;
    });

    test('Test 4: delegate seam true/false 两形态各自触发', () {
      final calls = <List<String>>[];
      SingleInstanceAdapter.requestLockDelegate = (identifier, arguments) {
        expect(identifier, SingleInstanceAdapter.lockIdentifier);
        calls.add(arguments);
        return true;
      };
      expect(
        SingleInstanceAdapter.requestLock(arguments: ['C:/videos/a.mp4']),
        isTrue,
      );
      expect(calls, [
        ['C:/videos/a.mp4'],
      ]);

      SingleInstanceAdapter.requestLockDelegate = (_, _) => false;
      expect(SingleInstanceAdapter.requestLock(arguments: []), isFalse);
    });
  });

  group('classifySecondInstanceArgs（四形态过滤 D-03）', () {
    test('Test 1: [exe路径, 白名单 .mp4] → playPaths 仅 .mp4（.exe/.dll 跳过）', () {
      final route = classifySecondInstanceArgs(<String>[
        'C:/tools/simple_player_flutter.exe',
        'C:/videos/a.mp4',
      ]);

      expect(route, isA<PlayPathsRoute>());
      expect((route as PlayPathsRoute).paths, ['C:/videos/a.mp4']);
    });

    test('Test 2: [exe路径, .txt] → focusOnly（非白名单不播不报错）', () {
      final route = classifySecondInstanceArgs(<String>[
        'C:/tools/simple_player_flutter.exe',
        'C:/notes/readme.txt',
      ]);

      expect(route, isA<FocusOnlyRoute>());
    });

    test('Test 3: [exe路径] → focusOnly', () {
      final route = classifySecondInstanceArgs(<String>[
        'C:/tools/simple_player_flutter.exe',
      ]);

      expect(route, isA<FocusOnlyRoute>());
    });

    test('Test 4: 混合 [flag, 白名单, 非白名单] → playPaths 仅白名单子集', () {
      final route = classifySecondInstanceArgs(<String>[
        '-new-window',
        'C:/videos/a.mp4',
        'C:/notes/readme.txt',
        'C:/tools/codec.dll',
        'C:/videos/b.MKV',
      ]);

      expect(route, isA<PlayPathsRoute>());
      // flag 项与 .exe/.dll 跳过；白名单子集顺序保持（大小写不敏感扩展名）
      expect((route as PlayPathsRoute).paths, [
        'C:/videos/a.mp4',
        'C:/videos/b.MKV',
      ]);
    });
  });

  group('SecondInstanceRouteHub（路由挂接槽位语义）', () {
    test('sink 在场直投 / 缺席入 pending（latest-wins）/ 注册冲刷恰一次', () {
      final delivered = <List<String>>[];

      // 缺席 → pending 单槽（latest-wins：后到覆盖前到）
      SecondInstanceRouteHub.deliverPlayPaths(['C:/videos/first.mp4']);
      SecondInstanceRouteHub.deliverPlayPaths(['C:/videos/second.mp4']);

      // 注册即冲刷恰一次（仅 latest）
      SecondInstanceRouteHub.registerPlayPathsSink(delivered.add);
      expect(delivered, [
        ['C:/videos/second.mp4'],
      ]);

      // 在场 → 直投
      SecondInstanceRouteHub.deliverPlayPaths(['C:/videos/third.mp4']);
      expect(delivered, [
        ['C:/videos/second.mp4'],
        ['C:/videos/third.mp4'],
      ]);
    });

    test('unregister 按 identity 摘除；pending 复位经 resetForTest', () {
      void sink(List<String> _) {}
      SecondInstanceRouteHub.registerPlayPathsSink(sink);
      SecondInstanceRouteHub.unregisterPlayPathsSink(sink);

      // 摘除后投递 → 入 pending；resetForTest 清槽（下一测试零泄漏）
      SecondInstanceRouteHub.deliverPlayPaths(['C:/videos/x.mp4']);
      final after = <List<String>>[];
      SecondInstanceRouteHub.registerPlayPathsSink(after.add);
      expect(after, [
        ['C:/videos/x.mp4'],
      ], reason: 'unregister 后投递应入 pending（本测试内验证槽位语义）');
    });
  });

  group('路由挂接 → PlayerFeature 公开缝（外部驱动，D-03 接线）', () {
    testWidgets('post-ready 直达 — hub 投递即入库链路分发', (tester) async {
      final harness = _FeatureHarness();
      addTearDown(harness.dispose);
      await tester.pumpWidget(harness.build());
      await tester.pump();
      expect(find.byType(PlayerFeature), findsOneWidget);

      // 外部驱动：hub 投递（生产 = 组合根会话 onRoute 调用面）
      SecondInstanceRouteHub.deliverPlayPaths([
        'D:/media/x.mp4',
        'D:/media/y.mp4',
      ]);
      await tester.pump();
      await tester.pump();

      expect(
        harness.engine.openPlaylistCallCount,
        1,
        reason: 'playPaths 经公开缝入既有入库链路',
      );
      expect(harness.engine.lastOpenPlaylistPaths, <String>[
        'D:/media/x.mp4',
        'D:/media/y.mp4',
      ]);
    });

    testWidgets('hub 早投递（runApp 前）→ 注册冲刷 → feature pending → '
        'ready 恰分发一次', (tester) async {
      final barrier = Completer<void>();
      SecondInstanceRouteHub.deliverPlayPaths([
        'D:/media/early1.mp4',
        'D:/media/early2.mp4',
      ]); // PlayerFeature 尚未存在 — hub pending 单槽兜

      final harness = _FeatureHarness(readinessBarrier: barrier);
      addTearDown(harness.dispose);
      await tester.pumpWidget(
        harness.build(),
      ); // initState 注册 → 冲刷 → feature pending
      expect(
        harness.engine.openPlaylistCallCount,
        0,
        reason: 'pre-ready 零分发（feature pending 兜底）',
      );

      barrier.complete();
      await tester.pump();
      await tester.pump();

      expect(
        harness.engine.openPlaylistCallCount,
        1,
        reason: 'ready 后 pending 恰分发一次（早投递零丢失）',
      );
      expect(harness.engine.lastOpenPlaylistPaths, <String>[
        'D:/media/early1.mp4',
        'D:/media/early2.mp4',
      ]);
    });
  });
}

/// 路由挂接测试台 — FakeEngine + fake picker + 真实 WindowService 假体装配
/// （player_feature_deferred_init_test._Harness 的最小化复制——路由域只需
/// 引擎侧 openPlaylist 可观察面）。
class _FeatureHarness {
  _FeatureHarness({Completer<void>? readinessBarrier})
    : _barrierCompleter = readinessBarrier {
    _dependencies = PlayerServicesDependencies(
      engineFactory: () => engine,
      reporter: _makeReporter(),
      readinessBarrier: _barrierCompleter?.future,
    );
  }

  final FakeEngine engine = FakeEngine();
  final Completer<void>? _barrierCompleter;
  final WindowService windowService = makeTestWindowService();
  late final PlayerServicesDependencies _dependencies;

  Widget build() {
    return MaterialApp(
      localizationsDelegates: l10nDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: PlayerFeature(
        startupTimeline: StartupTimeline(
          logger: KernelLoggerImpl(RecordingLogSink()),
        ),
        windowService: windowService,
        testingDependencies: _dependencies,
        testFilePickerGateway: _NoopPicker(),
        testVideoSurfaceBuilder: () => const SizedBox.expand(),
      ),
    );
  }

  void dispose() {
    windowService.dispose();
    engine.dispose();
  }
}

/// fake picker — 路由域不触选择器路径（恒 null，零调用记录需求）。
class _NoopPicker implements FilePickerGateway {
  @override
  Future<List<String>?> pickMediaPaths() async => null;
}

ErrorReporterImpl _makeReporter() {
  var sequence = 0;
  return ErrorReporterImpl.forTesting(
    clock: FakeClock(DateTime.utc(2026, 12, 3)),
    eventIdGenerator: () => 'si-route-${++sequence}',
    currentMediaPath: () => null,
  );
}
