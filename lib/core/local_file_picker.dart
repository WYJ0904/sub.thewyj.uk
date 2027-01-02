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

/// Detailed result returned by [LocalFilePicker.pickFileDetailed],
/// [LocalFilePicker.saveFileDetailed], and [LocalFilePicker.scanQrCodeDetailed]
/// so callers can distinguish user cancellation from real native I/O failures.
@immutable
class LocalFilePickResult {
  const LocalFilePickResult({
    this.path,
    this.cancelled = false,
    this.errorCode = '',
    this.errorMessage = '',
  });

  const LocalFilePickResult.cancelled()
      : path = null,
        cancelled = true,
        errorCode = '',
        errorMessage = '';

  const LocalFilePickResult.failure(this.errorMessage, {this.errorCode = 'error'})
      : path = null,
        cancelled = false;

  const LocalFilePickResult.ok(String value)
      : path = value,
        cancelled = false,
        errorCode = '',
        errorMessage = '';

  final String? path;
  final bool cancelled;
  final String errorCode;
  final String errorMessage;

  bool get isSuccess => path != null && path!.isNotEmpty;
  bool get hasError => !cancelled && errorMessage.isNotEmpty;
}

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

  static Future<LocalFilePickResult> pickFileDetailed({
    String title = '选择文件',
    List<({String label, String pattern})> filters = const [
      (label: 'YAML 配置 (*.yaml;*.yml)', pattern: '*.yaml;*.yml'),
      (label: '所有文件 (*.*)', pattern: '*.*'),
    ],
  }) async {
    if (kIsWeb) return const LocalFilePickResult.cancelled();
    if (Platform.isAndroid) {
      try {
        final mimeTypes = _filtersToMimeTypes(filters);
        final stagedPath = await _channel.invokeMethod<String>('pickFile', {
          'mimeTypes': mimeTypes,
          'title': title,
        });
        if (stagedPath == null || stagedPath.trim().isEmpty) {
          return const LocalFilePickResult.cancelled();
        }
        return LocalFilePickResult.ok(stagedPath.trim());
      } on PlatformException catch (e) {
        return LocalFilePickResult.failure(
          e.message ?? '读取所选文件失败（${e.code}）',
          errorCode: e.code,
        );
      } catch (e) {
        return LocalFilePickResult.failure('选择文件失败：$e');
      }
    }
    if (!Platform.isWindows) {
      return const LocalFilePickResult.failure(
        '当前平台不支持原生文件选择器',
        errorCode: 'unsupported_platform',
      );
    }
    final filterSpec = [
      for (final f in filters) ...[f.label, f.pattern],
      '',
    ].join('\u0000');

    try {
      final picked = await Isolate.run(() {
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
      return picked == null
          ? const LocalFilePickResult.cancelled()
          : LocalFilePickResult.ok(picked);
    } catch (e) {
      return LocalFilePickResult.failure('打开文件对话框失败：$e');
    }
  }

  static Future<String?> pickFile({
    String title = '选择文件',
    List<({String label, String pattern})> filters = const [
      (label: 'YAML 配置 (*.yaml;*.yml)', pattern: '*.yaml;*.yml'),
      (label: '所有文件 (*.*)', pattern: '*.*'),
    ],
    void Function(String error)? onError,
  }) async {
    final res = await pickFileDetailed(title: title, filters: filters);
    if (res.hasError) {
      onError?.call(res.errorMessage);
    }
    return res.path;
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

  static Future<LocalFilePickResult> saveFileDetailed({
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
    if (kIsWeb) return const LocalFilePickResult.cancelled();
    if (Platform.isAndroid) {
      try {
        final savedName = await _channel.invokeMethod<String>('saveFile', {
          'bytes': bytes,
          'suggestedName': suggestedName,
          'mimeType': mimeType,
        });
        if (savedName == null || savedName.isEmpty) {
          return const LocalFilePickResult.cancelled();
        }
        return LocalFilePickResult.ok(savedName);
      } on PlatformException catch (e) {
        return LocalFilePickResult.failure(
          e.message ?? '保存文件失败（${e.code}）',
          errorCode: e.code,
        );
      } catch (e) {
        return LocalFilePickResult.failure('保存文件失败：$e');
      }
    }
    if (Platform.isWindows) {
      try {
        final path = await pickSavePath(
          title: title,
          suggestedName: suggestedName,
          defaultExt: defaultExt,
          filters: filters,
        );
        if (path == null) return const LocalFilePickResult.cancelled();
        final file = File(path);
        final tmp = File(
          '${file.path}.${pid}_${DateTime.now().microsecondsSinceEpoch}.part',
        );
        try {
          await tmp.writeAsBytes(bytes, flush: true);
          await tmp.rename(file.path);
          return LocalFilePickResult.ok(file.path);
        } catch (e) {
          if (tmp.existsSync()) await tmp.delete();
          return LocalFilePickResult.failure('写入文件失败：$e');
        }
      } catch (e) {
        return LocalFilePickResult.failure('打开保存对话框失败：$e');
      }
    }
    return const LocalFilePickResult.failure(
      '当前平台不支持原生保存对话框',
      errorCode: 'unsupported_platform',
    );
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
    void Function(String error)? onError,
  }) async {
    final res = await saveFileDetailed(
      bytes: bytes,
      suggestedName: suggestedName,
      title: title,
      mimeType: mimeType,
      defaultExt: defaultExt,
      filters: filters,
    );
    if (res.hasError) {
      onError?.call(res.errorMessage);
    }
    return res.path;
  }

  /// Launches the native Android Camera2 + ZXing QR scanner (Apache-2.0).
  static Future<LocalFilePickResult> scanQrCodeDetailed() async {
    if (kIsWeb || !Platform.isAndroid) {
      return const LocalFilePickResult.failure(
        '仅 Android 支持原生扫码',
        errorCode: 'unsupported_platform',
      );
    }
    try {
      final raw = await _channel.invokeMethod<String>('scanQr');
      if (raw == null || raw.trim().isEmpty) {
        return const LocalFilePickResult.cancelled();
      }
      return LocalFilePickResult.ok(raw.trim());
    } on PlatformException catch (e) {
      return LocalFilePickResult.failure(
        e.message ?? '扫码失败（${e.code}）',
        errorCode: e.code,
      );
    } catch (e) {
      return LocalFilePickResult.failure('扫码失败：$e');
    }
  }

  /// Launches the native Android Camera2 + ZXing QR scanner (Apache-2.0).
  /// Returns the decoded QR text, or `null` on cancellation / unsupported OS.
  static Future<String?> scanQrCode({
    void Function(String error)? onError,
  }) async {
    if (kIsWeb || !Platform.isAndroid) return null;
    final res = await scanQrCodeDetailed();
    if (res.hasError) {
      onError?.call(res.errorMessage);
    }
    return res.path;
  }

  /// Deletes a temporary staged import file on Android (no-op elsewhere).
  static Future<bool> deleteStagedFile(String path) async {
    if (kIsWeb || !Platform.isAndroid || path.trim().isEmpty) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'deleteStagedFile',
        {'path': path},
      );
      return ok == true;
    } catch (_) {
      return false;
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
