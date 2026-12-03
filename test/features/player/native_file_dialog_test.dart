import 'package:flutter_test/flutter_test.dart';
import 'package:nativeapi/nativeapi.dart' show FileDialogResult;
import 'package:simple_player_flutter/features/player/native_file_dialog_adapters.dart';

/// nativeapi FileDialog 结果映射的行为锁定。
///
/// FFI 调用本身需真机（原生库 + 交互式对话框）；此处锁 Dart 侧的纯映射
/// 契约：accepted=首个路径、cancelled=null（用户取消）、failed/none=StateError。
void main() {
  group('NativeapiOpenDialog.mapResult', () {
    test('accepted → 返回首个路径', () {
      expect(
        NativeapiOpenDialog.mapResult(FileDialogResult.accepted, [
          r'D:\media\movie.mkv',
          r'D:\media\other.mkv',
        ], null),
        r'D:\media\movie.mkv',
      );
    });

    test('cancelled → null（用户取消，与 gateway 契约一致）', () {
      expect(
        NativeapiOpenDialog.mapResult(FileDialogResult.cancelled, [], null),
        isNull,
      );
    });

    test('failed → StateError 携带 lastError', () {
      expect(
        () => NativeapiOpenDialog.mapResult(
          FileDialogResult.failed,
          [],
          'COM dialog boom',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('COM dialog boom'),
          ),
        ),
      );
    });

    test('failed 且无 lastError → StateError 带 no detail 兜底', () {
      expect(
        () => NativeapiOpenDialog.mapResult(FileDialogResult.failed, [], null),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('no detail'),
          ),
        ),
      );
    });

    test('none → StateError（open() 声称成功但结果未定型）', () {
      expect(
        () => NativeapiOpenDialog.mapResult(FileDialogResult.none, [], null),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('showSystemOpenDialog 路由（2026-12-03 file_picker 退役 — nativeapi 全平台，注入 seam 驱动）', () {
    tearDown(() {
      systemOpenDialogIsWindowsOverride = null;
      RunnerFileDialog.showDelegate = null;
      NativeapiOpenDialog.showDelegate = null;
    });

    test('Windows + runner 正常返回 → 原路径（兜底不被调）', () async {
      systemOpenDialogIsWindowsOverride = () => true;
      String? capturedSpec;
      bool? capturedLock;
      RunnerFileDialog.showDelegate =
          ({
            required String extensionSpec,
            required bool lockParentWindow,
          }) async {
            capturedSpec = extensionSpec;
            capturedLock = lockParentWindow;
            return r'D:\media\runner.mkv';
          };
      var nativeapiCalled = false;
      NativeapiOpenDialog.showDelegate =
          ({required List<String> extensions}) async {
            nativeapiCalled = true;
            return r'D:\media\nativeapi.mkv';
          };

      final result = await showSystemOpenDialog(extensions: const ['mkv']);

      expect(result, r'D:\media\runner.mkv');
      expect(capturedSpec, 'mkv');
      expect(capturedLock, isFalse);
      expect(nativeapiCalled, isFalse);
    });

    test(
      'Windows + fallback 哨兵 → nativeapi 兜底被调（2026-12-03 file_picker 退役切换）',
      () async {
        systemOpenDialogIsWindowsOverride = () => true;
        RunnerFileDialog.showDelegate = ({
          required String extensionSpec,
          required bool lockParentWindow,
        }) => Future.value(RunnerFileDialog.fallback);
        List<String>? pickedExtensions;
        NativeapiOpenDialog.showDelegate =
            ({required List<String> extensions}) async {
              pickedExtensions = extensions;
              return r'D:\media\nativeapi.mkv';
            };

        final result = await showSystemOpenDialog(extensions: const ['mkv']);

        expect(result, r'D:\media\nativeapi.mkv');
        expect(pickedExtensions, const ['mkv']);
      },
    );

    test('Windows + legacy env → runner 直返哨兵 → nativeapi 兜底被调', () async {
      systemOpenDialogIsWindowsOverride = () => true;
      RunnerFileDialog.showDelegate = ({
        required String extensionSpec,
        required bool lockParentWindow,
      }) => Future.value(RunnerFileDialog.fallback);
      NativeapiOpenDialog.showDelegate = ({
        required List<String> extensions,
      }) async => r'D:\media\nativeapi-legacy.mkv';

      final result = await showSystemOpenDialog(extensions: const ['mkv']);

      expect(result, r'D:\media\nativeapi-legacy.mkv');
    });

    test('非 Windows → nativeapi 主路径（mac/Linux 不动 — D-03 边界）', () async {
      systemOpenDialogIsWindowsOverride = () => false;
      NativeapiOpenDialog.showDelegate = ({required List<String> extensions}) =>
          Future.value('/media/nativeapi.mkv');
      var runnerCalled = false;
      RunnerFileDialog.showDelegate =
          ({
            required String extensionSpec,
            required bool lockParentWindow,
          }) async {
            runnerCalled = true;
            return r'D:\media\runner.mkv';
          };

      final result = await showSystemOpenDialog(extensions: const ['mkv']);

      expect(result, '/media/nativeapi.mkv');
      expect(runnerCalled, isFalse);
    });
  });
}
