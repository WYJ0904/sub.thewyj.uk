import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:material_ui/material_ui.dart';

import '../core/local_file_picker.dart';
import '../task13/bridge.dart';
import '../task13/lan.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/preference_rows.dart';
import '../widgets/qr_code_widget.dart';

/// The active settings route owns the comparison dialog. The unlocked
/// library can outlive one visit to settings.
final _activePairing = Expando<_LanPairingPageState>();
Future<bool> verifyLanPeer(SettingsHub hub, String peer, String code) async {
  final page = _activePairing[hub];
  if (page == null || !page.valid || page.confirming) return false;
  return page.verify(peer, code);
}

class LanPairingPage extends StatefulWidget {
  const LanPairingPage({
    super.key,
    required this.hub,
    required this.lan,
    required this.english,
    required this.back,
    required this.lock,
    this.interfaces = listPrivateInterfaces,
  });
  final SettingsHub hub;
  final Lan lan;
  final bool english;
  final VoidCallback back, lock;
  final Future<List<LanInterface>> Function() interfaces;
  @override
  State<LanPairingPage> createState() => _LanPairingPageState();
}

class _LanPairingPageState extends State<LanPairingPage>
    with WidgetsBindingObserver {
  final address = TextEditingController(), pairCode = TextEditingController();
  final remaining = ValueNotifier<int>(0);
  bool _showPairCode = false;
  bool _filledHostHint = false;
  Timer? ticker;
  String? invitation;
  Set<String> discovered = const {};
  bool confirming = false, active = true;
  final verificationKey = GlobalKey();
  void dismissVerification() {
    final ctx = verificationKey.currentContext;
    if (ctx != null && ModalRoute.of(ctx)?.isCurrent == true) {
      Navigator.of(ctx).pop(false);
    }
  }

  SettingsHub get hub => widget.hub;
  Lan get lan => widget.lan;
  bool get valid =>
      mounted &&
      identical(hub.lan, lan) &&
      identical(_activePairing[hub], this);
  String t(String zh, String en) => widget.english ? en : zh;
  String shortId(String id) => id.substring(0, id.length.clamp(0, 8));
  @override
  void initState() {
    super.initState();
    _activePairing[hub] = this;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    if (identical(_activePairing[hub], this)) {
      _activePairing[hub] = null;
      lan.cancelInvite();
    }
    WidgetsBinding.instance.removeObserver(this);
    ticker?.cancel();
    remaining.dispose();
    address.dispose();
    pairCode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final visible = state == AppLifecycleState.resumed;
    if (!visible && confirming) dismissVerification();
    if (!visible && _showPairCode) _showPairCode = false;
    if (active != visible && mounted) setState(() => active = visible);
  }

  Future<bool> verify(String id, String code) async {
    if (!active || confirming || !valid) return false;
    confirming = true;
    // Do not leave the verification prompt active after the LAN handshake expires.
    final expiry = Timer(const Duration(seconds: 75), dismissVerification);
    try {
      final approved = await _confirm(
        t('核对两台设备', 'Verify both devices'),
        t(
          '仅当两台设备的验证码完全一致时才授权。授权后可交换订阅凭据与配置。',
          'Approve only if both codes match. Pairing allows exchange of subscription credentials and configuration.',
        ),
        t('一致并授权', 'Match and authorize'),
        code: code,
        id: id,
      );
      return approved && valid && active;
    } finally {
      expiry.cancel();
      confirming = false;
    }
  }

  Future<bool> _confirm(
    String title,
    String detail,
    String action, {
    String? code,
    String? id,
  }) async {
    return await showMeridianModal<bool>(
          context: context,
          maxWidth: 420,
          reducedMotion: MediaQuery.disableAnimationsOf(context),
          builder: (ctx) => SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(title, style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 12),
                if (code != null) ...[
                  Text('${t('设备', 'Device')} · ${shortId(id!)}'),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Text(
                      code,
                      key: verificationKey,
                      textAlign: TextAlign.center,
                      style: monoStyle(ctx, size: 28, letterSpacing: 3),
                    ),
                  ),
                ],
                Text(detail),
                const SizedBox(height: 18),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: Text(t('取消', 'Cancel')),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: Text(action),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ) ??
        false;
  }

  void run(Future<String> Function() task) {
    if (!valid || hub.working) return;
    FocusScope.of(context).unfocus();
    unawaited(hub.perform(task));
  }

  Future<String> selectInterface() async {
    final options = await widget.interfaces();
    if (!mounted || !valid) return '';
    if (options.isEmpty) {
      return t('未找到可用的局域网 IPv4 地址。', 'No private IPv4 adapter found.');
    }
    final selected = await showMeridianModal<LanInterface>(
      context: context,
      maxWidth: 440,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      builder: (ctx) => SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              t('选择网卡', 'Network adapter'),
              style: Theme.of(ctx).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            for (final nic in options)
              Material(
                type: MaterialType.transparency,
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    nic.isVirtual
                        ? Icons.hub_outlined
                        : Icons.settings_ethernet,
                    size: 20,
                  ),
                  title: Text(nic.name),
                  subtitle: Text(
                    [
                      nic.address.address,
                      if (nic.isVirtual) t('虚拟网卡', 'Virtual'),
                    ].join(' · '),
                  ),
                  trailing: nic.address.address == address.text.trim()
                      ? const Icon(Icons.check)
                      : null,
                  onTap: () => Navigator.pop(ctx, nic),
                ),
              ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(t('取消', 'Cancel')),
              ),
            ),
          ],
        ),
      ),
    );
    if (valid && selected != null) address.text = selected.address.address;
    return '';
  }

  Future<String> invite() async {
    final server = lan;
    final available = filterUsablePhysicalInterfaces(await widget.interfaces());
    if (!valid) return '';
    if (server.hosting) {
      final bound = server.boundAddress;
      final stillValid =
          bound != null &&
          available.any((nic) => nic.address.address == bound.address);
      if (!stillValid) {
        await server.close();
        if (!valid) return '';
      }
    }
    if (!server.hosting) {
      var ip = InternetAddress.tryParse(address.text.trim());
      if (address.text.trim().isEmpty && available.isNotEmpty) {
        ip = available.first.address;
        address.text = ip.address;
      }
      if (ip == null ||
          !available.any((nic) => nic.address.address == ip!.address)) {
        return t('请先选择本机的局域网地址。', 'Choose a private address on this device.');
      }
      if (!valid) return '';
      await server.listen(ip, port: server.vault.local['port'] ?? 0);
      if (!valid) {
        await server.close();
        return '';
      }
      await server.vault.metadata({'port': server.port});
    }
    if (!valid) return '';
    final issued = server.invite();
    final end = DateTime.now().add(const Duration(minutes: 2));
    ticker?.cancel();
    remaining.value = 120;
    setState(() => invitation = issued);
    ticker = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!valid) {
        timer.cancel();
        return;
      }
      final seconds = (end.difference(DateTime.now()).inMilliseconds / 1000)
          .ceil();
      if (seconds <= 0 || !server.inviting) {
        timer.cancel();
        setState(() => invitation = null);
      } else {
        remaining.value = seconds;
      }
    });
    try {
      await server.advertise();
    } catch (_) {
      return t(
        '设备发现不可用，仍可手动输入配对码。',
        'Discovery unavailable. Enter the code manually.',
      );
    }
    return '';
  }

  Future<String> stop() async {
    ticker?.cancel();
    setState(() => invitation = null);
    await lan.close();
    return t('已停止监听。', 'Listener stopped.');
  }

  Future<String> join() async {
    final code = pairCode.text.trim();
    if (code.isEmpty) return t('请先填写配对码。', 'Enter the pairing code first.');
    var succeeded = false;
    try {
      final peer = await lan.pair(code);
      succeeded = true;
      return '${t('已配对', 'Paired')} · ${shortId(peer)}';
    } finally {
      if (succeeded && mounted) pairCode.clear();
    }
  }

  Future<void> revoke(String id) async {
    final ok = await _confirm(
      t('解除设备绑定？', 'Remove this device?'),
      t(
        '设备 ${shortId(id)} 将无法继续同步。主动端撤销需要对方在线。',
        'Device ${shortId(id)} will no longer sync. The other device may need to be online.',
      ),
      t('解除绑定', 'Remove'),
    );
    if (!ok || !valid || !lan.peers.containsKey(id)) return;
    run(() async {
      await lan.forget(id);
      if (hub.target == id) {
        hub.schedule(0);
        hub.target = null;
      }
      return t('授权已撤销。', 'Authorization revoked.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context),
        busy = hub.working,
        hosting = lan.hosting;
    final peers = lan.peers;
    final code = invitation;
    final hasInvite = code != null && lan.inviting;
    final muted = TextStyle(color: c.inkMuted, fontSize: 13, height: 1.55);
    Widget field(
      String key,
      TextEditingController ctrl,
      String hint,
      IconData icon, {
      bool secret = false,
    }) => TextField(
      key: ValueKey(key),
      controller: ctrl,
      enabled: !busy,
      obscureText: secret && !_showPairCode,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      style: TextStyle(fontSize: 14, color: c.ink),
      decoration: InputDecoration(
        isDense: true,
        hintText: hint,
        filled: true,
        fillColor: c.surfaceSubtle,
        prefixIcon: Icon(icon, size: 18),
        suffixIcon: secret
            ? IconButton(
                tooltip: _showPairCode
                    ? t('隐藏配对码', 'Hide pairing code')
                    : t('显示配对码', 'Show pairing code'),
                onPressed: busy
                    ? null
                    : () => setState(() => _showPairCode = !_showPairCode),
                icon: Icon(
                  _showPairCode
                      ? Icons.visibility_off_outlined
                      : Icons.visibility_outlined,
                  size: 18,
                ),
              )
            : null,
        contentPadding: const EdgeInsets.symmetric(
          vertical: 15,
          horizontal: 12,
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(7),
          borderSide: BorderSide.none,
        ),
      ),
    );
    Widget action(
      String title,
      VoidCallback onTap, {
      bool primary = false,
      bool danger = false,
    }) {
      final shape = RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(7),
      );
      return primary
          ? FilledButton(
              onPressed: busy ? null : onTap,
              style: FilledButton.styleFrom(
                minimumSize: const Size(86, 44),
                shape: shape,
              ),
              child: Text(title),
            )
          : TextButton(
              onPressed: busy ? null : onTap,
              style: TextButton.styleFrom(
                minimumSize: const Size(44, 44),
                shape: shape,
                foregroundColor: danger ? c.danger : c.accent,
              ),
              child: Text(title),
            );
    }

    Widget line(Widget input, List<Widget> buttons) => LayoutBuilder(
      builder: (ctx, box) {
        final bar = Wrap(spacing: 8, runSpacing: 6, children: buttons);
        if (box.maxWidth >= 760 &&
            MediaQuery.textScalerOf(context).scale(14) <= 17) {
          return Row(
            children: [
              Expanded(child: input),
              const SizedBox(width: 12),
              bar,
            ],
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [input, const SizedBox(height: 10), bar],
        );
      },
    );
    return PreferenceLayout(
      hub: hub,
      title: t('局域网配对', 'Pair over LAN'),
      page: 3,
      english: widget.english,
      back: widget.back,
      lock: widget.lock,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text(
            t(
              '请将两台设备接入同一可信局域网，并核对两端的验证码。',
              'Use a trusted local network and compare the verification codes on both devices.',
            ),
            style: muted,
          ),
        ),
        PreferenceSection(
          t('在这台设备上生成配对码', 'Create a pairing code'),
          first: true,
        ),
        const SizedBox(height: 8),
        if (!hosting)
          line(
            field(
              'lan-address',
              address,
              t('本机局域网 IPv4 地址', 'Local IPv4 address'),
              Icons.lan_outlined,
            ),
            [
              action(t('选择网卡', 'Choose adapter'), () => run(selectInterface)),
              action(
                t('生成配对码', 'Generate code'),
                () => run(invite),
                primary: true,
              ),
            ],
          )
        else ...[
          Text(
            hasInvite
                ? t('正在等待另一台设备', 'Waiting for another device')
                : t(
                    '配对码已失效，仍在监听。',
                    'The invitation ended. The listener is still active.',
                  ),
            style: TextStyle(color: c.ink),
          ),
          if (hasInvite && active) ...[
            const SizedBox(height: 12),
            Center(child: QrCodeView(data: code, size: 188)),
            ValueListenableBuilder<int>(
              valueListenable: remaining,
              builder: (ctx, left, _) => Text(
                t('剩余 $left 秒', 'Expires in $left seconds'),
                textAlign: TextAlign.center,
                style: muted,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SelectableText(
                  code,
                  style: monoStyle(context, size: 12, color: c.inkBody),
                ),
                TextButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: code));
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(t('已复制配对码', 'Pairing code copied')),
                        ),
                      );
                    }
                  },
                  icon: const Icon(Icons.copy, size: 15),
                  label: Text(t('复制配对码', 'Copy code')),
                ),
              ],
            ),
          ],
          Wrap(
            spacing: 10,
            children: [
              action(t('重新生成', 'New code'), () => run(invite)),
              action(
                t('停止监听', 'Stop listening'),
                () => run(stop),
                danger: true,
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        Text(
          t(
            '配对码仅限一次，2 分钟后失效。监听会持续到手动停止或锁定资料库。',
            'The code is single-use and expires in two minutes. Listening continues until stopped or locked.',
          ),
          style: muted,
        ),
        const SizedBox(height: 8),
        PreferenceSection(
          t('加入另一台设备', 'Join another device'),
          helpKey: const ValueKey('lan-help'),
          help: t(
            '在另一台设备生成配对码，粘贴「地址:端口/指纹/一次性码」。查找设备只补全地址。',
            'Paste address:port/fingerprint/one-time-code from the other device. Discovery only fills in the address.',
          ),
        ),
        const SizedBox(height: 8),
        line(
          field(
            'lan-pair',
            pairCode,
            t('输入或粘贴完整配对码', 'Enter the full pairing code'),
            Icons.key_outlined,
            secret: true,
          ),
          [
            if (LocalFilePicker.isQrScannerSupported)
              action(
                t('扫码配对', 'Scan QR code'),
                () => run(() async {
                  final value = await LocalFilePicker.scanQrCode();
                  if (value == null || !valid) return '';
                  pairCode.text = value;
                  return t(
                    '已读取配对码，请确认后点击配对。',
                    'Code read. Choose Pair to continue.',
                  );
                }),
              ),
            action(
              t('查找设备', 'Find devices'),
              () => run(() async {
                final items = await Lan.discover();
                if (valid) setState(() => discovered = items);
                return t(
                  '发现 ${items.length} 台候选设备。',
                  '${items.length} devices found.',
                );
              }),
            ),
            action(t('配对', 'Pair'), () => run(join), primary: true),
          ],
        ),
        if (_filledHostHint)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              t(
                '已填入设备地址前缀，请继续粘贴「指纹/一次性码」。',
                'Address prefix filled. Paste fingerprint/one-time-code after the slash.',
              ),
              style: muted,
            ),
          ),
        for (final host in discovered)
          Material(
            type: MaterialType.transparency,
            child: ListTile(
              leading: const Icon(Icons.devices_outlined),
              title: Text(host),
              onTap: busy
                  ? null
                  : () {
                      pairCode.text = '$host/';
                      setState(() {
                        _showPairCode = true;
                        _filledHostHint = true;
                      });
                    },
            ),
          ),
        const SizedBox(height: 6),
        if (busy) const LinearProgressIndicator(minHeight: 2),
        PreferenceSection(t('已配对设备', 'Paired devices')),
        if (peers.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(t('暂无已配对设备', 'No paired devices'), style: muted),
          ),
        for (final item in peers.entries)
          Padding(
            key: ValueKey(item.key),
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${t('设备', 'Device')} ${shortId(item.key)}',
                      style: TextStyle(color: c.ink, fontSize: 15),
                    ),
                    Text(
                      item.value['host'] == null
                          ? t('由对方发起同步', 'Sync from the other device')
                          : t('可主动同步', 'Ready for manual sync'),
                      style: muted,
                    ),
                  ],
                ),
                Wrap(
                  spacing: 6,
                  children: [
                    if (item.value['host'] != null)
                      action(
                        t('同步', 'Sync'),
                        () => run(() async {
                          hub.schedule(0);
                          hub.target = item.key;
                          return hub.synchronize();
                        }),
                      ),
                    action(
                      t('解除绑定', 'Remove'),
                      () => revoke(item.key),
                      danger: true,
                    ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }
}
