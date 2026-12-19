import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../theme/tokens.dart';
import 'plain_slider.dart';

/// 滑块设置行 — label + slider + 数值显示，带防抖
///
/// ```dart
/// SettingSliderRow(
///   label: '亮度',
///   notifier: brightnessNotifier,
///   min: -1.0,
///   max: 1.0,
/// )
/// ```
class SettingSliderRow extends StatefulWidget {
  final String label;
  final ValueNotifier<double> notifier;
  final double min;
  final double max;
  final int displayMultiplier;
  final String? displaySuffix;
  final Duration debounceDuration;

  const SettingSliderRow({
    super.key,
    required this.label,
    required this.notifier,
    this.min = -1.0,
    this.max = 1.0,
    this.displayMultiplier = 100,
    this.displaySuffix,
    this.debounceDuration = const Duration(milliseconds: 50),
  });

  @override
  State<SettingSliderRow> createState() => _SettingSliderRowState();
}

class _SettingSliderRowState extends State<SettingSliderRow> {
  bool _hovered = false;
  bool _dragging = false;
  late final _display = ValueNotifier<double>(widget.notifier.value);
  Timer? _debounce;

  @override
  void initState() {
    super.initState();
    widget.notifier.addListener(_syncFromSource);
  }

  @override
  void didUpdateWidget(SettingSliderRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.notifier, widget.notifier)) {
      oldWidget.notifier.removeListener(_syncFromSource);
      widget.notifier.addListener(_syncFromSource);
      _dragging = false;
      _syncFromSource();
    }
  }

  void _syncFromSource() {
    if (_dragging) return;
    _debounce?.cancel();
    _display.value = widget.notifier.value;
  }

  // Keyboard and semantics changes have no end callback. Their writes still
  // settle through the timer while the readout follows the local value.
  void _change(double value) {
    _display.value = value;
    _debounce?.cancel();
    _debounce = Timer(widget.debounceDuration, () {
      widget.notifier.value = value;
    });
  }

  void _finish(double value) {
    if (!_dragging) return;
    _dragging = false;
    _debounce?.cancel();
    widget.notifier.value = value;
    _syncFromSource();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    widget.notifier.removeListener(_syncFromSource);
    _display.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: Tokens.durationFast),
        height: 42,
        padding: const EdgeInsets.symmetric(horizontal: Tokens.spSm),
        decoration: BoxDecoration(
          color: _hovered ? Tokens.bgHover : Colors.transparent,
          borderRadius: BorderRadius.circular(Tokens.radiusSm),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 64,
              child: Text(
                widget.label,
                style: const TextStyle(
                  color: Tokens.textSecondary,
                  fontSize: Tokens.fontOverline,
                ),
              ),
            ),
            Expanded(
              child: PlainSlider(
                key: ObjectKey(widget.notifier),
                trackHeight: 4,
                thumbRadius: 7,
                overlayRadius: 14,
                value: widget.notifier.value,
                valueListenable: _display,
                min: widget.min,
                max: widget.max,
                onChangeStart: (_) => _dragging = true,
                onChanged: _change,
                onChangeEnd: _finish,
              ),
            ),
            SizedBox(
              width: 36,
              child: ValueListenableBuilder<double>(
                valueListenable: _display,
                builder: (_, value, _) => Text(
                  '${(value * widget.displayMultiplier).round()}'
                  '${widget.displaySuffix ?? ''}',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    color: Tokens.textTertiary,
                    fontSize: Tokens.fontOverline,
                    fontFeatures: [Tokens.tabularFigures],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
