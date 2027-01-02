import 'package:flutter/foundation.dart';

import 'app_update_models.dart';
import 'backend_state.dart';
import 'log_redactor.dart';
import 'mihomo_models.dart';
import 'subscription_models.dart';

/// Actionable button kind shown directly inside Simple Mode Smart Diagnostics.
enum SimpleDiagnosticAction {
  reconnect('重新连接'),
  pickNode('选择其他节点'),
  openSubscriptions('查看订阅'),
  openNetwork('前往网络设置'),
  restoreRecommended('恢复推荐网络设置'),
  retryUpdate('重试检查更新'),
  none('');

  const SimpleDiagnosticAction(this.label);
  final String label;
}

/// Structured, plain-language finding for Simple Mode Smart Diagnostics.
/// Grounded strictly in real local state and redacted logs — never fabricated.
@immutable
class SimpleDiagnosticItem {
  const SimpleDiagnosticItem({
    required this.id,
    required this.severity,
    required this.title,
    required this.cause,
    required this.recommendation,
    required this.primaryAction,
    this.technicalDetail = '',
    this.lastSeen,
    this.causeConfirmed = true,
  });

  final String id;
  final DiagnosticSeverity severity;
  final String title;
  final String cause;
  final String recommendation;
  final SimpleDiagnosticAction primaryAction;
  final String technicalDetail;
  final DateTime? lastSeen;

  /// When false, the UI explicitly labels the cause as unconfirmed
  /// (`暂未确定原因`) instead of guessing.
  final bool causeConfirmed;
}

/// Evaluates all 13 required local diagnostic conditions from real runtime
/// state, subscription metadata, updater state, and redacted logs.
class SimpleDiagnosticsEvaluator {
  const SimpleDiagnosticsEvaluator._();

  static List<SimpleDiagnosticItem> evaluate({
    required BackendStateSnapshot snapshot,
    required List<DiagnosticFinding> baseFindings,
    required Iterable<CoreLogEntry> logs,
    required bool isAndroid,
    bool profilesLoadFailed = false,
    List<SubscriptionProfile> profiles = const [],
    AppUpdateState? updateState,
    String activeCoreError = '',
    String androidVpnError = '',
    bool hasProxyConflict = false,
    String proxyConflictDetail = '',
  }) {
    final items = <SimpleDiagnosticItem>[];
    final seenIds = <String>{};
    final now = DateTime.now();

    void addItem(SimpleDiagnosticItem item) {
      if (seenIds.add(item.id)) items.add(item);
    }

    final lowerLogs = logs
        .map((e) => LogRedactor.redact(e.message).toLowerCase())
        .toList(growable: false);
    final lowerCoreErr = LogRedactor.redact(activeCoreError).toLowerCase();
    final lowerVpnErr = LogRedactor.redact(androidVpnError).toLowerCase();

    bool logsMatch(bool Function(String line) pred) => lowerLogs.any(pred);

    // 1. 当前设备无网络连接
    final isOffline =
        snapshot.exit.verificationState == 'offline' ||
        logsMatch(
          (l) =>
              l.contains('network is unreachable') ||
              l.contains('no internet') ||
              l.contains('设备离线') ||
              l.contains('无网络连接'),
        );
    if (isOffline) {
      addItem(
        SimpleDiagnosticItem(
          id: 'device_offline',
          severity: DiagnosticSeverity.critical,
          title: '当前设备无网络连接',
          cause: '系统检测不到可用的 Wi-Fi 或有线/移动网络',
          recommendation: '请先确认设备已连接正常网络，再重新连接。',
          primaryAction: SimpleDiagnosticAction.reconnect,
          technicalDetail: 'exit.verificationState=${snapshot.exit.verificationState}',
          lastSeen: now,
        ),
      );
    }

    // 13. 订阅索引读取失败（优先提示写保护状态）
    if (profilesLoadFailed) {
      addItem(
        SimpleDiagnosticItem(
          id: 'profiles_index_load_failed',
          severity: DiagnosticSeverity.critical,
          title: '订阅索引读取失败',
          cause: '本机订阅清单文件无法正常读取，已开启写保护避免覆盖原数据',
          recommendation: '前往订阅页尝试重新读取索引，或从备份恢复。',
          primaryAction: SimpleDiagnosticAction.openSubscriptions,
          technicalDetail: 'profilesLoadFailed=true',
          lastSeen: now,
        ),
      );
    }

    // 2. 订阅下载失败
    final failedRemoteSubs = profiles
        .where((p) => p.isRemote && !p.lastUpdateSucceeded)
        .toList(growable: false);
    if (failedRemoteSubs.isNotEmpty) {
      final first = failedRemoteSubs.first;
      addItem(
        SimpleDiagnosticItem(
          id: 'subscription_download_failed',
          severity: DiagnosticSeverity.warning,
          title: '订阅下载失败',
          cause: failedRemoteSubs.length == 1
              ? '远程订阅暂时无法获取最新内容'
              : '有 ${failedRemoteSubs.length} 个远程订阅暂时无法更新',
          recommendation: '确认订阅链接有效且网络正常后，前往订阅页重试更新。',
          primaryAction: SimpleDiagnosticAction.openSubscriptions,
          technicalDetail: LogRedactor.redact(first.lastError),
          lastSeen: first.lastAttemptAt ?? now,
        ),
      );
    } else if (logsMatch(
      (l) =>
          (l.contains('订阅') || l.contains('subscription')) &&
          (l.contains('下载失败') ||
              l.contains('更新失败') ||
              l.contains('http ') ||
              l.contains('timeout')),
    )) {
      addItem(
        SimpleDiagnosticItem(
          id: 'subscription_download_failed',
          severity: DiagnosticSeverity.warning,
          title: '订阅下载失败',
          cause: '访问订阅地址时网络超时或返回异常',
          recommendation: '请检查订阅链接是否仍有效，并在订阅页重试。',
          primaryAction: SimpleDiagnosticAction.openSubscriptions,
          lastSeen: now,
        ),
      );
    }

    // 3. 订阅格式错误
    final configFinding = baseFindings
        .where((f) => f.id == 'config_validation_error')
        .firstOrNull;
    if (configFinding != null) {
      addItem(
        SimpleDiagnosticItem(
          id: 'subscription_format_error',
          severity: DiagnosticSeverity.critical,
          title: '订阅格式错误',
          cause: '订阅内容格式有误或已损坏，无法被代理服务解析',
          recommendation: '尝试更新订阅，或重新添加有效的订阅链接。',
          primaryAction: SimpleDiagnosticAction.openSubscriptions,
          technicalDetail: LogRedactor.redact(configFinding.sampleLine),
          lastSeen: configFinding.lastSeen,
        ),
      );
    }

    // 4. 订阅没有可用节点
    final activeProfile = profiles
        .where((p) => p.id == snapshot.profileApplyState.selectedProfileId)
        .firstOrNull;
    final emptyProfile =
        activeProfile != null &&
        activeProfile.proxyCount == 0 &&
        activeProfile.lastUpdateSucceeded;
    final emptyRunningGroups =
        snapshot.coreRunning &&
        snapshot.groups.isNotEmpty &&
        snapshot.groups.every((g) => g.nodes.isEmpty);
    if (emptyProfile || emptyRunningGroups) {
      addItem(
        SimpleDiagnosticItem(
          id: 'subscription_empty_nodes',
          severity: DiagnosticSeverity.warning,
          title: '订阅没有可用节点',
          cause: '当前订阅中未解析到任何可用代理节点',
          recommendation: '请前往订阅页刷新或更换有效订阅。',
          primaryAction: SimpleDiagnosticAction.openSubscriptions,
          technicalDetail:
              'proxyCount=${activeProfile?.proxyCount ?? 0}, groups=${snapshot.groups.length}',
          lastSeen: now,
        ),
      );
    }

    // 5. 当前节点无法连接
    final nodeFinding = baseFindings
        .where((f) => f.id == 'node_dial_failure')
        .firstOrNull;
    final selectedDelay = snapshot.nodeDelays[snapshot.selectedNodeName];
    final currentNodeFailed =
        snapshot.coreRunning &&
        snapshot.outboundMode != MihomoMode.direct &&
        snapshot.selectedNodeName.isNotEmpty &&
        selectedDelay != null &&
        (selectedDelay.state == ProxyDelayState.timeout ||
            selectedDelay.state == ProxyDelayState.failed);
    if (nodeFinding != null || currentNodeFailed) {
      addItem(
        SimpleDiagnosticItem(
          id: 'node_dial_failure',
          severity: DiagnosticSeverity.warning,
          title: '当前节点无法连接',
          cause: '当前节点响应超时或暂时不可用',
          recommendation: '重新连接，或切换到其他可用节点。',
          primaryAction: SimpleDiagnosticAction.pickNode,
          technicalDetail: nodeFinding != null
              ? LogRedactor.redact(nodeFinding.sampleLine)
              : 'delayState=${selectedDelay?.state.name}',
          lastSeen: nodeFinding?.lastSeen ?? now,
        ),
      );
    }

    // 6. Android VPN 授权未完成
    final vpnAuthMissing =
        isAndroid &&
        (lowerVpnErr.contains('授权') ||
            lowerVpnErr.contains('permission') ||
            lowerVpnErr.contains('denied') ||
            lowerVpnErr.contains('revoked') ||
            snapshot.androidVpnStateLabel == 'error');
    if (vpnAuthMissing) {
      addItem(
        SimpleDiagnosticItem(
          id: 'android_vpn_permission',
          severity: DiagnosticSeverity.warning,
          title: 'Android VPN 授权未完成',
          cause: '系统尚未允许本应用建立本地网络连接',
          recommendation: '点击首页开关并在系统弹窗中允许授权。',
          primaryAction: SimpleDiagnosticAction.reconnect,
          technicalDetail: LogRedactor.redact(androidVpnError),
          lastSeen: now,
        ),
      );
    }

    // 7. Windows 网络接管权限不足
    final winPermIssue =
        !isAndroid &&
        (lowerCoreErr.contains('权限') ||
            lowerCoreErr.contains('elevation') ||
            lowerCoreErr.contains('access is denied') ||
            lowerCoreErr.contains('administrator') ||
            logsMatch(
              (l) =>
                  (l.contains('tun') || l.contains('接管')) &&
                  (l.contains('权限不足') ||
                      l.contains('elevation') ||
                      l.contains('access is denied') ||
                      l.contains('requires admin')),
            ));
    if (winPermIssue) {
      addItem(
        SimpleDiagnosticItem(
          id: 'windows_takeover_permission',
          severity: DiagnosticSeverity.warning,
          title: '网络接管权限不足',
          cause: '开启「接管设备网络」需要管理员授权，当前未取得权限',
          recommendation: '重新开启时在系统提示中允许授权，或改用「应用网络管理」。',
          primaryAction: SimpleDiagnosticAction.openNetwork,
          technicalDetail: LogRedactor.redact(activeCoreError),
          lastSeen: now,
        ),
      );
    }

    // 8. 其他代理软件占用或冲突
    final portFinding = baseFindings
        .where((f) => f.id == 'core_port_in_use')
        .firstOrNull;
    final externalProxyOwner =
        !isAndroid &&
        snapshot.systemProxy.enabled &&
        !snapshot.systemProxy.appliedByMeridian;
    if (hasProxyConflict || portFinding != null || externalProxyOwner) {
      addItem(
        SimpleDiagnosticItem(
          id: 'proxy_conflict',
          severity: DiagnosticSeverity.warning,
          title: '检测到其他代理软件占用或冲突',
          cause: '本机端口或系统网络设置当前正由其他代理程序占用',
          recommendation: '关闭其他代理软件后重试；如需切换请前往网络设置确认。',
          primaryAction: SimpleDiagnosticAction.openNetwork,
          technicalDetail: LogRedactor.redact(
            proxyConflictDetail.isNotEmpty
                ? proxyConflictDetail
                : (portFinding?.sampleLine ?? 'external_system_proxy'),
          ),
          lastSeen: portFinding?.lastSeen ?? now,
        ),
      );
    }

    // 9. DNS 解析异常
    final dnsFinding = baseFindings
        .where((f) => f.id == 'dns_timeout_or_servfail')
        .firstOrNull;
    if (dnsFinding != null) {
      addItem(
        SimpleDiagnosticItem(
          id: 'dns_failure',
          severity: DiagnosticSeverity.warning,
          title: '域名解析异常',
          cause: '当前网络环境下域名解析超时或失败',
          recommendation: '稍后重试；如持续出现，可尝试恢复推荐网络设置。',
          primaryAction: SimpleDiagnosticAction.restoreRecommended,
          technicalDetail: LogRedactor.redact(dnsFinding.sampleLine),
          lastSeen: dnsFinding.lastSeen,
        ),
      );
    }

    // 10. 内核运行异常
    final coreFinding = baseFindings
        .where((f) => f.id == 'core_crash_or_exit')
        .firstOrNull;
    if (coreFinding != null ||
        snapshot.coreLifecycle == CoreLifecycleStatus.error) {
      addItem(
        SimpleDiagnosticItem(
          id: 'core_error',
          severity: DiagnosticSeverity.critical,
          title: '代理服务运行异常',
          cause: '后台代理服务意外停止或启动失败',
          recommendation: '重新连接；如反复出现，可尝试恢复推荐网络设置。',
          primaryAction: SimpleDiagnosticAction.reconnect,
          technicalDetail: LogRedactor.redact(
            coreFinding?.sampleLine ?? activeCoreError,
          ),
          lastSeen: coreFinding?.lastSeen ?? now,
        ),
      );
    }

    // 11. 软件状态与真实网络接管状态不一致
    final tunMismatch =
        !isAndroid &&
        snapshot.tun.enabled &&
        !snapshot.tun.busy &&
        !snapshot.tun.elevationPending &&
        !snapshot.tun.adapterUp;
    final proxyRecoveryMismatch =
        !isAndroid && snapshot.systemProxy.hasPendingRecovery;
    final vpnRunningMismatch =
        isAndroid && snapshot.androidVpnRunning && !snapshot.coreRunning;
    if (tunMismatch || proxyRecoveryMismatch || vpnRunningMismatch) {
      addItem(
        SimpleDiagnosticItem(
          id: 'takeover_state_mismatch',
          severity: DiagnosticSeverity.warning,
          title: '软件状态与实际网络接管不一致',
          cause: '系统网络设置或虚拟网卡的实际状态与软件显示不同步',
          recommendation: '前往网络设置刷新状态，或恢复推荐网络设置。',
          primaryAction: SimpleDiagnosticAction.restoreRecommended,
          technicalDetail:
              'tunEnabled=${snapshot.tun.enabled}, adapterUp=${snapshot.tun.adapterUp}, pendingRecovery=${snapshot.systemProxy.hasPendingRecovery}, vpnRunning=${snapshot.androidVpnRunning}, coreRunning=${snapshot.coreRunning}',
          lastSeen: now,
        ),
      );
    }

    // 12. 更新失败
    if (updateState != null && updateState.status == AppUpdateStatus.failed) {
      addItem(
        SimpleDiagnosticItem(
          id: 'update_failed',
          severity: DiagnosticSeverity.info,
          title: '更新失败',
          cause: updateState.errorMessage.trim().isNotEmpty
              ? LogRedactor.redact(updateState.errorMessage)
              : '检查或下载新版本时遇到问题',
          recommendation: '确认网络正常后重试检查更新；当前版本仍可正常使用。',
          primaryAction: SimpleDiagnosticAction.retryUpdate,
          lastSeen: now,
        ),
      );
    }

    // Explicit honest fallback when an error exists that matches NO confirmed
    // diagnostic rule. Never fabricate a root cause.
    final hasAnyError =
        activeCoreError.trim().isNotEmpty ||
        snapshot.operation.isFailed ||
        snapshot.exit.verificationState == 'failed';
    if (items.isEmpty && hasAnyError) {
      addItem(
        SimpleDiagnosticItem(
          id: 'unknown_error',
          severity: DiagnosticSeverity.warning,
          title: '当前连接异常',
          cause: '暂未确定原因',
          recommendation: '请先尝试重新连接或查看脱敏详情日志。',
          primaryAction: SimpleDiagnosticAction.reconnect,
          technicalDetail: LogRedactor.redact(
            activeCoreError.isNotEmpty
                ? activeCoreError
                : snapshot.operation.userMessage,
          ),
          lastSeen: now,
          causeConfirmed: false,
        ),
      );
    }

    // Sort critical first, then warning, then info.
    items.sort((a, b) => a.severity.index.compareTo(b.severity.index));
    return items;
  }
}
