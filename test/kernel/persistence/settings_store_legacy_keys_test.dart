/// 已移除功能的持久化键不迁移、不删除 (v0.0.14 阶段 1, 01-04 禁令的常驻锁).
///
/// 字幕 / 音频延迟功能已整体移除 (`1c4a10b5`), 用户设置文件里的旧键还在.
/// 禁令是「不迁移、不删除」: 读取时无视它们, 任何一次保存都原样保留.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:simple_player_flutter/kernel/persistence/settings_store.dart';

/// 已移除功能的旧键样例 (落盘时与现行 settings* 键同一命名空间).
const _legacyKeys = <String, Object>{
  'settingsSubtitleDelayMs': 450.5,
  'settingsAudioDelayMs': -120,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<SharedPreferences> seed() async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      ..._legacyKeys,
      'settingsVolume': 0.25,
    });
    return SharedPreferences.getInstance();
  }

  test('读取时无视旧键 — 现行设置里没有任何一项由旧键派生', () async {
    await seed();

    final data = await AppSettingsStore().load();

    expect(data.volume, 0.25); // 现行键照常恢复
    expect(data.isMuted, isFalse);
    expect(data.playbackRate, 1.0);
    expect(data.resumeEnabled, isTrue);
    expect(data.hardwareDecoding, isTrue);
    expect(data.contentProtection, isFalse);
  });

  test('保存现行设置后旧键与旧值原样保留 — 不删除也不改写', () async {
    final prefs = await seed();
    final store = AppSettingsStore();

    await store.saveVolume(0.75);
    await store.saveResumeEnabled(false);
    expect(await store.flushForExit(), isTrue);

    expect(prefs.get('settingsVolume'), 0.75);
    expect(prefs.get('settingsResumeEnabled'), false);
    for (final entry in _legacyKeys.entries) {
      expect(prefs.get(entry.key), entry.value, reason: entry.key);
    }
  });
}
