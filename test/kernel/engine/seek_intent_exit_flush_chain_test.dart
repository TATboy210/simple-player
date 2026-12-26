// 拖动 seek → 关窗落盘 → 重启续播 — 生产整链 native 测试 (真实 libmpv + 真实
// 引擎 + 真实 PlayerControlsState + 真实 PlaylistCoordinator + 真实 PlaylistStore).
//
// 复刻 UAT ② 的所有者场景: 续播起播 → 播放数秒 → 拖动 seek 到中段 →
// 立刻关窗 (flushForExit)。断言: 落盘断点 = 拖动目标, 而不是拖动前的
// 旧位置 (修复前真机实锤 Sintel 888s 只记 4125/5125ms); 以及跨会话: 重启后
// 首次点「续播」须从落盘位置起播 (修复前装载后 play() 重载条目, 必从头播).
@Tags(['native'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/engine/mpv_kit_engine.dart';
import 'package:simple_player_flutter/kernel/engine/open_result.dart';
import 'package:simple_player_flutter/kernel/persistence/playlist_store.dart';
import 'package:simple_player_flutter/kernel/services/playlist_coordinator.dart';
import 'package:simple_player_flutter/ui/player/player_controls_state.dart';

import '../../helpers/bundled_libmpv.dart';
import '../../helpers/fake_player_controls.dart';
import '../../helpers/native_engine_helpers.dart';

void main() {
  late Directory tmp;
  late Directory storeDir;
  late MpvKitEngine engine;
  late FakePlayerControls port;
  late PlayerControlsState state;
  late PlaylistCoordinator coordinator;
  late PlaylistStore store;
  // 跨会话用例在用例体内拆除会话 1 — tearDown 只拆尚存的那一个会话.
  late bool sessionTornDown;

  setUpAll(() {
    loadBundledLibmpvForTests();
    // restoreFromDisk 走 KernelLogger — 测试环境显式初始化 (项目惯例).
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
    tmp = Directory.systemTemp.createTempSync('seek_intent_chain');
  });
  tearDownAll(() => tmp.deleteSync(recursive: true));

  setUp(() async {
    sessionTornDown = false;
    engine = MpvKitEngine(playerOptions: const {'vo': 'null', 'ao': 'null'});
    port = FakePlayerControls();
    // 真实时序: 控制层先挂载 (无媒体, 时长快照 0), 媒体装载后时长事件才到.
    state = PlayerControlsState(port, engine: engine)..init();
    storeDir = await Directory.systemTemp.createTemp('seek_intent_store');
    store = PlaylistStore(resolveDirectory: () async => storeDir);
    coordinator = PlaylistCoordinator(engine: engine, store: store);
  });

  tearDown(() async {
    coordinator.dispose();
    if (!sessionTornDown) {
      state.dispose();
      port.dispose();
    }
    engine.dispose();
    await _delete(storeDir);
  });

  test('生产整链: 拖动 seek 后立刻关窗 — 断点落盘取 seek 目标', () async {
    final files = [wavFile(tmp, 'chain0.wav', ms: 30000).path];
    final result = await engine.openPlaylist(files);
    expect(result, isA<OpenSuccess>());
    engine.play();
    await untilValue(engine.position, (ms) => ms > 500);
    // 时长事件到达 UI (真实应用里 mpv duration 属性流同时喂引擎桥与 port).
    port.emitDuration(const Duration(milliseconds: 30000));
    await Future<void>.delayed(Duration.zero);

    // 拖动入口 = 生产 ProgressBar → vm.onSeek → state.seek (修复后走引擎).
    state.seek(20000);
    // 滞后的 time-pos 回流把镜像打回旧值 (mpv 未及确认目标) — 关窗时
    // 镜像与意图不一致, 落盘须以意图为准。
    engine.position.value = 600;

    // 「立刻关窗」— 不等 mpv 落定, 马上走关窗链落盘。
    await coordinator.flushForExit();

    final loaded = await store.load();
    expect(loaded, isNotNull);
    expect(loaded!.items.single.positionMs, 20000);
  });

  test('生产整链: 拖动 seek 后不关窗继续播 — 5s 节流落盘同样取到新位置', () async {
    final files = [wavFile(tmp, 'chain1.wav', ms: 30000).path];
    await engine.openPlaylist(files);
    engine.play();
    await untilValue(engine.position, (ms) => ms > 500);
    port.emitDuration(const Duration(milliseconds: 30000));
    await Future<void>.delayed(Duration.zero);

    state.seek(20000);

    // mpv 落定后镜像被真实回流确认 — 节流落盘照常取镜像。
    await untilValue(engine.position, (ms) => ms >= 19000);
    await untilConditionFile(
      store,
      (snapshot) => (snapshot.items.single.positionMs ?? 0) >= 19000,
    );
  });

  test('生产整链: 关窗落盘 → 重启恢复 → 续播按钮 — 真实起播位置 = 落盘位置', () async {
    final file = wavFile(tmp, 'chain2.wav', ms: 60000).path;
    // 会话 1: 播放 → 拖到 30s → 立刻关窗 (落盘取未确认的 seek 意图).
    final opened = await engine.openPlaylist([file]);
    expect(opened, isA<OpenSuccess>());
    engine.play();
    await untilValue(engine.position, (ms) => ms > 500);
    port.emitDuration(const Duration(milliseconds: 60000));
    await Future<void>.delayed(Duration.zero);
    state.seek(30000);
    engine.position.value = 600; // 同上: 镜像滞后于意图
    await coordinator.flushForExit();
    final saved = (await store.load())!.items.single.positionMs!;
    expect(saved, 30000);
    coordinator.dispose();
    state.dispose();
    port.dispose();
    engine.dispose();
    sessionTornDown = true;

    // 会话 2: 新引擎 + 新协调器读同一存储 (模拟重启). 恢复只高亮不装载,
    // 首次续播必走装载分支 — 正是「装载后 play() 被重载即从头播」的现场.
    engine = MpvKitEngine(playerOptions: const {'vo': 'null', 'ao': 'null'});
    coordinator = PlaylistCoordinator(engine: engine, store: store);
    await coordinator.restoreFromDisk();
    expect(engine.queuePaths.value, isEmpty);

    expect(await coordinator.resumeEntryAt(0), isTrue);

    // 60s 素材: 首个有效位置即断点附近 — 从头播时只有几十毫秒.
    final first = await untilValue(engine.position, (ms) => ms > 0);
    expect(first, greaterThanOrEqualTo(saved - 2000));
  });
}

Future<void> _delete(Directory dir) async {
  // 续播起播后协调器的落盘可能在途 (dispose 拦不住已入队的保存): 保存走
  // `.part` → flush → rename, 句柄未释放时删除报 sharing violation, 在途
  // 保存新建 `.part` 时删除报「目录不是空的」(errno 145) — 两种都要等.
  for (var attempt = 0; attempt < 40; attempt++) {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }
  if (await dir.exists()) await dir.delete(recursive: true);
}

/// 轮询等待 store 里出现满足 [predicate] 的快照 (落盘是 fire-and-forget).
Future<void> untilConditionFile(
  PlaylistStore store,
  bool Function(PersistedPlaylistSnapshot snapshot) predicate,
) async {
  for (var i = 0; i < 100; i++) {
    final snapshot = await store.load();
    if (snapshot != null && predicate(snapshot)) return;
    await Future<void>.delayed(const Duration(milliseconds: 50));
  }
  fail('store snapshot never satisfied the predicate');
}
