/// SMB 源兼容入口。
///
/// 真实实现已按原版模块树迁到 `sources/smb/smb_source.dart`（纯 Dart SMB2/3 +
/// NTLMv2，替换 P1 的 `mount_smbfs` 挂载桥）。本文件保留旧路径。
library;

export 'smb/smb_client.dart'
    show
        SmbClient,
        SmbTransport,
        TcpSmbTransport,
        MemorySmbTransport,
        SmbException,
        Smb2Command,
        SmbDialect,
        Smb2Status,
        Smb2Access,
        Smb2Share,
        Smb2Disposition,
        Smb2CreateOptions,
        Smb2FileId,
        Smb2CreateResult,
        Smb2ReadResult,
        SmbDirectoryEntry,
        Ntlm,
        NtlmChallenge;
export 'smb/smb_file_reader.dart' show SmbFileReader;
export 'smb/smb_source.dart' show SmbSource;
