/// 版本号同步守卫 — 关于页的 [kAppVersion] 必须与 pubspec.yaml 的 `version`
/// 一致。手工常量曾漂移两个小版本（0.0.10.1 vs 0.0.12），本测试把"发版时
/// 同步"从约定变成可执行的检查。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/about_content.dart';

void main() {
  test('kAppVersion matches pubspec version (build metadata ignored)', () {
    // Arrange: flutter test 以项目根为工作目录，直接读取 pubspec.yaml。
    final pubspec = File('pubspec.yaml').readAsStringSync();

    // Act: 取顶层 `version:` 行，去掉可能存在的 `+build` 后缀（项目已停用 build 号，
    // 但保留解析以免未来重新启用时误报）。
    final match = RegExp(
      r'^version:\s*([^\s+]+)',
      multiLine: true,
    ).firstMatch(pubspec);

    // Assert
    expect(match?.group(1), kAppVersion);
    expect(kAppVersion, matches(RegExp(r'^\d+\.\d+\.\d+$')));
    final msix = RegExp(
      r'^  msix_version:\s*([\d.]+)',
      multiLine: true,
    ).firstMatch(pubspec);
    expect(msix?.group(1), '$kAppVersion.0');
  });
}
