import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

// Win32 OPENFILENAMEW struct layout (64-bit Windows).
final class _OpenFileNameW extends Struct {
  @Uint32()
  external int lStructSize;
  @IntPtr()
  external int hwndOwner;
  @IntPtr()
  external int hInstance;
  external Pointer<Utf16> lpstrFilter;
  external Pointer<Utf16> lpstrCustomFilter;
  @Uint32()
  external int nMaxCustFilter;
  @Uint32()
  external int nFilterIndex;
  external Pointer<Utf16> lpstrFile;
  @Uint32()
  external int nMaxFile;
  external Pointer<Utf16> lpstrFileTitle;
  @Uint32()
  external int nMaxFileTitle;
  external Pointer<Utf16> lpstrInitialDir;
  external Pointer<Utf16> lpstrTitle;
  @Uint32()
  external int flags;
  @Uint16()
  external int nFileOffset;
  @Uint16()
  external int nFileExtension;
  external Pointer<Utf16> lpstrDefExt;
  @IntPtr()
  external int lCustData;
  @IntPtr()
  external int lpfnHook;
  external Pointer<Utf16> lpTemplateName;
  @IntPtr()
  external int pvReserved;
  @Uint32()
  external int dwReserved;
  @Uint32()
  external int flagsEx;
}

typedef _GetFileNameNative = Int32 Function(Pointer<_OpenFileNameW>);
typedef _GetFileNameDart = int Function(Pointer<_OpenFileNameW>);

const int _ofnOverwritePrompt = 0x00000002;
const int _ofnFileMustExist = 0x00001000;
const int _ofnPathMustExist = 0x00000800;
const int _ofnNoChangeDir = 0x00000008;

/// Zero-plugin native file open/save dialog and QR scanner bridge.
///
/// - **Windows**: Win32 `comdlg32.dll` (`GetOpenFileNameW` / `GetSaveFileNameW`)
///   inside a worker isolate.
/// - **Android**: Native SAF (`ACTION_OPEN_DOCUMENT` / `ACTION_CREATE_DOCUMENT`)
///   and Camera2 + ZXing QR scanner via `sub.thewyj.uk.meridian/platform_io`.
class LocalFilePicker {
  const LocalFilePicker._();

  static const MethodChannel _channel = MethodChannel(
    'sub.thewyj.uk.meridian/platform_io',
  );

  static bool get isNativeDialogSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  static bool get isQrScannerSupported => !kIsWeb && Platform.isAndroid;

  static Future<String?> pickFile({
    String title = '选择文件',
    List<({String label, String pattern})> filters = const [
      (label: 'YAML 配置 (*.yaml;*.yml)', pattern: '*.yaml;*.yml'),
      (label: '所有文件 (*.*)', pattern: '*.*'),
    ],
  }) async {
    if (kIsWeb) return null;
    if (Platform.isAndroid) {
      try {
        final mimeTypes = _filtersToMimeTypes(filters);
        final stagedPath = await _channel.invokeMethod<String>('pickFile', {
          'mimeTypes': mimeTypes,
          'title': title,
        });
        if (stagedPath == null || stagedPath.trim().isEmpty) return null;
        return stagedPath.trim();
      } catch (_) {
        return null;
      }
    }
    if (!Platform.isWindows) return null;
    final filterSpec = [
      for (final f in filters) ...[f.label, f.pattern],
      '',
    ].join('\u0000');

    return Isolate.run(() {
      final comdlg = DynamicLibrary.open('comdlg32.dll');
      final getOpenFileName = comdlg
          .lookupFunction<_GetFileNameNative, _GetFileNameDart>(
            'GetOpenFileNameW',
          );

      final ofn = calloc<_OpenFileNameW>();
      final fileBuf = calloc<Uint16>(4096);
      final titlePtr = title.toNativeUtf16();
      final filterUnits = filterSpec.codeUnits;
      final filterPtr = calloc<Uint16>(filterUnits.length + 1);
      for (var i = 0; i < filterUnits.length; i++) {
        filterPtr[i] = filterUnits[i];
      }
      filterPtr[filterUnits.length] = 0;

      try {
        ofn.ref
          ..lStructSize = sizeOf<_OpenFileNameW>()
          ..lpstrFilter = filterPtr.cast<Utf16>()
          ..nFilterIndex = 1
          ..lpstrFile = fileBuf.cast<Utf16>()
          ..nMaxFile = 4096
          ..lpstrTitle = titlePtr
          ..flags = _ofnFileMustExist | _ofnPathMustExist | _ofnNoChangeDir;
        final ok = getOpenFileName(ofn);
        if (ok == 0) return null;
        final path = fileBuf.cast<Utf16>().toDartString();
        return path.trim().isEmpty ? null : path.trim();
      } finally {
        calloc.free(ofn);
        calloc.free(fileBuf);
        calloc.free(titlePtr);
        calloc.free(filterPtr);
      }
    });
  }

  /// Opens a native save dialog on Windows and returns the selected path
  /// without writing to it. Returns `null` on cancellation.
  static Future<String?> pickSavePath({
    String title = '保存文件',
    String suggestedName = 'backup.wyj',
    String defaultExt = 'wyj',
    List<({String label, String pattern})> filters = const [
      (label: '加密备份 (*.wyj)', pattern: '*.wyj'),
      (label: '所有文件 (*.*)', pattern: '*.*'),
    ],
  }) async {
    if (kIsWeb || !Platform.isWindows) return null;
    final filterSpec = [
      for (final f in filters) ...[f.label, f.pattern],
      '',
    ].join('\u0000');

    return Isolate.run(() {
      final comdlg = DynamicLibrary.open('comdlg32.dll');
      final getSaveFileName = comdlg
          .lookupFunction<_GetFileNameNative, _GetFileNameDart>(
            'GetSaveFileNameW',
          );

      final ofn = calloc<_OpenFileNameW>();
      final fileBuf = calloc<Uint16>(4096);
      final nameUnits = suggestedName.codeUnits;
      for (var i = 0; i < nameUnits.length && i < 4095; i++) {
        fileBuf[i] = nameUnits[i];
      }
      final titlePtr = title.toNativeUtf16();
      final defExtPtr = defaultExt.toNativeUtf16();
      final filterUnits = filterSpec.codeUnits;
      final filterPtr = calloc<Uint16>(filterUnits.length + 1);
      for (var i = 0; i < filterUnits.length; i++) {
        filterPtr[i] = filterUnits[i];
      }
      filterPtr[filterUnits.length] = 0;

      try {
        ofn.ref
          ..lStructSize = sizeOf<_OpenFileNameW>()
          ..lpstrFilter = filterPtr.cast<Utf16>()
          ..nFilterIndex = 1
          ..lpstrFile = fileBuf.cast<Utf16>()
          ..nMaxFile = 4096
          ..lpstrTitle = titlePtr
          ..lpstrDefExt = defExtPtr
          ..flags = _ofnOverwritePrompt | _ofnPathMustExist | _ofnNoChangeDir;
        final ok = getSaveFileName(ofn);
        if (ok == 0) return null;
        final path = fileBuf.cast<Utf16>().toDartString();
        return path.trim().isEmpty ? null : path.trim();
      } finally {
        calloc.free(ofn);
        calloc.free(fileBuf);
        calloc.free(titlePtr);
        calloc.free(defExtPtr);
        calloc.free(filterPtr);
      }
    });
  }

  /// Cross-platform native save: writes [bytes] via SAF `ACTION_CREATE_DOCUMENT`
  /// on Android or `GetSaveFileNameW` on Windows (never overwrites silently).
  /// Returns a human-readable destination description or `null` if cancelled.
  static Future<String?> saveFileBytes({
    required Uint8List bytes,
    required String suggestedName,
    String title = '保存文件',
    String mimeType = 'application/octet-stream',
    String defaultExt = 'wyj',
    List<({String label, String pattern})> filters = const [
      (label: '加密备份 (*.wyj)', pattern: '*.wyj'),
      (label: '所有文件 (*.*)', pattern: '*.*'),
    ],
  }) async {
    if (kIsWeb) return null;
    if (Platform.isAndroid) {
      try {
        final savedName = await _channel.invokeMethod<String>('saveFile', {
          'bytes': bytes,
          'suggestedName': suggestedName,
          'mimeType': mimeType,
        });
        return (savedName == null || savedName.isEmpty) ? null : savedName;
      } catch (_) {
        return null;
      }
    }
    if (Platform.isWindows) {
      final path = await pickSavePath(
        title: title,
        suggestedName: suggestedName,
        defaultExt: defaultExt,
        filters: filters,
      );
      if (path == null) return null;
      final file = File(path);
      final tmp = File(
        '${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.part',
      );
      try {
        await tmp.writeAsBytes(bytes, flush: true);
        await tmp.rename(file.path);
        return file.path;
      } catch (_) {
        if (tmp.existsSync()) await tmp.delete();
        rethrow;
      }
    }
    return null;
  }

  /// Launches the native Android Camera2 + ZXing QR scanner (Apache-2.0).
  /// Returns the decoded QR text, or `null` on cancellation / unsupported OS.
  static Future<String?> scanQrCode() async {
    if (kIsWeb || !Platform.isAndroid) return null;
    try {
      final raw = await _channel.invokeMethod<String>('scanQr');
      return (raw == null || raw.trim().isEmpty) ? null : raw.trim();
    } catch (_) {
      return null;
    }
  }

  static List<String> _filtersToMimeTypes(
    List<({String label, String pattern})> filters,
  ) {
    final joined = filters.map((f) => f.pattern.toLowerCase()).join(';');
    if (joined.contains('yaml') || joined.contains('yml')) {
      return const [
        'application/x-yaml',
        'text/yaml',
        'text/plain',
        'application/octet-stream',
      ];
    }
    if (joined.contains('wyj')) {
      return const ['application/octet-stream', '*/*'];
    }
    return const ['*/*'];
  }
}
