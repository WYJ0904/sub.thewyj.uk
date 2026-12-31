import '../core/log_redactor.dart' show ConfigRollbackStatus;
import '../core/profile_manager.dart';
import '../core/yaml_config_engine.dart' show sha256Hex;

/// View of one disk revision. Capture before the user starts editing or
/// confirming an operation, never just before committing a stale draft.
typedef ProfileDocument = ({String text, ConfigVersionToken version});

bool sameVersion(ConfigVersionToken a, ConfigVersionToken b) =>
    a.profileId == b.profileId &&
    a.profileRevision == b.profileRevision &&
    a.sourceSha256 == b.sourceSha256 &&
    a.overrideRevision == b.overrideRevision &&
    a.overrideSetSha256 == b.overrideSetSha256;

Future<ProfileDocument> readProfileDocument(
  ProfileManager pm,
  String id,
) async {
  final source = await pm.readProfileYaml(id, bypassCache: true);
  final token = await pm.captureConfigVersion(id);
  if (source.isEmpty ||
      token.profileId != id ||
      token.sourceSha256 != sha256Hex(source) ||
      token.overrideSetSha256.isEmpty) {
    throw StateError('无法核对配置来源，请重新读取。');
  }
  return (text: source, version: token);
}

Future<ConfigApplyDetailedResult> saveProtectedProfile(
  ProfileManager pm,
  ConfigVersionToken version,
  String yaml,
  String reason,
) {
  if (version.sourceSha256.isEmpty || version.overrideSetSha256.isEmpty) {
    throw StateError('缺少配置版本。');
  }
  return pm.saveProfileYamlDetailed(
    profileId: version.profileId,
    newYaml: yaml,
    reason: reason,
    applyToCore: false,
    expectedSourceRevision: version.profileRevision,
    expectedSourceSha256: version.sourceSha256,
    expectedOverrideRevision: version.overrideRevision,
    expectedOverrideSetSha256: version.overrideSetSha256,
    requireBackup: true,
  );
}

/// After a successful write, only adopt a token for the exact bytes we sent.
Future<ConfigVersionToken?> writtenVersion(
  ProfileManager pm,
  ConfigVersionToken previous,
  String yaml,
) async {
  final next = await pm.captureConfigVersion(previous.profileId);
  if (next.profileId != previous.profileId ||
      next.sourceSha256 != sha256Hex(yaml) ||
      next.overrideRevision != previous.overrideRevision ||
      next.overrideSetSha256 != previous.overrideSetSha256) {
    return null;
  }
  return next;
}

String configOutcome(ConfigApplyDetailedResult result) {
  if (result.conflictDetected ||
      result.applyStatus == ApplyStageStatus.blockedByConflict) {
    return '配置或覆写已变化，未覆盖。请重新读取并核对。';
  }
  if (result.applyStatus == ApplyStageStatus.blockedByBackup ||
      result.backupStatus == BackupStageStatus.failed ||
      result.backupStatus == BackupStageStatus.sourceMissing) {
    return result.backupStatus == BackupStageStatus.sourceMissing
        ? '原配置缺失，无法备份。已停止操作。'
        : '备份失败，已停止操作。';
  }
  if (result.applyStatus == ApplyStageStatus.coreNotRunning) {
    return '内核未启动，未应用配置。';
  }
  if (result.errorCode == 'config_write_failed') return '写入配置失败，请检查存储权限。';
  if (result.errorCode == 'candidate_read_failed') return '无法读取原配置，已阻止覆盖。';
  if (result.errorCode == 'profile_not_found') return '原配置已不存在。';
  if (result.success) {
    return result.applyStatus == ApplyStageStatus.succeeded
        ? '配置已应用。'
        : '已备份并保存，尚未应用。';
  }
  final rejected = result.validationStatus == ValidationStageStatus.failed;
  final reason =
      result.applyStatus == ApplyStageStatus.blockedByValidation &&
          result.rollbackStatus == ConfigRollbackStatus.notNeeded
      ? '配置校验失败，未应用。'
      : rejected
      ? '内核校验拒绝。'
      : '内核未能应用配置。';
  final outcome = switch (result.rollbackStatus) {
    ConfigRollbackStatus.succeeded => '已回滚到上一份配置。',
    ConfigRollbackStatus.failed =>
      result.isFirstApply ? '首次应用的候选清理失败，请检查配置。' : '回滚失败，请检查服务并从备份恢复。',
    ConfigRollbackStatus.notAttempted =>
      result.isFirstApply ? '首次应用，没有上一份配置可回滚。' : '未执行回滚。',
    ConfigRollbackStatus.notNeeded => '',
    ConfigRollbackStatus.unknown => '回滚状态尚未确认。',
  };
  return '$reason$outcome';
}

String restoreOutcome(BackupRestoreResult r) => switch (r.status) {
  BackupRestoreStatus.notFound ||
  BackupRestoreStatus.fileMissing => '备份文件不存在，未恢复。',
  BackupRestoreStatus.hashMismatch => '备份完整性校验失败，未恢复。',
  BackupRestoreStatus.validationFailed => '备份配置校验失败，未恢复。',
  BackupRestoreStatus.backupFailed => '当前配置备份失败，已阻止恢复。',
  BackupRestoreStatus.versionConflict => '配置或覆写已变化，请重新核对后恢复。',
  BackupRestoreStatus.rollbackFailed => '恢复失败，回滚也未完成，请检查配置。',
  BackupRestoreStatus.rollbackSucceeded => '恢复失败，已回滚到上一份配置。',
  BackupRestoreStatus.restored =>
    r.success && r.integrityVerified ? '已恢复备份，运行中的配置未自动切换。' : '未能确认备份完整性。',
  BackupRestoreStatus.applyFailed =>
    r.applyDetail == null ? '恢复失败，请检查文件。' : configOutcome(r.applyDetail!),
};
