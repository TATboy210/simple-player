/// 进程静态事实 —— 启动期写入运行环境报告的条目。
///
/// 自组合根 `lib/main.dart` 原样迁出（IN-04：main.dart 越过项目「文件
/// < 500 行」约定）：函数体逐字不变，仅可见性由库私有改为公开。
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import 'runtime_environment_report.dart';

/// 进程静态事实 — 引擎侧 (render/decode) 条目由 MpvKitEngine 运行期补齐.
void recordStaticEnvironment() {
  RuntimeEnvironmentReport.I
    ..record('started', DateTime.now().toIso8601String())
    ..record(
      'build',
      kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
    )
    ..record(
      'os',
      '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    )
    ..record('cpus', '${Platform.numberOfProcessors}')
    ..record('locale', Platform.localeName);
}
