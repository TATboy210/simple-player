import 'dart:io' show ProcessException, ProcessResult;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/utils/path_utils.dart';

void main() {
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });
  group('PathUtils.basename', () {
    test('Windows path with backslashes', () {
      expect(PathUtils.basename(r'C:\Videos\movie.mkv'), 'movie.mkv');
    });

    test('Unix path with forward slashes', () {
      expect(PathUtils.basename('/home/user/video.mp4'), 'video.mp4');
    });

    test('mixed separators', () {
      expect(PathUtils.basename(r'C:/Videos\movie.mkv'), 'movie.mkv');
    });

    test('filename only (no directory)', () {
      expect(PathUtils.basename('song.mp3'), 'song.mp3');
    });

    test('deeply nested path', () {
      expect(PathUtils.basename('/a/b/c/d/e/f/file.txt'), 'file.txt');
    });

    test('trailing separator returns empty', () {
      expect(PathUtils.basename('/home/user/'), '');
    });

    test('root path', () {
      expect(PathUtils.basename('/'), '');
    });

    test('empty string', () {
      expect(PathUtils.basename(''), '');
    });

    test('Windows drive root', () {
      expect(PathUtils.basename(r'C:\'), '');
    });

    test('path with spaces', () {
      expect(PathUtils.basename(r'C:\My Documents\my file.txt'), 'my file.txt');
    });

    test('path with unicode characters', () {
      expect(PathUtils.basename('/视频/测试.mp4'), '测试.mp4');
    });
  });

  group('PathUtils.openFileLocation', () {
    test('calls runner with explorer on Windows', () {
      String? calledCmd;
      List<String>? calledArgs;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      PathUtils.openFileLocation(
        r'C:\Videos\movie.mkv',
        runner: (cmd, args) async {
          calledCmd = cmd;
          calledArgs = args;
        },
      );

      expect(calledCmd, 'explorer');
      expect(calledArgs, [r'C:\Videos']);
    });

    test('calls runner with xdg-open on Linux', () {
      String? calledCmd;
      List<String>? calledArgs;
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      PathUtils.openFileLocation(
        '/home/user/video.mp4',
        runner: (cmd, args) async {
          calledCmd = cmd;
          calledArgs = args;
        },
      );

      expect(calledCmd, 'xdg-open');
      expect(calledArgs, ['/home/user']);
    });

    test('calls runner with open on macOS', () {
      String? calledCmd;
      List<String>? calledArgs;
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      PathUtils.openFileLocation(
        '/Users/dev/movie.mp4',
        runner: (cmd, args) async {
          calledCmd = cmd;
          calledArgs = args;
        },
      );

      expect(calledCmd, 'open');
      expect(calledArgs, ['/Users/dev']);
    });

    test('does not call runner on unsupported platform (Android)', () {
      var called = false;
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      PathUtils.openFileLocation(
        '/sdcard/video.mp4',
        runner: (cmd, args) async {
          called = true;
        },
      );

      expect(called, isFalse);
    });

    test('extracts dirname correctly for runner', () {
      String? calledArgs;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      PathUtils.openFileLocation(
        r'D:\Movies\sub\clip.mkv',
        runner: (cmd, args) async {
          calledArgs = args[0];
        },
      );

      expect(calledArgs, r'D:\Movies\sub');
    });
  });

  group('PathUtils.openUrl', () {
    late List<(String command, List<String> arguments)> calls;
    late int exitCode;
    late Object? launchError;

    setUp(() {
      calls = [];
      exitCode = 0;
      launchError = null;
      // 假启动器：只录制调用，永不启动真实进程。
      PathUtils.debugUrlRunner = (command, arguments) {
        calls.add((command, arguments));
        if (launchError != null) {
          return Future<ProcessResult>.error(launchError!);
        }
        return Future<ProcessResult>.value(ProcessResult(7, exitCode, '', ''));
      };
    });

    tearDown(() {
      PathUtils.debugUrlRunner = null;
    });

    /// 在 [platform] 分支上打开 [url]，放行内部异步链后返回结果回调收到的值。
    Future<List<bool>> launch(
      String url, {
      TargetPlatform platform = TargetPlatform.windows,
    }) async {
      debugDefaultTargetPlatformOverride = platform;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final results = <bool>[];
      PathUtils.openUrl(url, onLaunched: results.add);
      await Future<void>.delayed(Duration.zero);
      return results;
    }

    test('Windows: cmd start carries the URL after the empty title', () async {
      final results = await launch('https://example.invalid/x#top');

      expect(calls.single.$1, 'cmd');
      expect(calls.single.$2, [
        '/c',
        'start',
        '',
        'https://example.invalid/x#top',
      ]);
      expect(results, [true]);
    });

    test('Linux: xdg-open with the URL', () async {
      final results = await launch(
        'https://example.invalid/',
        platform: TargetPlatform.linux,
      );

      expect(calls.single.$1, 'xdg-open');
      expect(calls.single.$2, ['https://example.invalid/']);
      expect(results, [true]);
    });

    test('macOS: open with the URL', () async {
      final results = await launch(
        'https://example.invalid/',
        platform: TargetPlatform.macOS,
      );

      expect(calls.single.$1, 'open');
      expect(results, [true]);
    });

    test('非零退出码 → 没能发起打开', () async {
      exitCode = 1;
      final results = await launch('https://example.invalid/');

      expect(results, [false]);
    });

    test('启动器进程无法启动（抛异常）→ 没能发起打开', () async {
      launchError = const ProcessException('cmd', [], 'access denied', 5);
      final results = await launch('https://example.invalid/');

      expect(results, [false]);
    });

    test('不支持的平台：不调用启动器，结果为 false', () async {
      final results = await launch(
        'https://example.invalid/',
        platform: TargetPlatform.android,
      );

      expect(calls, isEmpty);
      expect(results, [false]);
    });

    test('没有结果回调且启动失败时同样不外抛', () async {
      exitCode = 1;
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      PathUtils.openUrl('https://example.invalid/');
      await Future<void>.delayed(Duration.zero);

      expect(calls, hasLength(1));
    });
  });
}
