// ignore_for_file: prefer-async-await, avoid-passing-async-when-sync-expected
import 'dart:async' show unawaited;
import 'dart:io' show Process, ProcessResult;

import 'package:flutter/foundation.dart';

import '../diagnostics/kernel_logger.dart';

final _log = KernelLogger.I;

/// 路径工具函数
///
/// 统一的文件名提取，替代 4 处不一致的 split 逻辑。
///
/// Contract:
/// - Pure static utility class — no I/O for `basename`/`dirname`.
/// - `openFileLocation` has platform side effects (launches file manager).
/// - Handles both Unix (`/`) and Windows (`\`) path separators.
class PathUtils {
  PathUtils._();

  /// 从完整路径中提取文件名
  ///
  /// 兼容 Unix (/)、Windows (\) 和混合分隔符路径。
  /// 用 lastIndexOf 单次定位分隔符，避免旧版双重 split + 中间列表分配。
  ///
  /// - `path`: full file path with any separator style.
  /// - Returns: the filename portion after the last separator.
  /// - Returns [path] unchanged if no separator is found.
  ///
  /// Examples:
  /// `'C:/Videos/movie.mkv'` → `'movie.mkv'`
  /// `'/home/user/video.mp4'` → `'video.mp4'`
  /// `'song.mp3'` → `'song.mp3'`
  static String basename(String path) {
    // 从末尾找最后一个 / 或 \
    var lastSep = -1;
    for (var i = path.length - 1; i >= 0; i--) {
      final c = path.codeUnitAt(i);
      if (c == 0x2F || c == 0x5C) {
        // '/' or '\'
        lastSep = i;
        break;
      }
    }
    return lastSep >= 0 ? path.substring(lastSep + 1) : path;
  }

  /// 从完整路径中提取目录路径
  ///
  /// - `path`: full file path with any separator style.
  /// - Returns: the directory portion before the last separator.
  /// - Returns `'.'` when [path] contains no directory separator.
  ///
  /// Examples:
  /// `'C:/Videos/movie.mkv'` → `'C:/Videos'`
  /// `'song.mp3'` → `'.'`
  static String dirname(String path) {
    var lastSep = -1;
    for (var i = path.length - 1; i >= 0; i--) {
      final c = path.codeUnitAt(i);
      if (c == 0x2F || c == 0x5C) {
        lastSep = i;
        break;
      }
    }
    return lastSep >= 0 ? path.substring(0, lastSep) : '.';
  }

  /// 打开文件所在目录（平台感知）
  ///
  /// - `path`: full file path; its parent directory will be opened.
  /// - `runner`: optional injectable process runner for testing; defaults to [Process.run].
  /// - Side effect: launches the platform file manager (explorer/xdg-open/open).
  /// - No-op with a warning log on unsupported platforms.
  static void openFileLocation(
    String path, {
    Future<void> Function(String, List<String>)? runner,
  }) {
    final run = runner ?? Process.run;
    final dir = dirname(path);
    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        run('explorer', [dir]);
      case TargetPlatform.linux:
        run('xdg-open', [dir]);
      case TargetPlatform.macOS:
        run('open', [dir]);
      default:
        _log.w('openFileLocation: unsupported platform');
    }
  }

  /// 测试缝：替换 [openUrl] 的进程启动器（默认 [Process.run]）。
  ///
  /// 关于页的端到端测试经真实设置面板触发点击，无法把启动器从构造参数
  /// 一路穿到 [openUrl]，故提供静态替换点；生产代码不得赋值。
  @visibleForTesting
  static Future<ProcessResult> Function(String command, List<String> arguments)?
  debugUrlRunner;

  /// 入口校验拒绝的字符 —— 空白、控制字符（C0 与 DEL），以及 `cmd` 会
  /// 解释的元字符 `" & | < > ^`。
  ///
  /// Windows 分支把 URL 原样交给 `cmd /c start`，这些字符都由 shell 解释；
  /// 校验先于平台分支，Linux/macOS 分支（不经 shell）受同一道校验约束。
  static final RegExp _forbiddenUrlChars = RegExp(r'[\s\x00-\x1F\x7F"&|<>^]');

  /// [openUrl] 的入口校验 —— 通过返回 true，否则调用方不得启动。
  ///
  /// - 非空，且不含 [_forbiddenUrlChars]；
  /// - 不含 `%…%`（`cmd` 的环境变量展开形态）：出现两个及以上 `%` 即
  ///   拒绝，单个百分号编码（如 `%20`）放行；
  /// - 可解析为 URI，scheme 为 http/https，host 非空。
  static bool _isLaunchableUrl(String url) {
    if (url.isEmpty || _forbiddenUrlChars.hasMatch(url)) return false;
    if (url.indexOf('%') != url.lastIndexOf('%')) return false;
    final uri = Uri.tryParse(url);
    return uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
  }

  /// 用系统默认浏览器打开外部 URL（平台感知）。
  ///
  /// - `url`: http(s) 外链。入口处先校验（见 [_isLaunchableUrl]）：空串、
  ///   空白/控制字符、`cmd` 元字符 `" & | < > ^`、`%…%` 环境变量展开形态、
  ///   非 http(s) scheme 或无 host 的一律拒绝 —— 不启动，走
  ///   `report(false, 'rejected url')`，日志不带 URL 原文。调用方的常量
  ///   来源约束照旧（本项目内只有「关于」页的社交链接常量表调用）。
  /// - `onLaunched`: 可选的结果回调。`true` = 平台启动器接受了打开请求
  ///   （浏览器已交给系统）；`false` = 没能发起打开 —— 入口校验拒绝、平台
  ///   不支持、启动器进程无法启动、或启动器以非零退出码结束。走到启动器的
  ///   三种结果（成功、非零退出码、启动失败）在 [openUrl] 返回之后的异步
  ///   续体里回调；入口校验拒绝与平台不支持两个分支不启动进程，回调在
  ///   [openUrl] 返回前同步调用。网站是否可达不在判定之内（请求由浏览器
  ///   发出）。
  /// - Side effect: 启动平台浏览器（cmd start / xdg-open / open）。
  /// - Fire-and-forget：启动失败只记 warn 日志，绝不外抛（点链接失败
  ///   不应打断设置面板交互）。
  /// - No-op with a warning log on unsupported platforms.
  static void openUrl(String url, {ValueChanged<bool>? onLaunched}) {
    final run = debugUrlRunner ?? Process.run;

    /// 失败/不支持统一记 warn 日志，并把结果交给调用方（如有）。
    void report(bool launched, String reason, [Object? error]) {
      _log.w(
        'openUrl: $reason',
        context: {if (error != null) 'error': error.toString()},
      );
      onLaunched?.call(launched);
    }

    Future<void> launch(String command, List<String> arguments) async {
      try {
        final result = await run(command, arguments);
        if (result.exitCode != 0) {
          report(false, 'launcher exited with code ${result.exitCode}');
          return;
        }
        onLaunched?.call(true);
      } on Object catch (error) {
        report(false, 'failed to launch browser', error);
      }
    }

    // 入口校验先于平台分支：三个平台分支拿到的都是已放行的 URL。拒绝时
    // 日志只记固定原因，不带 URL 原文（被拒输入可能就是恶意构造的内容）。
    if (!_isLaunchableUrl(url)) {
      report(false, 'rejected url');
      return;
    }

    switch (defaultTargetPlatform) {
      case TargetPlatform.windows:
        // start 是 cmd 内建命令（不是可执行文件），必须经 cmd /c 调用；
        // 空串参数占位防止 URL 里的 # 等字符被 start 当窗口标题解析。
        unawaited(launch('cmd', ['/c', 'start', '', url]));
      case TargetPlatform.linux:
        unawaited(launch('xdg-open', [url]));
      case TargetPlatform.macOS:
        unawaited(launch('open', [url]));
      default:
        report(false, 'unsupported platform');
    }
  }
}
