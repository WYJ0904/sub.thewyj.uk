import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../widgets/context_help.dart';
import '../core/android_mihomo_backend.dart';
import '../core/backend_state.dart';
import '../core/profile_manager.dart' show ConfigVersionToken;
import '../core/log_redactor.dart' show ConfigRollbackStatus;
import 'config_write_contract.dart';
import '../core/core_session_controller.dart';
import '../core/ui_terminology.dart';
import '../core/network_dns_models.dart';
import '../core/yaml_config_engine.dart' show validateMihomoYaml;
import '../core/windows_system_proxy.dart';
import '../core/windows_tun_manager.dart';
import '../models/app_state.dart';
import '../models/ui_preferences.dart' show UiMode;
import '../theme/meridian_theme.dart';
import '../widgets/network_dns_tabs.dart';
import '../widgets/home_controls.dart';
import '../widgets/common_ui.dart' show showMeridianModal;
import '../widgets/network_access_actions.dart';
import '../widgets/yaml_editor_view.dart';

part 'network_access.dart';
part 'network_dns_settings.dart';
part 'network_field.dart';
part 'network_sniffer.dart';
part 'network_controller.dart';

enum _NetworkTab {
  access('接入与代理'),
  dns('DNS'),
  network('网络与嗅探'),
  controller('外部控制器'),
  yaml('YAML 联动'),
  diagnostics('DNS 诊断');

  const _NetworkTab(this.label);
  final String label;
}

/// Task 10 + Task 11 real Network, System Proxy, TUN, Android VpnService,
/// complete DNS, Sniffer, Hosts, Advanced Networking, External Controller,
/// bidirectional YAML linkage with kernel validation & rollback, and real DNS
/// diagnostics screen.
class RealNetworkScreen extends StatefulWidget {
  const RealNetworkScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
    this.openController = false,
  });

  final PrototypeState state;
  final bool isDesktopLayout;
  final bool openController;

  @override
  State<RealNetworkScreen> createState() => _RealNetworkScreenState();
}

class _RealNetworkScreenState extends State<RealNetworkScreen>
    with WidgetsBindingObserver, NetworkAccessActions<RealNetworkScreen> {
  @override
  bool accessReduced(BuildContext context) =>
      widget.state.reducedMotionOverride ||
      MediaQuery.disableAnimationsOf(context);
  final _openSections = <String>{};
  bool _appLoadFailed = false;
  final TextEditingController _bypassCtrl = TextEditingController();
  final TextEditingController _pacCtrl = TextEditingController();
  final TextEditingController _excludeCidrCtrl = TextEditingController();
  final TextEditingController _appSearchCtrl = TextEditingController();
  final YamlHighlightController _yamlCtrl = YamlHighlightController();
  final _redacted = RedactedYamlController();

  late _NetworkTab _tab = widget.openController ? _NetworkTab.controller : _NetworkTab.access;
  List<AndroidInstalledApp> _installedApps = const [];
  bool _includeSystemApps = false;
  bool _loadingApps = false;
  String _uwpExemptText = '';

  // Task 11 unified network/DNS configuration state
  FullNetworkDnsConfig _savedConfig = const FullNetworkDnsConfig();
  FullNetworkDnsConfig _draftConfig = const FullNetworkDnsConfig();
  String _savedYaml = '';
  String _draftYaml = '';
  String _rollbackYaml = '';
  String _targetYamlPath = '';
  String _coreValidationMsg = '';
  bool _maskYamlSecrets = true;
  bool _checking = false;
  String? _unsyncedYaml;
  String get _candidate =>
      _maskYamlSecrets ? (_unsyncedYaml ?? _draftYaml) : _yamlCtrl.text;
  bool get _hasUnsynced => _candidate != _draftYaml;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted && !_maskYamlSecrets) {
      _hideYaml();
    }
  }

  void _hideYaml() {
    if (_maskYamlSecrets) return;
    setState(() {
      _unsyncedYaml = _hasUnsynced ? _yamlCtrl.text : null;
      _maskYamlSecrets = true;
      _refreshYamlEditorText();
    });
  }

  Future<void> _toggleYaml() async {
    if (!_maskYamlSecrets) {
      _hideYaml();
      return;
    }
    if (!await confirm(
          '查看完整 YAML？',
          '原文可能包含订阅地址、节点凭据和密钥。请确认周围环境安全。',
          accept: '查看并编辑',
        ) ||
        !mounted ||
        _tab != _NetworkTab.yaml) {
      return;
    }
    setState(() {
      _maskYamlSecrets = false;
      _yamlCtrl.text = _unsyncedYaml ?? _draftYaml;
      _unsyncedYaml = null;
    });
  }

  void _onYamlEdit() {
    if (_maskYamlSecrets || !mounted || _tab != _NetworkTab.yaml) return;
    final now = _yamlCtrl.text;
    if (_lastText == now) return;
    _lastText = now;
    setState(() => _coreValidationMsg = '');
  }

  String _lastText = '';

  bool _applying = false;
  bool _draftNeedsSync = false;
  bool _readingConfig = true;
  bool _configFailed = false;
  bool _template = false;
  String? _configProfileId;
  ConfigVersionToken? _configVersion;

  @override
  CoreSessionController get core => widget.state.coreSession!;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _yamlCtrl.addListener(_onYamlEdit);
    _syncControllers();
    unawaited(core.refreshSystemNetworkState());
    unawaited(_loadActiveYamlConfig());
    if (core.androidBackend != null) {
      unawaited(_loadApps());
    }
  }

  Future<void> _loadActiveYamlConfig() async {
    if (!_readingConfig) setState(() => _readingConfig = true);
    bool failed = false;
    ConfigVersionToken? loadedVersion;
    String yaml = '';
    String path = '';
    final pm = widget.state.profileManager;
    final active = pm?.activeProfile;
    if (pm != null && active != null) {
      path = active.cachedYamlPath;
      try {
        final document = await readProfileDocument(pm, active.id);
        yaml = document.text;
        loadedVersion = document.version;
      } catch (_) {
        failed = true;
      }
    }
    if (path.isEmpty) {
      final home = core.isolatedConfig.homeDir;
      final candidate = File('$home${Platform.pathSeparator}config.yaml');
      path = candidate.path;
      if (candidate.existsSync()) {
        try {
          yaml = await candidate.readAsString();
        } catch (_) {
          failed = true;
        }
      }
    }
    final sourceBeforeTemplate = yaml;
    final useTemplate = yaml.trim().isEmpty;
    if (useTemplate) {
      if (active != null) failed = true;
      yaml =
          'mixed-port: ${core.isolatedConfig.mixedPort}\n'
          'allow-lan: false\n'
          'mode: rule\n'
          'external-controller: "127.0.0.1:19090"\n'
          'dns:\n'
          '  enable: false\n'
          '  enhanced-mode: fake-ip\n';
    }
    FullNetworkDnsConfig parsed;
    try {
      parsed = parseFullNetworkDnsConfig(yaml);
    } catch (_) {
      failed = true;
      parsed = const FullNetworkDnsConfig();
    }
    if (!mounted) return;
    setState(() {
      _maskYamlSecrets = true;
      _unsyncedYaml = null;
      _rollbackYaml = '';
      _coreValidationMsg = '';
      _readingConfig = false;
      _draftNeedsSync = false;
      _configFailed = failed;
      _configProfileId = active?.id;
      _configVersion = loadedVersion;
      _template = useTemplate;
      _savedYaml = yaml;
      _draftYaml = yaml;
      _targetYamlPath = path;
      _savedConfig = parsed;
      _draftConfig = parsed;
      if (failed) {
        _redacted.load(sourceBeforeTemplate);
      } else if (_tab == _NetworkTab.yaml) {
        _refreshYamlEditorText();
      }
    });
  }

  void _refreshYamlEditorText() {
    if (_maskYamlSecrets) {
      _redacted.load(_unsyncedYaml ?? _draftYaml);
    } else if (_yamlCtrl.text != _draftYaml) {
      _yamlCtrl.text = _draftYaml;
    }
  }

  void _onDraftConfigChanged(FullNetworkDnsConfig next) {
    if (_hasUnsynced) {
      message('请先同步 YAML 中的更改。');
      return;
    }
    setState(() {
      _draftConfig = next;
      _draftNeedsSync = true;
      _coreValidationMsg = '';
    });
  }

  // Form editing is independent of serialising the full subscription.
  // Materialise the latest revision only at the two consumers.
  bool _syncPendingDraft() {
    if (!_draftNeedsSync) return true;
    try {
      _draftYaml = applyFullNetworkDnsConfigToYaml(_draftYaml, _draftConfig);
      _refreshYamlEditorText();
      _draftNeedsSync = false;
      return true;
    } catch (_) {
      message('无法更新草稿，请先检查 YAML 格式。');
      return false;
    }
  }

  void _parseYamlToForm() {
    if (_maskYamlSecrets || _applying) return;
    final raw = _yamlCtrl.text;
    try {
      if (raw.trim().isEmpty) throw const FormatException();
      final parsed = _parsedWithConsent(raw);
      setState(() {
        _draftYaml = raw;
        _draftConfig = parsed;
        _draftNeedsSync = false;
        _coreValidationMsg = '已同步到表单，尚未应用。';
      });
    } catch (_) {
      setState(() => _coreValidationMsg = '无法解析 YAML，请检查缩进和语法。');
    }
  }

  Future<void> _validateDraftWithCore() async {
    if (_checking || _applying) return;
    final candidate = _candidate;
    final profileId = _configProfileId;
    setState(() {
      _checking = true;
      _coreValidationMsg = '';
    });
    String result;
    try {
      final parsed = _parsedWithConsent(candidate);
      final syntax = validateMihomoYaml(candidate);
      final errors = parsed.validate().where((e) => !e.isWarning);
      if (!syntax.isValid) {
        result = '本地检查发现 ${syntax.errorCount} 个问题，请在原文中检查。';
      } else if (errors.isNotEmpty) {
        result = '请检查${errors.first.section}设置，当前参数未通过校验。';
      } else if (!core.backendState.coreRunning) {
        result = '本地校验通过。服务未启动，尚未执行内核校验。';
      } else {
        final issue = await core.backend.validateYamlContent(candidate);
        result = issue == null || issue.trim().isEmpty
            ? '内核校验通过，未应用更改。'
            : '内核未通过校验，请检查配置。';
      }
    } catch (_) {
      result = '校验未完成，请检查 YAML 格式和服务状态。';
    }
    if (!mounted) return;
    setState(() {
      _checking = false;
      if (candidate == _candidate &&
          profileId == _configProfileId &&
          !_draftNeedsSync) {
        _coreValidationMsg = result;
      }
    });
  }

  Future<void> _applyDraft({bool rollback = false}) async {
    if (_applying || _checking || _readingConfig || _configFailed) return;
    if (_configProfileId != widget.state.profileManager?.activeProfile?.id) {
      message('订阅已切换，请重新进入网络设置后再应用。');
      return;
    }
    if (rollback) {
      if (_rollbackYaml.isEmpty ||
          !await confirm(
            '回滚上次配置？',
            '将使用上次保存前的完整配置替换当前草稿，并提交给服务。',
            accept: '确认回滚',
          ) ||
          !mounted) {
        return;
      }
      if (_configProfileId != widget.state.profileManager?.activeProfile?.id ||
          _applying) {
        return;
      }
    } else {
      if (_hasUnsynced) {
        message('请先把 YAML 同步到表单，核对后再应用。');
        return;
      }
      if (!_syncPendingDraft()) return;
    }
    setState(() => _applying = true);
    try {
      final candidateYaml = rollback ? _rollbackYaml : _draftYaml;
      final candidateConfig = rollback
          ? parseFullNetworkDnsConfig(candidateYaml)
          : _draftConfig;
      if (candidateConfig.controller.validate().any((i) => !i.isWarning)) {
        if (rollback) {
          setState(() {
            _draftConfig = candidateConfig;
            _draftYaml = candidateYaml;
            _draftNeedsSync = false;
            _maskYamlSecrets = true;
            _unsyncedYaml = null;
            _refreshYamlEditorText();
            _coreValidationMsg = '已将快照载入草稿，请先检查外部控制器，再应用。';
          });
        }
        message('请先检查外部控制器地址、密钥和访问确认。');
        return;
      }
      if (candidateConfig.hasErrors) {
        message('请先修正网络配置中的错误。');
        return;
      }
      final pm = widget.state.profileManager;
      final active = pm?.activeProfile;
      final previousYaml = _savedYaml;
      final running = core.backendState.coreRunning;
      String? writeFailure;
      bool firstWriteCommitted = false;
      var expected = _configVersion;
      if (active != null &&
          (expected == null || expected.profileId != active.id)) {
        message('配置版本未确认，请重新读取。');
        return;
      }
      if (active == null && File(_targetYamlPath).existsSync()) {
        message('当前文件未纳入订阅管理，无法创建受保护备份。请先导入为本地配置。');
        return;
      }
      final res = await core.applyNetworkDnsConfig(
        previousConfig: _savedConfig,
        nextConfig: candidateConfig,
        previousYaml: previousYaml,
        nextYaml: candidateYaml,
        targetYamlPath: _targetYamlPath,
        persistYaml: pm != null && active != null
            ? (yaml) async {
                // The controller may call back with previousYaml on a core
                // rejection. Never let that retry overwrite a stale source.
                final version = expected;
                if (writeFailure != null ||
                    version == null ||
                    pm.activeProfile?.id != active.id) {
                  writeFailure ??= '配置版本已变化，已停止写入。';
                  throw StateError('Profile version unavailable');
                }
                expected = null;
                final r = await saveProtectedProfile(
                  pm,
                  version,
                  yaml,
                  rollback ? 'task11-network-rollback' : 'task11-network-dns',
                );
                if (!r.success) {
                  writeFailure = configOutcome(r);
                  throw StateError('Profile write not committed');
                }
                firstWriteCommitted = true;
                expected = await writtenVersion(pm, version, yaml);
                if (expected == null) {
                  writeFailure = '配置写入后发生变化，请重新核对。';
                  throw StateError('Post-write version conflict');
                }
              }
            : null,
      );
      if (!mounted) return;
      setState(() {
        if (active != null && expected != null) _configVersion = expected;
        if (res.success) {
          _rollbackYaml = rollback ? '' : previousYaml;
          _template = false;
          _savedYaml = candidateYaml;
          _draftYaml = candidateYaml;
          _savedConfig = candidateConfig;
          _draftConfig = candidateConfig;
          _draftNeedsSync = false;
          _maskYamlSecrets = true;
          _unsyncedYaml = null;
          _coreValidationMsg = running && core.backendState.coreRunning
              ? (rollback
                    ? '已回滚上次配置。'
                    : res.hotReloaded
                    ? '配置已热更新。'
                    : '已保存并重载配置。')
              : '已保存配置，服务未运行时不会生效。';
          _refreshYamlEditorText();
        } else {
          _coreValidationMsg = writeFailure != null && firstWriteCommitted
              ? '配置已写入，无法安全完成回滚。请核对文件和备份。'
              : writeFailure ??
                    switch (core.lastConfigRollbackStatus) {
                      ConfigRollbackStatus.failed => '应用失败，回滚失败。请核对服务并从备份恢复。',
                      ConfigRollbackStatus.succeeded => '应用失败，服务已回滚。',
                      ConfigRollbackStatus.notNeeded => '配置校验未通过，未写入。',
                      _ => res.rolledBack ? '应用失败，服务已回滚。' : '保存或应用未完成，请检查配置。',
                    };
        }
      });
      message(_coreValidationMsg);
    } catch (_) {
      if (mounted) {
        setState(() => _coreValidationMsg = '配置未能提交，请检查 YAML 和服务状态。');
      }
      message('配置未能提交，请检查 YAML 和服务状态。');
    } finally {
      if (mounted) setState(() => _applying = false);
    }
  }

  void _syncControllers() {
    _bypassCtrl.text = core.systemProxy.bypassDomains.join('\n');
    final port = core.backendState.coreRunning
        ? core.backend.activeMixedPort
        : core.isolatedConfig.mixedPort;
    _pacCtrl.text = core.systemProxy.customPacScript.isNotEmpty
        ? core.systemProxy.customPacScript
        : WinInetBypassHelper.defaultPacScript(
            port: port,
            bypassDomains: core.systemProxy.bypassDomains,
          );
    _excludeCidrCtrl.text = core.tunManager.config.routeExcludeAddress.join(
      '\n',
    );
  }

  Future<void> _loadApps() async {
    if (core.androidBackend == null) return;
    if (_loadingApps) return;
    setState(() {
      _loadingApps = true;
      _appLoadFailed = false;
    });
    try {
      final list = await core.listAndroidInstalledApps(
        includeSystem: _includeSystemApps,
      );
      if (mounted) setState(() => _installedApps = list);
    } catch (_) {
      if (mounted) setState(() => _appLoadFailed = true);
    } finally {
      if (mounted) setState(() => _loadingApps = false);
    }
  }

  @override
  void dispose() {
    _bypassCtrl.dispose();
    _pacCtrl.dispose();
    _excludeCidrCtrl.dispose();
    _appSearchCtrl.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _yamlCtrl.removeListener(_onYamlEdit);
    _redacted.dispose();
    _yamlCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final wide = widget.isDesktopLayout;
    final padH = wide ? 32.0 : 16.0;
    final simple = widget.state.isSimpleMode;
    final changes = _savedConfig.diffApplyMode(_draftConfig);
    final needsRestart = changes.any(
      (x) => x.applyMode == ConfigApplyMode.restartRequired,
    );

    return ListenableBuilder(
      listenable: Listenable.merge([core, widget.state]),
      builder: (context, _) {
        final snap = core.backendState;
        if (snap.contractVersion != 1) {
          return const Center(child: Text('当前服务版本与网络页不兼容，请更新 Meridian。'));
        }
        resumeTakeoverIfNeeded(snap);
        return ListView(
          key: const PageStorageKey('network-settings'),
          padding: EdgeInsets.fromLTRB(padH, wide ? 20 : 8, padH, 28),
          children: [
            _networkHeader(
              context,
              snap,
              simple ? 0 : changes.length,
              needsRestart,
            ),
            if (simple) ...[
              const SizedBox(height: 12),
              _simpleNetworkOverview(context, snap),
            ] else ...[
              const SizedBox(height: 16),
              _networkTabs(context),
              const SizedBox(height: 14),
              MeridianPanelMotion(
                view: _tab,
                child: KeyedSubtree(
                  key: ValueKey(_tab),
                  child: switch (_tab) {
                    _NetworkTab.access => _access(context, snap),
                    _NetworkTab.dns => _dnsSettings(context, snap),
                    _NetworkTab.network => _networkSettings(context),
                    _NetworkTab.controller => _controllerSettings(context),
                    _NetworkTab.yaml =>
                      _readingConfig
                          ? const LinearProgressIndicator(minHeight: 2)
                          : _configFailed ||
                                _configProfileId !=
                                    widget
                                        .state
                                        .profileManager
                                        ?.activeProfile
                                        ?.id
                          ? Column(
                              children: [
                                _notice(
                                  MeridianColors.of(context),
                                  _configFailed && !_redacted.available
                                      ? _redacted.issue
                                      : '配置无法读取或订阅已切换。',
                                ),
                                _action('重新读取', _loadActiveYamlConfig),
                              ],
                            )
                          : YamlSyncTab(
                              yamlController: _maskYamlSecrets
                                  ? _redacted
                                  : _yamlCtrl,
                              changes: changes,
                              unknownKeys: _draftConfig.unknownTopLevelKeys,
                              maskSecrets: _maskYamlSecrets,
                              onToggleMaskSecrets: _toggleYaml,
                              coreValidationResult: _coreValidationMsg,
                              onValidateWithCore: _validateDraftWithCore,
                              onParseYamlToForm: _parseYamlToForm,
                              onApply: _applyDraft,
                              onRollback: () => _applyDraft(rollback: true),
                              canRollback: _rollbackYaml.isNotEmpty,
                              template: _template,
                              checking: _checking,
                              applying: _applying,
                              unsynced: _hasUnsynced,
                              dirty:
                                  changes.isNotEmpty ||
                                  _draftYaml != _savedYaml,
                            ),
                    _NetworkTab.diagnostics => DnsDiagnosticsTab(
                      template: _template,
                      core: core,
                      config: _draftConfig,
                    ),
                  },
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  void renderChange(VoidCallback action) => setState(action);
}
