import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

/// Pure-Dart offline Ed25519 release-manifest signing and verification CLI for Meridian.
///
/// Usage:
/// - `dart run tool/release_manifest_tool.dart keygen --out-dir <private_dir> --key-id <id>`
/// - `dart run tool/release_manifest_tool.dart sign --manifest <manifest.json> --private-key <key.json> --out <manifest.sig.json>`
/// - `dart run tool/release_manifest_tool.dart verify --manifest <manifest.json> --sig <manifest.sig.json> --public-key <pubkey_b64> --key-id <id>`
Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('Expected subcommand: keygen | sign | verify');
    exitCode = 2;
    return;
  }
  final algo = Ed25519();
  final cmd = args.first;
  final opts = _parseArgs(args.sublist(1));

  switch (cmd) {
    case 'keygen':
      final outDir = opts['out-dir'];
      final keyId = opts['key-id'];
      if (outDir == null || keyId == null || keyId.isEmpty) {
        stderr.writeln('keygen requires --out-dir and --key-id');
        exitCode = 2;
        return;
      }
      final dir = Directory(outDir)..createSync(recursive: true);
      final kp = await algo.newKeyPair();
      final seed = await kp.extractPrivateKeyBytes();
      final pub = await kp.extractPublicKey();
      final privFile = File('${dir.path}${Platform.pathSeparator}$keyId.private.json');
      final pubFile = File('${dir.path}${Platform.pathSeparator}$keyId.public.json');
      if (privFile.existsSync() || pubFile.existsSync()) {
        stderr.writeln(
          'FAIL: key files for "$keyId" already exist in ${dir.path}; refusing to overwrite.',
        );
        exitCode = 1;
        return;
      }
      privFile.createSync(exclusive: true);
      pubFile.createSync(exclusive: true);
      await privFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'algorithm': 'ed25519',
          'keyId': keyId,
          'privateSeedBase64': base64Encode(seed),
          'publicKeyBase64': base64Encode(pub.bytes),
        }),
        flush: true,
      );
      await pubFile.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'algorithm': 'ed25519',
          'keyId': keyId,
          'publicKeyBase64': base64Encode(pub.bytes),
        }),
        flush: true,
      );
      stdout.writeln('Generated Ed25519 keypair (KEEP PRIVATE KEY OFFLINE):');
      stdout.writeln('  private: ${privFile.path}');
      stdout.writeln('  public : ${pubFile.path}');
      return;

    case 'sign':
      final manifestPath = opts['manifest'];
      final keyPath = opts['private-key'];
      final outPath = opts['out'];
      if (manifestPath == null || keyPath == null || outPath == null) {
        stderr.writeln('sign requires --manifest, --private-key, and --out');
        exitCode = 2;
        return;
      }
      final rawManifest = await File(manifestPath).readAsBytes();
      final manifestJson = jsonDecode(utf8.decode(rawManifest));
      if (manifestJson is! Map<String, dynamic> ||
          manifestJson['schemaVersion'] != 1 ||
          manifestJson['product'] != 'Meridian' ||
          manifestJson['channel'] != 'stable' ||
          manifestJson['assets'] is! List) {
        stderr.writeln('Invalid manifest schema');
        exitCode = 1;
        return;
      }
      final keyJson = jsonDecode(await File(keyPath).readAsString()) as Map<String, dynamic>;
      final keyId = keyJson['keyId'] as String;
      final seed = base64Decode(keyJson['privateSeedBase64'] as String);
      final kp = await algo.newKeyPairFromSeed(seed);
      final sig = await algo.sign(
        _canonicalBytes(manifestJson),
        keyPair: kp,
      );
      final envelope = {
        'algorithm': 'ed25519',
        'keyId': keyId,
        'signatureBase64': base64Encode(sig.bytes),
        'manifestSha256': sha256.convert(rawManifest).toString().toLowerCase(),
      };
      await File(outPath).writeAsString(
        const JsonEncoder.withIndent('  ').convert(envelope),
        flush: true,
      );
      stdout.writeln('Signed manifest -> $outPath (keyId=$keyId)');
      return;

    case 'verify':
      final manifestPath = opts['manifest'];
      final sigPath = opts['sig'];
      final pubB64 = opts['public-key'];
      final expectedKeyId = opts['key-id'];
      if (manifestPath == null || sigPath == null || pubB64 == null || expectedKeyId == null) {
        stderr.writeln('verify requires --manifest, --sig, --public-key, and --key-id');
        exitCode = 2;
        return;
      }
      final rawManifest = await File(manifestPath).readAsBytes();
      final manifestJson = jsonDecode(utf8.decode(rawManifest));
      final env = jsonDecode(await File(sigPath).readAsString());
      if (manifestJson is! Map<String, dynamic> ||
          env is! Map<String, dynamic> ||
          env['algorithm'] != 'ed25519' ||
          env['keyId'] != expectedKeyId) {
        stderr.writeln('FAIL: invalid manifest/signature envelope or keyId mismatch');
        exitCode = 1;
        return;
      }
      final declaredDigest =
          (env['manifestSha256'] as String?)?.trim().toLowerCase() ?? '';
      final actualDigest = sha256.convert(rawManifest).toString().toLowerCase();
      if (declaredDigest.isEmpty || declaredDigest != actualDigest) {
        stderr.writeln('FAIL: missing or mismatched manifestSha256');
        exitCode = 1;
        return;
      }
      final pubKey = SimplePublicKey(base64Decode(pubB64), type: KeyPairType.ed25519);
      final ok = await algo.verify(
        _canonicalBytes(manifestJson),
        signature: Signature(base64Decode(env['signatureBase64'] as String), publicKey: pubKey),
      );
      if (!ok) {
        stderr.writeln('FAIL: Ed25519 signature invalid');
        exitCode = 1;
        return;
      }
      stdout.writeln('OK: verified manifest ${manifestJson['tag']} (keyId=$expectedKeyId)');
      return;

    default:
      stderr.writeln('Unknown subcommand: $cmd');
      exitCode = 2;
  }
}

List<int> _canonicalBytes(Map<String, dynamic> json) =>
    utf8.encode(jsonEncode(_canonicalizeJsonValue(json)));

dynamic _canonicalizeJsonValue(dynamic value) {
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

Map<String, String> _parseArgs(List<String> args) {
  final out = <String, String>{};
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    if (a.startsWith('--') && i + 1 < args.length) {
      out[a.substring(2)] = args[++i];
    }
  }
  return out;
}
