import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Platform-backed credential protection for subscription URLs and local secrets.
///
/// - **Windows**: OS DPAPI (`crypt32.dll` `CryptProtectData` /
///   `CryptUnprotectData`), scoped to the current Windows user account.
/// - **Android**: Android Keystore AES-256-GCM (`AndroidKeyStore`), hardware-
///   backed where the device provides TEE/StrongBox.
/// - **Tests / unsupported hosts**: explicit injectable [SecureCredentialStore]
///   so unit tests remain deterministic and never falsely claim OS protection.
abstract interface class SecureCredentialStore {
  bool get isHardwareOrOsProtected;
  String get backendLabel;
  Future<String?> protect(String plaintext);
  Future<String?> unprotect(String sealedValue);
}

/// Deterministic in-memory credential store for unit tests (never for prod).
class InMemoryCredentialStore implements SecureCredentialStore {
  static const String _prefix = 'mem1:';

  @override
  bool get isHardwareOrOsProtected => false;

  @override
  String get backendLabel => 'InMemory (test-only)';

  @override
  Future<String?> protect(String plaintext) async =>
      '$_prefix${base64Encode(utf8.encode(plaintext))}';

  @override
  Future<String?> unprotect(String sealedValue) async {
    if (!sealedValue.startsWith(_prefix)) return null;
    try {
      return utf8.decode(base64Decode(sealedValue.substring(_prefix.length)));
    } catch (_) {
      return null;
    }
  }
}

/// Production platform credential protector routing to Windows DPAPI or
/// Android Keystore AES-256-GCM.
class PlatformCredentialStore implements SecureCredentialStore {
  PlatformCredentialStore({
    this.channel = const MethodChannel('sub.thewyj.uk.meridian/platform_io'),
  });

  final MethodChannel channel;

  static const String dpapiPrefix = 'dpapi1:';
  static const String keystorePrefix = 'ak1:';

  @override
  bool get isHardwareOrOsProtected =>
      !kIsWeb && (Platform.isWindows || Platform.isAndroid);

  @override
  String get backendLabel {
    if (!kIsWeb && Platform.isWindows) return 'Windows DPAPI (CurrentUser)';
    if (!kIsWeb && Platform.isAndroid) return 'Android Keystore (AES-256-GCM)';
    return 'Unsupported';
  }

  /// Returns true when [value] already uses a sealed envelope prefix.
  static bool isSealed(String? value) =>
      value != null &&
      (value.startsWith(dpapiPrefix) || value.startsWith(keystorePrefix));

  @override
  Future<String?> protect(String plaintext) async {
    if (plaintext.isEmpty) return '';
    if (kIsWeb) return null;
    if (Platform.isWindows) {
      try {
        final sealed = _WindowsDpapi.protect(utf8.encode(plaintext));
        return sealed == null ? null : '$dpapiPrefix${base64Encode(sealed)}';
      } catch (_) {
        return null;
      }
    }
    if (Platform.isAndroid) {
      try {
        final b64 = await channel.invokeMethod<String>(
          'encryptSecret',
          {'plaintext': plaintext},
        );
        if (b64 == null || b64.isEmpty) return null;
        return '$keystorePrefix$b64';
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  @override
  Future<String?> unprotect(String sealedValue) async {
    if (sealedValue.isEmpty) return '';
    if (kIsWeb) return null;
    if (sealedValue.startsWith(dpapiPrefix) && Platform.isWindows) {
      try {
        final cipher = base64Decode(sealedValue.substring(dpapiPrefix.length));
        final plain = _WindowsDpapi.unprotect(cipher);
        return plain == null ? null : utf8.decode(plain);
      } catch (_) {
        return null;
      }
    }
    if (sealedValue.startsWith(keystorePrefix) && Platform.isAndroid) {
      try {
        return await channel.invokeMethod<String>(
          'decryptSecret',
          {'ciphertext': sealedValue.substring(keystorePrefix.length)},
        );
      } catch (_) {
        return null;
      }
    }
    return null;
  }
}

// =============================================================================
// Win32 DPAPI FFI (`crypt32.dll` + `kernel32.dll` LocalFree)
// =============================================================================

final class _DataBlob extends Struct {
  @Uint32()
  external int cbData;
  external Pointer<Uint8> pbData;
}

typedef _CryptProtectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptProtectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Utf16> szDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _CryptUnprotectDataNative = Int32 Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  Uint32 dwFlags,
  Pointer<_DataBlob> pDataOut,
);
typedef _CryptUnprotectDataDart = int Function(
  Pointer<_DataBlob> pDataIn,
  Pointer<Pointer<Utf16>> ppszDataDescr,
  Pointer<_DataBlob> pOptionalEntropy,
  Pointer<Void> pvReserved,
  Pointer<Void> pPromptStruct,
  int dwFlags,
  Pointer<_DataBlob> pDataOut,
);

typedef _LocalFreeNative = Pointer<Void> Function(Pointer<Void> hMem);
typedef _LocalFreeDart = Pointer<Void> Function(Pointer<Void> hMem);

abstract final class _WindowsDpapi {
  static const int _cryptProtectUiForbidden = 0x01;
  static const String _entropyTag = 'sub.thewyj.uk.meridian.dpapi.v1';
  static const String _legacyEntropyTag = 'uk.thewyj.proxy.prototype.dpapi.v1';

  static bool _loaded = false;
  static _CryptProtectDataDart? _protect;
  static _CryptUnprotectDataDart? _unprotect;
  static _LocalFreeDart? _localFree;

  static void _ensureLoaded() {
    if (_loaded) return;
    final crypt32 = DynamicLibrary.open('crypt32.dll');
    final kernel32 = DynamicLibrary.open('kernel32.dll');
    final protectFn = crypt32
        .lookupFunction<_CryptProtectDataNative, _CryptProtectDataDart>(
          'CryptProtectData',
        );
    final unprotectFn = crypt32
        .lookupFunction<_CryptUnprotectDataNative, _CryptUnprotectDataDart>(
          'CryptUnprotectData',
        );
    final localFreeFn = kernel32.lookupFunction<_LocalFreeNative, _LocalFreeDart>(
      'LocalFree',
    );
    _protect = protectFn;
    _unprotect = unprotectFn;
    _localFree = localFreeFn;
    _loaded = true;
  }

  static Uint8List? protect(List<int> plaintext) {
    if (!Platform.isWindows) return null;
    _ensureLoaded();
    final inBuf = calloc<Uint8>(plaintext.isEmpty ? 1 : plaintext.length);
    final entropyBytes = utf8.encode(_entropyTag);
    final entBuf = calloc<Uint8>(entropyBytes.length);
    final inBlob = calloc<_DataBlob>();
    final entBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    try {
      inBuf.asTypedList(plaintext.length).setAll(0, plaintext);
      entBuf.asTypedList(entropyBytes.length).setAll(0, entropyBytes);
      inBlob.ref
        ..cbData = plaintext.length
        ..pbData = inBuf;
      entBlob.ref
        ..cbData = entropyBytes.length
        ..pbData = entBuf;
      final ok = _protect!(
        inBlob,
        nullptr,
        entBlob,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0 || outBlob.ref.pbData == nullptr) return null;
      try {
        return Uint8List.fromList(
          outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
        );
      } finally {
        _localFree!(outBlob.ref.pbData.cast<Void>());
      }
    } finally {
      // Zero plaintext buffer before freeing.
      inBuf.asTypedList(plaintext.length).fillRange(0, plaintext.length, 0);
      calloc.free(inBuf);
      calloc.free(entBuf);
      calloc.free(inBlob);
      calloc.free(entBlob);
      calloc.free(outBlob);
    }
  }

  static Uint8List? unprotect(List<int> ciphertext) {
    if (!Platform.isWindows || ciphertext.isEmpty) return null;
    _ensureLoaded();
    return _unprotectWithEntropy(ciphertext, _entropyTag) ??
        _unprotectWithEntropy(ciphertext, _legacyEntropyTag);
  }

  static Uint8List? _unprotectWithEntropy(
    List<int> ciphertext,
    String entropyTag,
  ) {
    final inBuf = calloc<Uint8>(ciphertext.length);
    final entropyBytes = utf8.encode(entropyTag);
    final entBuf = calloc<Uint8>(entropyBytes.length);
    final inBlob = calloc<_DataBlob>();
    final entBlob = calloc<_DataBlob>();
    final outBlob = calloc<_DataBlob>();
    try {
      inBuf.asTypedList(ciphertext.length).setAll(0, ciphertext);
      entBuf.asTypedList(entropyBytes.length).setAll(0, entropyBytes);
      inBlob.ref
        ..cbData = ciphertext.length
        ..pbData = inBuf;
      entBlob.ref
        ..cbData = entropyBytes.length
        ..pbData = entBuf;
      final ok = _unprotect!(
        inBlob,
        nullptr,
        entBlob,
        nullptr,
        nullptr,
        _cryptProtectUiForbidden,
        outBlob,
      );
      if (ok == 0 || outBlob.ref.pbData == nullptr) return null;
      try {
        return Uint8List.fromList(
          outBlob.ref.pbData.asTypedList(outBlob.ref.cbData),
        );
      } finally {
        outBlob.ref.pbData
            .asTypedList(outBlob.ref.cbData)
            .fillRange(0, outBlob.ref.cbData, 0);
        _localFree!(outBlob.ref.pbData.cast<Void>());
      }
    } finally {
      calloc.free(inBuf);
      calloc.free(entBuf);
      calloc.free(inBlob);
      calloc.free(entBlob);
      calloc.free(outBlob);
    }
  }
}
