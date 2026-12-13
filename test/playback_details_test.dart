import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/playback/playback_details.dart';
import 'package:lexinema/sources/media_source.dart';

void main() {
  group('PlaybackDetailsSnapshot', () {
    test('macOS VideoToolbox 10-bit HDR10 HEVC 远端流完整解析', () {
      const snap = PlaybackDetailsSnapshot(
        protocol: 'http',
        extension: 'mkv',
        throughCache: true,
        isRemote: true,
        fileFormat: 'matroska,webm',
        fileSizeBytes: 12 * 1024 * 1024 * 1024,
        durationSec: 7200,
        videoFormat: 'hevc',
        videoCodec: 'HEVC (High Efficiency Video Coding)',
        width: 3840,
        height: 2160,
        fps: 23.976,
        videoBitrate: 15200000,
        audioBitrate: 768000,
        pixelFormat: 'videotoolbox',
        hwPixelFormat: 'p010',
        hwdecCurrent: 'videotoolbox',
        gamma: 'pq',
        primaries: 'bt.2020',
        colormatrix: 'bt.2020-ncl',
        sigPeak: 10.0,
        audioCodec: 'eac3',
        audioChannels: '5.1(side)',
        audioChannelCount: 6,
        audioSampleRate: 48000,
        cacheDurationSec: 45.2,
        cacheSpeedBytesPerSec: 12 * 1024 * 1024,
      );

      expect(snap.formatContainer(), 'mkv');
      expect(snap.formatBitrate(), '16.0 Mbps');
      expect(snap.formatFps(), '23.98 fps');
      expect(snap.formatVideoCodec(), 'HEVC (H.265)');
      expect(snap.formatDecoder(zh: true), '硬件解码 (VideoToolbox)');
      expect(snap.formatBitDepth(), '10-bit');
      expect(snap.formatVideoRange(), 'HDR10 · BT.2020');
      expect(snap.formatAudio(), 'EAC3 · 5.1 · 48 kHz');
      expect(snap.formatBuffer(), '45.2s · 12.0 MB/s');

      final rows = snap.buildRows();
      expect(rows.length, 13);
      expect(rows.any((r) => r.value == '3840 × 2160'), isTrue);
      expect(rows.any((r) => r.value.contains('12.0 GB')), isTrue);
    });

    test('Dolby Vision / HLG / SDR 视频范围识别准确', () {
      const dv = PlaybackDetailsSnapshot(
        colormatrix: 'dolbyvision',
        gamma: 'pq',
        primaries: 'bt.2020',
      );
      expect(dv.formatVideoRange(), 'Dolby Vision');

      const hlg = PlaybackDetailsSnapshot(
        gamma: 'hlg',
        primaries: 'bt.2020',
      );
      expect(hlg.formatVideoRange(), 'HLG · BT.2020');

      const sdr = PlaybackDetailsSnapshot(
        gamma: 'bt.1886',
        primaries: 'bt.709',
        colorLevels: 'limited',
      );
      expect(sdr.formatVideoRange(), 'SDR · BT.709');
    });

    test('无实时码率时按文件大小与时长估算平均码率，低码率显示 kbps', () {
      const snap = PlaybackDetailsSnapshot(
        fileSizeBytes: 50 * 1024 * 1024, // 50 MiB
        durationSec: 1000, // ~419 kbps
      );
      expect(snap.formatBitrate(), '419 kbps');
    });

    test('容器格式与 URL 扩展名剥离 query 参数', () {
      final ext = PlaybackDetailsSnapshot.extensionOf(
        const StreamTarget(
          url: 'http://10.0.0.6:8096/Videos/123/stream.mkv?Static=true&api_key=abc',
        ),
      );
      expect(ext, 'mkv');

      const mp4 = PlaybackDetailsSnapshot(
        extension: 'mp4',
        fileFormat: 'mov,mp4,m4a,3gp,3g2,mj2',
      );
      expect(mp4.formatContainer(), 'mp4');
    });

    test('软件解码 8-bit/12-bit 位深与音频声道回退', () {
      const sw8 = PlaybackDetailsSnapshot(
        pixelFormat: 'yuv420p',
        hwdecCurrent: 'no',
        audioCodec: 'aac',
        audioChannelCount: 2,
        audioSampleRate: 44100,
      );
      expect(sw8.formatBitDepth(), '8-bit');
      expect(sw8.formatDecoder(zh: true), '软件解码');
      expect(sw8.formatAudio(), 'AAC · 2.0 · 44.1 kHz');

      const sw12 = PlaybackDetailsSnapshot(pixelFormat: 'yuv420p12le');
      expect(sw12.formatBitDepth(), '12-bit');
    });
  });
}
