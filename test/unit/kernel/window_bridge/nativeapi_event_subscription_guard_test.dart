/// 契约 1 守卫测试:window_bridge 源码零 nativeapi 事件订阅(CONTRACT.md 契约 1)。
///
/// 扫描型守卫 — 与 test/l10n/arb_completeness_test.dart 同构(仓内既有扫描型
/// 不变量测试):递归扫描 lib/kernel/window_bridge 全部 .dart,剥离注释后匹配
/// 事件订阅调用形状黑名单 + nativeapi import 门。任何向本层引入 nativeapi
/// 事件订阅形状的改动在 CI 当场打红,而不是运行时才暴露卡顿根因。
///
/// 守卫自证(研究 Pitfall 7「守卫必须有牙」):
/// 1. 违规样本自检红 — 合成违规串必须命中,黑名单/门失效时守卫自身先红;
/// 2. landmine 免疫钉死 — nativeapi_window.dart:106 的载重注释(记录刻意
///    避开的 WindowMessageDispatcher 税)剥离后必须零命中,守卫不得误伤
///    自己的规格文档;
/// 3. 扫描 sanity — 文件集为空或放行锚缺失时守卫先红,防止错误工作目录下
///    空扫恒绿。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// nativeapi 事件订阅调用形状黑名单 — 契约 1「零订阅」的机器形态。
///
/// `.addListener(` 是调用形状(点前缀 + 开括号);onWindowEvent /
/// addEventListener / startEventListening / addMessageHandler / EventEmitter
/// 为裸词;WindowMessageDispatcher 收窄为调用形状(后跟 `(` 或 `.`)—
/// 注释里「WindowMessageDispatcher handler」这种带空格的叙述不命中,与
/// 注释剥离([stripComments])构成双保险。
final RegExp _subscriptionShapePattern = RegExp(
  r'\.addListener\(|onWindowEvent|addEventListener|startEventListening|'
  r'addMessageHandler|EventEmitter|WindowMessageDispatcher(?=[(.])',
);

/// 层内唯一放行的 nativeapi import — port/nativeapi_window.dart 的命令通道
/// import(基线核实:全层仅此 1 处 nativeapi import @f5c3e118)。
const String _allowlistedImportLine =
    "import 'package:nativeapi/nativeapi.dart' as na;";

/// 拥有放行 import 的文件(包根相对路径,/ 分隔)。
const String _allowlistedImportPath =
    'lib/kernel/window_bridge/port/nativeapi_window.dart';

/// 剥离注释 — 守卫不被自家文档误伤的关键(nativeapi_window.dart:106 landmine)。
///
/// 先剥整行注释(trim 后以 // 开头,覆盖 // 与 ///),再剥行内从 // 起到
/// 行尾;但 // 前紧邻 `:` 时除外 — 防止误伤字符串里的 URL(如 https://)。
/// 剥离不求语法完美:多剥只会把潜在违规一并去掉,少剥有 WindowMessageDispatcher
/// 的调用形状收窄兜底,两个方向都不产生漏报。
String stripComments(String source) {
  final kept = <String>[];
  for (final line in source.split('\n')) {
    // 整行注释(含 /// doc)— 全剥。
    if (line.trimLeft().startsWith('//')) continue;
    final slashIdx = line.indexOf('//');
    // 行内注释:剥离 // 起到行尾;紧邻 : 属于 URL 文本(http://),不剥。
    if (slashIdx > 0 && line[slashIdx - 1] != ':') {
      kept.add(line.substring(0, slashIdx));
    } else {
      kept.add(line);
    }
  }
  return kept.join('\n');
}

/// 扫描(已剥注释的)Dart 源码,返回带行号的黑名单命中列表 — 供 reason: 诊断。
List<String> findEventSubscriptionViolations(String strippedSource) {
  final hits = <String>[];
  final lines = strippedSource.split('\n');
  for (var i = 0; i < lines.length; i++) {
    for (final match in _subscriptionShapePattern.allMatches(lines[i])) {
      hits.add('第 ${i + 1} 行命中 "${match.group(0)}"');
    }
  }
  return hits;
}

/// import 门:层内禁止 package:nativeapi import,唯一豁免 =
/// [_allowlistedImportPath] 的命令通道 import(整行精确匹配)。返回违规
/// import 行(已 trim)— 放行文件内的其他 nativeapi import 同样算违规。
List<String> findForbiddenNativeapiImports(
  String strippedSource,
  String normalizedPath,
) {
  final importLines = strippedSource
      .split('\n')
      .map((line) => line.trim())
      .where((line) => line.contains('package:nativeapi'))
      .toList();
  if (importLines.isEmpty) return const [];
  final isAllowlistedFile = normalizedPath == _allowlistedImportPath;
  return [
    for (final line in importLines)
      if (!(isAllowlistedFile && line == _allowlistedImportLine)) line,
  ];
}

void main() {
  final bridgeDir = Directory('lib/kernel/window_bridge');

  // 递归收集层内全部 .dart(包根相对路径、统一 / 分隔、稳定排序)。
  final dartFiles =
      bridgeDir
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'))
          .map((file) => file.path.replaceAll('\\', '/'))
          .toList()
        ..sort();

  // sanity — 空扫即绿不是守卫:文件集为空或放行锚缺失时先红,暴露环境问题。
  test('sanity: 层内源码树非空且放行文件在位', () {
    expect(
      dartFiles,
      isNotEmpty,
      reason:
          'lib/kernel/window_bridge 下未扫到任何 .dart — flutter test 必须从包根运行,'
          '否则守卫是空扫,恒绿失守',
    );
    expect(
      dartFiles,
      contains(_allowlistedImportPath),
      reason: '放行文件 $_allowlistedImportPath 缺失 — import 门失去锚点,守卫语义不完整',
    );
  });

  // 真实源码树扫描:顶层 for 逐文件生成 test() 使失败点名违规文件(analog 同构)。
  for (final path in dartFiles) {
    test('$path 契约 1:零 nativeapi 事件订阅且 import 门合规', () {
      final stripped = stripComments(File(path).readAsStringSync());
      final violations = findEventSubscriptionViolations(stripped);
      expect(
        violations,
        isEmpty,
        reason:
            '契约 1: $path 含疑似 nativeapi 事件订阅 — nativeapi 在窗口线程逐步构建'
            '并投递 moved/resized 事件,是边缘拖拽「内容追边框」的根因,本层三平台'
            '统一零订阅(几何检测走 WindowMetricsObserver):$violations',
      );
      final importViolations = findForbiddenNativeapiImports(stripped, path);
      expect(
        importViolations,
        isEmpty,
        reason:
            '契约 1: $path 越界 import — 层内唯一放行是 port/nativeapi_window.dart '
            '的命令通道 import(整行须为 $_allowlistedImportLine):$importViolations',
      );
    });
  }

  // 自检红 — 守卫必须有牙:合成违规必须命中,否则黑名单/门已失效,守卫不可信。
  test('自检红:违规样本命中黑名单与 import 门(证明有牙)', () {
    const violatingSource = '''
class BogusWindow {
  void bind(Object emitter) {
    emitter.addListener(() {}); // 调用形状违规
    track(onWindowEvent); // 裸词违规
    register(EventEmitter()); // 裸词违规
  }
}
''';
    final violations = findEventSubscriptionViolations(
      stripComments(violatingSource),
    );
    expect(
      violations,
      isNotEmpty,
      reason:
          '自检红失败:合成违规源零命中 — 黑名单匹配已失效,守卫不可信,'
          '请先修匹配再信任真实树扫描结果',
    );

    const violatingImport = '''
import 'package:nativeapi/event_stream.dart' as events;
''';
    final importViolations = findForbiddenNativeapiImports(
      stripComments(violatingImport),
      'lib/kernel/window_bridge/service/bogus.dart',
    );
    expect(
      importViolations,
      isNotEmpty,
      reason: '自检红失败:合成越界 import 未被命中 — import 门已失效',
    );
  });

  // landmine 免疫钉死:载重注释剥离后零命中 — 该注释是对刻意避开的
  // dispatcher 税的文档,永久保留,守卫不得逼人删规格。
  test('landmine 免疫: nativeapi_window.dart:106 载重注释剥离后零命中', () {
    const landmineComment = '''
    // Windows:走 runner 导出符号 + WM_GETMINMAXINFO,不走 nativeapi 的
    // minimumSize setter — 后者注册 WindowMessageDispatcher handler 时对
    // 宿主窗口做 GWLP_WNDPROC 全量替换,拖拽热路径每条消息都付 dispatcher
    // 互斥锁税(事件钩子家族问题:libnativeapi/nativeapi#40;修复经
    // nativeapi-core PR #96/#97 + Dart PR #43,发版后重估此绕行)。
''';
    final violations = findEventSubscriptionViolations(
      stripComments(landmineComment),
    );
    expect(
      violations,
      isEmpty,
      reason:
          'landmine 免疫失败:载重注释被守卫误伤 — 注释剥离或 WindowMessageDispatcher '
          '调用形状收窄已破坏,守卫会逼人删除刻意避开的 dispatcher 税文档,请先修复',
    );
  });
}
