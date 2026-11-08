import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/services/open_files_channel.dart';

/// P5 打开文件通道：可播放过滤 + 事件送达（原生 openFiles → Dart）。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('playableFiles：视频扩展名（大小写不敏感），非视频忽略', () {
    expect(
      playableFiles([
        '/Movies/a.MP4',
        '/Movies/b.mkv',
        '/Movies/c.WebM',
        '/Movies/notes.txt',
        '/Movies/cover.jpg',
        '/Movies/noext',
      ]),
      ['/Movies/a.MP4', '/Movies/b.mkv', '/Movies/c.WebM'],
    );
    expect(playableFiles(const []), isEmpty);
  });

  test('attach 后收到原生 onFiles 事件', () async {
    final channel = OpenFilesChannel();
    final batches = <List<String>>[];
    await channel.attach(batches.add);

    final messenger = TestDefaultBinaryMessengerBinding
        .instance.defaultBinaryMessenger;
    Future<void> fire(List<String> paths) =>
        messenger.handlePlatformMessage(
      'lexinema/open_files',
      const StandardMethodCodec().encodeMethodCall(MethodCall('onFiles', paths)),
      (_) {},
    );

    await fire(['/tmp/a.mp4', '/tmp/b.srt']);
    await fire(['/tmp/c.mkv']);
    expect(batches, [
      ['/tmp/a.mp4', '/tmp/b.srt'],
      ['/tmp/c.mkv'],
    ]);

    // 空批次不回调。
    await fire(<String>[]);
    expect(batches, hasLength(2));
  });
}
