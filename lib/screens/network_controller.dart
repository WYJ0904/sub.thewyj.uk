part of 'real_network_screen.dart';

extension _ControllerLayout on _RealNetworkScreenState {
  // A confirmation is scoped to the exact listeners and credential shown.
  FullNetworkDnsConfig _parsedWithConsent(String yaml) {
    final next = parseFullNetworkDnsConfig(yaml);
    final before = _draftConfig.controller, after = next.controller;
    if (!before.allowExternalExposeConfirmed ||
        before.externalController != after.externalController ||
        before.externalControllerTls != after.externalControllerTls ||
        before.secret != after.secret) {
      return next;
    }
    return next.copyWith(
      controller: after.copyWith(allowExternalExposeConfirmed: true),
    );
  }

  Widget _controllerSettings(BuildContext context) {
    final c = MeridianColors.of(context);
    if (_readingConfig) return const LinearProgressIndicator(minHeight: 2);
    if (_configFailed ||
        _configProfileId != widget.state.profileManager?.activeProfile?.id) {
      return Column(
        children: [
          _notice(c, _configFailed ? '无法读取控制器配置，请检查订阅文件。' : '订阅已切换，需要重新读取配置。'),
          _action('重新读取', _loadActiveYamlConfig),
        ],
      );
    }
    if (_hasUnsynced) {
      return _notice(c, 'YAML 有未同步的编辑，请先在「YAML 联动」中解析。');
    }
    final ec = _draftConfig.controller;
    final exposed = ec.isExposedBeyondLoopback;
    final issues = ec.validate();
    final configured = ec.secret.trim().isNotEmpty;
    final dirty = _savedConfig
        .diffApplyMode(_savedConfig.copyWith(controller: ec))
        .isNotEmpty;
    final hasNetwork =
        ec.externalController.isNotEmpty || ec.externalControllerTls.isNotEmpty;
    final hasLocal =
        ec.externalControllerPipe.isNotEmpty ||
        ec.externalControllerUnix.isNotEmpty;
    bool valid(String address) =>
        address.isEmpty || isValidListenHostPort(address);
    final invalid =
        !valid(ec.externalController) || !valid(ec.externalControllerTls);
    bool current() =>
        mounted && identical(_draftConfig.controller, ec) && !_applying;
    void update(ExternalControllerConfigModel value) {
      if (!current()) return;
      final changed =
          value.externalController != ec.externalController ||
          value.externalControllerTls != ec.externalControllerTls ||
          value.secret != ec.secret;
      _onDraftConfigChanged(
        _draftConfig.copyWith(
          controller: changed
              ? value.copyWith(allowExternalExposeConfirmed: false)
              : value,
        ),
      );
    }

    Widget entry(
      String id,
      String label,
      String raw,
      ExternalControllerConfigModel Function(String) change, {
      bool address = false,
      bool secret = false,
      bool multi = false,
      String? help,
      String? summary,
    }) => _draftField(
      context,
      'ctrl-$id',
      label,
      raw,
      (v) => update(change(v)),
      sensitive: secret,
      multiline: multi,
      summary:
          summary ??
          (raw.isEmpty
              ? '未设置'
              : address && !core.maskIp
              ? raw
              : '已设置'),
      hint: help,
      error: (v) {
        if (address && !valid(v)) return '请填写地址和端口，例如 127.0.0.1:19090。';
        if (secret && v != v.trim()) return '请去掉密钥首尾的空白字符。';
        return null;
      },
    );
    String describe(String address) {
      if (address.isEmpty) return '未设置';
      if (!valid(address)) return '格式有误';
      if (!core.maskIp) return address;
      return isControllerExposedBeyondLoopback(address) ? '非本机地址' : '本机地址';
    }

    Future<void> generate() async {
      if (configured &&
          !await confirm(
            '替换访问密钥？',
            '应用这项更改后，已连接的客户端需要使用新密钥。',
            accept: '替换密钥',
          )) {
        return;
      }
      if (!current()) return;
      update(ec.copyWith(secret: generateSecureControllerSecret()));
      message('已生成新密钥，应用配置后生效。');
    }

    Future<void> consent() async {
      if (ec.allowExternalExposeConfirmed) {
        update(ec.copyWith(allowExternalExposeConfirmed: false));
        return;
      }
      if (await confirm(
            '允许其他设备访问？',
            '能连接此地址并持有密钥的设备可以管理代理和连接。请确认监听地址和访问范围。',
            accept: '确认允许',
          ) &&
          current()) {
        update(ec.copyWith(allowExternalExposeConfirmed: true));
      }
    }

    return AbsorbPointer(
      absorbing: _applying,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_template) _notice(c, '暂无本地配置，以下为默认草稿。'),
          MeridianReveal(
            open: dirty,
            builder: () => Row(
              children: [
                Expanded(
                  child: Text(
                    _applying ? '正在应用控制器更改…' : '控制器更改尚未应用',
                    style: TextStyle(fontSize: 13, color: c.accent),
                  ),
                ),
                _action('撤销本页更改', () => update(_savedConfig.controller)),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Row(
              children: [
                Icon(
                  exposed ? Icons.shield_outlined : Icons.computer_outlined,
                  size: 20,
                  color: exposed ? c.warn : c.inkMuted,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '控制器访问范围',
                        style: TextStyle(color: c.ink, fontSize: 15),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        invalid
                            ? '请检查监听地址'
                            : exposed
                            ? '配置允许非本机地址监听'
                            : hasNetwork
                            ? '配置仅允许本机网络访问'
                            : hasLocal
                            ? '仅配置了本地通信接口'
                            : '当前配置未设置控制器',
                        style: TextStyle(fontSize: 13, color: c.inkMuted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          entry(
            'http',
            'HTTP 地址',
            ec.externalController,
            (v) => ec.copyWith(externalController: v),
            address: true,
            summary: describe(ec.externalController),
            help: '留空关闭 HTTP 监听。本机默认地址为 127.0.0.1:19090。',
          ),
          entry(
            'tls',
            'TLS 地址',
            ec.externalControllerTls,
            (v) => ec.copyWith(externalControllerTls: v),
            address: true,
            summary: describe(ec.externalControllerTls),
            help: '填写 TLS 监听地址和端口，留空关闭。',
          ),
          Padding(
            padding: const EdgeInsets.only(left: 20),
            child: Wrap(
              spacing: 8,
              children: [
                _action(
                  '仅限本机',
                  ec.externalController == '127.0.0.1:19090' &&
                          ec.externalControllerTls.isEmpty
                      ? null
                      : () => update(
                          ec.copyWith(
                            externalController: '127.0.0.1:19090',
                            externalControllerTls: '',
                          ),
                        ),
                ),
                _action(
                  '关闭控制器',
                  !hasNetwork && !hasLocal
                      ? null
                      : () async {
                          if (await confirm(
                                '关闭控制器？',
                                '将从草稿中移除 HTTP、TLS、命名管道和 Unix 套接字。保留访问密钥。',
                                accept: '关闭控制器',
                              ) &&
                              current()) {
                            update(
                              ec.copyWith(
                                externalController: '',
                                externalControllerTls: '',
                                externalControllerPipe: '',
                                externalControllerUnix: '',
                              ),
                            );
                          }
                        },
                ),
              ],
            ),
          ),
          const Divider(),
          _section(
            context,
            '访问密钥',
            Icons.key_outlined,
            () => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                entry(
                  'secret',
                  '编辑密钥',
                  ec.secret,
                  (v) => ec.copyWith(secret: v),
                  secret: true,
                  summary: configured ? '••••••••' : '未设置',
                  help: '请妥善保管密钥，切换窗口时会自动隐藏。',
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    _action(configured ? '重新生成密钥' : '生成随机密钥', generate),
                    _action(
                      '复制密钥',
                      !configured
                          ? null
                          : () => perform('copy-controller', () async {
                              await Clipboard.setData(
                                ClipboardData(text: ec.secret),
                              );
                              message('密钥已复制，请注意剪贴板安全。');
                            }),
                    ),
                  ],
                ),
              ],
            ),
            hint: configured
                ? '已设置 · 默认隐藏'
                : exposed
                ? '外部访问需要设置密钥'
                : issues.any((i) => i.field == 'secret')
                ? '建议为本机访问设置密钥'
                : '尚未设置',
          ),
          MeridianReveal(
            open: exposed,
            builder: () => Column(
              children: [
                _notice(
                  c,
                  !configured
                      ? '请先设置密钥，再确认外部访问。'
                      : ec.allowExternalExposeConfirmed
                      ? '已确认当前地址与密钥。更改任意一项后需重新确认。'
                      : '其他设备可能访问控制器，应用前请确认范围。',
                ),
                AccessRow(
                  label: '确认外部访问',
                  icon: Icons.verified_user_outlined,
                  value: ec.allowExternalExposeConfirmed,
                  onTap: !configured || invalid ? null : consent,
                ),
              ],
            ),
          ),
          const Divider(),
          _section(
            context,
            '本地通信与 DoH',
            Icons.cable_outlined,
            () => Column(
              children: [
                entry(
                  'pipe',
                  'Windows 命名管道',
                  ec.externalControllerPipe,
                  (v) => ec.copyWith(externalControllerPipe: v),
                ),
                entry(
                  'unix',
                  'Unix 套接字',
                  ec.externalControllerUnix,
                  (v) => ec.copyWith(externalControllerUnix: v),
                ),
                entry(
                  'doh',
                  '外部 DoH 服务',
                  ec.externalDohServer,
                  (v) => ec.copyWith(externalDohServer: v),
                ),
              ],
            ),
            help: '命名管道、Unix 套接字与外部解析服务',
          ),
          _section(
            context,
            '跨域访问',
            Icons.language,
            () => Column(
              children: [
                AccessRow(
                  label: '允许访问私有网络',
                  icon: Icons.lan_outlined,
                  value: ec.corsAllowPrivateNetwork,
                  onTap: () => update(
                    ec.copyWith(
                      corsAllowPrivateNetwork: !ec.corsAllowPrivateNetwork,
                    ),
                  ),
                ),
                entry(
                  'origins',
                  '允许的来源',
                  ec.corsAllowOrigins.join('\n'),
                  (v) =>
                      ec.copyWith(corsAllowOrigins: NetworkDraftText.lines(v)),
                  multi: true,
                  summary: '${ec.corsAllowOrigins.length} 项',
                ),
              ],
            ),
            help: '网页来源与私有网络权限',
          ),
          _section(
            context,
            '网页控制台',
            Icons.web_outlined,
            () => Column(
              children: [
                entry(
                  'ui',
                  '本地目录',
                  ec.externalUi,
                  (v) => ec.copyWith(externalUi: v),
                ),
                entry(
                  'ui-name',
                  '控制台名称',
                  ec.externalUiName,
                  (v) => ec.copyWith(externalUiName: v),
                ),
                entry(
                  'ui-url',
                  '下载地址',
                  ec.externalUiUrl,
                  (v) => ec.copyWith(externalUiUrl: v),
                ),
              ],
            ),
            help: 'WebUI 目录、名称与下载地址',
          ),
        ],
      ),
    );
  }
}
