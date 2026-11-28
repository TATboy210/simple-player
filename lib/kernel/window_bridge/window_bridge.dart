/// R4 barrel 终态——UI 唯一入口（ROADMAP SC3/REFA-02）。
///
/// 三件套（旧接口 / 门面 / 假体）已折叠为单一 WindowService，
/// 本文件是窗口类型的唯一命名空间出口：service 实现 + WindowMode 枚举 +
/// resize 边沿枚举 + 内容保护三态枚举（端口抽象类 NativeWindow 不泄入
/// barrel 命名空间，只 show 三态枚举）。UI 层约定不变：一切窗口能力必须
/// 经本出口，禁止直接依赖 nativeapi；生命周期（init/reveal/dispose）归
/// 组合根，不在窗口消费面内。行为规格见 CONTRACT.md（十条契约）。
library;

export 'port/window_resize_edge.dart';
export 'port/native_window.dart' show ContentProtectionOutcome;
export 'service/window_service.dart';
export 'window_mode.dart';
