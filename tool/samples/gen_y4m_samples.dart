/// 生成无窗口解码和播放器几何检查共用的原始样本。
///
/// dart tool/samples/gen_y4m_samples.dart build/settings-mcp-014/samples-02
library;

import 'dart:io';

import '../../test/helpers/y4m_sample.dart';

const _samples = ['landscape', 'portrait', 'letterbox'];

/// 只接受仓库 build 下的目录，且所有目标文件都必须尚不存在。
void main(List<String> args) {
  if (args.length != 1) {
    stderr.writeln('Usage: dart tool/samples/gen_y4m_samples.dart build/<dir>');
    exitCode = 64;
    return;
  }
  try {
    final out = Directory.fromUri(
      Directory(args.single).absolute.uri.normalizePath(),
    );
    _validateOutput(out);
    out.createSync(recursive: true);
    _validateOutput(out);
    for (final name in _samples) {
      final portrait = name == 'portrait';
      final file = y4mSample(
        out,
        '$name.y4m',
        width: portrait ? 1080 : 1920,
        height: portrait ? 1920 : 1080,
        frames: 24,
        fps: 2,
        edgeMarkers: true,
        centerCross: true,
        letterbox: name == 'letterbox',
        subtitleBand: name == 'landscape',
      );
      stdout.writeln(file.path);
      stdout.writeln(file.uri.resolve('$name.srt').toFilePath());
    }
    stdout.writeln('samples written: ${_samples.length}');
    stdout.writeln(
      'Y4M 是内核夹具。播放器手测请按 '
      '.planning/workstreams/settings-mcp-014/evidence/player-samples/README.md '
      '制作 FFV1/MKV 副本并使用同名字幕。',
    );
  } on FileSystemException catch (error) {
    stderr.writeln(error);
    exitCode = 1;
  }
}

/// 按脚本位置定位仓库，避免从其他工作目录运行时信任同名 build。
void _validateOutput(Directory out) {
  final root = File.fromUri(Platform.script).parent.parent.parent;
  final build = Directory.fromUri(root.uri.resolve('build/'));
  final prefix = build.uri.toFilePath();
  if (!out.path.startsWith(prefix) || out.path == prefix) {
    throw FileSystemException('Expected a directory under $prefix', out.path);
  }

  // 逐级检查已有路径，防止链接或 Windows 目录联接绕过前缀检查。
  var dir = build;
  _checkDirectory(dir);
  for (final part
      in out.path.substring(prefix.length).split(Platform.pathSeparator)) {
    if (part.isEmpty) continue;
    if (part.endsWith('.') || part.endsWith(' ') || part.contains(':')) {
      throw FileSystemException('Unsafe directory name', part);
    }
    dir = Directory.fromUri(dir.uri.resolveUri(Uri(pathSegments: [part])));
    _checkDirectory(dir);
  }
  for (final name in _samples) {
    for (final ext in ['y4m', 'srt']) {
      final path = out.uri.resolve('$name.$ext').toFilePath();
      if (FileSystemEntity.typeSync(path, followLinks: false) !=
          FileSystemEntityType.notFound) {
        throw FileSystemException('Refusing to overwrite', path);
      }
    }
  }
}

/// 只允许实际位置与传入路径一致的普通目录。
void _checkDirectory(Directory dir) {
  final type = FileSystemEntity.typeSync(dir.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return;
  if (type != FileSystemEntityType.directory ||
      Directory(dir.resolveSymbolicLinksSync()).uri != dir.uri) {
    throw FileSystemException('Expected a directory without links', dir.path);
  }
}
