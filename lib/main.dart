import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:marionette_flutter/marionette_flutter.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'kernel/diagnostics/dwm_capabilities.dart';
import 'kernel/diagnostics/error_log_location.dart';
import 'kernel/diagnostics/error_reporter.dart';
import 'kernel/diagnostics/error_reporting_dependencies.dart';
import 'kernel/diagnostics/global_error_hooks.dart';
import 'kernel/diagnostics/kernel_logger.dart';
import 'kernel/diagnostics/runtime_environment_report.dart';
import 'kernel/diagnostics/startup_timeline.dart';
import 'kernel/lifecycle/single_instance_adapter.dart';
import 'kernel/window_bridge/service/window_metrics_observer.dart';
import 'kernel/window_bridge/service/window_service.dart';
import 'ui/dialogs/settings/diagnostic_log_target.dart';
import 'ui/dialogs/settings/error_feedback_settings.dart';
import 'ui/player/error_capture_snapshot.dart';
import 'ui/shared/entrance_choreographer.dart';
import 'ui/shared/startup_entrance.dart';

/// UAT Test 16 故障注入开关 — 仅当
/// `--dart-define=UAT_FAULT_WINDOW_INIT=true` 时启用，模拟 windowService.init()
/// 平台通道故障。生产构建默认 false，无任何行为变化。
const uatFaultWindowInit = bool.fromEnvironment('UAT_FAULT_WINDOW_INIT');

/// 应用组合根：在同一 guarded zone 内初始化并启动应用。
///
/// [args] 为 runner 经 `set_dart_entrypoint_arguments` 注入的命令行参数
/// （main.cpp GetCommandLineArguments，argv[0] 已被 runner 剥除 utils.cpp
/// skip-first 循环）——单实例锁请求期原样透传，native 侧负责把二次实例的
/// arguments 转发给主实例（SendToPrimary）。
///
/// The zone encloses binding creation, diagnostic setup, global callbacks, and
/// every bootstrap await so callback registration remains in the app's zone.
Future<void> main(List<String> args) {
  return runZonedGuarded<Future<void>>(
        () async {
          if (kDebugMode) {
            MarionetteBinding.ensureInitialized(
              MarionetteConfiguration(logCollector: _marionetteLogCollector),
            );
          } else {
            WidgetsFlutterBinding.ensureInitialized();
          }

          KernelLoggerImpl.init();
          // marionette 取证 (临时): 探针会话摘要走 .debug 级, 生产 console 链是
          // LoggerPackageSink (自持 minLevel=info) — 取证会话临时放行 debug 级。
          LoggerPackageSink.minLevel = LogLevel.debug;
          // ── 单实例锁（12-02 D-03；exit-before-reveal 不变量）──
          // 位置约束：KernelLogger init 之后（退出日志可取证）、一切重量级
          // 初始化与 runApp 之前。false = 已有主实例且本实例 arguments 已由
          // native SendToPrimary 转发 —— 二次实例必须立即退出。runner 窗口
          // 创建即隐藏（main.cpp「CreateWindow 无 WS_VISIBLE」），亮窗由本
          // 组合根在首帧栅格化后控制（_revealWindowAfterFirstFrame）；
          // exit(0) 在 reveal 调度之前完成，二次实例窗口永不显示。
          // debugPrint 一行含 arguments 原文（路由失败取证；KernelLogger init
          // 后 sink 可达，同步性不加等待——12-02 计划口径）。
          if (!SingleInstanceAdapter.requestLock(arguments: args)) {
            debugPrint(
              '[single-instance] secondary instance, exiting; args=$args',
            );
            exit(0);
          }
          // ── 二次启动事件接线（12-02 D-03）──
          // WindowService 构造提前到锁请求后（纯 Dart 组装零平台面）：
          // 事件监听紧随锁持有注册，收窄「native ListenLoop 已在收连接、
          // Dart 侧 listener 未注册」的事件丢失窗口（addListener 之前的
          // 事件按 nativeapi 语义无人接收）。
          final windowService = WindowService();
          _secondInstanceSession = SingleInstanceAdapter.startSession(
            onRoute: (route) {
              // D-03：focusOnly / playPaths 都先聚焦。聚焦失败不阻断
              // playPaths 投递（init 失败降级路径 _native 为 null → 静默
              // no-op；容纳 on Object 与 windowService.init 同口径）。
              try {
                windowService.focus();
              } on Object catch (error) {
                KernelLogger.I.w('[main] second-instance focus failed: $error');
              }
              switch (route) {
                case FocusOnlyRoute():
                  break;
                case PlayPathsRoute(:final paths):
                  // 直接投递 hub（PlayerFeature 缺席时入 pending 单槽，
                  // initState 注册即冲刷——路由层不等待不轮询）。
                  SecondInstanceRouteHub.deliverPlayPaths(paths);
              }
            },
          );
          // Dart 侧图像缓存治理 (v0.0.9 内存) — Flutter 默认 1000 条/100MB
          // 对播放器场景过大 (缩略图 LRU 之外的双层缓存), 压到 500 条/32MB.
          // 预期省 ~50-70MB RSS (大量列表滚动时) 且不产生可感知重解码.
          PaintingBinding.instance.imageCache
            ..maximumSize = 500
            ..maximumSizeBytes = 32 << 20;
          // Install capture before any platform path or directory I/O can fail or stall.
          // 快照 effect（D-11）：错误卡片徽标轮览的呈现层有界快照数据源，
          // 经既有 effects 缝挂入 —— kernel 零改动（见 ErrorCaptureSnapshot 注释）。
          final diagnosticLogEffect = DelegatingDiagnosticLogEffect();
          ErrorReporterImpl.init(
            effects: [
              diagnosticLogEffect.record,
              ErrorCaptureSnapshot.I.record,
            ],
            diagnosticLogStatus: diagnosticLogEffect,
          );
          GlobalErrorHooks.install(ErrorReporterImpl.I);
          // 极光预热（审计 002）：fire-and-forget，与下方 windowService.init 等待重叠；图像经进程级缓存
          // 跨 F10 壳与真源双实例共享。入场编排零改动，MR-6 即 bc0e9136 终稿；位置约束：hooks-first 之后
          // 且单实例锁之后（二次实例已 exit(0)，不付生成成本）；失败降级留 warn，实例挂载时单飞键已清自然重试。
          EntranceChoreographer.I.arm();
          // 预热就绪诊断：仅非 Release 挂起（kReleaseMode 编译期常量 → Release 零输出零计时开销）；合流 arm() 在途单飞，零额外生成。
          if (!kReleaseMode) {
            unawaited(_traceAuroraPrewarm());
          }
          // 协调器同步 attach：先于任何激活路径（unawaited）与 runApp，协调器
          // 在应用任意 UI 交互前就绪；重复 attach 静默忽略由协调器承载。
          // 位置约束：必须位于 hooks 安装之后（hooks-first 契约测试锁定
          // 「首个平台目录引用不得先于 GlobalErrorHooks.install」），且在
          // _activateDiagnosticLog 启动之前完成绑定。
          DiagnosticLogTarget.I.attach(
            effect: diagnosticLogEffect,
            applicationSupportDirectory: getApplicationSupportDirectory,
            executableDirectory: () => File(Platform.resolvedExecutable).parent,
          );
          unawaited(_activateDiagnosticLog(diagnosticLogEffect));
          // 窗口层为 nativeapi（纯 FFI，无插件/MethodChannel 初始化步骤）：
          // 当前 runner 窗口在 windowService.init() 内绑定。

          // 启动时序诊断 — 打点式纯计时器，无 UI 广播职责（见 StartupTimeline 注释）。
          // windowService 构造已提前到单实例锁接线处（12-02：事件监听紧随
          // 锁持有注册），此处仅继续 init 时序。
          final startupTimeline = StartupTimeline();
          String? windowInitError;
          try {
            // 故障注入：在真正调用 init 前抛出，走同一 try/catch 容纳路径（UAT Test 16）。
            if (uatFaultWindowInit) {
              throw StateError(
                'UAT fault injection: windowService.init() faulted',
              );
            }
            await windowService.init();
            windowService.addClosingListener(
              ErrorFeedbackSettings.I.flushForExit,
            );
            startupTimeline.mark(StartupTimeline.phaseInfrastructure);
          } on Object catch (error, stackTrace) {
            // Preserve the App-facing state while recording this handled failure once.
            windowInitError = '$error';
            KernelLogger.I.e(
              '[main] Window initialization failed: $error',
              error: error,
              stackTrace: stackTrace,
            );
            ErrorReporterImpl.I.reportBootstrapSafely(error, stackTrace);

            // 降级可见性兜底：原生窗口的 show 由首帧后的 reveal 路径负责，
            // 但 init 失败时 reveal 可能同样受阻，降级文字态将对用户不可见
            // （UAT Test 16 首轮实测发现的"隐形孤儿进程"）。
            await _showWindowDegraded(windowService);
          }

          // 故障注入模式下的可观察证据：打印待展示报告数，验证恰好一份入队。
          if (uatFaultWindowInit) {
            debugPrint(
              '[uat-window-init-fault] pendingCount='
              '${ErrorReporterImpl.I.presentation.value.pendingCount}',
            );
          }

          // 启动期一次性 DWM 能力探测（D-01，Phase 6 ENAB-01）：同步 FFI，
          // 结果写入门面自有 notifier。失败优雅降级——快照保持 null，Phase 7/8 属性门
          // 视 null 为「能力未知」跳过属性调用；本 try/catch 保证探测故障
          // 不阻断应用启动（261009-fio H1：容纳层为 on Object —— probe()
          // 内部已把绑定解析 ArgumentError 降级 null，此层兜其余 Error 家族
          // 如分配器故障，与紧邻 windowService.init() 的 on Object 容纳
          // 同款，保证 Release 下 runApp 恒可达、无隐形孤儿进程）。
          try {
            DwmCapabilities.I.probe();
          } on Object catch (error, stackTrace) {
            KernelLogger.I.e(
              '[main] DwmCapabilities probe failed: $error',
              error: error,
              stackTrace: stackTrace,
            );
          }

          // 所有者 2026-12-05 裁决授权挪启动锚点：runApp 前有界等待默认光团就绪（≤300 ms，超时照常启动），并开启外框与居中内容同帧淡入。
          await StartupEntrance.I.openGate();
          runApp(
            App(
              startupTimeline: startupTimeline,
              windowService: windowService,
              windowInitError: windowInitError,
            ),
          );

          // 拖拽会话检测源：引擎视图尺寸变化 → WindowService 会话（阶段一）。
          // nativeapi 事件流已整体退订（阶段二，见 nativeapi_window 类注释）。
          // v2 接线（B2 方案②）：带尺寸 tear-off — 观察者把已在手
          // physicalSize 直达诊断 trace 几何共采样，service 内部转发既有
          // 零参链路（resize 会话链路保持完整）。sized seam 在场时观察者
          // 不再触发零参回调（零参 tear-off 为必填字段的降级形态保留）。
          WidgetsBinding.instance.addObserver(
            WindowMetricsObserver(
              onGeometryChanged: windowService.noteGeometryChanged,
              onGeometryChangedWithSize:
                  windowService.noteGeometryChangedWithSize,
            ),
          );

          // v0.0.4 空白窗口修复：首帧栅格化后再亮窗。此前窗口在
          // windowService.init()（runApp 之前）内 show，首帧尚未渲染，
          // 用户看到数百毫秒空白窗口。窗口隐藏态完成几何恢复 + runApp
          // 排程首帧 → 此处亮窗，窗口出现即带完整内容。
          // G4 诊断 plumbing：startupTimeline 注入 reveal 路径打锚点
          // （firstFrameRasterized/revealed + G8 超时结构化计数），
          // 语义零变化 — 只加打点。
          unawaited(
            _revealWindowAfterFirstFrame(windowService, startupTimeline),
          );
        },
        BootstrapErrorFallback.report,
        // marionette 取证桥 (debug) — 把 zone 内全部 print 输出 (KernelLogger
        // debug sink 的 debugPrint 在内) 转喂 marionette get_logs, 供自动化
        // 会话读取 resize 探针的结构化摘要。kDebugMode const → release 零开销。
        zoneSpecification: ZoneSpecification(
          print: (self, parent, zone, line) {
            parent.print(zone, line);
            if (kDebugMode) _marionetteLogCollector.addLog(line);
          },
        ),
      ) ??
      Future<void>.value();
}

/// marionette 日志收集器 — 仅 debug 构建接线 (见 main() 的 zone print 拦截)。
final PrintLogCollector _marionetteLogCollector = PrintLogCollector();

/// 二次启动事件会话持有 — 进程生命周期持有使 NativeCallable.listener 存活
/// （native ListenLoop 线程 post 回主 isolate 的投递面）；显式不 dispose
/// （进程退出即释放，12-02 D-03）。纯持有可能无读点 — unused_element 有据
/// 豁免（持有即语义，同 ThumbnailService.cacheLength ignore 先例）。
// ignore: unused_element
SingleInstanceSession? _secondInstanceSession;

/// 首帧栅格化后亮窗 — 窗口出现即带完整首帧内容（v0.0.4 空白窗口修复）。
///
/// 等待 [WidgetsBinding.waitUntilFirstFrameRasterized]，带超时兜底：
/// 若引擎在隐藏窗口下迟迟不产帧（平台差异风险），超时后照常亮窗 ——
/// 最坏情形退化为旧行为（短暂空白），窗口绝不因等待而永不显示。
/// 等待或亮窗失败都 best-effort 直接 show（与 init 失败降级同一兜底），
/// 绝不影响已 runApp 的应用本体。
///
/// G4/G8 度量面（research 盘点二 §2.3，零行为变化只加打点）：首帧栅格化
/// 打 [StartupTimeline.phaseFirstFrameRasterized] 锚、亮窗成功打
/// [StartupTimeline.phaseRevealed] 锚；超时路径升级为结构化计数
/// （revealTimeoutCount 一等字段，锚点时钟独立于 startup_timeline 停表，
/// ready() 前后都可记录）。
Future<void> _revealWindowAfterFirstFrame(
  WindowService windowService,
  StartupTimeline startupTimeline,
) async {
  final waitStopwatch = Stopwatch()..start();
  final firstFrame = WidgetsBinding.instance.waitUntilFirstFrameRasterized;
  try {
    await firstFrame.timeout(_firstFrameRevealTimeout);
    // G4 锚 — 首帧栅格化即打点（真实首帧时延的测量终点）。
    startupTimeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
  } on Object catch (error, stackTrace) {
    // 超时仍在等的首帧: 到达时补记真实耗时, 供调 _firstFrameRevealTimeout 时
    // 区分"稍慢一点"与"严重拖后"(只看超时 warn 无从判断).
    unawaited(
      // 首帧补记是 fire-and-forget 续体, .then/.catchError 链比包装 async 闭包直白.
      firstFrame
          // ignore: prefer-async-await
          .then((_) {
            // G4 锚 — 迟到首帧补记：真实首帧耗时进结构化 startup_anchors
            //（不再只进 warn 文本，research §2.3 G4 原文口径）。
            startupTimeline.anchor(StartupTimeline.phaseFirstFrameRasterized);
            KernelLogger.I.i(
              '[main] first frame rasterized ${waitStopwatch.elapsedMilliseconds}ms '
              'after wait start (reveal timeout was '
              '${_firstFrameRevealTimeout.inMilliseconds}ms)',
            );
          })
          // ignore: no-empty-block
          .catchError((Object _) {
            // 首帧等待本身失败 — 已在下方 warn 记录, 此处不重复.
          }),
    );
    // G8 结构化计数 — 超时不再只活在消息串：revealTimeoutCount 一等字段
    // 进 warn context + startup_anchors（基线采集可机器数出超时次数）。
    startupTimeline.noteRevealTimeout();
    // 超时/等待异常不阻断亮窗 — 记 warn 后继续。
    KernelLogger.I.w(
      '[main] First-frame wait timed out or failed: $error',
      context: <String, Object?>{
        'error': error.toString(),
        'stackTrace': stackTrace.toString(),
        'revealTimeoutCount': 1,
        'timeoutMs': _firstFrameRevealTimeout.inMilliseconds,
      },
    );
  }
  try {
    await windowService.reveal();
    // G4 锚 — 亮窗成功即打点（「窗口出现=内容可见」时延的测量终点）。
    startupTimeline.anchor(StartupTimeline.phaseRevealed);
  } on Object catch (error, stackTrace) {
    KernelLogger.I.e(
      '[main] Window reveal failed: $error',
      error: error,
      stackTrace: stackTrace,
    );
    await _showWindowDegraded(windowService);
  }
}

/// best-effort 直接 show 窗口 — init/reveal 失败后的可见性兜底。
///
/// 窗口以系统默认标题栏形态出现（紧急态可接受），关闭拦截未生效故默认
/// 关闭行为可用。若 show 本身失败，仅记录、不再上抛，保证容纳路径本身不会
/// 制造新的未处理异常。宿主未绑定时 runner 首帧回调仍会亮窗（windows/runner）。
Future<void> _showWindowDegraded(WindowService windowService) async {
  try {
    await windowService.showDegraded();
  } on Object catch (showError, showStack) {
    KernelLogger.I.w(
      '[main] Degraded window show failed: $showError',
      context: <String, Object?>{
        'error': '$showError',
        'stackTrace': '$showStack',
      },
    );
  }
}

/// 进程静态事实 — 引擎侧 (render/decode) 条目由 MpvKitEngine 运行期补齐.
void _recordStaticEnvironment() {
  RuntimeEnvironmentReport.I
    ..record('started', DateTime.now().toIso8601String())
    ..record(
      'build',
      kReleaseMode ? 'release' : (kProfileMode ? 'profile' : 'debug'),
    )
    ..record(
      'os',
      '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    )
    ..record('cpus', '${Platform.numberOfProcessors}')
    ..record('locale', Platform.localeName);
}

/// 首帧等待超时 — 覆盖引擎在隐藏窗口下不产帧的平台差异风险。
const _firstFrameRevealTimeout = Duration(milliseconds: 1200);

/// Resolves and activates durable diagnostic evidence after global capture is live.
///
/// This asynchronous side effect intentionally does not delay engine init, window,
/// or runApp. Its failure is reported only through KernelLogger to avoid reporter
/// reentrancy while the file effect is itself unavailable.
Future<void> _activateDiagnosticLog(
  DelegatingDiagnosticLogEffect _, // 参数保留兼容调用契约 — 落点解析已收敛到 resolve 链.
) async {
  try {
    // 设置加载先于位置解析且同在 unawaited 激活路径内（RESEARCH Pitfall 7）：
    // 绝不阻塞引擎初始化/window/runApp。store 构造同步零 I/O；save 失败静默
    // 回退（D-01）。AS provider 供 WR-06 两层回退：exe 旁目录不可写
    //（MSIX/ACL 保护目录）时设置改存 Application Support，探测一次性在
    // load 内完成并记住层级。
    await ErrorFeedbackSettings.I.load(
      applicationSupportDirectory: getApplicationSupportDirectory,
    );
    // 双层链（D-07：G-04-1 后无用户配置目录）：exe 根 logs/error.log 优先，
    // exe 层不可写时静默回退 Application Support logs/。
    final result = await ErrorLogLocation.resolve(
      applicationSupportDirectory: getApplicationSupportDirectory,
      // 组合根注入运行中可执行文件所在目录（kernel 不直接读进程位置；
      // 生产注入真实 exe 目录，测试注入临时目录）。
      executableDirectory: () => File(Platform.resolvedExecutable).parent,
    );
    switch (result) {
      case ErrorLogLocationResolved(:final file):
        // 启动激活收敛到协调器的唯一激活实现（research 单一激活实现
        // caveat）：sink 构造与 delegate.activate 只存在于协调器内。
        DiagnosticLogTarget.I.activateResolved(file: file);
        // 运行环境快照与 error.log 同目录 (跨机器排障, 见其 doc).
        _recordStaticEnvironment();
        RuntimeEnvironmentReport.I.attach(file.parent);
      case ErrorLogLocationUnavailable(:final error, :final stackTrace):
        KernelLogger.I.warn(
          'Diagnostic file evidence is unavailable during startup.',
          context: <String, Object?>{
            'error': error.toString(),
            'stackTrace': stackTrace.toString(),
          },
        );
    }
  } on Object catch (error, stackTrace) {
    KernelLogger.I.warn(
      'Diagnostic file activation failed.',
      context: <String, Object?>{
        'error': error.toString(),
        'stackTrace': stackTrace.toString(),
      },
    );
  }
}

/// 极光预热就绪诊断 — 合流 [EntranceChoreographer.arm] 的在途单飞（零额外生成），只量 arm→就绪
/// 墙钟并落一条独立 debug 记录；与 startup_anchors 六键 schema 无关，Release 由调用点常量门零挂载。
Future<void> _traceAuroraPrewarm() async {
  final stopwatch = Stopwatch()..start();
  try {
    await EntranceChoreographer.I.ensureImages(
      colors: EntranceChoreographer.defaultBlobColors,
      opacities: EntranceChoreographer.defaultBlobOpacities,
    );
    KernelLogger.I.debug(
      'aurora_prewarm_ready',
      context: <String, Object?>{'armToReadyMs': stopwatch.elapsedMilliseconds},
    );
  } on Object catch (error) {
    // 刻意 on Object（对 CLAUDE.md「不捕获 Error 子类型」通例的有理由偏离，与本文件
    // windowService.init() 的同款容纳一致）：缓存层把生成失败包成 StateError（Error 家族），
    // 本函数是同一失败链路上即发后不管的诊断合流——arm() 的 onError 已落 warn，不重复、不上抛。
    debugPrint('[main] aurora prewarm trace skipped: $error');
  }
}

/// 启动期 zone 错误的独立、非递归兜底。
///
/// Delegates only when the reporter lifecycle probe confirms singleton access
/// is safe. Otherwise it attempts one terminal output and always returns.
final class BootstrapErrorFallback {
  /// Handles a guarded-zone error with production singleton collaborators.
  static void report(Object error, StackTrace stackTrace) {
    reportWith(
      error,
      stackTrace,
      isReporterInitialized: () => ErrorReporterImpl.isInitialized,
      reportInitialized: (failure, trace) =>
          ErrorReporterImpl.I.reportBootstrapSafely(failure, trace),
      lastResortOutput: _defaultLastResortOutput,
    );
  }

  /// Executes the fallback with injected lifecycle seams for deterministic tests.
  @visibleForTesting
  static void reportWith(
    Object error,
    StackTrace stackTrace, {
    required bool Function() isReporterInitialized,
    required LastResortOutput reportInitialized,
    required LastResortOutput lastResortOutput,
  }) {
    try {
      if (isReporterInitialized()) {
        try {
          reportInitialized(error, stackTrace);
          return;
        } on Object catch (failure, fallbackStackTrace) {
          _emitLastResort(lastResortOutput, failure, fallbackStackTrace);
          return;
        }
      }
    } on Object catch (failure, fallbackStackTrace) {
      _emitLastResort(lastResortOutput, failure, fallbackStackTrace);
      return;
    }
    _emitLastResort(lastResortOutput, error, stackTrace);
  }

  static void _emitLastResort(
    LastResortOutput lastResortOutput,
    Object error,
    StackTrace stackTrace,
  ) {
    try {
      lastResortOutput(error, stackTrace);
    } on Object {
      // Terminal containment: no reporter, logger, UI, or retry may follow.
    }
  }

  static void _defaultLastResortOutput(Object error, StackTrace stackTrace) {
    try {
      developer.log('Bootstrap error fallback: $error', stackTrace: stackTrace);
    } on Object {
      // A failing terminal output is intentionally ignored to avoid recursion.
    }
  }
}
