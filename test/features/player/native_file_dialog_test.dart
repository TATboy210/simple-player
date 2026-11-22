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
        NativeapiOpenDialog.mapResult(
          FileDialogResult.accepted,
          [r'D:\media\movie.mkv', r'D:\media\other.mkv'],
          null,
        ),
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
        () => NativeapiOpenDialog.mapResult(
          FileDialogResult.failed,
          [],
          null,
        ),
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
        () => NativeapiOpenDialog.mapResult(
          FileDialogResult.none,
          [],
          null,
        ),
        throwsA(isA<StateError>()),
      );
    });
  });
}
