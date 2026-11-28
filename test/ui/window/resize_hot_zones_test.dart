import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/window_bridge/service/window_service.dart';
import 'package:simple_player_flutter/ui/window/resize_hot_zones.dart';

import '../../helpers/fake_native_window.dart';
import '../../helpers/window_service_test_kit.dart';

void main() {
  late WindowService windowService;
  late FakeNativeWindow native;

  setUp(() async {
    native = FakeNativeWindow();
    windowService = makeTestWindowService(nativeWindow: native);
    // 陷阱 R2 绑定前提（INVENTORY §3.3）：startResizing 经真实现转发绑定的
    // FakeNativeWindow——未绑定则静默 no-op。init() 即绑定（几何恢复走
    // mock persistence，零真实 FFI）。
    await windowService.init();
  });
  tearDown(() => windowService.dispose());

  Future<void> pumpZones(WidgetTester tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 800,
            height: 600,
            child: ResizeHotZones(windowService: windowService),
          ),
        ),
      ),
    );
  }

  testWidgets('left edge press starts a left resize', (tester) async {
    await pumpZones(tester);

    await tester.tapAt(const Offset(3, 300));

    // startResizingCallCount+lastResizeEdge 计数面 → calls 字符串等价承接
    // （FakeNativeWindow L205 形状：`startResizing=$edge`，恰好一次）。
    expect(native.calls, containsOnce('startResizing=WindowResizeEdge.left'));
  });

  testWidgets('bottom edge press starts a bottom resize', (tester) async {
    await pumpZones(tester);

    await tester.tapAt(const Offset(400, 597));

    // lastResizeEdge 计数面 → calls 字符串等价承接（全元素相等匹配——
    // bottom 与 bottomRight 前缀不互混）。
    expect(native.calls, containsOnce('startResizing=WindowResizeEdge.bottom'));
  });

  testWidgets('corner press wins over the edge bands', (tester) async {
    await pumpZones(tester);

    // 右下角 2px 内 — 角块（后声明）优先于边带命中。
    await tester.tapAt(const Offset(799, 599));

    expect(
      native.calls,
      containsOnce('startResizing=WindowResizeEdge.bottomRight'),
    );
  });

  testWidgets('window center is not a resize zone', (tester) async {
    await pumpZones(tester);

    await tester.tapAt(const Offset(400, 300));

    // startResizingCallCount==0 计数面 → calls 无 resize 项承接。
    expect(native.calls.where((c) => c.startsWith('startResizing')), isEmpty);
  });
}
