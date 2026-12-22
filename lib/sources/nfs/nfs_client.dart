import 'dart:typed_data';

import 'onc_rpc.dart';
import 'xdr.dart';

/// NFSv3 客户端 —— 对应原版 `sources/nfs/nfs_client.dart`。
///
/// 覆盖媒体播放所需的只读子集：MOUNT、GETATTR、LOOKUP、READDIRPLUS、READ、FSSTAT。
/// 程序号/过程号取自 RFC 1813（NFSv3）与 RFC 1813 附带的 MOUNT v3。
class NfsClient {
  NfsClient({required this.nfsRpc, this.mountRpc});

  /// 已连到 NFS 服务端口的 RPC 客户端（program = 100003, version = 3）。
  final OncRpcClient nfsRpc;

  /// 已连到 mountd 的 RPC 客户端（program = 100005, version = 3），可为空。
  final OncRpcClient? mountRpc;

  static const int nfsVersion = 3;
  static const int mountVersion = 3;

  // NFSv3 过程号（RFC 1813 §3）。
  static const int procNull = 0;
  static const int procGetattr = 1;
  static const int procSetattr = 2;
  static const int procLookup = 3;
  static const int procAccess = 4;
  static const int procReadlink = 5;
  static const int procRead = 6;
  static const int procWrite = 7;
  static const int procCreate = 8;
  static const int procMkdir = 9;
  static const int procSymlink = 10;
  static const int procMknod = 11;
  static const int procRemove = 12;
  static const int procRmdir = 13;
  static const int procRename = 14;
  static const int procLink = 15;
  static const int procReaddir = 16;
  static const int procReaddirplus = 17;
  static const int procFsstat = 18;
  static const int procFsinfo = 19;
  static const int procPathconf = 20;
  static const int procCommit = 21;

  // MOUNT v3 过程号。
  static const int mountNull = 0;
  static const int mountMnt = 1;

  /// `NULL`（探活）。
  Future<void> null_() async {
    await _call(procNull, null);
  }

  /// `GETATTR`。
  Future<NfsAttributes> getattr(NfsFileHandle handle) async {
    final reader = await _call(procGetattr, (w) => w.opaque(handle.bytes));
    _checkStatus(reader);
    return _readPostOpAttr(reader);
  }

  /// `LOOKUP`（在 [dir] 下找 [name]）。
  Future<NfsLookupResult> lookup(NfsFileHandle dir, String name) async {
    final reader = await _call(procLookup, (w) {
      w.opaque(dir.bytes);
      w.string(name);
    });
    _checkStatus(reader);
    final handle = NfsFileHandle(_readNfsFh(reader));
    final objAttrs = _readPostOpAttrOrNull(reader);
    final dirAttrs = _readPostOpAttrOrNull(reader);
    return NfsLookupResult(
      handle: handle,
      attributes: objAttrs,
      dirAttributes: dirAttrs,
    );
  }

  /// `READDIRPLUS`（列出 [dir] 的条目，含子条目属性与句柄）。
  Future<NfsDirectoryListing> readdirplus(
    NfsFileHandle dir, {
    int cookie = 0,
    List<int>? cookieverf,
    int dirCount = 8192,
    int maxCount = 32768,
  }) async {
    final verf = cookieverf ?? const [0, 0, 0, 0, 0, 0, 0, 0];
    if (verf.length != 8) {
      throw ArgumentError.value(cookieverf, 'cookieverf', 'must be 8 bytes');
    }
    final reader = await _call(procReaddirplus, (w) {
      w.opaque(dir.bytes);
      w.u64(cookie);
      w.fixedOpaque(verf);
      w.u32(dirCount);
      w.u32(maxCount);
    });
    _checkStatus(reader);
    final dirAttrs = _readPostOpAttrOrNull(reader);
    reader.fixedOpaque(8); // cookieverf
    final entries = <NfsDirectoryEntry>[];
    while (true) {
      final present = reader.boolean();
      if (!present) break;
      final fileId = reader.u64();
      final name = reader.string();
      final entryCookie = reader.u64();
      final attrs = _readPostOpAttrOrNull(reader);
      final handle = _readPostOpFh(reader);
      entries.add(NfsDirectoryEntry(
        name: name,
        fileId: fileId,
        cookie: entryCookie,
        attributes: attrs,
        handle: handle,
      ));
    }
    return NfsDirectoryListing(entries: entries, dirAttributes: dirAttrs);
  }

  /// `READ`（[count] 字节从 [offset] 起）。
  Future<NfsReadResult> read(
    NfsFileHandle handle, {
    int offset = 0,
    int count = 1 << 20,
  }) async {
    final reader = await _call(procRead, (w) {
      w.opaque(handle.bytes);
      w.u64(offset);
      w.u32(count);
    });
    _checkStatus(reader);
    final attrs = _readPostOpAttrOrNull(reader);
    final readCount = reader.u32();
    final eof = reader.boolean();
    final data = reader.opaque();
    return NfsReadResult(
      data: data,
      eof: eof,
      count: readCount,
      attributes: attrs,
    );
  }

  /// `FSSTAT`（容量/空闲）。
  Future<NfsFsStat> fsstat(NfsFileHandle handle) async {
    final reader = await _call(procFsstat, (w) => w.opaque(handle.bytes));
    _checkStatus(reader);
    _readPostOpAttrOrNull(reader);
    return NfsFsStat(
      totalBytes: reader.u64(),
      freeBytes: reader.u64(),
      availableBytes: reader.u64(),
      totalFiles: reader.u64(),
      freeFiles: reader.u64(),
      availableFiles: reader.u64(),
    );
  }

  /// `FSINFO`（RFC 1813 §3.3.19：协商最大读写块 `rtmax`/`wtmax`）。
  Future<NfsFsInfo> fsinfo(NfsFileHandle handle) async {
    final reader = await _call(procFsinfo, (w) => w.opaque(handle.bytes));
    _checkStatus(reader);
    _readPostOpAttrOrNull(reader);
    return NfsFsInfo(
      rtmax: reader.u32(),
      rtpref: reader.u32(),
      rtmult: reader.u32(),
      wtmax: reader.u32(),
      wtpref: reader.u32(),
      wtmult: reader.u32(),
      dtpref: reader.u32(),
      maxFileSize: reader.u64(),
    );
  }

  /// MOUNT `MNT`：把导出路径换成根文件句柄。
  Future<NfsFileHandle> mount(String exportPath) async {
    final rpc = mountRpc;
    if (rpc == null) {
      throw const NfsException('未提供 mountd RPC 客户端，无法 MOUNT');
    }
    final reader = await rpc.call(
      RpcProgram.mountd,
      mountVersion,
      mountMnt,
      (w) => w.string(exportPath),
    );
    final status = reader.u32();
    if (status != 0) {
      throw NfsException('MOUNT 失败，状态码 $status');
    }
    final handle = reader.opaque();
    // 其后是 auth_flavors 数组，播放不需要，忽略。
    return NfsFileHandle(handle);
  }

  Future<XdrReader> _call(
    int procedure, [
    void Function(XdrWriter args)? writeArgs,
  ]) =>
      nfsRpc.call(RpcProgram.nfs, nfsVersion, procedure, writeArgs);

  static void _checkStatus(XdrReader reader) {
    final status = reader.u32();
    if (status != 0) throw NfsException('NFS 返回状态码 $status', status: status);
  }

  static NfsAttributes _readPostOpAttr(XdrReader reader) {
    final attrs = _readPostOpAttrOrNull(reader);
    if (attrs == null) throw const NfsException('响应缺少文件属性');
    return attrs;
  }

  static NfsAttributes? _readPostOpAttrOrNull(XdrReader reader) {
    if (!reader.boolean()) return null;
    return NfsAttributes(
      type: reader.u32(),
      mode: reader.u32(),
      nlink: reader.u32(),
      uid: reader.u32(),
      gid: reader.u32(),
      size: reader.u64(),
      used: reader.u64(),
      rdevMajor: reader.u32(),
      rdevMinor: reader.u32(),
      fsid: reader.u64(),
      fileId: reader.u64(),
      atimeSeconds: reader.u32(),
      atimeNanos: reader.u32(),
      mtimeSeconds: reader.u32(),
      mtimeNanos: reader.u32(),
      ctimeSeconds: reader.u32(),
      ctimeNanos: reader.u32(),
    );
  }

  static Uint8List _readNfsFh(XdrReader reader) => reader.opaque();

  static NfsFileHandle? _readPostOpFh(XdrReader reader) =>
      reader.boolean() ? NfsFileHandle(reader.opaque()) : null;
}

/// NFSv3 文件句柄（变长 opaque，最多 64 字节）。
class NfsFileHandle {
  const NfsFileHandle(this.bytes);

  final Uint8List bytes;

  @override
  bool operator ==(Object other) =>
      other is NfsFileHandle && _equal(other.bytes, bytes);

  @override
  int get hashCode => Object.hashAll(bytes);

  static bool _equal(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// NFSv3 文件类型（fattr3.type）。
abstract final class NfsFileType {
  static const int regular = 1;
  static const int directory = 2;
  static const int blockDevice = 3;
  static const int charDevice = 4;
  static const int symlink = 5;
  static const int socket = 6;
  static const int fifo = 7;
}

/// 文件属性（fattr3 子集）。
class NfsAttributes {
  const NfsAttributes({
    required this.type,
    required this.mode,
    required this.nlink,
    required this.uid,
    required this.gid,
    required this.size,
    required this.used,
    required this.rdevMajor,
    required this.rdevMinor,
    required this.fsid,
    required this.fileId,
    required this.atimeSeconds,
    required this.atimeNanos,
    required this.mtimeSeconds,
    required this.mtimeNanos,
    required this.ctimeSeconds,
    required this.ctimeNanos,
  });

  final int type;
  final int mode;
  final int nlink;
  final int uid;
  final int gid;
  final int size;
  final int used;
  final int rdevMajor;
  final int rdevMinor;
  final int fsid;
  final int fileId;
  final int atimeSeconds;
  final int atimeNanos;
  final int mtimeSeconds;
  final int mtimeNanos;
  final int ctimeSeconds;
  final int ctimeNanos;

  bool get isDirectory => type == NfsFileType.directory;
  bool get isRegular => type == NfsFileType.regular;

  DateTime get mtime => DateTime.fromMillisecondsSinceEpoch(
        mtimeSeconds * 1000 + mtimeNanos ~/ 1000000,
        isUtc: true,
      );
}

/// LOOKUP 结果。
class NfsLookupResult {
  const NfsLookupResult({required this.handle, this.attributes, this.dirAttributes});

  final NfsFileHandle handle;
  final NfsAttributes? attributes;
  final NfsAttributes? dirAttributes;
}

/// READDIRPLUS 单条目。
class NfsDirectoryEntry {
  const NfsDirectoryEntry({
    required this.name,
    required this.fileId,
    required this.cookie,
    this.attributes,
    this.handle,
  });

  final String name;
  final int fileId;
  final int cookie;
  final NfsAttributes? attributes;
  final NfsFileHandle? handle;

  bool get isDirectory => attributes?.isDirectory ?? false;
}

/// READDIRPLUS 结果。
class NfsDirectoryListing {
  const NfsDirectoryListing({required this.entries, this.dirAttributes});

  final List<NfsDirectoryEntry> entries;
  final NfsAttributes? dirAttributes;
}

/// READ 结果。
class NfsReadResult {
  const NfsReadResult({
    required this.data,
    required this.eof,
    required this.count,
    this.attributes,
  });

  final Uint8List data;
  final bool eof;
  final int count;
  final NfsAttributes? attributes;
}

/// FSSTAT 结果。
class NfsFsStat {
  const NfsFsStat({
    required this.totalBytes,
    required this.freeBytes,
    required this.availableBytes,
    required this.totalFiles,
    required this.freeFiles,
    required this.availableFiles,
  });

  final int totalBytes;
  final int freeBytes;
  final int availableBytes;
  final int totalFiles;
  final int freeFiles;
  final int availableFiles;
}

/// FSINFO 结果（RFC 1813 §3.3.19）。
class NfsFsInfo {
  const NfsFsInfo({
    required this.rtmax,
    required this.rtpref,
    required this.rtmult,
    required this.wtmax,
    required this.wtpref,
    required this.wtmult,
    required this.dtpref,
    required this.maxFileSize,
  });

  final int rtmax;
  final int rtpref;
  final int rtmult;
  final int wtmax;
  final int wtpref;
  final int wtmult;
  final int dtpref;
  final int maxFileSize;
}

/// NFS 错误。
class NfsException implements Exception {
  const NfsException(this.message, {this.status});

  final String message;
  final int? status;

  @override
  String toString() => 'NfsException: $message';
}
