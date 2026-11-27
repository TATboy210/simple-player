/// DWM 框架抑制桥的源码契约锁（FFI-free，CI 可跑）— 03-02 FS-01② D-02 路线 A。
///
/// 扫描型守卫 — 沿 nativeapi_event_subscription_guard_test.dart 的源码扫描
/// 先例（读源文本 + stripComments 后断言），把 D-02「三属性同事务」机械锁进
/// 源码形态，任何悄悄退化（属性写被拆走、常量被改、签名被扩）当场打红：
///
/// 1. corner preference 三常量在位：属性 `DWMWA_WINDOW_CORNER_PREFERENCE` = 33、
///    `DWMWCP_DONOTROUND` = 1、`DWMWCP_ROUND` = 2（常量名沿仓内
///    `_dwmwaXxx`/`_dwmwcpXxx` 形态；值逐一对照 Windows SDK dwmapi.h）；
/// 2. `_dwmSetWindowAttribute(` 调用点恰 3 处（剔除 external 声明行）——
///    NCRENDERING + BORDER_COLOR + CORNER 三属性同事务的机械形态；
/// 3. `setDwmFrameSuppressed` 公开签名不变（int hwnd + {required bool
///    suppressed} 返回 bool）— 端口调用方零改动。
///
/// 调用点口径（2026-11-28 checker 实测钉死）：改前 2 个调用点 + 1 处
/// external 声明 = 全源出现 3 处；改后 3 个调用点 + 1 处声明 = 4 处。
/// 声明行若计入会使 RED 阶段断言已绿（3=3）、GREEN 正确实现反而变红 —
/// 机械锁必须按「剔除声明行的调用点」口径落。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 被锁定的桥源文件（包根相对路径）。
const String _bridgePath = 'lib/kernel/bridge/win32/dwm_frame_bridge.dart';

/// 剥离注释 — 沿 nativeapi_event_subscription_guard_test.dart 同款算法：
/// 整行注释（含 /// doc）全剥；行内从 // 起剥到行尾；// 前紧邻 `:` 属
/// URL 文本（https://）不剥。剥离不求语法完美：多剥只会把潜在违规一并去掉，
/// 少剥有调用形状收窄（本文件按行匹配 `_dwmSetWindowAttribute(`）兜底。
String stripComments(String source) {
  final kept = <String>[];
  for (final line in source.split('\n')) {
    // 整行注释（含 /// doc）— 全剥。
    if (line.trimLeft().startsWith('//')) continue;
    final slashIdx = line.indexOf('//');
    // 行内注释：剥离 // 起到行尾；紧邻 : 属于 URL 文本，不剥。
    if (slashIdx > 0 && line[slashIdx - 1] != ':') {
      kept.add(line.substring(0, slashIdx));
    } else {
      kept.add(line);
    }
  }
  return kept.join('\n');
}

/// 统计（已剥注释的）源码中 `_dwmSetWindowAttribute(` 的调用点数 —
/// 剔除 `external` 声明行（声明行含 `external int _dwmSetWindowAttribute(`，
/// 按行判定）。口径契约见文件头注释。
int countAttributeCallSites(String strippedSource) {
  return strippedSource
      .split('\n')
      .where((line) => line.contains('_dwmSetWindowAttribute('))
      .where((line) => !line.contains('external'))
      .length;
}

/// 全源出现总数（含 external 声明行）— 调用点口径的交叉核对面。
int countAttributeOccurrences(String strippedSource) {
  return '_dwmSetWindowAttribute('.allMatches(strippedSource).length;
}

void main() {
  late String stripped;

  setUpAll(() {
    final file = File(_bridgePath);
    expect(
      file.existsSync(),
      isTrue,
      reason:
          '桥源文件 $_bridgePath 不存在 — flutter test 必须从包根运行，'
          '否则扫描是空扫，恒绿失守',
    );
    stripped = stripComments(file.readAsStringSync());
  });

  test('sanity: 桥源文件非空且含扫描锚', () {
    expect(
      stripped.trim(),
      isNotEmpty,
      reason: '$_bridgePath 剥注释后为空 — 扫描锚失效，守卫不可信',
    );
    expect(
      stripped,
      contains('setDwmFrameSuppressed'),
      reason: '公开入口缺失 — 被锁文件可能已换名，契约锁需同步迁移而非空转',
    );
    expect(
      stripped,
      contains('_dwmSetWindowAttribute'),
      reason: 'FFI 绑定缺失 — 被锁文件可能已换名，契约锁需同步迁移而非空转',
    );
  });

  test('corner preference 三常量在位（属性 33 / DONOTROUND 1 / ROUND 2）', () {
    // 常量名沿仓内 _dwmwaXxx/_dwmwcpXxx 形态；值逐一对照 SDK dwmapi.h。
    expect(
      stripped,
      contains('const int _dwmwaWindowCornerPreference = 33;'),
      reason:
          'DWMWA_WINDOW_CORNER_PREFERENCE(33) 缺失或值漂移 — 四角防线'
          '（D-02 路线 A）依赖该属性号，勿凭记忆改',
    );
    expect(
      stripped,
      contains('const int _dwmwcpDoNotRound = 1;'),
      reason: 'DWMWCP_DONOTROUND(1) 缺失或值漂移 — 全屏期间方角语义',
    );
    expect(
      stripped,
      contains('const int _dwmwcpRound = 2;'),
      reason:
          'DWMWCP_ROUND(2) 缺失或值漂移 — 退出恢复语义须与 init 装配'
          ' applyCornerPreference(ROUND) 一致',
    );
  });

  test('_dwmSetWindowAttribute 调用点恰 3 处（剔除 external 声明行）', () {
    final callSites = countAttributeCallSites(stripped);
    final total = countAttributeOccurrences(stripped);
    expect(
      callSites,
      3,
      reason:
          '三属性同事务（D-02）要求 NCRENDERING_POLICY + BORDER_COLOR + '
          'CORNER_PREFERENCE 各恰一次属性写；调用点 = $callSites — 属性写被'
          '增删即事务形态漂移',
    );
    expect(
      total,
      4,
      reason:
          '全源出现总数（含 1 处 external 声明）应为调用点 3 + 声明 1 = 4，'
          '实际 $total — 若声明行形态变化，请同步修本锁的剔除口径',
    );
  });

  test('自检红：调用点计数器有牙（合成样本命中判定）', () {
    // 守卫必须有牙（沿订阅守卫先例）：合成 2 调用点 + 1 声明必须被数出 2，
    // 否则计数器已失效，真实树扫描结果不可信。
    const synthetic = '''
external int _dwmSetWindowAttribute(
  int hwnd,
  int attribute,
);
final a = _dwmSetWindowAttribute(1, 2, p, 4);
final b = _dwmSetWindowAttribute(1, 2, p, 4);
''';
    expect(countAttributeCallSites(stripComments(synthetic)), 2);
  });

  test('setDwmFrameSuppressed 公开签名不变 — 端口调用方零改动', () {
    expect(
      stripped,
      contains(
        'bool setDwmFrameSuppressed(int hwnd, {required bool suppressed})',
      ),
      reason:
          '公开签名漂移 — NativeWindow 端口与适配器按此签名调用，'
          '扩参/改名须走端口契约评审而非就地变更',
    );
  });
}
