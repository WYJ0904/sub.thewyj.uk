import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Lifecycle state of the in-app updater backend.
enum AppUpdateStatus {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  verifying,
  permissionRequired,
  readyToInstall,
  installing,
  cancelled,
  failed,
}

/// Machine-readable error codes emitted by [AppUpdateService].
enum AppUpdateErrorCode {
  none,
  networkError,
  rateLimited,
  invalidResponse,
  manifestMissing,
  manifestSignatureInvalid,
  manifestUntrustedKey,
  manifestVersionMismatch,
  downgradeRejected,
  archMismatch,
  assetNotFound,
  untrustedOrigin,
  sizeMismatch,
  hashMismatch,
  apkPackageMismatch,
  apkVersionRejected,
  apkSignatureMismatch,
  apkAbiMismatch,
  permissionDenied,
  installLaunchFailed,
  takeoverReleaseFailed,
  cancelled,
  portableManualRequired,
  unsupportedPlatform,
}

/// Parsed semantic version + optional build number (`major.minor.patch+build`).
@immutable
class SemanticAppVersion implements Comparable<SemanticAppVersion> {
  const SemanticAppVersion({
    required this.major,
    required this.minor,
    required this.patch,
    this.buildNumber = 0,
  });

  final int major;
  final int minor;
  final int patch;
  final int buildNumber;

  /// Parses `v1.0.1+20001`, `1.0.1`, etc. Rejects prerelease tags (`-alpha`)
  /// because the updater only accepts formal releases.
  static SemanticAppVersion? tryParseFormal(String raw, {int? buildOverride}) {
    var text = raw.trim();
    if (text.isEmpty) return null;
    if (text.startsWith('v') || text.startsWith('V')) {
      text = text.substring(1);
    }
    var build = buildOverride ?? 0;
    final plusIdx = text.indexOf('+');
    if (plusIdx >= 0) {
      final buildText = text.substring(plusIdx + 1).trim();
      final parsedBuild = int.tryParse(buildText);
      if (parsedBuild == null || parsedBuild < 0) return null;
      if (buildOverride == null) build = parsedBuild;
      text = text.substring(0, plusIdx).trim();
    }
    // Reject prerelease suffixes such as 1.0.2-beta.1
    if (text.contains('-')) return null;
    final parts = text.split('.');
    if (parts.length != 3) return null;
    final maj = int.tryParse(parts[0]);
    final min = int.tryParse(parts[1]);
    final pat = int.tryParse(parts[2]);
    if (maj == null || min == null || pat == null) return null;
    if (maj < 0 || min < 0 || pat < 0) return null;
    return SemanticAppVersion(
      major: maj,
      minor: min,
      patch: pat,
      buildNumber: build,
    );
  }

  String get displayVersion =>
      buildNumber > 0 ? '$major.$minor.$patch+$buildNumber' : '$major.$minor.$patch';

  String get tagName => 'v$major.$minor.$patch';

  @override
  int compareTo(SemanticAppVersion other) {
    final cMaj = major.compareTo(other.major);
    if (cMaj != 0) return cMaj;
    final cMin = minor.compareTo(other.minor);
    if (cMin != 0) return cMin;
    final cPat = patch.compareTo(other.patch);
    if (cPat != 0) return cPat;
    // Only compare build numbers when both sides carry one.
    if (buildNumber > 0 && other.buildNumber > 0) {
      return buildNumber.compareTo(other.buildNumber);
    }
    return 0;
  }

  bool isStrictlyNewerThan(SemanticAppVersion current) => compareTo(current) > 0;

  Map<String, dynamic> toJson() => {
    'major': major,
    'minor': minor,
    'patch': patch,
    'buildNumber': buildNumber,
    'displayVersion': displayVersion,
  };

  @override
  String toString() => displayVersion;

  @override
  bool operator ==(Object other) =>
      other is SemanticAppVersion &&
      major == other.major &&
      minor == other.minor &&
      patch == other.patch &&
      buildNumber == other.buildNumber;

  @override
  int get hashCode => Object.hash(major, minor, patch, buildNumber);
}

/// Embedded Ed25519 public key descriptor used to authenticate signed release
/// manifests independently of Windows Authenticode signing.
@immutable
class TrustedReleaseKey {
  const TrustedReleaseKey({
    required this.keyId,
    required this.publicKeyBase64,
    this.label = '',
  });

  final String keyId;
  final String publicKeyBase64;
  final String label;
}

/// Static configuration for [AppUpdateService].
@immutable
class AppUpdateConfig {
  const AppUpdateConfig({
    this.repoOwner = 'WYJ0904',
    this.repoName = 'sub.thewyj.uk',
    this.manifestAssetName = 'meridian-release-manifest.json',
    this.manifestSignatureAssetName = 'meridian-release-manifest.sig.json',
    this.trustedKeys = defaultTrustedKeys,
    this.allowedHosts = defaultAllowedHosts,
    this.maxDownloadBytes = 500 * 1024 * 1024,
    this.maxManifestBytes = 512 * 1024,
    this.requestTimeout = const Duration(seconds: 20),
    this.downloadTimeout = const Duration(minutes: 10),
  });

  final String repoOwner;
  final String repoName;
  final String manifestAssetName;
  final String manifestSignatureAssetName;
  final List<TrustedReleaseKey> trustedKeys;
  final Set<String> allowedHosts;
  final int maxDownloadBytes;
  final int maxManifestBytes;
  final Duration requestTimeout;
  final Duration downloadTimeout;

  /// Production Ed25519 trust ring for signed release manifests.
  ///
  /// Only public keys are embedded here; corresponding private keys remain
  /// offline under the release owner's private directory.
  static const List<TrustedReleaseKey> defaultTrustedKeys = [
    TrustedReleaseKey(
      keyId: 'meridian-2026-12',
      publicKeyBase64: '57cS75oJ6dM0rpXAcoR15KITsLVJ3DbCdzWVBl9HiiY=',
      label: 'Meridian Official Release Key (2026-12)',
    ),
  ];

  static const Set<String> defaultAllowedHosts = {
    'api.github.com',
    'github.com',
    'objects.githubusercontent.com',
    'github-releases.githubusercontent.com',
    'release-assets.githubusercontent.com',
  };

  Uri get latestReleaseApiUri => Uri.https(
    'api.github.com',
    '/repos/$repoOwner/$repoName/releases/latest',
  );

  bool isAllowedUri(Uri uri) {
    if (uri.scheme.toLowerCase() != 'https') return false;
    if (uri.userInfo.isNotEmpty) return false;
    if (uri.hasPort && uri.port != 443) return false;
    final host = uri.host.toLowerCase();
    return allowedHosts.contains(host);
  }
}

/// One downloadable release artifact declared in a signed release manifest.
@immutable
class ReleaseManifestAsset {
  const ReleaseManifestAsset({
    required this.name,
    required this.platform,
    required this.arch,
    required this.variant,
    required this.size,
    required this.sha256,
    required this.downloadUrl,
    this.packageName = '',
    this.versionCode,
    this.minAndroidSdk,
    this.signingCertSha256 = '',
  });

  final String name;
  final String platform; // 'windows' | 'android'
  final String arch; // 'x64' | 'arm64-v8a' | 'x86_64'
  final String variant; // 'installer' | 'portable' | 'apk'
  final int size;
  final String sha256; // lowercase 64-char hex
  final String downloadUrl;
  final String packageName;
  final int? versionCode;
  final int? minAndroidSdk;
  final String signingCertSha256; // lowercase 64-char hex (Android)

  static final RegExp _safeFileNamePattern = RegExp(r'^[A-Za-z0-9._-]{1,128}$');

  bool get isSafeFileName {
    if (!_safeFileNamePattern.hasMatch(name)) return false;
    if (name.startsWith('.') || name.contains('..')) return false;
    final lower = name.toLowerCase();
    return switch (variant) {
      'installer' => lower.endsWith('.exe'),
      'portable' => lower.endsWith('.zip'),
      'apk' => lower.endsWith('.apk'),
      _ => false,
    };
  }

  Map<String, dynamic> toJson() => {
    'name': name,
    'platform': platform,
    'arch': arch,
    'variant': variant,
    'size': size,
    'sha256': sha256.toLowerCase(),
    'downloadUrl': downloadUrl,
    if (packageName.isNotEmpty) 'packageName': packageName,
    if (versionCode != null) 'versionCode': versionCode,
    if (minAndroidSdk != null) 'minAndroidSdk': minAndroidSdk,
    if (signingCertSha256.isNotEmpty)
      'signingCertSha256': signingCertSha256.toLowerCase(),
  };

  static ReleaseManifestAsset? fromJson(Map<String, dynamic> json) {
    final name = (json['name'] as String?)?.trim() ?? '';
    final platform = (json['platform'] as String?)?.trim().toLowerCase() ?? '';
    final arch = (json['arch'] as String?)?.trim().toLowerCase() ?? '';
    final variant = (json['variant'] as String?)?.trim().toLowerCase() ?? '';
    final size = (json['size'] as num?)?.toInt() ?? -1;
    final sha = (json['sha256'] as String?)?.trim().toLowerCase() ?? '';
    final url = (json['downloadUrl'] as String?)?.trim() ?? '';
    if (name.isEmpty ||
        platform.isEmpty ||
        arch.isEmpty ||
        variant.isEmpty ||
        size <= 0 ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha) ||
        url.isEmpty) {
      return null;
    }
    return ReleaseManifestAsset(
      name: name,
      platform: platform,
      arch: arch,
      variant: variant,
      size: size,
      sha256: sha,
      downloadUrl: url,
      packageName: (json['packageName'] as String?)?.trim() ?? '',
      versionCode: (json['versionCode'] as num?)?.toInt(),
      minAndroidSdk: (json['minAndroidSdk'] as num?)?.toInt(),
      signingCertSha256:
          (json['signingCertSha256'] as String?)?.trim().toLowerCase() ?? '',
    );
  }
}

/// Signed release manifest (`meridian-release-manifest.json`).
@immutable
class SignedReleaseManifest {
  const SignedReleaseManifest({
    required this.schemaVersion,
    required this.product,
    required this.channel,
    required this.tag,
    required this.version,
    required this.buildNumber,
    required this.publishedAt,
    required this.assets,
    this.notes = '',
  });

  static const int currentSchemaVersion = 1;

  final int schemaVersion;
  final String product;
  final String channel;
  final String tag;
  final String version;
  final int buildNumber;
  final String publishedAt;
  final String notes;
  final List<ReleaseManifestAsset> assets;

  SemanticAppVersion? get parsedVersion =>
      SemanticAppVersion.tryParseFormal(version, buildOverride: buildNumber);

  Map<String, dynamic> toJson() => {
    'schemaVersion': schemaVersion,
    'product': product,
    'channel': channel,
    'tag': tag,
    'version': version,
    'buildNumber': buildNumber,
    'publishedAt': publishedAt,
    'notes': notes,
    'assets': [for (final a in assets) a.toJson()],
  };

  /// Deterministic canonical JSON UTF-8 bytes used for Ed25519 signing and
  /// verification.
  List<int> canonicalBytesForSigning() =>
      utf8.encode(jsonEncode(_canonicalizeJsonValue(toJson())));

  static dynamic _canonicalizeJsonValue(dynamic value) {
    if (value is Map) {
      final sorted = SplayTreeMap<String, dynamic>();
      for (final entry in value.entries) {
        sorted[entry.key.toString()] = _canonicalizeJsonValue(entry.value);
      }
      return sorted;
    }
    if (value is List) {
      return [for (final item in value) _canonicalizeJsonValue(item)];
    }
    return value;
  }

  static SignedReleaseManifest? fromJson(Map<String, dynamic> json) {
    final schemaVersion = (json['schemaVersion'] as num?)?.toInt() ?? 0;
    final product = (json['product'] as String?)?.trim() ?? '';
    final channel = (json['channel'] as String?)?.trim().toLowerCase() ?? '';
    final tag = (json['tag'] as String?)?.trim() ?? '';
    final version = (json['version'] as String?)?.trim() ?? '';
    final buildNumber = (json['buildNumber'] as num?)?.toInt() ?? 0;
    final publishedAt = (json['publishedAt'] as String?)?.trim() ?? '';
    final notes = (json['notes'] as String?) ?? '';
    final rawAssets = json['assets'];
    if (schemaVersion != currentSchemaVersion ||
        product.isEmpty ||
        channel.isEmpty ||
        tag.isEmpty ||
        version.isEmpty ||
        buildNumber < 0 ||
        rawAssets is! List) {
      return null;
    }
    final assets = <ReleaseManifestAsset>[];
    for (final item in rawAssets) {
      if (item is! Map) return null;
      final parsed = ReleaseManifestAsset.fromJson(
        Map<String, dynamic>.from(item),
      );
      if (parsed == null) return null;
      assets.add(parsed);
    }
    return SignedReleaseManifest(
      schemaVersion: schemaVersion,
      product: product,
      channel: channel,
      tag: tag,
      version: version,
      buildNumber: buildNumber,
      publishedAt: publishedAt,
      notes: notes,
      assets: assets,
    );
  }
}

/// Detached Ed25519 signature envelope (`meridian-release-manifest.sig.json`).
@immutable
class ReleaseManifestSignatureEnvelope {
  const ReleaseManifestSignatureEnvelope({
    required this.algorithm,
    required this.keyId,
    required this.signatureBase64,
    this.manifestSha256 = '',
  });

  final String algorithm; // 'ed25519'
  final String keyId;
  final String signatureBase64;
  final String manifestSha256;

  Map<String, dynamic> toJson() => {
    'algorithm': algorithm,
    'keyId': keyId,
    'signatureBase64': signatureBase64,
    if (manifestSha256.isNotEmpty)
      'manifestSha256': manifestSha256.toLowerCase(),
  };

  static ReleaseManifestSignatureEnvelope? fromJson(Map<String, dynamic> json) {
    final algorithm = (json['algorithm'] as String?)?.trim().toLowerCase() ?? '';
    final keyId = (json['keyId'] as String?)?.trim() ?? '';
    final sig = (json['signatureBase64'] as String?)?.trim() ?? '';
    final digest = (json['manifestSha256'] as String?)?.trim().toLowerCase() ?? '';
    if (algorithm != 'ed25519' || keyId.isEmpty || sig.isEmpty) return null;
    return ReleaseManifestSignatureEnvelope(
      algorithm: algorithm,
      keyId: keyId,
      signatureBase64: sig,
      manifestSha256: digest,
    );
  }
}

/// Live download progress reported to UI layers.
@immutable
class AppUpdateProgress {
  const AppUpdateProgress({
    this.receivedBytes = 0,
    this.totalBytes = 0,
    this.bytesPerSecond = 0,
  });

  final int receivedBytes;
  final int totalBytes;
  final double bytesPerSecond;

  double get fraction =>
      totalBytes > 0 ? (receivedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;

  Map<String, dynamic> toJson() => {
    'receivedBytes': receivedBytes,
    'totalBytes': totalBytes,
    'fraction': fraction,
    'bytesPerSecond': bytesPerSecond,
  };
}

/// Observable immutable state snapshot exposed by [AppUpdateService].
@immutable
class AppUpdateState {
  const AppUpdateState({
    required this.status,
    required this.currentVersion,
    required this.platform,
    required this.arch,
    required this.variant,
    this.latestVersion,
    this.releaseTag = '',
    this.releaseNotes = '',
    this.publishedAt = '',
    this.selectedAsset,
    this.downloadedFilePath = '',
    this.manifestVerified = false,
    this.manifestKeyId = '',
    this.progress = const AppUpdateProgress(),
    this.errorCode = AppUpdateErrorCode.none,
    this.errorMessage = '',
    this.recoveryHint = '',
    this.checkedAt,
    this.takeoverReleasedBeforeInstall = false,
  });

  final AppUpdateStatus status;
  final SemanticAppVersion currentVersion;
  final String platform;
  final String arch;
  final String variant;
  final SemanticAppVersion? latestVersion;
  final String releaseTag;
  final String releaseNotes;
  final String publishedAt;
  final ReleaseManifestAsset? selectedAsset;
  final String downloadedFilePath;
  final bool manifestVerified;
  final String manifestKeyId;
  final AppUpdateProgress progress;
  final AppUpdateErrorCode errorCode;
  final String errorMessage;
  final String recoveryHint;
  final DateTime? checkedAt;
  final bool takeoverReleasedBeforeInstall;

  bool get hasUpdate =>
      latestVersion != null && latestVersion!.isStrictlyNewerThan(currentVersion);
  bool get isChecking => status == AppUpdateStatus.checking;
  bool get isDownloading => status == AppUpdateStatus.downloading;
  bool get canCancel =>
      status == AppUpdateStatus.downloading || status == AppUpdateStatus.checking;
  bool get canInstall =>
      (status == AppUpdateStatus.readyToInstall ||
          status == AppUpdateStatus.permissionRequired) &&
      manifestVerified &&
      downloadedFilePath.isNotEmpty;
  bool get canRetry =>
      status == AppUpdateStatus.failed || status == AppUpdateStatus.cancelled;

  AppUpdateState copyWith({
    AppUpdateStatus? status,
    SemanticAppVersion? currentVersion,
    String? platform,
    String? arch,
    String? variant,
    SemanticAppVersion? latestVersion,
    bool clearLatestVersion = false,
    String? releaseTag,
    String? releaseNotes,
    String? publishedAt,
    ReleaseManifestAsset? selectedAsset,
    bool clearSelectedAsset = false,
    String? downloadedFilePath,
    bool? manifestVerified,
    String? manifestKeyId,
    AppUpdateProgress? progress,
    AppUpdateErrorCode? errorCode,
    String? errorMessage,
    String? recoveryHint,
    DateTime? checkedAt,
    bool? takeoverReleasedBeforeInstall,
  }) {
    return AppUpdateState(
      status: status ?? this.status,
      currentVersion: currentVersion ?? this.currentVersion,
      platform: platform ?? this.platform,
      arch: arch ?? this.arch,
      variant: variant ?? this.variant,
      latestVersion:
          clearLatestVersion ? null : (latestVersion ?? this.latestVersion),
      releaseTag: releaseTag ?? this.releaseTag,
      releaseNotes: releaseNotes ?? this.releaseNotes,
      publishedAt: publishedAt ?? this.publishedAt,
      selectedAsset:
          clearSelectedAsset ? null : (selectedAsset ?? this.selectedAsset),
      downloadedFilePath: downloadedFilePath ?? this.downloadedFilePath,
      manifestVerified: manifestVerified ?? this.manifestVerified,
      manifestKeyId: manifestKeyId ?? this.manifestKeyId,
      progress: progress ?? this.progress,
      errorCode: errorCode ?? this.errorCode,
      errorMessage: errorMessage ?? this.errorMessage,
      recoveryHint: recoveryHint ?? this.recoveryHint,
      checkedAt: checkedAt ?? this.checkedAt,
      takeoverReleasedBeforeInstall:
          takeoverReleasedBeforeInstall ?? this.takeoverReleasedBeforeInstall,
    );
  }

  Map<String, dynamic> toJson() => {
    'contractVersion': 1,
    'status': status.name,
    'currentVersion': currentVersion.toJson(),
    'platform': platform,
    'arch': arch,
    'variant': variant,
    if (latestVersion != null) 'latestVersion': latestVersion!.toJson(),
    'hasUpdate': hasUpdate,
    'releaseTag': releaseTag,
    'releaseNotes': releaseNotes,
    'publishedAt': publishedAt,
    if (selectedAsset != null) 'selectedAsset': selectedAsset!.toJson(),
    'downloadedFilePath': downloadedFilePath,
    'manifestVerified': manifestVerified,
    'manifestKeyId': manifestKeyId,
    'progress': progress.toJson(),
    'errorCode': errorCode.name,
    'errorMessage': errorMessage,
    'recoveryHint': recoveryHint,
    if (checkedAt != null) 'checkedAt': checkedAt!.toUtc().toIso8601String(),
    'takeoverReleasedBeforeInstall': takeoverReleasedBeforeInstall,
    'isChecking': isChecking,
    'isDownloading': isDownloading,
    'canCancel': canCancel,
    'canInstall': canInstall,
    'canRetry': canRetry,
  };
}
