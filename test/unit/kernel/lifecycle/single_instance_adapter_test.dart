// ignore_for_file: avoid-dynamic
import 'package:flutter_test/flutter_test.dart';
import 'package:nativeapi/nativeapi.dart' as na;
import 'package:simple_player_flutter/kernel/lifecycle/single_instance_adapter.dart';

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
  // 生产默认 delegate 快照（main() 入口捕获，先于任何 override）
  final originalRequestLockDelegate = SingleInstanceAdapter.requestLockDelegate;

  setUp(() {
    SecondInstanceRouteHub.resetForTest();
  });

  group('SingleInstanceSession（事件注入 seam）', () {
    late List<SecondInstanceRoute> routes;
    late SingleInstanceSession session;

    setUp(() {
      routes = [];
      session = SingleInstanceSession.forTest(onRoute: routes.add);
    });

    test('Test 1: handleSecondInstance(白名单 .mp4) → 路由结果 = playPaths',
        () {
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
      session.handleEvent(
        const na.ApplicationExitingEvent(exitCode: 0),
      );
      expect(routes, hasLength(1));
    });
  });

  group('SingleInstanceAdapter.requestLock（delegate seam）', () {
    tearDown(() {
      // 恢复生产默认（静态 seam 跨测试泄漏防线）
      SingleInstanceAdapter.requestLockDelegate = originalRequestLockDelegate;
    });

    test('Test 4: delegate seam true/false 两形态各自触发', () {
      var calls = <List<String>>[];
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

      SingleInstanceAdapter.requestLockDelegate = (_, __) => false;
      expect(SingleInstanceAdapter.requestLock(arguments: []), isFalse);
    });
  });
}
