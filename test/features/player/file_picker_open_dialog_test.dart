import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/features/player/file_picker_open_dialog.dart';

import 'fake_platform_file.dart';

/// file_picker 兜底对话框（候选 1 笔 1 先建 — 02-RULING D-03）的行为锁定。
///
/// 锁 Dart 侧纯映射契约（mapResult 三态）与注入 seam 驱动的 show 透传；
/// file_picker 插件通道 / isolate 本身需真机（兜底路径实机验证归 UAT）。
///
/// file_picker 13.x：PlatformFile 改 abstract base class 不可直接构造 ——
/// 测试经共享假件 [FakePlatformFile]（name/path 消费面）。
void main() {
  tearDown(() {
    FilePickerOpenDialog.pickFilesDelegate = null;
  });

  group('FilePickerOpenDialog.mapResult', () {
    test('null → null（用户取消，与 gateway 契约一致）', () {
      expect(FilePickerOpenDialog.mapResult(null), isNull);
    });

    test('正常 → 返回首个非空路径', () {
      expect(
        FilePickerOpenDialog.mapResult([
          FakePlatformFile('a.mkv', path: r'D:\media\a.mkv'),
          FakePlatformFile('b.mkv', path: r'D:\media\b.mkv'),
        ]),
        r'D:\media\a.mkv',
      );
    });

    test('首路径为空串时跳过，取后继非空路径', () {
      expect(
        FilePickerOpenDialog.mapResult([
          FakePlatformFile('a', path: ''),
          FakePlatformFile('b.mkv', path: r'D:\media\b.mkv'),
        ]),
        r'D:\media\b.mkv',
      );
    });

    test('空列表 → StateError（选了但没有路径 = 异常态）', () {
      expect(
        () => FilePickerOpenDialog.mapResult(const []),
        throwsA(isA<StateError>()),
      );
    });

    test('全部路径为 null/空串 → StateError', () {
      expect(
        () => FilePickerOpenDialog.mapResult([
          FakePlatformFile('a'),
          FakePlatformFile('b', path: ''),
        ]),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('FilePickerOpenDialog.show（注入 seam 驱动，零插件通道依赖）', () {
    test('delegate 返回 null → show 返回 null（取消）', () async {
      FilePickerOpenDialog.pickFilesDelegate = ({
        required FileType type,
        required List<String>? allowedExtensions,
      }) => Future.value(null);
      expect(
        await FilePickerOpenDialog.show(extensions: const ['mkv']),
        isNull,
      );
    });

    test('delegate 返回单路径 → show 返回该路径', () async {
      FilePickerOpenDialog.pickFilesDelegate = ({
        required FileType type,
        required List<String>? allowedExtensions,
      }) => Future.value([FakePlatformFile('x.mkv', path: r'D:\media\x.mkv')]);
      expect(
        await FilePickerOpenDialog.show(extensions: const ['mkv']),
        r'D:\media\x.mkv',
      );
    });

    test('extensions 透传：type=custom 且 allowedExtensions 与入参一致', () async {
      FileType? capturedType;
      List<String>? capturedExtensions;
      FilePickerOpenDialog.pickFilesDelegate =
          ({
            required FileType type,
            required List<String>? allowedExtensions,
          }) async {
            capturedType = type;
            capturedExtensions = allowedExtensions;
            return null;
          };
      await FilePickerOpenDialog.show(extensions: const ['mkv', 'mp4']);
      expect(capturedType, FileType.custom);
      expect(capturedExtensions, const ['mkv', 'mp4']);
    });

    test('mapResult 异常态经 show 原样透传（StateError）', () async {
      FilePickerOpenDialog.pickFilesDelegate = ({
        required FileType type,
        required List<String>? allowedExtensions,
      }) => Future.value(const []);
      expect(
        () => FilePickerOpenDialog.show(extensions: const ['mkv']),
        throwsA(isA<StateError>()),
      );
    });
  });
}
