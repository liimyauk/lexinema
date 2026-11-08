import 'package:flutter_test/flutter_test.dart';
import 'package:lexinema/sources/media_source.dart';
import 'package:lexinema/ui/sources_screen.dart';

/// P12 · 服务器 / 文件源两页的作用域与添加入口。
///
/// 原版「服务器」页只列 Emby/Jellyfin/Plex，「文件」页只列本地/SMB/FTP/
/// WebDAV/NFS；两页的「添加」菜单也不同（真机取证
/// `analysis/ui_orig_collapsed_servers.png` / `ui_orig_collapsed_files.png`）。
void main() {
  SourceConfig cfg(SourceKind kind) =>
      SourceConfig(id: kind.name, kind: kind, name: kind.name, address: 'x');

  test('服务器页：只匹配服务器型源', () {
    expect(sourceMatchesScope(cfg(SourceKind.emby), SourceScope.servers),
        isTrue);
    expect(sourceMatchesScope(cfg(SourceKind.jellyfin), SourceScope.servers),
        isTrue);
    expect(sourceMatchesScope(cfg(SourceKind.plex), SourceScope.servers),
        isTrue);
    expect(sourceMatchesScope(cfg(SourceKind.local), SourceScope.servers),
        isFalse);
    expect(sourceMatchesScope(cfg(SourceKind.smb), SourceScope.servers),
        isFalse);
  });

  test('文件页：本地/SMB/FTP/WebDAV/NFS 才匹配', () {
    for (final kind in [
      SourceKind.local,
      SourceKind.smb,
      SourceKind.ftp,
      SourceKind.webdav,
      SourceKind.nfs,
    ]) {
      expect(sourceMatchesScope(cfg(kind), SourceScope.files), isTrue,
          reason: '$kind 应属于文件页');
      expect(sourceMatchesScope(cfg(kind), SourceScope.servers), isFalse);
    }
    expect(sourceMatchesScope(cfg(SourceKind.emby), SourceScope.files),
        isFalse);
    expect(sourceMatchesScope(cfg(SourceKind.plex), SourceScope.files),
        isFalse);
  });

  test('添加菜单：服务器 3 项、文件 5 项且顺序符合原版', () {
    expect(addKindsForScope(SourceScope.servers), [
      SourceKind.emby,
      SourceKind.jellyfin,
      SourceKind.plex,
    ]);
    expect(addKindsForScope(SourceScope.files), [
      SourceKind.local,
      SourceKind.smb,
      SourceKind.ftp,
      SourceKind.webdav,
      SourceKind.nfs,
    ]);
  });
}
