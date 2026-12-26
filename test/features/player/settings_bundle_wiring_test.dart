/// 「引擎换片信号接进设置服务包」接线的回归锁（VID-03 / 02-06）。
///
/// 组合根 `lib/features/player/player_feature.dart` 的 `_buildPlayerScreen`
/// 把 `SettingsServicesBundle` 构造一次并缓存 —— 它不在任何测试进程内执行，
/// 去掉那一行 `queueRevision:` 没有任何行为用例会红。
///
/// 这把锁把组合根当纯文本审读：`SettingsServicesBundle(` 的实参里出现
/// `queueRevision:`，且取值来自引擎（`engine.queueRevision`）。匹配容忍空白
/// 与换行、不绑行号；注释与字符串内容不参与计数。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// 去掉行注释、块注释与字符串字面量 — 注释与字符串内容不参与计数。
String stripCommentsAndStrings(String source) {
  final buffer = StringBuffer();
  var index = 0;
  while (index < source.length) {
    final rest = source.length - index;
    if (rest >= 2 && source.startsWith('//', index)) {
      final end = source.indexOf('\n', index);
      index = end < 0 ? source.length : end;
      continue;
    }
    if (rest >= 2 && source.startsWith('/*', index)) {
      final end = source.indexOf('*/', index + 2);
      index = end < 0 ? source.length : end + 2;
      continue;
    }
    final char = source[index];
    if (char == "'" || char == '"') {
      final quote = char;
      index++;
      while (index < source.length && source[index] != quote) {
        if (source[index] == r'\') index++;
        index++;
      }
      index++;
      buffer.write('""');
      continue;
    }
    buffer.write(char);
    index++;
  }
  return buffer.toString();
}

/// 从 [start]（左括号之后）起取出配平的实参原文。
String balancedArguments(String source, int start) {
  var depth = 1;
  for (var i = start; i < source.length; i++) {
    final char = source[i];
    if (char == '(') depth++;
    if (char == ')') {
      depth--;
      if (depth == 0) return source.substring(start, i);
    }
  }
  return source.substring(start);
}

void main() {
  const path = 'lib/features/player/player_feature.dart';

  test(
    'the composition root passes the engine queue revision to the bundle',
    () {
      final source = File(path).readAsStringSync();
      final text = stripCommentsAndStrings(source);

      const call = 'SettingsServicesBundle(';
      var index = text.indexOf(call);
      expect(index, isNonNegative, reason: '$path 里没有 $call 构造（接线锁失效）');

      var wired = false;
      while (index >= 0) {
        final args = balancedArguments(text, index + call.length);
        if (args.contains('queueRevision:') &&
            args.contains('engine.queueRevision')) {
          wired = true;
        }
        index = text.indexOf(call, index + call.length);
      }

      expect(
        wired,
        isTrue,
        reason: 'SettingsServicesBundle( 的实参里没有来自引擎的 queueRevision:',
      );
    },
  );
}
