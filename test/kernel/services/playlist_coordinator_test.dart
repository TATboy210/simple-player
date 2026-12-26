// ignore_for_file: no-empty-block, avoid-passing-async-when-sync-expected, avoid-dynamic, avoid-redundant-async, avoid-self-compare, avoid-unnecessary-type-assertions, avoid-unused-parameters
/// PlaylistCoordinator + PlaylistStore 服务层测试 (v0.0.5 Phase 3).
///
/// Coordinator: 引擎镜像同步/停止保留逻辑队列/path 键断点/磁盘恢复装载分支.
/// Store: JSON 往返 + 损坏容错. 全部 FakeEngine — 无 libmpv FFI, headless 安全.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/engine/engine_state.dart';
import 'package:simple_player_flutter/kernel/models/play_mode.dart';
import 'package:simple_player_flutter/kernel/models/playlist_item.dart';
import 'package:simple_player_flutter/kernel/models/playlist_sort.dart';
import 'package:simple_player_flutter/kernel/persistence/playlist_store.dart';
import 'package:simple_player_flutter/kernel/services/playlist_coordinator.dart';

import '../../helpers/fake_engine.dart';

/// 删除测试临时目录 — Windows 上 Coordinator 的 fire-and-forget _save 可能
/// 还握着 playlist.json 句柄, 短暂重试规避 errno 32 (文件被占用).
Future<void> _deleteTempDir(Directory dir) async {
  for (var attempt = 0; attempt < 5; attempt++) {
    try {
      await dir.delete(recursive: true);
      return;
    } on FileSystemException {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }
}

/// 轮询等待 fire-and-forget _save 落盘并返回快照.
///
/// 261009-fj2 起 store 走原子发布（temp+flush+rename）, 比旧单发
/// writeAsString 慢 — 固定 50ms 在冷缓存/并行负载下会超窗（实测首跑
/// 偶发 load 为 null）. 每 50ms 轮询一次, 上限 40 次（~2s）; 超时返回
/// 最后一次结果, 由调用方断言（真失败照常失败, 不掩盖回归）.
Future<PersistedPlaylistSnapshot?> _waitForSavedSnapshot(
  PlaylistStore store,
) async {
  PersistedPlaylistSnapshot? loaded;
  for (var attempt = 0; attempt < 40; attempt++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    loaded = await store.load();
    if (loaded != null) return loaded;
  }
  return loaded;
}

/// 轮询等待落盘快照满足 [condition] — 断点**更新**落盘断言用
/// （_waitForSavedSnapshot 只等"首次非空", 无法区分"旧快照"与"新快照";
///  条件不满足时超时返回最后一次结果, 由调用方断言 — 真失败照常失败）.
///
/// **条件必须只匹配目标写点** — 同一 store 的写入按调用序串行落地,
/// 先落地的是历史写点: 条件若被历史写点满足会读到陈旧快照
/// （261009-vjf CI 实锤: `positionMs == null` 被装载初存"从未写过断点"
/// 满足 → 形态 B 假清除; 首个非空轮询吃到 addedOrder 初存 → 排序假败）.
///
/// [onStall] — 轮询半程（第 20 次, ~1s）补偿触发器: fire-and-forget save
/// 与并发读盘碰撞被吞时内容可能永久缺失（Windows errno 32 实测存在,
/// 写失败仅记日志不重试）, 半程补一次**等价**写点消除单点瞬态丢失;
/// 真回归两次都写不进, 照常红. null = 不补偿.
Future<PersistedPlaylistSnapshot?> _waitForSavedSnapshotWhere(
  PlaylistStore store,
  bool Function(PersistedPlaylistSnapshot snapshot) condition, {
  void Function()? onStall,
}) async {
  PersistedPlaylistSnapshot? loaded;
  var nudged = false;
  for (var attempt = 0; attempt < 40; attempt++) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    loaded = await store.load();
    if (loaded != null && condition(loaded)) return loaded;
    if (onStall != null && !nudged && attempt == 20) {
      nudged = true;
      onStall();
    }
  }
  return loaded;
}

/// 计数包装 — 断点节流落盘测试用（save 次数可观测, 内容仍真写盘）.
class _CountingStore extends PlaylistStore {
  _CountingStore({required super.resolveDirectory});

  int saveCount = 0;

  @override
  Future<void> save(PersistedPlaylistSnapshot snapshot) async {
    saveCount++;
    return super.save(snapshot);
  }
}

/// 按 path 取落盘条目（缺失返回 null, 不抛）— 条件轮询的取材辅助.
PlaylistItem? _itemOf(PersistedPlaylistSnapshot snapshot, String path) {
  for (final item in snapshot.items) {
    if (item.path == path) return item;
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    // Store/Coordinator 走 KernelLogger — 测试环境显式初始化 (项目惯例).
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  late FakeEngine engine;
  late PlaylistCoordinator coordinator;

  setUp(() {
    engine = FakeEngine();
    coordinator = PlaylistCoordinator(engine: engine); // 纯内存 — store 测试单独跑
  });

  tearDown(() {
    coordinator.dispose();
    engine.dispose();
  });

  group('引擎镜像同步', () {
    test('装载队列 — entries 重建且顺序跟随引擎', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4', 'c.mp4'], startIndex: 0);

      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4', 'c.mp4'],
      );
      expect(coordinator.currentIndex.value, 0);
    });

    test('追加/移除 — 经引擎镜像回流', () async {
      await engine.openPlaylist(['a.mp4']);
      await coordinator.appendEntries(['b.mp4']);

      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4'],
      );

      await coordinator.removeEntryAt(0);

      expect([for (final e in coordinator.entries.value) e.path], ['b.mp4']);
    });

    test('引擎 stop 清空装载队列 — 逻辑队列保留（停止不清面板）', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      expect(coordinator.entries.value, hasLength(2));

      await engine.stop();

      // 引擎镜像已清空…
      expect(engine.queuePaths.value, isEmpty);
      // …但逻辑队列（面板视图）保留.
      expect(coordinator.entries.value, hasLength(2));
    });

    test('打开新内容 — 逻辑队列被新装载覆盖', () async {
      await engine.openPlaylist(['old1.mp4', 'old2.mp4']);
      await engine.openPlaylist(['new.mp4']);

      expect([for (final e in coordinator.entries.value) e.path], ['new.mp4']);
    });
  });

  group('断点续播', () {
    test('切曲时旧条目按 path 记断点（最后位置 + 时间戳）', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000; // 模拟 a.mp4 播到 42s

      await coordinator.playEntryAt(1); // 切到 b.mp4

      final a = coordinator.entries.value.firstWhere((e) => e.path == 'a.mp4');
      expect(a.positionMs, 42000);
      expect(a.durationMs, 100000);
      expect(a.timestamp, isNotNull);
    });

    test('换队列后切曲 — 旧队列断点保留, 新队列条目各自归属', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 90000;
      engine.position.value = 10000;
      await coordinator.playEntryAt(1); // 播 a 到 10s → 切到 b, a 记 10000

      // 换一个含 a 的新队列 — a 的旧断点应原样保留.
      await engine.openPlaylist(['x.mp4', 'a.mp4'], startIndex: 0);
      engine.position.value = 7000;
      await coordinator.playEntryAt(1); // 播 x → 切到 a, x 记 7000

      final a = coordinator.entries.value.firstWhere((e) => e.path == 'a.mp4');
      final x = coordinator.entries.value.firstWhere((e) => e.path == 'x.mp4');
      expect(a.positionMs, 10000); // 旧断点未错位到别的条目
      expect(x.positionMs, 7000);
    });
  });

  group('断点补全 (v0.0.6)', () {
    test('effectiveBreakpointMs — 近 EOF 规则纯函数', () {
      // 正常中途 — 保留.
      expect(PlaylistCoordinator.effectiveBreakpointMs(50000, 100000), 50000);
      // ≥ duration−5s — 视为看完.
      expect(PlaylistCoordinator.effectiveBreakpointMs(95000, 100000), isNull);
      // ≥ 98% — 视为看完.
      expect(PlaylistCoordinator.effectiveBreakpointMs(98000, 100000), isNull);
      // 未播放 — 不留断点.
      expect(PlaylistCoordinator.effectiveBreakpointMs(0, 100000), isNull);
      // 时长未知 — 位置有效即保留.
      expect(PlaylistCoordinator.effectiveBreakpointMs(42000, 0), 42000);
      // 短文件 (<5s) — 整个都在片尾阈值区, 永不留断点.
      expect(PlaylistCoordinator.effectiveBreakpointMs(3000, 4000), isNull);
      // 防御: 非法负值.
      expect(PlaylistCoordinator.effectiveBreakpointMs(-1, 100000), isNull);
    });

    test('stop 保留断点 — 粘性最后非零位置（修复停止清零）', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 0);
      engine.duration.value = 100000;
      engine.position.value = 42000;

      // FakeEngine.stop 同步置 position=0 先于 revision 回流 —
      // 与真机 _clearLoadedMediaState 时序同构, 复现"停止清零"场景.
      await engine.stop();

      final a = coordinator.entries.value.firstWhere((e) => e.path == 'a.mp4');
      expect(a.positionMs, 42000);
      expect(a.durationMs, 100000);
    });

    test('切曲竞态 — 新曲 position(0) 先到不污染旧曲断点', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;

      // 模拟 mpv 真实时序: 新文件 position(0) 先于 playlist 事件到达.
      engine.position.value = 0;
      await coordinator.playEntryAt(1);

      final a = coordinator.entries.value.firstWhere((e) => e.path == 'a.mp4');
      expect(a.positionMs, 42000);
    });

    test('曲目切换后粘性取材重置 — 死文件不继承上曲断点', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;
      await coordinator.playEntryAt(1); // a 记 42000, 粘性取材重置

      // b 是"死文件": position/duration 从不推进 (b 未被断点污染的前提).
      await coordinator.playEntryAt(0); // 切回 a — 给 b 记断点

      final b = coordinator.entries.value.firstWhere((e) => e.path == 'b.mp4');
      expect(b.positionMs, isNull); // 不是 42000 — 无上曲残留
    });

    test('节流落盘 — 5s 窗口内多次 position 只落盘一次', () async {
      final tempDir = await Directory.systemTemp.createTemp('bp_throttle_test');
      final store = _CountingStore(resolveDirectory: () async => tempDir);
      final coord = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(() => coord.dispose());
      addTearDown(() => _deleteTempDir(tempDir));

      var now = DateTime(2026, 1, 1);
      coord.clock = () => now;

      await engine.openPlaylist(['a.mp4']);
      engine.duration.value = 100000;

      // 装载本身触发一次 _save (既有行为) — 以此为基线计数.
      final baseline = store.saveCount;
      expect(baseline, greaterThanOrEqualTo(1));

      engine.position.value = 1000; // 首次进度 → 立即落盘
      expect(store.saveCount, baseline + 1);

      now = now.add(const Duration(seconds: 1));
      engine.position.value = 2000; // 窗口内 → 不落盘
      expect(store.saveCount, baseline + 1);

      now = now.add(const Duration(seconds: 6));
      engine.position.value = 3000; // 窗口已过 → 落盘
      expect(store.saveCount, baseline + 2);

      // 当前曲目断点内容已随节流保存刷新.
      final a = coord.entries.value.firstWhere((e) => e.path == 'a.mp4');
      expect(a.positionMs, 3000);
    });
  });

  group('看完清除断点 (v0.0.12 K2)', () {
    test('copyWith null-keep 语义锚点 — copyWith(positionMs: null) 保留旧值', () {
      // 证伪现状用例: copyWith 的 null 参数 = "保留旧值", 不是"清除为
      // null" — 这正是断点看完清除失效的根因. 本用例锁定该语义本身,
      // 防未来对 copyWith 行为的理解漂移.
      final item = PlaylistItem(
        path: 'a.mp4',
        positionMs: 1000,
        durationMs: 5000,
      );
      final updated = item.copyWith(positionMs: null);
      expect(updated.positionMs, 1000); // null-keep — 未被清除
      expect(updated.durationMs, 5000); // 其余字段照常保留
    });

    test('看完清除断点 — 近 EOF 切曲时 positionMs 清为 null', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;
      await coordinator.playEntryAt(1); // a 记中途断点 42000
      engine.position.value = 20000;
      engine.duration.value = 90000; // b 的时长 (异值必通知 — fake 同值去重)
      await coordinator.playEntryAt(0); // b 记 20000, 回到 a

      // 看完 a — 真机每次装载都会重发 duration 事件回填粘性取材 (切曲
      // 粘性重置已清 sticky); fake 同值赋值不再通知, b 段已换成 90000,
      // 此处 90000 → 100000 为真实通知. 推进到 ≥98% 近 EOF 区后切曲.
      engine.position.value = 98000;
      engine.duration.value = 100000;
      await coordinator.playEntryAt(1);

      final a = coordinator.entries.value.firstWhere((e) => e.path == 'a.mp4');
      // effectiveBreakpointMs(98000, 100000) = null ("看完"约定) —
      // 断点必须真正清为 null (现行为 copyWith 吞掉 null 保留 42000 → 红).
      expect(a.positionMs, isNull);
      expect(a.durationMs, 100000); // durationMs 照写 (排序按时长需要)
      expect(a.timestamp, isNotNull); // 最后播放时间戳照常刷新
    });

    test('看完清除断点 — 节流落盘路径同步清除 (盘上不留陈旧中途位置)', () async {
      final tempDir = await Directory.systemTemp.createTemp('bp_watch_end');
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final coord = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(() => coord.dispose());
      addTearDown(() => _deleteTempDir(tempDir));

      var now = DateTime(2026, 1, 1);
      coord.clock = () => now;

      // 每个写点相位后按内容排空 (261009-vjf 确定性修复): store 写入按
      // 调用序串行落地, 各相位条件只匹配**本相位**写点 — 轮询先落地的是
      // 历史快照, 不可能误判; 相位间互不重叠 → 任意时刻至多一个写点在途.
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      await _waitForSavedSnapshot(store); // 装载初存 (a 无断点) 排空

      engine.duration.value = 100000;
      engine.position.value = 42000; // 首次进度 → 立即节流落盘, a 记 42000
      await _waitForSavedSnapshotWhere(
        store,
        (s) => _itemOf(s, 'a.mp4')?.positionMs == 42000,
      );

      engine.position.value = 20000; // 节流窗内 — 不写盘
      await coord.playEntryAt(1); // 切到 b, a 记 20000
      await _waitForSavedSnapshotWhere(
        store,
        (s) => _itemOf(s, 'a.mp4')?.positionMs == 20000,
      );

      engine.position.value = 20000; // 节流窗内 — 不写盘
      engine.duration.value = 90000; // b 的时长 (异值必通知 — fake 同值去重)
      await coord.playEntryAt(0); // b 记 20000, current 回到 a
      await _waitForSavedSnapshotWhere(
        store,
        (s) => _itemOf(s, 'b.mp4')?.positionMs == 20000,
      );

      // 看完 a — 节流窗口 (5s) 过后的 position 事件触发断点刷新 + 落盘.
      // duration 先回填 (切曲粘性重置后; b 段已换 90000, 此处为真实通知,
      // 真机装载必发 duration), position 事件才以完整取材触发节流写点.
      now = now.add(const Duration(seconds: 6));
      engine.duration.value = 100000;
      engine.position.value = 98000; // ≥98% — 触发 _maybeThrottledSave

      // 轮询等待盘上 a 的断点被清除. 条件带 durationMs=100000 — 与装载
      // 初存 (a=null/null) 区分: 裸 positionMs==null 会被"从未写过断点"
      // 的陈旧快照满足 (CI 形态 B 实锤). 半程补触发一次等价清除写点
      // (98500 仍 ≥98%), 消除单次 rename 被并发读盘碰撞吞掉的风险.
      final loaded = await _waitForSavedSnapshotWhere(
        store,
        (s) =>
            _itemOf(s, 'a.mp4')?.positionMs == null &&
            _itemOf(s, 'a.mp4')?.durationMs == 100000,
        onStall: () => engine.position.value = 98500,
      );
      final a = loaded!.items.firstWhere((e) => e.path == 'a.mp4');
      expect(a.positionMs, isNull); // 盘上断点已清除
      expect(a.durationMs, 100000);
    });

    test('看完后 resumeEntryAt — 断点已清 null → 从头播不挂起 seek', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;
      await coordinator.playEntryAt(1); // a 记 42000
      engine.position.value = 20000;
      engine.duration.value = 90000; // b 的时长 (异值必通知 — fake 同值去重)
      await coordinator.playEntryAt(0); // b 记 20000, 回到 a
      // duration 回填 (切曲粘性重置后; b 段已换 90000, 此处为真实通知,
      // 真机装载必发 duration 事件).
      engine.position.value = 98000;
      engine.duration.value = 100000;
      await coordinator.playEntryAt(1); // a 断点应被清除

      // 断点已清 (positionMs == null) → 起播位置为 0 (从头), 不下发断点.
      final ok = await coordinator.resumeEntryAt(0);
      expect(ok, isTrue);
      expect(engine.lastJumpStartPositionMs, 0);
      expect(engine.lastSeekToMs, isNull); // 不再装载后 seek
    });

    test('resumeEntryAt — 有断点时把断点作为一次性起播位置交给引擎', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;
      await coordinator.playEntryAt(1); // a 记断点 42000 (切走时落盘)

      final ok = await coordinator.resumeEntryAt(0);

      expect(ok, isTrue);
      expect(engine.lastJumpStartPositionMs, 42000);
      expect(engine.lastSeekToMs, isNull, reason: '断点走起播参数, 不做装载后 seek');
    });

    test('playEntryAt — 从头播放始终下发起播位置 0', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;
      await coordinator.playEntryAt(1); // a 记断点 42000

      await coordinator.playEntryAt(0); // 普通播放 — 忽略断点

      expect(engine.lastJumpStartPositionMs, 0);
    });
  });

  group('排序 (v0.0.6)', () {
    test('sortEntries 按名称 — 引擎队列物理重排, 当前 index 跟随', () async {
      await engine.openPlaylist(['c.mp4', 'a.mp4', 'b.mp4'], startIndex: 2);

      await coordinator.sortEntries(PlaylistSortKey.name);

      expect(engine.lastSortQueueTarget, ['a.mp4', 'b.mp4', 'c.mp4']);
      // 引擎镜像已重排 (FakeEngine 同构), 视图经 revision 回流重建.
      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4', 'c.mp4'],
      );
      // 当前播放 b.mp4 (原 index 2) → 新 index 1 — 播放身份不丢.
      expect(coordinator.currentIndex.value, 1);
    });

    test('同键再次排序 — 翻转方向', () async {
      await engine.openPlaylist(['b.mp4', 'a.mp4']);

      await coordinator.sortEntries(PlaylistSortKey.name);
      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4'],
      );

      await coordinator.sortEntries(PlaylistSortKey.name);
      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['b.mp4', 'a.mp4'],
      );
    });

    test('停止态排序 — 仅重排逻辑队列, 引擎队列不动', () async {
      await engine.openPlaylist(['b.mp4', 'a.mp4']);
      await engine.stop(); // 引擎装载清空, 逻辑队列保留

      await coordinator.sortEntries(PlaylistSortKey.name);

      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4'],
      );
      expect(engine.queuePaths.value, isEmpty);
      // 下次点击装载时按排序后的逻辑队列装载.
      await coordinator.playEntryAt(0);
      expect(engine.queuePaths.value, ['a.mp4', 'b.mp4']);
    });

    test('addedOrder 排序 — 依 addedSeq 还原添加顺序 (物理重排后仍可逆)', () async {
      await engine.openPlaylist(['c.mp4', 'a.mp4', 'b.mp4']);

      await coordinator.sortEntries(PlaylistSortKey.name);
      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4', 'c.mp4'],
      );

      await coordinator.sortEntries(PlaylistSortKey.addedOrder);
      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['c.mp4', 'a.mp4', 'b.mp4'], // 添加顺序还原
      );
    });

    test('identity 快路径 — 同实例 paths+同 index 重复 revision 零重建零落盘', () async {
      final tempDir = await Directory.systemTemp.createTemp('rev_identity');
      final store = _CountingStore(resolveDirectory: () async => tempDir);
      final coord = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(() => coord.dispose());
      addTearDown(() => _deleteTempDir(tempDir));

      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      final baseline = store.saveCount;
      final entriesBefore = coord.entries.value;

      // 模拟重复/同值 revision 通知 — 引擎镜像未换实例、index 未变。
      engine.queueRevision.value++;
      engine.queueRevision.value++;

      expect(
        identical(coord.entries.value, entriesBefore),
        isTrue,
        reason: '快路径短路 — 零重建',
      );
      expect(store.saveCount, baseline, reason: '快路径短路 — 零落盘');
    });

    test('paths 换实例 — 快路径不误吞, 视图照常重建', () async {
      final tempDir = await Directory.systemTemp.createTemp('rev_rebuild');
      final store = _CountingStore(resolveDirectory: () async => tempDir);
      final coord = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(() => coord.dispose());
      addTearDown(() => _deleteTempDir(tempDir));

      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      final baseline = store.saveCount;

      // 引擎每次变化都新建 unmodifiable List — 换实例必须走主路径。
      engine.queuePaths.value = List<String>.unmodifiable(<String>[
        'a.mp4',
        'b.mp4',
        'c.mp4',
      ]);
      engine.queueIndex.value = 0;
      engine.queueRevision.value++;

      expect(
        [for (final e in coord.entries.value) e.path],
        ['a.mp4', 'b.mp4', 'c.mp4'],
        reason: '内容虽含旧条目, 引用已变 — 必须重建',
      );
      expect(store.saveCount, greaterThan(baseline), reason: '变化须落盘');
    });

    test('排序状态持久化 — 落盘含 sortKey/排序方向/addedSeq', () async {
      final tempDir = await Directory.systemTemp.createTemp('sort_persist');
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final coord = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(() => coord.dispose());
      addTearDown(() => _deleteTempDir(tempDir));

      await engine.openPlaylist(['b.mp4', 'a.mp4']);
      await coord.sortEntries(PlaylistSortKey.name);
      // _save 是 fire-and-forget — 按 sortKey 条件轮询等待排序写点落地
      // (261009-vjf: 装载初存先落地且 sortKey=addedOrder, "首个非空"
      // 轮询会吃到它 → Expected name/Actual addedOrder, CI windows-x64 实锤).
      final loaded = await _waitForSavedSnapshotWhere(
        store,
        (s) => s.sortKey == PlaylistSortKey.name,
      );
      expect(loaded, isNotNull);
      expect(loaded!.sortKey, PlaylistSortKey.name);
      expect(loaded.sortAscending, isTrue);
      expect(loaded.items.first.path, 'a.mp4');
      expect(loaded.items.first.addedSeq, isNotNull); // addedSeq 已持久化
    });

    test('恢复重放排序 — restoreFromDisk 按持久化排序键重排逻辑队列', () async {
      final tempDir = await Directory.systemTemp.createTemp('sort_restore');
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      addTearDown(() => _deleteTempDir(tempDir));
      await store.save(
        PersistedPlaylistSnapshot(
          items: [
            PlaylistItem(path: 'b.mp4', addedSeq: 0),
            PlaylistItem(path: 'a.mp4', addedSeq: 1),
          ],
          playMode: PlayMode.loopAll,
          sortKey: PlaylistSortKey.name,
          sortAscending: true,
        ),
      );

      final restoring = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(restoring.dispose);
      await restoring.restoreFromDisk();

      expect(
        [for (final e in restoring.entries.value) e.path],
        ['a.mp4', 'b.mp4'], // name 排序重放
      );
      expect(restoring.sortKey, PlaylistSortKey.name);
    });
  });

  group('shuffle 解耦 (v0.0.6)', () {
    test('随机播放不再乱序列表 — 面板顺序恒定 (bug 修复直接断言)', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4', 'c.mp4']);
      await coordinator.setPlayMode(PlayMode.shuffle);

      // 连续步进 — 旧实现此处会触发 mpv playlist-shuffle 物理重排.
      coordinator.next();
      coordinator.next();
      coordinator.next();

      expect(engine.lastSetPlayMode, PlayMode.shuffle);
      expect(
        [for (final e in coordinator.entries.value) e.path],
        ['a.mp4', 'b.mp4', 'c.mp4'],
      );
      expect(engine.queuePaths.value, ['a.mp4', 'b.mp4', 'c.mp4']);
      expect(coordinator.currentIndex.value, isNonNegative);
    });

    test('shuffle 下切曲 — 断点仍按 path 正常记录', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      engine.duration.value = 100000;
      engine.position.value = 42000;
      await coordinator.setPlayMode(PlayMode.shuffle);

      coordinator.next(); // 随机跳走 — a 的断点照记

      final a = coordinator.entries.value.firstWhere((e) => e.path == 'a.mp4');
      expect(a.positionMs, 42000);
    });
  });

  group('playEntryAt 装载分支', () {
    test('停止态点击条目 — 重新装载完整逻辑队列并起播', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      await engine.stop(); // 引擎装载清空, 逻辑队列保留

      final ok = await coordinator.playEntryAt(1);

      expect(ok, isTrue);
      // 引擎重新装载了逻辑队列, 且从点击索引起播.
      expect(engine.queuePaths.value, ['a.mp4', 'b.mp4']);
      expect(engine.lastOpenPlaylistStartIndex, 1);
      expect(engine.state.value, MediaState.playing);
    });

    test('引擎已装载同队列 — 直接 jumpTo（不重建装载）', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);
      final loadsBefore = engine.openPlaylistCallCount;

      await coordinator.playEntryAt(0);

      expect(engine.openPlaylistCallCount, loadsBefore); // 无新装载
      expect(engine.jumpedToIndices, [0]);
    });

    test('越界索引 — false', () async {
      await engine.openPlaylist(['a.mp4']);
      expect(await coordinator.playEntryAt(5), isFalse);
    });
  });

  group('播放模式', () {
    test('setPlayMode — 转发引擎（单一数据源）', () async {
      await coordinator.setPlayMode(PlayMode.shuffle);

      expect(coordinator.playMode.value, PlayMode.shuffle);
      expect(engine.lastSetPlayMode, PlayMode.shuffle);
    });

    test('next/previous — 薄委托引擎步进', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4']);

      expect(coordinator.next(), isTrue);
      expect(coordinator.currentIndex.value, 1);
      expect(coordinator.previous(), isTrue);
      expect(coordinator.currentIndex.value, 0);
    });
  });

  group('磁盘恢复', () {
    late Directory tempDir;
    late PlaylistStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('playlist_store_test');
      store = PlaylistStore(resolveDirectory: () async => tempDir);
    });

    tearDown(() => _deleteTempDir(tempDir));

    test('restoreFromDisk — 引擎队列非空时跳过（磁盘快照不覆盖用户会话）', () async {
      // 预置磁盘快照.
      await store.save(
        PersistedPlaylistSnapshot(
          items: [PlaylistItem(path: 'from-disk.mp4')],
          playMode: PlayMode.loopAll,
        ),
      );

      final restoring = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(restoring.dispose);
      // 用户在恢复排程前已拖入文件（restore 移出关键路径后的竞态窗口）.
      await engine.openPlaylist(['live-session.mp4']);

      await restoring.restoreFromDisk();

      // 引擎队列非空 → 快照让位, 用户会话视图不被覆盖.
      expect(
        [for (final e in restoring.entries.value) e.path],
        ['live-session.mp4'],
      );
      // 模式也不吃快照 — 保持引擎当前值（FakeEngine 默认 loopAll）.
      expect(restoring.playMode.value, engine.playMode.value);
    });

    test('restoreFromDisk — 恢复逻辑队列与模式, 不装载引擎', () async {
      // 预置快照.
      await store.save(
        PersistedPlaylistSnapshot(
          items: [
            PlaylistItem(
              path: 'a.mp4',
              positionMs: 30000,
              durationMs: 90000,
              timestamp: 1700000000000,
            ),
            PlaylistItem(path: 'b.mp4'),
          ],
          playMode: PlayMode.loopSingle,
        ),
      );

      final restoring = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(restoring.dispose);
      await restoring.restoreFromDisk();

      expect(restoring.entries.value, hasLength(2));
      expect(restoring.entries.value.first.positionMs, 30000);
      expect(restoring.playMode.value, PlayMode.loopSingle);
      // 不装载: 引擎队列仍空, state 仍 idle — 满足"恢复不自动播放".
      expect(engine.queuePaths.value, isEmpty);
      expect(engine.state.value, MediaState.idle);
    });

    test('恢复后点击条目 — 走装载分支并从该条目起播', () async {
      await store.save(
        PersistedPlaylistSnapshot(
          items: [
            PlaylistItem(path: 'a.mp4'),
            PlaylistItem(path: 'b.mp4'),
          ],
          playMode: PlayMode.loopAll,
        ),
      );
      final restoring = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(restoring.dispose);
      await restoring.restoreFromDisk();

      await restoring.playEntryAt(1);

      expect(engine.queuePaths.value, ['a.mp4', 'b.mp4']);
      expect(engine.queueIndex.value, 1);
      expect(engine.state.value, MediaState.playing);
    });
  });

  group('上次播放锚点 (v0.0.6.2)', () {
    test('装载置锚 — lastPlayedPath 跟随装载起点', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 0);

      expect(coordinator.lastPlayedPath.value, 'a.mp4');
    });

    test('切曲置锚 — jumpTo 后锚随当前条目更新', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 0);
      await coordinator.playEntryAt(1);

      expect(coordinator.lastPlayedPath.value, 'b.mp4');
    });

    test('stop 不清锚 — 停止态锚保留 ("停止也有锚")', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 0);
      expect(coordinator.lastPlayedPath.value, 'a.mp4');

      await engine.stop();

      expect(coordinator.lastPlayedPath.value, 'a.mp4');
    });

    test('播放态移除非播放条目 → 锚不动; 删正在播 → 锚跟随 mpv 跳转', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4', 'c.mp4'], startIndex: 1);
      expect(coordinator.lastPlayedPath.value, 'b.mp4');

      await coordinator.removeEntryAt(0); // 移除 a (非播放) — 锚 b 不动

      expect(coordinator.lastPlayedPath.value, 'b.mp4');

      await coordinator.removeEntryAt(0); // 移除正在播的 b → mpv 跳下一首

      expect(coordinator.lastPlayedPath.value, 'c.mp4');
    });

    test('停止态移除锚点条目 → 锚清空 (无回流覆盖)', () async {
      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 1);
      expect(coordinator.lastPlayedPath.value, 'b.mp4');

      await engine.stop(); // 逻辑队列保留, 锚保留
      expect(coordinator.lastPlayedPath.value, 'b.mp4');

      await coordinator.removeEntryAt(1); // 停止态移除 b (锚)

      expect(coordinator.lastPlayedPath.value, isNull);
    });

    test('restoreFromDisk — 恢复 lastPlayedPath 锚点', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_anchor_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      await store.save(
        PersistedPlaylistSnapshot(
          items: [
            PlaylistItem(path: 'a.mp4'),
            PlaylistItem(path: 'b.mp4'),
          ],
          playMode: PlayMode.loopAll,
          lastPlayedPath: 'b.mp4',
        ),
      );

      final restoring = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(restoring.dispose);
      await restoring.restoreFromDisk();

      expect(restoring.lastPlayedPath.value, 'b.mp4');
      // 引擎仍不装载 — 锚恢复是纯逻辑态.
      expect(engine.queuePaths.value, isEmpty);
    });

    test('restoreFromDisk — v2 快照 (无字段) 锚点为 null', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_anchor_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      await File('${tempDir.path}/playlist.json').writeAsString(
        '{"version":2,"playMode":"loopAll",'
        '"items":[{"path":"a.mp4"},{"path":"b.mp4"}]}',
      );

      final restoring = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(restoring.dispose);
      await restoring.restoreFromDisk();

      expect(restoring.lastPlayedPath.value, isNull);
      expect(restoring.entries.value, hasLength(2));
    });

    test('锚随 _save 落盘 — 切曲后盘上快照含 lastPlayedPath', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_anchor_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final withStore = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(withStore.dispose);

      // 引擎装载 → revision 回流置锚 → 同步块内 unawaited(_save) 落盘.
      await engine.openPlaylist(['a.mp4'], startIndex: 0);

      // _save 是 fire-and-forget — 轮询等待原子发布落盘（见 helper 注释）.
      final loaded = await _waitForSavedSnapshot(store);
      expect(loaded, isNotNull);
      expect(loaded!.lastPlayedPath, 'a.mp4');
    });
  });

  group('退出落盘 flushForExit (v0.0.6.2)', () {
    test('播放中 flushForExit — 绕过 5s 节流把最新位置落盘', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_flush_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final withStore = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(withStore.dispose);

      // 固定时钟: 首次节流落盘发生在 position=42000 (窗口起点 0 → 立即).
      var nowMs = 1000000;
      withStore.clock = () => DateTime.fromMillisecondsSinceEpoch(nowMs);

      await engine.openPlaylist(['a.mp4'], startIndex: 0);
      engine.position.value = 42000; // 首存 — 节流窗口从现在起算
      // _save 是 fire-and-forget — 按内容条件轮询等待 42000 写点落地
      // (261009-vjf: 装载初存先落地且 positionMs 为 null, "首个非空"
      // 轮询会吃到它 → Expected 42000/Actual null, CI windows-arm64 实锤).
      var loaded = await _waitForSavedSnapshotWhere(
        store,
        (s) => s.items.single.positionMs == 42000,
      );
      expect(loaded!.items.single.positionMs, 42000);

      nowMs += 2000; // 2s < 5s 节流窗口
      engine.position.value = 60000; // 窗口内 → 节流落盘跳过, 盘上仍是 42000
      await Future<void>.delayed(const Duration(milliseconds: 50));

      loaded = await store.load();
      expect(loaded!.items.single.positionMs, 42000);

      // flushForExit 绕过节流 — 强杀前的最终断点落盘.
      await withStore.flushForExit();

      loaded = await store.load();
      expect(loaded!.items.single.positionMs, 60000);
      expect(loaded.lastPlayedPath, 'a.mp4');
    });

    test('未播放 flushForExit — 仅落盘当前快照不抛', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_flush_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final withStore = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(withStore.dispose);

      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 0);
      await engine.stop(); // 停止: current = null

      await withStore.flushForExit();

      final loaded = await store.load();
      expect(loaded, isNotNull);
      expect(loaded!.items, hasLength(2)); // 逻辑队列照常落盘
      expect(loaded.lastPlayedPath, 'a.mp4'); // 停止不清锚
    });

    test('dispose 后 flushForExit no-op 不抛', () async {
      coordinator.dispose();

      await expectLater(coordinator.flushForExit(), completes);
    });

    test('拖动 seek 后立即关窗 — 未确认的 seek 意图取代滞后的引擎镜像'
        ' (UAT ② 回归锁: 拖动 seek 直达 mpv 曾把拖动前位置落成断点)', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_flush_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final withStore = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(withStore.dispose);

      await engine.openPlaylist(['sintel.mkv'], startIndex: 0);
      // 真实时序: 播放到 ~4.1s (镜像已上报); 用户拖到中段, 引擎记录 seek
      // 意图但 mpv 未及回读; 滞后的 time-pos 回流把镜像打回旧值。
      engine.position.value = 4125;
      engine.lastSeekTargetMs = 440000;
      await withStore.flushForExit();

      final loaded = await store.load();
      expect(loaded!.items.single.positionMs, 440000);
    });

    test('拖动 seek 后立刻换曲 — 上一曲断点取未确认的 seek 意图而非滞后的镜像'
        ' (换曲出口与关窗出口同一口径)', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_flush_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final withStore = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(withStore.dispose);

      await engine.openPlaylist(['a.mp4', 'b.mp4'], startIndex: 0);
      engine.position.value = 4125;
      engine.lastSeekTargetMs = 440000;
      // 手动换曲: 引擎 bump queueRevision 时 mpv 事件未到, 意图仍挂着且
      // 属于上一曲 (真实引擎到 start-file 才清; fake 不会自动清).
      await engine.jumpTo(1);
      engine.lastSeekTargetMs = null;
      // 等在途落盘排空 (fake 不清意图, 不能直接 flush — 会把意图写给 b).
      await withStore.flushForExit();

      final loaded = await store.load();
      expect(loaded!.items.first.positionMs, 440000);
      expect(loaded.items.last.positionMs, isNull); // 新曲不继承上一曲意图
    });

    test('拖回开头后立即关窗 — 意图为 0 时清空断点而非保留拖动前位置', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'playlist_flush_test',
      );
      addTearDown(() => _deleteTempDir(tempDir));
      final store = PlaylistStore(resolveDirectory: () async => tempDir);
      final withStore = PlaylistCoordinator(engine: engine, store: store);
      addTearDown(withStore.dispose);

      await engine.openPlaylist(['sintel.mkv'], startIndex: 0);
      engine.position.value = 4125;
      engine.lastSeekTargetMs = 0;
      await withStore.flushForExit();

      final loaded = await store.load();
      expect(loaded!.items.single.positionMs, isNull);
    });
  });

  group('PlaylistStore', () {
    late Directory tempDir;
    late PlaylistStore store;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('playlist_store_test');
      store = PlaylistStore(resolveDirectory: () async => tempDir);
    });

    tearDown(() => _deleteTempDir(tempDir));

    test('save → load 往返保真', () async {
      await store.save(
        PersistedPlaylistSnapshot(
          items: [
            PlaylistItem(
              path: r'D:\v\a.mp4',
              positionMs: 12000,
              durationMs: 90000,
              timestamp: 1700000000000,
            ),
            PlaylistItem(path: r'D:\v\b.mp4'),
          ],
          playMode: PlayMode.shuffle,
        ),
      );

      final loaded = await store.load();

      expect(loaded, isNotNull);
      expect(loaded!.items, hasLength(2));
      expect(loaded.items.first.path, r'D:\v\a.mp4');
      expect(loaded.items.first.positionMs, 12000);
      expect(loaded.items.first.durationMs, 90000);
      expect(loaded.items.first.timestamp, 1700000000000);
      expect(loaded.items.last.positionMs, isNull);
      expect(loaded.playMode, PlayMode.shuffle);
    });

    test('无文件 — load 返回 null', () async {
      expect(await store.load(), isNull);
    });

    test('损坏 JSON — load 返回 null 不抛', () async {
      await File('${tempDir.path}/playlist.json').writeAsString('{broken');

      expect(await store.load(), isNull);
    });

    test('损坏条目跳过, 好条目保留', () async {
      await File('${tempDir.path}/playlist.json').writeAsString(
        '{"version":1,"playMode":"loopAll",'
        '"items":[{"path":"good.mp4"},{"positionMs":"bad"},'
        '"not-a-map",{"path":42}]}',
      );

      final loaded = await store.load();

      expect(loaded, isNotNull);
      expect(loaded!.items, hasLength(1));
      expect(loaded.items.first.path, 'good.mp4');
    });

    test('未知 playMode 回退 loopAll', () async {
      await File('${tempDir.path}/playlist.json').writeAsString(
        '{"version":1,"playMode":"bogus","items":[{"path":"a.mp4"}]}',
      );

      final loaded = await store.load();

      expect(loaded!.playMode, PlayMode.loopAll);
    });

    test('v3 往返保真 — lastPlayedPath 落盘后原样读回', () async {
      await store.save(
        PersistedPlaylistSnapshot(
          items: [PlaylistItem(path: r'D:\v\a.mp4')],
          playMode: PlayMode.loopAll,
          lastPlayedPath: r'D:\v\a.mp4',
        ),
      );

      final loaded = await store.load();

      expect(loaded, isNotNull);
      expect(loaded!.lastPlayedPath, r'D:\v\a.mp4');
    });

    test('v2 文件迁移 — 顶层缺 lastPlayedPath 回退 null, 其余字段完好', () async {
      await File('${tempDir.path}/playlist.json').writeAsString(
        '{"version":2,"playMode":"shuffle","sortKey":"name","sortAscending":false,'
        '"items":[{"path":"a.mp4","positionMs":5000}]}',
      );

      final loaded = await store.load();

      expect(loaded, isNotNull);
      expect(loaded!.lastPlayedPath, isNull);
      expect(loaded.playMode, PlayMode.shuffle);
      expect(loaded.items.single.positionMs, 5000);
    });

    test('lastPlayedPath 类型异常回退 null 不抛', () async {
      await File('${tempDir.path}/playlist.json').writeAsString(
        '{"version":3,"playMode":"loopAll","lastPlayedPath":42,'
        '"items":[{"path":"a.mp4"}]}',
      );

      final loaded = await store.load();

      expect(loaded!.lastPlayedPath, isNull);
    });

    test('lastPlayedPath 为 null 时落盘 JSON 不含该键', () async {
      await store.save(
        PersistedPlaylistSnapshot(
          items: [PlaylistItem(path: r'D:\v\a.mp4')],
          playMode: PlayMode.loopAll,
        ),
      );

      final content = await File('${tempDir.path}/playlist.json')
          .readAsString();

      expect(content.contains('lastPlayedPath'), isFalse);
    });
  });
  group('批量移除 removeEntriesAt (v0.0.7)', () {
    test('停止态批量移除 — 逻辑队列重算 + 引擎降序移除', () async {
      await coordinator.appendEntries(['a.mp4', 'b.mp4', 'c.mp4', 'd.mp4']);
      expect(coordinator.entries.value.length, equals(4));

      await coordinator.removeEntriesAt({0, 2});

      // 逻辑队列剩 a/c 之外的两条, 顺序保持
      expect([
        for (final e in coordinator.entries.value) e.path,
      ], equals(['b.mp4', 'd.mp4']));
      // 引擎批量降序移除 — 2 先于 0 (删除位移安全序)
      expect(engine.batchRemovedIndices, equals([2, 0]));
    });

    test('锚点清理 — 被移除条目是上次播放锚时置空', () async {
      await coordinator.appendEntries(['a.mp4', 'b.mp4']);
      // 锚点条目 b.mp4 (index 1)
      coordinator.lastPlayedPath.value = 'b.mp4';

      await coordinator.removeEntriesAt({1});

      expect(coordinator.lastPlayedPath.value, isNull);
      expect(coordinator.entries.value.length, equals(1));
    });

    test('非锚条目移除不动锚 (path 键防误伤)', () async {
      await coordinator.appendEntries(['a.mp4', 'b.mp4']);
      coordinator.lastPlayedPath.value = 'a.mp4';

      await coordinator.removeEntriesAt({1});

      expect(coordinator.lastPlayedPath.value, equals('a.mp4'));
    });

    test('契合: 批量删除含正在播放条目 — 引擎跳转 + 视图收敛 + 无崩溃', () async {
      // 装载并从 index 0 起播 — coordinator 镜像同步 current
      await coordinator.appendEntries(['a.mp4', 'b.mp4', 'c.mp4']);
      await coordinator.playEntryAt(0);
      await Future<void>.delayed(Duration.zero); // revision 回流
      expect(coordinator.currentIndex.value, equals(0));

      // 批量删除含正在播的 index 0 + 尾部 index 2
      await coordinator.removeEntriesAt({0, 2});
      await Future<void>.delayed(Duration.zero);

      // 视图收敛到剩余条目, 引擎批量同步移除
      expect([
        for (final e in coordinator.entries.value) e.path,
      ], equals(['b.mp4']));
      expect(engine.batchRemovedIndices, equals([2, 0]));
      // 断点孤儿防护: _updateBreakpoint 对已删条目 return — 无异常即通过
    });

    test('空集合与越界索引 — no-op 不落盘不崩', () async {
      await coordinator.appendEntries(['a.mp4']);
      final before = coordinator.entries.value;

      await coordinator.removeEntriesAt({});
      await coordinator.removeEntriesAt({5, -1});

      expect(coordinator.entries.value, same(before));
      expect(engine.removedIndices, isEmpty);
      expect(engine.batchRemovedIndices, isEmpty);
    });
  });
  group('批量删除事件放大治理 (v0.0.9)', () {
    test('装载态批量删除 N 项 — revision 单发收敛 (恰好 +1)', () async {
      await coordinator.appendEntries([
        'a.mp4',
        'b.mp4',
        'c.mp4',
        'd.mp4',
        'e.mp4',
      ]);
      final revisionBefore = engine.queueRevision.value;

      await coordinator.removeEntriesAt({0, 2, 4});

      // 引擎单次批量调用, 降序删除序列内省 (位移安全序)
      expect(engine.batchRemovedIndices, equals([4, 2, 0]));
      // 治理前 N 项 = N 次 touch; 治理后恰好 +1 (单发收敛契约)
      expect(engine.queueRevision.value, equals(revisionBefore + 1));
      // 视图收敛
      expect([
        for (final e in coordinator.entries.value) e.path,
      ], equals(['b.mp4', 'd.mp4']));
    });

    test('批量删除含正在播放条目 — index 收敛 + revision 单发', () async {
      await coordinator.appendEntries(['a.mp4', 'b.mp4', 'c.mp4']);
      await coordinator.playEntryAt(0);
      await Future<void>.delayed(Duration.zero); // revision 回流
      expect(coordinator.currentIndex.value, equals(0));
      final revisionBefore = engine.queueRevision.value;

      await coordinator.removeEntriesAt({0, 2});
      await Future<void>.delayed(Duration.zero);

      expect([
        for (final e in coordinator.entries.value) e.path,
      ], equals(['b.mp4']));
      expect(engine.batchRemovedIndices, equals([2, 0]));
      expect(engine.queueRevision.value, equals(revisionBefore + 1));
    });

    test('混合 valid/越界索引 — coordinator 域先滤, 只删 valid', () async {
      await coordinator.appendEntries(['a.mp4', 'b.mp4', 'c.mp4']);
      final revisionBefore = engine.queueRevision.value;

      await coordinator.removeEntriesAt({0, 5, -1});

      // coordinator 域校验滤掉 5/-1 (entries 长度 3), 引擎只收到 {0}
      expect(engine.batchRemovedIndices, equals([0]));
      expect(engine.queueRevision.value, equals(revisionBefore + 1));
      expect([
        for (final e in coordinator.entries.value) e.path,
      ], equals(['b.mp4', 'c.mp4']));
    });

    test('engine 域越界过滤 — 直接传混合集合只删引擎队列内索引', () async {
      await coordinator.appendEntries(['a.mp4', 'b.mp4', 'c.mp4']);
      final revisionBefore = engine.queueRevision.value;

      await engine.removeFromQueueBatch({0, 5, -1});

      // engine 域校验基于引擎队列长度 (3), 滤掉 5/-1
      expect(engine.batchRemovedIndices, equals([0]));
      expect(engine.queueRevision.value, equals(revisionBefore + 1));
      expect(engine.queuePaths.value, equals(['b.mp4', 'c.mp4']));
    });
  });

  group('sortQueue 迟到 move 事件断点污染 (v0.0.12 V1 — 证伪测试 261009-rp1)', () {
    // 假设 (261009-rp1 PLAN, T1 已证红): sortQueue 完成后 media_kit 迟到的
    // move 事件携带排序前 index (包侧已证实: move() 重排条目后不修正
    // playlist.index, 每个事件 index 保持旧值); 若该事件在引擎抑制期解除
    // 后投递, 桥接 stream.playlist 处理器会**无条件**新建 unmodifiable
    // paths + 写 index + touch revision → Coordinator 收到"新序+旧索引"
    // 陈旧帧, 误判切曲 → 锚点误置 + 未播放条目吸收播放位置 (断点污染).
    //
    // 本用例锁定修复后契约 (T2 引擎清流+重申, FakeEngine 同构): 迟到事件
    // 在抑制清流窗内投递 — 只写镜像不发 revision; 窗末引擎重申权威 index
    // 后单发. 断言: 锚点不被误置 + 未播放条目不吸收播放位置.
    test('排序后清流窗内迟到事件 — 锚点不被误置、他条目不吸收断点', () async {
      var nowMs = 1000000;
      coordinator.clock = () => DateTime.fromMillisecondsSinceEpoch(nowMs);

      // ── 1. 播放中: 队列 [a, x, b], x 在播 (index 1), 播到 42s ──
      await engine.openPlaylist(['a.mp4', 'x.mp4', 'b.mp4'], startIndex: 1);
      engine.duration.value = 100000;
      engine.position.value = 42000; // 首次节流落盘 — x 记 42000 (真实断点)
      expect(coordinator.lastPlayedPath.value, 'x.mp4');
      nowMs += 6000; // 推过节流窗口 — 下一 position tick 独立成窗

      // ── 2. 迟到 move 事件预挂清流窗 — 桥接语义回放 (修复后) ──
      // FakeEngine.sortQueue 的清流 await (Future.delayed(Duration.zero))
      // 是事件循环 timer — 现在登记的 microtask 必在其前投递, 精确落入
      // 抑制窗. 处理器写镜像 (新实例 paths + 排序前 index 旧序 1), 抑制
      // 窗内不发 revision — 有意不 touch queueRevision.
      scheduleMicrotask(() {
        engine.queuePaths.value = List<String>.unmodifiable(<String>[
          'a.mp4',
          'b.mp4',
          'x.mp4',
        ]);
        engine.queueIndex.value = 1; // 旧序索引 (x 在旧序的位置) — 陈旧值
      });

      // ── 3. sortQueue 完成: name 升序 → [a, b, x], x 1→2 ──
      // 清流窗末引擎重申权威 index (2) 后单发 revision — Coordinator 只
      // 见修正帧, current 恒为 x, 无切曲.
      await coordinator.sortEntries(PlaylistSortKey.name);
      expect(coordinator.lastPlayedPath.value, 'x.mp4');
      // 重申生效 — 陈旧旧序索引 1 已被权威值 2 覆盖.
      expect(coordinator.currentIndex.value, 2);

      // ── 4. x 实际仍在播 — 播放推进, 节流窗已过 ──
      engine.position.value = 50000;

      // ── 裁决断言: 正确行为契约 ──
      // 锚点不得被旧序索引误置 — paths[1] 是 b.mp4, 但真在播的仍是 x.
      expect(
        coordinator.lastPlayedPath.value,
        'x.mp4',
        reason:
            '迟到 move 事件 (旧序索引) 不得被误判为切曲 — '
            '锚点仍须指向真在播的 x.mp4',
      );
      // b.mp4 从未播放 — 不得吸收 x 的节流断点 (断点污染主症状:
      // 误判切曲后 coordinator 视 b 为当前条目, 节流落盘把 x 的实时
      // 位置写进 b 的断点元数据).
      final b = coordinator.entries.value.firstWhere((e) => e.path == 'b.mp4');
      expect(b.positionMs, isNull, reason: '未播放条目 b.mp4 不得在误判切曲后吸收 x 的节流断点');
    });
  });
}
