import 'dart:io';

import '../l10n/app_strings.dart';
import '../models/app_settings.dart';
import '../models/queue_item.dart';
import '../sources/media_source.dart';

/// 播放器「播放详情」面板采集到的原始属性快照。
class PlaybackDetailsSnapshot {
  const PlaybackDetailsSnapshot({
    this.protocol = '',
    this.extension = '',
    this.throughCache = false,
    this.isRemote = false,
    this.fileFormat = '',
    this.fileSizeBytes,
    this.durationSec = 0,
    this.videoFormat = '',
    this.videoCodec = '',
    this.width = 0,
    this.height = 0,
    this.fps = 0,
    this.videoBitrate = 0,
    this.audioBitrate = 0,
    this.pixelFormat = '',
    this.hwPixelFormat = '',
    this.hwdecCurrent = '',
    this.gamma = '',
    this.primaries = '',
    this.colormatrix = '',
    this.sigPeak = 0,
    this.colorLevels = '',
    this.audioCodec = '',
    this.audioChannels = '',
    this.audioChannelCount = 0,
    this.audioSampleRate = 0,
    this.cacheDurationSec = 0,
    this.cacheSpeedBytesPerSec = 0,
  });

  final String protocol;
  final String extension;
  final bool throughCache;
  final bool isRemote;
  final String fileFormat;
  final int? fileSizeBytes;
  final double durationSec;
  final String videoFormat;
  final String videoCodec;
  final int width;
  final int height;
  final double fps;
  final int videoBitrate;
  final int audioBitrate;
  final String pixelFormat;
  final String hwPixelFormat;
  final String hwdecCurrent;
  final String gamma;
  final String primaries;
  final String colormatrix;
  final double sigPeak;
  final String colorLevels;
  final String audioCodec;
  final String audioChannels;
  final int audioChannelCount;
  final int audioSampleRate;
  final double cacheDurationSec;
  final double cacheSpeedBytesPerSec;

  /// 构建「播放详情」面板展示行。
  List<({String label, String value})> buildRows() {
    final zh = S.locale.languageCode == 'zh';
    final rows = <({String label, String value})>[
      (label: S.playerKernel, value: 'mpv'),
      (label: S.protocol, value: formatProtocol()),
      (label: S.format, value: formatContainer()),
      (
        label: S.fileSize,
        value: (fileSizeBytes != null && fileSizeBytes! > 0)
            ? formatBytes(fileSizeBytes!)
            : '—',
      ),
      (label: S.bitrate, value: formatBitrate()),
      (
        label: S.resolution,
        value: width > 0 && height > 0 ? '$width × $height' : '—',
      ),
      (
        label: zh ? '帧率' : 'Frame rate',
        value: formatFps(),
      ),
      (label: S.encoding, value: formatVideoCodec()),
      (
        label: zh ? '解码' : 'Decoder',
        value: formatDecoder(zh: zh),
      ),
      (label: S.bitDepth, value: formatBitDepth()),
      (label: S.videoRange, value: formatVideoRange()),
      (
        label: zh ? '音频' : 'Audio',
        value: formatAudio(),
      ),
    ];

    if (isRemote && (cacheDurationSec > 0 || cacheSpeedBytesPerSec > 0)) {
      rows.add((
        label: zh ? '缓冲' : 'Buffer',
        value: formatBuffer(),
      ));
    }

    return rows;
  }

  String formatProtocol() {
    final base = protocol.isEmpty ? '—' : protocol;
    if (base == '—' || !throughCache) return base;
    final tag = S.locale.languageCode == 'zh' ? '缓存代理' : 'cached';
    return '$base · $tag';
  }

  /// 将 mpv 的 `file-format` 列表（如 `mov,mp4,m4a,3gp,3g2,mj2`、`matroska,webm`）
  /// 规整为简洁的容器名；优先与文件扩展名对齐。
  String formatContainer() {
    final ext = extension.toLowerCase();
    final raw = fileFormat.toLowerCase().trim();
    if (raw.isEmpty) return ext.isEmpty ? '—' : ext;

    final tokens = raw
        .split(',')
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();
    if (tokens.isEmpty) return ext.isEmpty ? '—' : ext;

    if (ext.isNotEmpty) {
      if (tokens.contains(ext)) return ext;
      if (ext == 'mkv' && tokens.contains('matroska')) return 'mkv';
      if (ext == 'ts' && tokens.contains('mpegts')) return 'ts';
      if (ext == 'm3u8' && tokens.contains('hls')) return 'hls';
    }

    if (tokens.contains('matroska')) return 'mkv';
    if (tokens.contains('mp4')) return 'mp4';
    if (tokens.contains('mpegts')) return 'ts';
    if (tokens.contains('hls')) return 'hls';
    return tokens.first;
  }

  /// 优先展示实时码率（视频 + 音频），若 mpv 未上报则按 文件大小 / 时长 估算平均码率。
  String formatBitrate() {
    var bps = videoBitrate + (audioBitrate > 0 ? audioBitrate : 0);
    if (bps <= 0 &&
        fileSizeBytes != null &&
        fileSizeBytes! > 0 &&
        durationSec > 1) {
      bps = ((fileSizeBytes! * 8) / durationSec).round();
    }
    if (bps <= 0) return '—';
    if (bps >= 1000000) {
      return '${(bps / 1e6).toStringAsFixed(1)} Mbps';
    }
    return '${(bps / 1e3).round()} kbps';
  }

  String formatFps() {
    if (fps <= 0) return '—';
    final rounded = fps.roundToDouble();
    if ((fps - rounded).abs() < 0.01) {
      return '${rounded.toInt()} fps';
    }
    return '${fps.toStringAsFixed(2)} fps';
  }

  String formatVideoCodec() {
    final key = (videoFormat.isNotEmpty ? videoFormat : videoCodec)
        .trim()
        .toLowerCase();
    if (key.isEmpty) return '—';
    if (key == 'hevc' || key.contains('hevc') || key.contains('h265') || key.contains('h.265')) {
      return 'HEVC (H.265)';
    }
    if (key == 'h264' || key.contains('h264') || key.contains('h.264') || key.contains('avc')) {
      return 'H.264 (AVC)';
    }
    if (key == 'av1' || key.contains('av1')) return 'AV1';
    if (key == 'vp9' || key.contains('vp9')) return 'VP9';
    if (key == 'vp8' || key.contains('vp8')) return 'VP8';
    if (key == 'mpeg4' || key.contains('mpeg-4')) return 'MPEG-4';
    if (key == 'mpeg2video' || key.contains('mpeg-2')) return 'MPEG-2';
    if (key == 'vc1' || key.contains('vc-1')) return 'VC-1';
    if (key == 'prores' || key.contains('prores')) return 'ProRes';
    return videoFormat.isNotEmpty ? videoFormat.toUpperCase() : videoCodec;
  }

  String formatDecoder({required bool zh}) {
    final hw = hwdecCurrent.trim();
    if (hw.isEmpty || hw == 'no' || hw == 'none') {
      return zh ? '软件解码' : 'Software';
    }
    final name = switch (hw.toLowerCase()) {
      'videotoolbox' || 'videotoolbox-copy' => 'VideoToolbox',
      'd3d11va' || 'd3d11va-copy' => 'D3D11VA',
      'dxva2' || 'dxva2-copy' => 'DXVA2',
      'vaapi' || 'vaapi-copy' => 'VA-API',
      'nvdec' || 'nvdec-copy' => 'NVDEC',
      'vulkan' || 'vulkan-copy' => 'Vulkan',
      _ => hw,
    };
    return zh ? '硬件解码 ($name)' : 'Hardware ($name)';
  }

  /// 优先从 `video-params/hw-pixelformat` 解析真实位深（macOS VideoToolbox 下
  /// `pixelformat` 恒为 `videotoolbox`，真实格式在 `hw-pixelformat` 如 `p010` / `nv12`）。
  String formatBitDepth() {
    final candidate = hwPixelFormat.trim().isNotEmpty
        ? hwPixelFormat.trim().toLowerCase()
        : pixelFormat.trim().toLowerCase();
    if (candidate.isEmpty) return '—';

    final bits = _parseBitDepth(candidate);
    if (bits != null) return '$bits-bit';

    // 兜底：若 hw-pixelformat 未命中再试 pixelFormat
    if (hwPixelFormat.trim().isNotEmpty && pixelFormat.trim().isNotEmpty) {
      final fallback = _parseBitDepth(pixelFormat.trim().toLowerCase());
      if (fallback != null) return '$fallback-bit';
    }
    return '—';
  }

  static int? _parseBitDepth(String fmt) {
    if (fmt.isEmpty || fmt == 'videotoolbox' || fmt == 'd3d11' || fmt == 'vaapi') {
      return null;
    }
    // 10/12/16-bit 硬件像素格式：p010, p012, p016, p210, p410, x2rgb10, ayuv64 等
    final hwMatch = RegExp(r'^p[024](10|12|16)').firstMatch(fmt);
    if (hwMatch != null) return int.parse(hwMatch.group(1)!);
    if (fmt.contains('10bit') || fmt.contains('rgb10') || fmt.contains('bgr10')) {
      return 10;
    }
    if (fmt.contains('12bit')) return 12;
    if (fmt.contains('16bit') || fmt.contains('ayuv64') || fmt.contains('rgba64')) {
      return 16;
    }
    // 软件像素格式：yuv420p10le, yuv422p12be, gbrp10le, gray10le 等
    final swMatch = RegExp(r'(?:p|gray)(10|12|14|16)(?:le|be)?$').firstMatch(fmt);
    if (swMatch != null) return int.parse(swMatch.group(1)!);
    // 常见 8-bit 格式
    if (fmt == 'nv12' ||
        fmt == 'nv21' ||
        fmt == 'bgra' ||
        fmt == 'rgba' ||
        fmt == 'uyvy422' ||
        fmt == 'yuyv422' ||
        fmt.startsWith('yuv420p') ||
        fmt.startsWith('yuvj420p') ||
        fmt.startsWith('yuv422p') ||
        fmt.startsWith('yuv444p')) {
      return 8;
    }
    return null;
  }

  /// 依据 mpv 色彩属性（`colormatrix` / `gamma` / `sig-peak` / `primaries`）
  /// 准确识别 Dolby Vision / HDR10 / HLG / SDR，而非误用 `colorlevels`。
  String formatVideoRange() {
    final cm = colormatrix.trim().toLowerCase();
    final g = gamma.trim().toLowerCase();
    final p = primaries.trim().toLowerCase();

    String range;
    if (cm == 'dolbyvision' || cm.contains('dolby')) {
      range = 'Dolby Vision';
    } else if (g == 'pq' || g == 'smpte2084') {
      range = 'HDR10';
    } else if (g == 'hlg' || g == 'arib-std-b67') {
      range = 'HLG';
    } else if (sigPeak > 1.05) {
      range = 'HDR';
    } else if (g.isNotEmpty || p.isNotEmpty || cm.isNotEmpty || colorLevels.isNotEmpty) {
      range = 'SDR';
    } else {
      return '—';
    }

    final gamut = switch (p) {
      'bt.2020' => 'BT.2020',
      'display-p3' || 'dci-p3' => 'P3',
      'bt.709' => 'BT.709',
      _ => '',
    };
    if (gamut.isNotEmpty && range != 'Dolby Vision') {
      return '$range · $gamut';
    }
    return range;
  }

  String formatAudio() {
    final parts = <String>[];
    final codec = _normalizeAudioCodec(audioCodec);
    if (codec.isNotEmpty) parts.add(codec);

    final ch = _normalizeChannels(audioChannels, audioChannelCount);
    if (ch.isNotEmpty) parts.add(ch);

    if (audioSampleRate > 0) {
      final khz = audioSampleRate / 1000.0;
      final label = (khz - khz.roundToDouble()).abs() < 0.05
          ? '${khz.round()} kHz'
          : '${khz.toStringAsFixed(1)} kHz';
      parts.add(label);
    }

    if (parts.isEmpty) return '—';
    return parts.join(' · ');
  }

  static String _normalizeAudioCodec(String raw) {
    final s = raw.trim().toLowerCase();
    if (s.isEmpty) return '';
    if (s == 'eac3' || s.contains('e-ac-3')) return 'EAC3';
    if (s == 'ac3' || s.contains('ac-3')) return 'AC3';
    if (s == 'aac' || s.contains('aac')) return 'AAC';
    if (s == 'truehd' || s.contains('truehd')) return 'TrueHD';
    if (s == 'dts' || s.contains('dts')) return 'DTS';
    if (s == 'flac' || s.contains('flac')) return 'FLAC';
    if (s == 'opus' || s.contains('opus')) return 'Opus';
    if (s == 'mp3' || s.contains('mp3')) return 'MP3';
    if (s == 'alac') return 'ALAC';
    if (s.startsWith('pcm_')) return 'PCM';
    return raw.trim().toUpperCase();
  }

  static String _normalizeChannels(String hr, int count) {
    final clean = hr.trim().toLowerCase();
    if (clean == 'stereo') return '2.0';
    if (clean == 'mono') return '1.0';
    if (RegExp(r'^\d+\.\d+$').hasMatch(clean)) return clean;
    if (clean.contains('5.1')) return '5.1';
    if (clean.contains('7.1')) return '7.1';
    if (clean.contains('2.1')) return '2.1';
    if (count > 0) {
      return switch (count) {
        1 => '1.0',
        2 => '2.0',
        6 => '5.1',
        8 => '7.1',
        _ => '${count}ch',
      };
    }
    return '';
  }

  String formatBuffer() {
    final parts = <String>[];
    if (cacheDurationSec > 0) {
      parts.add('${cacheDurationSec.toStringAsFixed(1)}s');
    }
    if (cacheSpeedBytesPerSec > 0) {
      parts.add('${formatBytes(cacheSpeedBytesPerSec.round())}/s');
    }
    return parts.isEmpty ? '—' : parts.join(' · ');
  }

  /// 从 [StreamTarget] 提取文件扩展名（自动剥离 URL query/fragment）。
  static String extensionOf(StreamTarget? target) {
    final local = target?.localPath;
    if (local != null && local.isNotEmpty) {
      return _extFromPath(local);
    }
    final url = target?.url;
    if (url != null && url.isNotEmpty) {
      final path = Uri.tryParse(url)?.path ?? url;
      return _extFromPath(path);
    }
    return '';
  }

  static String _extFromPath(String path) {
    final name = path.split('/').last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  /// 本地文件大小；远端目标返回 null（交由 mpv `file-size` 补齐）。
  static int? localFileSize(StreamTarget? target) {
    final path = target?.localPath;
    if (path == null || path.isEmpty) return null;
    try {
      return File(path).lengthSync();
    } catch (_) {
      return null;
    }
  }

  /// 从 [QueueItem] 推断协议标识。
  static String protocolOf(QueueItem? item) {
    final target = item?.target;
    if (target == null) return '';
    final url = target.url;
    if (url != null && url.isNotEmpty) {
      return Uri.tryParse(url)?.scheme.toLowerCase() ?? '';
    }
    if (target.localPath != null && target.localPath!.isNotEmpty) {
      return 'file';
    }
    return '';
  }
}
