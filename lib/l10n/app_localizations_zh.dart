// ignore: unused_import
import 'package:intl/intl.dart' as intl;

import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for Chinese (`zh`).
class AppLocalizationsZh extends AppLocalizations {
  AppLocalizationsZh([String locale = 'zh']) : super(locale);

  @override
  String get moveToCenter => '移到中间';

  @override
  String get appTitle => 'Simple Player';

  @override
  String get windowInitializationFailed => '窗口初始化失败';

  @override
  String get brandName => 'S I M P L E   P L A Y E R';

  @override
  String get emptyStateSubtitle => '沉浸视听体验';

  @override
  String get openFile => '打开文件';

  @override
  String get openFileTooltip => '打开文件 (O)';

  @override
  String get dragHint => '拖拽视频至窗口松开即可播放';

  @override
  String get playModeLoopAll => '顺序播放';

  @override
  String get playModeLoopSingle => '单曲循环';

  @override
  String get playModeShuffle => '随机播放';

  @override
  String get shortcutPlayPause => '播放 / 暂停';

  @override
  String get shortcutSeek => '后退 / 前进 5 秒';

  @override
  String get shortcutVolume => '音量 +/- 5%';

  @override
  String get shortcutFullscreen => '全屏切换';

  @override
  String get shortcutExitFullscreen => '退出全屏';

  @override
  String get shortcutMute => '静音切换';

  @override
  String get shortcutNext => '下一个';

  @override
  String get shortcutPrevious => '上一个';

  @override
  String get shortcutOpenFile => '打开文件';

  @override
  String get shortcutSubtitle => '字幕开关';

  @override
  String get shortcutPlaylist => '开关播放列表';

  @override
  String get shortcutHelp => '显示帮助';

  @override
  String get shortcutMediaKeys => '播放/暂停';

  @override
  String get settings => '设置';

  @override
  String get back => '返回';

  @override
  String get settingsSummaryGeneral => '语言 · 错误卡片 · 断点续播';

  @override
  String get settingsSummaryVideo => '亮度 · 对比度 · 旋转 · 宽高比';

  @override
  String get settingsSummaryAbout => '开源组件 · 特别鸣谢 · 技术栈';

  @override
  String get audioTab => '音频';

  @override
  String get specialThanks => '特别鸣谢';

  @override
  String get thanksPending => '名单正在准备中，敬请期待';

  @override
  String get lgplNotice =>
      'mpv 与 FFmpeg 以 LGPL-2.1-or-later 动态链接 · 合规信息详见随附 NOTICE 文件';

  @override
  String get generalTab => '通用';

  @override
  String get language => '语言';

  @override
  String get theme => '主题';

  @override
  String get shortcutsTab => '快捷键';

  @override
  String get aboutTab => '关于';

  @override
  String get equalizer => '均衡器';

  @override
  String get audioTrack => '音轨';

  @override
  String get videoTab => '视频';

  @override
  String get noAudioTracks => '无可用音轨';

  @override
  String get videoProcessingUnavailable => '画面处理不可用';

  @override
  String audioTrackN(int index) {
    return '音轨 $index';
  }

  @override
  String get eqOff => '关闭';

  @override
  String get eqBassBoost => '低音增强';

  @override
  String get eqVocalBoost => '人声增强';

  @override
  String get eqRock => '摇滚';

  @override
  String get eqClassical => '古典';

  @override
  String get colorCorrection => '色彩校正';

  @override
  String get brightness => '亮度';

  @override
  String get contrast => '对比度';

  @override
  String get saturation => '饱和度';

  @override
  String get hue => '色调';

  @override
  String get rotation => '旋转';

  @override
  String get aspectRatio => '宽高比';

  @override
  String get deinterlace => '去隔行';

  @override
  String get resetAll => '重置全部';

  @override
  String get enableDeinterlace => '启用去隔行';

  @override
  String get softwareDecoderOnly => '仅软件解码器生效';

  @override
  String get videoProcessing => '画面';

  @override
  String get shortcutsHelpTitle => '快捷键';

  @override
  String get close => '关闭';

  @override
  String get previousTrack => '上一个';

  @override
  String get nextTrack => '下一个';

  @override
  String get playlist => '播放列表';

  @override
  String get fullscreen => '全屏 (F)';

  @override
  String get exitFullscreen => '退出全屏 (F)';

  @override
  String get openSubtitle => '打开字幕';

  @override
  String get play => '播放';

  @override
  String get resumePlayback => '断点续播';

  @override
  String get pause => '暂停';

  @override
  String get stop => '停止';

  @override
  String get rewind10 => '快退 10 秒';

  @override
  String get forward30 => '快进 30 秒';

  @override
  String get pin => '置顶';

  @override
  String get unpin => '取消置顶';

  @override
  String get minimize => '最小化';

  @override
  String get maximize => '最大化';

  @override
  String get restore => '还原';

  @override
  String get playlistEmpty => '播放列表为空';

  @override
  String get resumeRememberPosition => '记住播放位置';

  @override
  String get sortBy => '排序';

  @override
  String get sortByAddedOrder => '按添加顺序';

  @override
  String get sortByName => '按名称';

  @override
  String get sortByLastPlayed => '按最后播放';

  @override
  String get sortByDuration => '按时长';

  @override
  String get sortAscending => '升序';

  @override
  String get sortDescending => '降序';

  @override
  String get noHistory => '暂无播放记录';

  @override
  String get playlistTab => '播放列表';

  @override
  String get historyTab => '播放历史';

  @override
  String get clear => '清空';

  @override
  String get playAction => '播放';

  @override
  String get copyPath => '复制路径';

  @override
  String get properties => '属性';

  @override
  String get remove => '移除';

  @override
  String get pathCopied => '路径已复制';

  @override
  String breakpointAt(String time) {
    return '断点 $time';
  }

  @override
  String lastPlayedAt(String time) {
    return '上次播放到 $time';
  }

  @override
  String get justNow => '刚刚';

  @override
  String minutesAgo(int minutes) {
    return '$minutes分钟前';
  }

  @override
  String hoursAgo(int hours) {
    return '$hours小时前';
  }

  @override
  String daysAgo(int days) {
    return '$days天前';
  }

  @override
  String get propertiesDialog => '属性';

  @override
  String get fileSection => '文件';

  @override
  String get filePath => '路径';

  @override
  String get fileName => '文件名';

  @override
  String get videoSection => '视频';

  @override
  String get resolution => '分辨率';

  @override
  String get codec => '编码';

  @override
  String get pixelAspectRatio => '像素宽高比';

  @override
  String get aspectRatioLabel => '宽高比';

  @override
  String get durationSection => '时长';

  @override
  String get totalDuration => '总时长';

  @override
  String get audioSection => '音频';

  @override
  String get trackCount => '轨道数';

  @override
  String trackN(int index) {
    return '轨道 $index';
  }

  @override
  String get subtitleSection => '字幕';

  @override
  String get copied => '已复制';

  @override
  String get doubleClickToCopy => '双击复制';

  @override
  String get unknown => '未知';

  @override
  String get reopen => '重新打开';

  @override
  String get selectOtherFile => '选择其他文件';

  @override
  String get retry => '重试';

  @override
  String get unmute => '取消静音';

  @override
  String get mute => '静音';

  @override
  String get volume => '音量';

  @override
  String volumePercent(String percent) {
    return '音量 $percent%';
  }

  @override
  String get aspectRatioOriginal => '原始';

  @override
  String get aspectRatioStretch => '拉伸';

  @override
  String get aspectRatioCropFill => '裁剪填充';

  @override
  String get aspectRatioFree => '自由';

  @override
  String get progressBar => '播放进度';

  @override
  String get speedDecrease => '减速';

  @override
  String get speedReset => '倍速 (双击重置)';

  @override
  String get speedIncrease => '加速';

  @override
  String get folderTab => '文件夹';

  @override
  String get resumeAction => '继续播放';

  @override
  String get openFileLocation => '打开文件所在目录';

  @override
  String get clearHistory => '清空历史';

  @override
  String get scanFolder => '扫描文件夹';

  @override
  String get noVideosInFolder => '文件夹中无视频';

  @override
  String get themeMidnight => '午夜';

  @override
  String get themeOcean => '海洋';

  @override
  String get themeForest => '森林';

  @override
  String get version => '版本';

  @override
  String get techStack => '技术栈';

  @override
  String get licenses => '开源许可';

  @override
  String get copyright => '基于 Flutter + mpv_kit (libmpv) 构建';

  @override
  String get aboutLinkOpenFailed => '无法打开链接';

  @override
  String get resetShortcuts => '恢复默认';

  @override
  String get pressKeyToBind => '请按下新按键...';

  @override
  String get shortcutConflict => '按键已被占用';

  @override
  String get currentTheme => '当前主题';

  @override
  String get ok => '确定';

  @override
  String get cancel => '取消';

  @override
  String get apply => '应用';

  @override
  String get playerLoadError => '播放器模块加载失败';

  @override
  String get playerInitFailed => '播放器初始化失败';

  @override
  String get performanceTab => '性能';

  @override
  String get d3d11Rendering => 'D3D11 渲染';

  @override
  String get d3d11Sync => 'D3D11 CPU 同步';

  @override
  String get d3d11SyncDesc => '每帧同步 CPU 和 GPU。关闭可降低延迟，可能产生画面撕裂。';

  @override
  String get decoderSettings => '解码器';

  @override
  String get hardwareDecoding => '硬件解码';

  @override
  String get hardwareDecodingDesc => '使用 GPU 进行视频解码。如出现画面异常请关闭。';

  @override
  String get performanceHint => '更改在下次打开文件时生效。';

  @override
  String get resetToDefaults => '恢复默认';

  @override
  String resetConfirmTitle(String tabName) {
    return '重置$tabName设置？';
  }

  @override
  String get resetConfirmMessage => '以下设置将恢复为默认值：';

  @override
  String get confirmReset => '确认重置';

  @override
  String get exportSettings => '导出';

  @override
  String get importSettings => '导入';

  @override
  String get importConfirmTitle => '导入设置？';

  @override
  String get importConfirmMessage => '以下设置将被覆盖：';

  @override
  String get importConfirmCategories => '播放、视频效果、字幕、窗口、快捷键、主题、语言';

  @override
  String get importSuccess => '设置已导入';

  @override
  String importError(String error) {
    return '导入失败：$error';
  }

  @override
  String get exportError => '导出失败';

  @override
  String get exportSuccess => '设置已导出';

  @override
  String importParseError(String error) {
    return '无效 JSON：$error';
  }

  @override
  String importFileReadError(String error) {
    return '无法读取文件：$error';
  }

  @override
  String get openingMedia => '正在打开媒体';

  @override
  String get bufferingMedia => '正在缓冲媒体';

  @override
  String get errorFilePathEmpty => '文件路径为空';

  @override
  String get errorFileNotFound => '文件不存在';

  @override
  String get errorFilepathTraversal => '文件路径无效';

  @override
  String get errorCodecUnsupportedFormat => '不支持的媒体格式';

  @override
  String get errorCodecDecodeFailed => '无法解码媒体';

  @override
  String get errorCodecCodecUnsupported => '编解码器不支持';

  @override
  String get errorPlaybackPlayFailed => '播放失败';

  @override
  String get errorPlaybackSeekFailed => '跳转失败';

  @override
  String get errorPlaybackTextureFailed => '视频渲染失败';

  @override
  String get errorPlaybackOpenTimeout => '打开超时';

  @override
  String get errorNetworkTimeout => '网络超时';

  @override
  String get errorNetworkConnectionLost => '连接中断';

  @override
  String get errorUnknown => '发生未知错误';

  @override
  String errorCardBadgeLabel(int count) {
    return '$count 错误';
  }

  @override
  String get errorCardClose => '关闭';

  @override
  String get errorCardCopyTooltip => '复制诊断信息';

  @override
  String get errorCardCopied => '已复制';

  @override
  String get errorCardCopiedPathInLog => '已复制，完整路径见 error.log';

  @override
  String get errorCardCopyFailed => '复制失败';

  @override
  String get errorCardOpenLogTooltip => '打开日志位置';

  @override
  String get errorCardLogOpened => '已打开日志位置';

  @override
  String get errorCardOpenLogFailed => '打开日志失败';

  @override
  String get errorCardSectionLocation => '定位';

  @override
  String get errorCardSectionSource => '源码行';

  @override
  String get errorCardSectionStack => '调用栈';

  @override
  String get errorCardSectionLogPath => '日志文件';

  @override
  String errorCardSectionRepeats(int count) {
    return '重复 $count 次';
  }

  @override
  String get errorCardLogUnavailable => '日志文件不可用';

  @override
  String get errorCardLocationUnavailable => '定位不可用';

  @override
  String get errorCardCycleTooltip => '轮览错误';

  @override
  String get errorCardToggleLabel => '错误卡片';

  @override
  String get languageLabel => '语言';

  @override
  String get languageSystem => '跟随系统';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageChinese => '中文';

  @override
  String get batchDelete => '批量删除';

  @override
  String batchSelectedCount(int count) {
    return '已选择 $count 项';
  }

  @override
  String get selectAll => '全选';

  @override
  String get batchDeleteConfirmTitle => '删除所选视频项';

  @override
  String batchDeleteConfirmBody(int count) {
    return '即将从播放列表中移除 $count 个视频条目。此操作仅影响播放列表本身，不会删除本地磁盘上的任何文件。';
  }

  @override
  String get batchDeleteConfirmAction => '确认删除';

  @override
  String get playlistEntriesGone => '条目已不在列表中';

  @override
  String resetVideoField(String label) {
    return '重置$label';
  }

  @override
  String get resetAllVideoSemantics => '重置亮度、对比度、饱和度、色相、旋转、比例与去隔行';

  @override
  String get resetVideoNote => '重置画面不会更改硬件解码。';

  @override
  String get videoValueNeutral => '中性';

  @override
  String get videoValueAbove => '高于中性';

  @override
  String get videoValueBelow => '低于中性';

  @override
  String videoValueSemantic(String value, String state) {
    return '$value，$state';
  }

  @override
  String get aspectFillUnverified => '拉伸与裁剪填充尚未在实机验证，暂不可用。';

  @override
  String aspectModeUnverified(String mode) {
    return '$mode（未验证）';
  }

  @override
  String hwdecActual(String value) {
    return '实际解码：$value';
  }

  @override
  String get hwdecSoftware => '软件解码';

  @override
  String get decodeStatusNone => '暂无视频';

  @override
  String get hwdecFallbackHint => '已开启硬件解码，但当前视频使用软件解码。';

  @override
  String deinterlaceStatus(String value) {
    return '去隔行：$value';
  }

  @override
  String get deinterlaceActiveWord => '生效中';

  @override
  String get deinterlaceInactiveWord => '未生效';

  @override
  String get deinterlaceMismatchHint => '去隔行已开启，但当前未生效。';
}
