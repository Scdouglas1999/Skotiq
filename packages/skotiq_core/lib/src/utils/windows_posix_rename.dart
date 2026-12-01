import 'dart:ffi';
import 'dart:io';

import 'package:path/path.dart' as p;

// Values from the Windows SDK and WDK headers (winnt.h, ntifs.h, WinBase.h).
const _delete = 0x00010000;
const _synchronize = 0x00100000;
const _shareReadWriteDelete = 0x7;
const _synchronousNonDirectory = 0x20 | 0x40;
const _objCaseInsensitive = 0x40;
const _fileRenameInformationEx = 65;
const _renameReplaceIfExists = 0x1;
const _renamePosixSemantics = 0x2;
const _localZeroInit = 0x40;

// Layouts on 64-bit Windows.
// UNICODE_STRING: Length u16 at 0, MaximumLength u16 at 2, Buffer at 8.
const _unicodeStringSize = 16;
// OBJECT_ATTRIBUTES: Length u32 at 0, ObjectName at 16, Attributes u32 at 24.
const _objectAttributesSize = 48;
// IO_STATUS_BLOCK: two pointer-sized fields.
const _ioStatusSize = 16;
// FILE_RENAME_INFORMATION: Flags u32 at 0, RootDirectory at 8,
// FileNameLength u32 at 16, FileName at 20; the struct itself is 24 bytes.
const _renameNameLengthOffset = 16;
const _renameNameOffset = 20;
const _renameStructSize = 24;

typedef _NtOpenFileNative =
    Int32 Function(
      Pointer<IntPtr>,
      Uint32,
      Pointer<Void>,
      Pointer<Void>,
      Uint32,
      Uint32,
    );
typedef _NtOpenFile =
    int Function(Pointer<IntPtr>, int, Pointer<Void>, Pointer<Void>, int, int);
typedef _NtSetInformationFileNative =
    Int32 Function(IntPtr, Pointer<Void>, Pointer<Void>, Uint32, Int32);
typedef _NtSetInformationFile =
    int Function(int, Pointer<Void>, Pointer<Void>, int, int);
typedef _NtCloseNative = Int32 Function(IntPtr);
typedef _NtClose = int Function(int);
typedef _StatusToErrorNative = Uint32 Function(Int32);
typedef _StatusToError = int Function(int);
typedef _LocalAllocNative = Pointer<Void> Function(Uint32, IntPtr);
typedef _LocalAlloc = Pointer<Void> Function(int, int);
typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void>);
typedef _LocalFree = Pointer<Void> Function(Pointer<Void>);

/// The native API returns its status directly; GetLastError read from Dart
/// after a kernel32 call is not reliable.
class _Native {
  _Native(DynamicLibrary ntdll, DynamicLibrary kernel32)
    : openFile = ntdll.lookupFunction<_NtOpenFileNative, _NtOpenFile>(
        'NtOpenFile',
      ),
      setInformation = ntdll
          .lookupFunction<_NtSetInformationFileNative, _NtSetInformationFile>(
            'NtSetInformationFile',
          ),
      close = ntdll.lookupFunction<_NtCloseNative, _NtClose>('NtClose'),
      statusToError = ntdll
          .lookupFunction<_StatusToErrorNative, _StatusToError>(
            'RtlNtStatusToDosErrorNoTeb',
          ),
      alloc = kernel32.lookupFunction<_LocalAllocNative, _LocalAlloc>(
        'LocalAlloc',
      ),
      free = kernel32.lookupFunction<_LocalFreeNative, _LocalFree>('LocalFree');

  final _NtOpenFile openFile;
  final _NtSetInformationFile setInformation;
  final _NtClose close;
  final _StatusToError statusToError;
  final _LocalAlloc alloc;
  final _LocalFree free;
}

final _native = _Native(
  DynamicLibrary.open('ntdll.dll'),
  DynamicLibrary.open('kernel32.dll'),
);

/// Renames [sourcePath] onto [targetPath] with POSIX semantics (Windows 10
/// 1607 and later, NTFS): an existing target is unlinked even while another
/// process holds it open, as long as that process allowed delete sharing, as
/// antivirus scanners and the search indexer do. The holder keeps reading the
/// old contents. Windows only. A refusal is thrown as a
/// [FileSystemException] carrying the Win32 error code: 5 or 32 when the
/// target's holder did not allow delete sharing (or something holds the
/// source), 1, 50, 87 or 124 when the volume cannot rename this way (FAT,
/// exFAT, some network shares).
void renameWithPosixSemantics(String sourcePath, String targetPath) {
  final n = _native;
  final source = ntPath(sourcePath);
  final target = ntPath(targetPath);
  final renameSize = _renameNameOffset + (target.length + 1) * 2;
  final allocations = <Pointer<Void>>[];
  Pointer<Uint8> allocate(int size) {
    final block = n.alloc(_localZeroInit, size);
    if (block.address == 0) {
      throw FileSystemException(
        'Cannot rename file',
        sourcePath,
        const OSError('Not enough memory', 8),
      );
    }
    allocations.add(block);
    return block.cast();
  }

  try {
    final name = allocate((source.length + 1) * 2);
    _copyUtf16(source, name.cast());
    final unicode = allocate(_unicodeStringSize);
    unicode.cast<Uint16>()[0] = source.length * 2;
    unicode.cast<Uint16>()[1] = (source.length + 1) * 2;
    (unicode + 8).cast<IntPtr>().value = name.address;
    final attributes = allocate(_objectAttributesSize);
    attributes.cast<Uint32>().value = _objectAttributesSize;
    (attributes + 16).cast<IntPtr>().value = unicode.address;
    (attributes + 24).cast<Uint32>().value = _objCaseInsensitive;
    final ioStatus = allocate(_ioStatusSize);
    final handle = allocate(8).cast<IntPtr>();

    final opened = n.openFile(
      handle,
      _delete | _synchronize,
      attributes.cast(),
      ioStatus.cast(),
      _shareReadWriteDelete,
      _synchronousNonDirectory,
    );
    if (opened < 0) {
      _throwStatus(n, opened, 'Cannot open file to rename it', sourcePath);
    }
    try {
      final size = renameSize < _renameStructSize
          ? _renameStructSize
          : renameSize;
      final info = allocate(size);
      info.cast<Uint32>().value =
          _renameReplaceIfExists | _renamePosixSemantics;
      (info + _renameNameLengthOffset).cast<Uint32>().value = target.length * 2;
      _copyUtf16(target, (info + _renameNameOffset).cast());
      final renamed = n.setInformation(
        handle.value,
        ioStatus.cast(),
        info.cast(),
        size,
        _fileRenameInformationEx,
      );
      if (renamed < 0) {
        _throwStatus(
          n,
          renamed,
          "Cannot rename file to '$targetPath'",
          sourcePath,
        );
      }
    } finally {
      n.close(handle.value);
    }
  } finally {
    for (final block in allocations) {
      n.free(block);
    }
  }
}

/// [path] in the native API's form: `\??\C:\dir\file` or
/// `\??\UNC\server\share\file`, absolute and with `.` and `..` resolved.
String ntPath(String path) {
  if (path.startsWith(r'\\?\')) return '\\??\\${path.substring(4)}';
  final full = p.windows.normalize(
    p.windows.isAbsolute(path)
        ? path
        : p.windows.join(Directory.current.path, path),
  );
  if (full.startsWith(r'\\')) return '\\??\\UNC\\${full.substring(2)}';
  return '\\??\\$full';
}

Never _throwStatus(_Native n, int status, String message, String path) {
  final code = n.statusToError(status);
  throw FileSystemException(
    message,
    path,
    OSError('NTSTATUS 0x${(status & 0xffffffff).toRadixString(16)}', code),
  );
}

void _copyUtf16(String text, Pointer<Uint16> into) {
  for (var i = 0; i < text.length; i++) {
    into[i] = text.codeUnitAt(i);
  }
}
