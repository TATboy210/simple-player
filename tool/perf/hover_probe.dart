/// 独立 Windows Profile 入口。只在本进程发送 Flutter 悬停事件，不启动
/// 正式应用的窗口呈现、偏好存储或单实例转发。结果不能计入 P7 对照。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mpv_kit_video/mpv_kit_video.dart' show MpvVideo;
import 'package:simple_player_flutter/kernel/diagnostics/kernel_logger.dart';
import 'package:simple_player_flutter/kernel/diagnostics/steady_state_frame_sampler.dart';
import 'package:simple_player_flutter/kernel/engine/mpv_kit_engine.dart';
import 'package:simple_player_flutter/kernel/engine/open_result.dart';
import 'package:simple_player_flutter/kernel/models/play_mode.dart';
import 'package:simple_player_flutter/kernel/window_bridge/window_bridge.dart';
import 'package:simple_player_flutter/l10n/app_localizations.dart';
import 'package:simple_player_flutter/ui/player/controls_bar_visibility.dart';
import 'package:simple_player_flutter/ui/player/mpv_kit_player_port.dart';
import 'package:simple_player_flutter/ui/player/player_actions.dart';
import 'package:simple_player_flutter/ui/player/player_video_controls.dart';
import 'package:simple_player_flutter/ui/player/progress_bar.dart';
import 'package:simple_player_flutter/ui/theme/tokens.dart';

import 'slow_frame_trace.dart';

/// 用环境变量传入本地素材与结果目录，报告不记录媒体路径。
Future<void> main() async {
  if (!kProfileMode || !Platform.isWindows) {
    throw UnsupportedError('Use the Windows profile build.');
  }
  final env = Platform.environment;
  final source = File(env['PROBE_MEDIA']!);
  final directory = Directory(env['PROBE_OUTPUT']!);
  final seconds = int.parse(env['PROBE_SECONDS'] ?? '60');
  if (!source.existsSync() ||
      !directory.existsSync() ||
      seconds < 10 ||
      seconds > 600) {
    throw ArgumentError(
      'Expected local sample, output directory and 10..600 seconds.',
    );
  }
  final output = File('${directory.path}/hover-$pid.json');
  final report = <String, Object?>{
    'seconds': seconds,
    'blurOff': Tokens.blurDisabled,
  };
  WidgetsFlutterBinding.ensureInitialized();
  KernelLoggerImpl.init();
  var errors = 0;
  FlutterError.onError = (details) {
    errors++;
    FlutterError.presentError(details);
  };
  try {
    await _Probe(report)
        .run(source.path, seconds)
        .timeout(Duration(seconds: seconds + 60));
    if (errors > 0) throw StateError('Flutter errors: $errors');
    report['completed'] = true;
  } on Object catch (error, stack) {
    report['completed'] = false;
    report['failure'] = error.runtimeType.toString();
    debugPrint('$error\n$stack');
  }
  await output.create(exclusive: true);
  await output.writeAsString(jsonEncode(report), flush: true);
  exit(report['completed'] == true ? 0 : 1);
}

final class _Probe {
  _Probe(this.report);

  final Map<String, Object?> report;
  final _host = GlobalKey();
  final _mode = ValueNotifier(WindowMode.windowed);
  final _name = ValueNotifier('4K');
  final _trace = SlowFrameTrace();
  final _loops = <int>[];
  final _engine = MpvKitEngine(playerOptions: const {'audio': 'no'});
  final _clock = Stopwatch()..start();
  late final MpvKitVideoControlsPort _port;
  int _previousMs = 0;
  double _height = 0;

  int get _wallUs => DateTime.now().microsecondsSinceEpoch;

  /// 仅标记位置回绕的观察时刻。通知可延后，不将它解释成精确解码边界。
  void _positionChanged() {
    final current = _engine.position.value;
    if (_previousMs - current > 1000) _loops.add(_wallUs);
    _previousMs = current;
  }

  Future<void> run(String file, int seconds) async {
    final binding = WidgetsBinding.instance;
    final steady = SteadyStateFrameSampler();
    binding.addTimingsCallback(_trace.record);
    _engine.position.addListener(_positionChanged);
    try {
      await _start(file);
      await _checkControls();
      await _sweep(seconds);
      await Future<void>.delayed(const Duration(seconds: 2));
      if (_trace.frames == 0 || _loops.isEmpty) {
        throw StateError('No frame timing or playback loop observed');
      }
    } finally {
      steady.dispose();
      binding.removeTimingsCallback(_trace.record);
      _engine.position.removeListener(_positionChanged);
      report.addAll({
        'frames': _trace.frames,
        'callbackUs': _trace.callbackUs,
        'slowFrames': _trace.slowFrames,
        'dropped': _trace.dropped,
        'worst': _trace.worst,
        'samples': _trace.samples,
        'loopWallUs': _loops,
      });
      runApp(const SizedBox.shrink());
      await binding.endOfFrame;
      _engine.dispose();
      _mode.dispose();
      _name.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }

  Future<void> _start(String file) async {
    await _engine.attachVideo();
    report['backend'] = _engine.videoController!.backend.name;
    _port = MpvKitVideoControlsPort(
      engine: _engine,
      windowMode: _mode,
      surfaceHeight: () => _height,
    );
    runApp(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: LayoutBuilder(key: _host, builder: _surface),
        ),
      ),
    );
    await _engine.setPlayMode(PlayMode.loopSingle);
    if (await _engine.open(file) is! OpenSuccess) {
      throw StateError('Open failed');
    }
    _engine.play();
    await _port.player.position
        .firstWhere((p) => p.inMilliseconds > 0)
        .timeout(const Duration(seconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }

  Widget _surface(BuildContext context, BoxConstraints constraints) {
    _height = constraints.maxHeight;
    return Stack(
      fit: StackFit.expand,
      children: [
        MpvVideo(
          controller: _engine.videoController!,
          resizeDebounce: const Duration(
            milliseconds: Tokens.videoResizeDebounceMs,
          ),
        ),
        PlayerVideoControls(
          engine: _engine,
          video: _port,
          actions: const PlayerActions(),
          currentFileName: _name,
          windowMode: _mode,
        ),
      ],
    );
  }

  /// 只在准备阶段查询布局。高频输入循环内不遍历元素树。
  Element _find<T extends Widget>() {
    Element? found;
    void visit(Element e) {
      if (e.widget is T) {
        found = e;
      } else if (found == null) {
        e.visitChildren(visit);
      }
    }

    _host.currentContext!.visitChildElements(visit);
    if (found == null) throw StateError('Missing $T');
    return found!;
  }

  void _hover(Offset point) {
    GestureBinding.instance.handlePointerEvent(
      PointerHoverEvent(
        device: 71,
        kind: PointerDeviceKind.mouse,
        position: point,
        timeStamp: _clock.elapsed,
      ),
    );
  }

  late Rect _track;

  Future<void> _checkControls() async {
    final bar = _find<ControlsBarVisibility>().widget as ControlsBarVisibility;
    final controls = bar.autoHide;
    final box = _find<ProgressBar>().findRenderObject()! as RenderBox;
    _track = box.localToGlobal(Offset.zero) & box.size;
    _hover(_track.center);
    await Future<void>.delayed(const Duration(milliseconds: 250));
    final start = _clock.elapsedMilliseconds;
    var minimum = controls.opacity.value;
    void sample() {
      if (controls.opacity.value < minimum) minimum = controls.opacity.value;
    }

    controls.opacity.addListener(sample);
    try {
      await Future<void>.delayed(const Duration(seconds: 10));
    } finally {
      controls.opacity.removeListener(sample);
    }
    report['holdMs'] = _clock.elapsedMilliseconds - start;
    report['holdMinOpacity'] = minimum;
    if (!controls.visible.value || minimum != 1) {
      throw StateError('Unstable hover');
    }
    _hover(Offset(_track.center.dx, _height / 2));
    await Future<void>.delayed(
      const Duration(seconds: Tokens.hideDelayWindowed + 1),
    );
    report['hiddenAfterExit'] =
        !controls.visible.value && controls.opacity.value == 0;
    if (report['hiddenAfterExit'] != true) {
      throw StateError('Controls stayed visible');
    }
    _hover(_track.center);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    if (controls.opacity.value != 1) {
      throw StateError('Controls did not reappear');
    }
  }

  /// Timer 的真实分发率由宿主决定，报告只记实际输入次数，不冒充物理鼠标频率。
  Future<void> _sweep(int seconds) async {
    var sent = 0;
    report['sweepStartWallUs'] = _wallUs;
    final timer = Timer.periodic(const Duration(milliseconds: 1), (_) {
      final step = sent++ % 2000;
      final x = (step <= 1000 ? step : 2000 - step) / 1000;
      _hover(
        Offset(_track.left + 1 + (_track.width - 2) * x, _track.center.dy),
      );
    });
    try {
      await Future<void>.delayed(Duration(seconds: seconds));
    } finally {
      timer.cancel();
      report['sweepEndWallUs'] = _wallUs;
      report['hoverEvents'] = sent;
    }
  }
}
