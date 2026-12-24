/// 关于页外链的失败反馈（SET-05）。
///
/// 全程注入假启动器：不启动任何真实进程，不向真实站点发请求。
library;

import 'dart:io' show ProcessException, ProcessResult;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/utils/path_utils.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/dialogs/settings/about_content.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/shared/osd_overlay.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import '../../helpers/fake_engine.dart';
import '../../helpers/fake_video_controls.dart';
import '../../helpers/l10n_delegates.dart' show l10nDelegates;

/// 录制调用的假启动器 —— 永不启动真实进程。
final class _FakeLauncher {
  _FakeLauncher({this.exitCode = 0, this.error});

  final int exitCode;
  final Object? error;
  final calls = <(String command, List<String> arguments)>[];

  Future<ProcessResult> call(String command, List<String> arguments) {
    calls.add((command, arguments));
    if (error != null) return Future<ProcessResult>.error(error!);
    return Future<ProcessResult>.value(ProcessResult(4242, exitCode, '', ''));
  }
}

void main() {
  setUpAll(() {
    KernelLoggerImpl.resetForTesting();
    KernelLoggerImpl.init();
  });

  /// 收尾：卸载树并清掉全局 OSD 的消息与定时器。
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    OsdService.I.hide();
  }

  /// 在用例内启用 Windows 分支并注入假启动器（框架要求用例结束前复位）。
  _FakeLauncher useLauncher(_FakeLauncher launcher) {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    PathUtils.debugUrlRunner = launcher.call;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    addTearDown(() => PathUtils.debugUrlRunner = null);
    return launcher;
  }

  /// 关于页 + OSD 反馈浮层同树挂载（对应生产里两者同在一个视频区栈中）。
  Future<_FakeLauncher> pumpAbout(
    WidgetTester tester, {
    int exitCode = 0,
    Object? error,
    Locale locale = const Locale('zh'),
  }) async {
    final launcher = useLauncher(
      _FakeLauncher(exitCode: exitCode, error: error),
    );
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: Stack(
            children: [
              Align(
                alignment: Alignment.topLeft,
                child: SizedBox(width: 400, height: 600, child: AboutContent()),
              ),
              Positioned(
                top: Tokens.spMd,
                left: Tokens.spMd,
                right: Tokens.spMd,
                bottom: 100,
                child: OsdOverlay(),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    return launcher;
  }

  /// 关于页上第 [index] 个外链 logo（顺序同 kSocialLinks）。
  Finder logo(int index) => find
      .descendant(of: find.byType(AboutContent), matching: find.byType(InkWell))
      .at(index);

  Finder feedbackInOverlay(String text) =>
      find.descendant(of: find.byType(OsdOverlay), matching: find.text(text));

  /// 点击后放行假启动器的异步结果与 OSD 入场动画。
  Future<void> settleLaunch(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('启动器非零退出 — 界面出现失败反馈，原有内容保留', (tester) async {
    final launcher = await pumpAbout(tester, exitCode: 1);
    final before = tester.getRect(find.byType(AboutContent));

    await tester.tap(logo(3));
    await settleLaunch(tester);

    // 走的是 Windows 分支的真实参数（经 cmd start 打开 GitHub 外链）。
    expect(launcher.calls, hasLength(1));
    expect(launcher.calls.single.$1, 'cmd');
    expect(launcher.calls.single.$2, ['/c', 'start', '', kSocialLinks[3].url]);
    final message = OsdService.I.message.value;
    expect(message?.text, '无法打开链接');
    expect(message?.priority, OsdPriority.failure);
    expect(feedbackInOverlay('无法打开链接'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 品牌行、版本徽标、四个外链、鸣谢与技术栈原样保留，页面几何不变。
    expect(tester.getRect(find.byType(AboutContent)), before);
    expect(find.text('v$kAppVersion'), findsOneWidget);
    expect(logo(0), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AboutContent),
        matching: find.byType(InkWell),
      ),
      findsNWidgets(4),
    );
    final l10n = AppLocalizations.of(tester.element(find.byType(AboutContent)));
    expect(find.text(l10n.specialThanks), findsOneWidget);
    expect(find.text(l10n.techStack), findsOneWidget);
    for (final name in kSpecialThanks) {
      expect(find.text(name), findsOneWidget);
    }
    for (final component in kOpenSourceComponents) {
      expect(find.text(component.name), findsOneWidget);
    }
    await finish(tester);
  });

  testWidgets('启动器抛异常 — 界面出现失败反馈', (tester) async {
    final launcher = await pumpAbout(
      tester,
      error: const ProcessException('cmd', [], 'boom', 2),
    );

    await tester.tap(logo(0));
    await settleLaunch(tester);

    expect(launcher.calls, hasLength(1));
    expect(OsdService.I.message.value?.text, '无法打开链接');
    expect(OsdService.I.message.value?.priority, OsdPriority.failure);
    await finish(tester);
  });

  testWidgets('启动器接受打开请求 — 不显示任何反馈', (tester) async {
    await pumpAbout(tester, exitCode: 0);

    await tester.tap(logo(1));
    await settleLaunch(tester);

    expect(OsdService.I.message.value, isNull);
    expect(find.byType(OsdOverlay), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('四个外链各自指向自己的地址', (tester) async {
    final launcher = await pumpAbout(tester, exitCode: 0);

    for (var i = 0; i < kSocialLinks.length; i++) {
      await tester.tap(logo(i));
      await settleLaunch(tester);
    }

    expect(
      launcher.calls.map((call) => call.$2.last),
      kSocialLinks.map((l) => l.url),
    );
    expect(OsdService.I.message.value, isNull);
    await finish(tester);
  });

  testWidgets('键盘 Tab + Enter 激活 logo 同样发起打开，失败时同样反馈', (tester) async {
    final launcher = await pumpAbout(tester, exitCode: 1);

    // 焦点落在第一个 logo 上后按 Enter（InkWell 的默认激活键）。
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleLaunch(tester);

    expect(launcher.calls, hasLength(1));
    expect(launcher.calls.single.$2.last, kSocialLinks.first.url);
    expect(feedbackInOverlay('无法打开链接'), findsOneWidget, reason: '键盘用户同样得到失败反馈');
    // 反馈不抢焦点：仍在同一个 logo 上，再按 Enter 发起第二次打开。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settleLaunch(tester);
    expect(launcher.calls, hasLength(2));
    expect(launcher.calls.last.$2.last, kSocialLinks.first.url);
    await finish(tester);
  });

  testWidgets('八种语言的失败反馈都是各自的本地化文案', (tester) async {
    for (final locale in AppLocalizations.supportedLocales) {
      final launcher = await pumpAbout(tester, exitCode: 1, locale: locale);

      await tester.tap(logo(2));
      await settleLaunch(tester);

      final l10n = AppLocalizations.of(
        tester.element(find.byType(AboutContent)),
      );
      expect(
        feedbackInOverlay(l10n.aboutLinkOpenFailed),
        findsOneWidget,
        reason: '语言 ${locale.languageCode} 的失败反馈',
      );
      expect(launcher.calls.single.$2.last, kSocialLinks[2].url);
      expect(tester.takeException(), isNull);
      await finish(tester);
    }
  });

  testWidgets('真实控制层：设置面板打开时失败反馈浮层可见，面板不被挤动', (tester) async {
    final launcher = useLauncher(_FakeLauncher(exitCode: 1));
    final engine = FakeEngine();
    final video = FakeVideoControlsPort();
    final title = ValueNotifier<String>('');
    final mode = ValueNotifier<WindowMode>(WindowMode.windowed);
    final settings = ValueNotifier<bool>(true);
    final resizing = ValueNotifier<bool>(false);
    addTearDown(() {
      video.dispose();
      engine.dispose();
      title.dispose();
      mode.dispose();
      settings.dispose();
      resizing.dispose();
    });
    // 生产最小窗口：854x480。
    tester.view.physicalSize = const Size(854, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        localizationsDelegates: l10nDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: PlayerVideoControls(
            video: video,
            engine: engine,
            actions: const PlayerActions(),
            currentFileName: title,
            windowMode: mode,
            settingsVisible: settings,
            resizing: resizing,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    // 设置面板开在标签层（关于 = 默认选中）；进入关于分区内容层。
    expect(find.byType(AboutContent), findsNothing);
    await tester.tap(find.byKey(const ValueKey('settings-tab-about')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(AboutContent), findsOneWidget);
    expect(find.byType(OsdOverlay), findsOneWidget);
    final panelBefore = tester.getRect(find.byType(AboutContent));

    await tester.tap(logo(3));
    await settleLaunch(tester);

    expect(launcher.calls, hasLength(1));
    final text = feedbackInOverlay('无法打开链接');
    expect(text, findsOneWidget);
    final rect = tester.getRect(text);
    final window = Offset.zero & const Size(854, 480);
    expect(
      window.contains(rect.topLeft) && window.contains(rect.bottomRight),
      isTrue,
      reason: '失败反馈完整落在窗口内：$rect',
    );
    expect(tester.getRect(find.byType(AboutContent)), panelBefore);
    expect(find.byType(AboutContent), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
