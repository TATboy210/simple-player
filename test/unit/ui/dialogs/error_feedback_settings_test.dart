/// ErrorFeedbackSettings 派生 locale 通知源行为测试（Phase 9 F3）。
///
/// 锁死 F3 派生层契约：
/// 1. 9 种 AppLanguage → 期望 Locale 映射与 system → null（跟随系统）；
/// 2. distinct-until-changed：errorCardEnabled 等非语言写入与同语言重复写入
///    均在派生层截停（零通知），不触发 MaterialApp 全树重建；
/// 3. 语言边沿变化恰通知一次（T-09-04 缓解：绝不误过滤真实语言切换）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Locale;

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/error_feedback_settings.dart';

void main() {
  group('ErrorFeedbackSettings localeListenable (F3)', () {
    late Directory tempDir;
    late File settingsFile;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ef-locale-derived-');
      addTearDown(() async {
        try {
          await tempDir.delete(recursive: true);
        } on FileSystemException {
          // 临时目录清理失败不致命。
        }
      });
      settingsFile = File(
        '${tempDir.path}${Platform.pathSeparator}settings.json',
      );
    });

    ErrorFeedbackSettings createStore() =>
        ErrorFeedbackSettings.forTesting(settingsFile: () => settingsFile);

    test(
      'maps all 9 AppLanguage values to expected Locale (system -> null)',
      () async {
        final store = createStore();
        // 初始默认态即 AppLanguage.system → null（跟随系统）。
        expect(store.state.value.language, AppLanguage.system);
        expect(store.localeListenable.value, isNull);

        final expected = <AppLanguage, Locale?>{
          AppLanguage.english: const Locale('en'),
          AppLanguage.chinese: const Locale('zh'),
          AppLanguage.korean: const Locale('ko'),
          AppLanguage.japanese: const Locale('ja'),
          AppLanguage.spanish: const Locale('es'),
          AppLanguage.french: const Locale('fr'),
          AppLanguage.malay: const Locale('ms'),
          AppLanguage.vietnamese: const Locale('vi'),
          AppLanguage.system: null,
        };
        expect(
          expected.keys.toSet(),
          AppLanguage.values.toSet(),
          reason: '映射断言必须覆盖全部 9 种 AppLanguage 枚举值',
        );

        for (final entry in expected.entries) {
          store.setLanguage(entry.key);
          expect(
            store.localeListenable.value,
            entry.value,
            reason: '${entry.key} 应映射为 ${entry.value}',
          );
        }
        await store.pendingPersist;
      },
    );

    test(
      'system maps to null both initially and when switching back',
      () async {
        final store = createStore();
        expect(store.localeListenable.value, isNull);

        store.setLanguage(AppLanguage.japanese);
        expect(store.localeListenable.value, const Locale('ja'));

        store.setLanguage(AppLanguage.system);
        expect(store.localeListenable.value, isNull);
        await store.pendingPersist;
      },
    );

    test('distinct-until-changed: non-language writes and repeated language emit zero notifications', () async {
      final store = createStore();
      var stateNotifications = 0;
      var localeNotifications = 0;
      void onState() => stateNotifications++;
      void onLocale() => localeNotifications++;
      store.state.addListener(onState);
      store.localeListenable.addListener(onLocale);
      addTearDown(() {
        store.state.removeListener(onState);
        store.localeListenable.removeListener(onLocale);
      });

      // errorCardEnabled 翻转 ×2 → state 正常通知 2 次（非空证），locale 零通知。
      store.setCardEnabled(false);
      store.setCardEnabled(true);
      expect(stateNotifications, 2);
      expect(
        localeNotifications,
        0,
        reason: 'errorCardEnabled 写入必须在派生层截停，不得通知 localeListenable',
      );

      // 切到中文（边沿 1 次），重复写同语言 → 零新增通知。
      store.setLanguage(AppLanguage.chinese);
      expect(localeNotifications, 1);
      store.setLanguage(AppLanguage.chinese);
      expect(localeNotifications, 1, reason: '同语言重复写入不得重复通知 localeListenable');

      // 非 system 语言下再翻 errorCardEnabled → 仍零新增通知。
      store.setCardEnabled(false);
      store.setCardEnabled(true);
      expect(stateNotifications, 5);
      expect(localeNotifications, 1);

      await store.pendingPersist;
    });

    test('language edge emits exactly once per distinct transition', () async {
      final store = createStore();
      final observed = <Locale?>[];
      void onLocale() => observed.add(store.localeListenable.value);
      store.localeListenable.addListener(onLocale);
      addTearDown(() => store.localeListenable.removeListener(onLocale));

      // system -> english -> chinese -> english -> system：四次边沿恰四次通知。
      store.setLanguage(AppLanguage.english);
      store.setLanguage(AppLanguage.chinese);
      store.setLanguage(AppLanguage.english);
      store.setLanguage(AppLanguage.system);

      expect(observed, <Locale?>[
        const Locale('en'),
        const Locale('zh'),
        const Locale('en'),
        null,
      ]);
      await store.pendingPersist;
    });

    test('load() notifies locale only when loaded language differs', () async {
      // 只改 errorCardEnabled 的 settings.json：language 保持 system → 零通知。
      await settingsFile.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'errorCardEnabled': false,
          'language': 'system',
        }),
      );
      final store = createStore();
      var localeNotifications = 0;
      void onLocale() => localeNotifications++;
      store.localeListenable.addListener(onLocale);
      addTearDown(() => store.localeListenable.removeListener(onLocale));

      await store.load();
      expect(store.state.value.errorCardEnabled, isFalse);
      expect(localeNotifications, 0);

      // 变更文件 language 为 korean → load 后恰通知一次且值为 ko。
      await settingsFile.writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'errorCardEnabled': false,
          'language': 'korean',
        }),
      );
      await store.load();
      expect(localeNotifications, 1);
      expect(store.localeListenable.value, const Locale('ko'));
    });
  });
}
