import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/profile_manager.dart';
import '../core/subscription_models.dart';
import '../emoji/flag_name_controller.dart';
import '../theme/meridian_theme.dart';
import '../widgets/home_controls.dart';

Future<bool?> showSubscriptionDetails(
  BuildContext context,
  ProfileManager manager,
  SubscriptionProfile profile,
) {
  final reduced = MediaQuery.disableAnimationsOf(context);
  return showGeneralDialog<bool>(
    context: context,
    barrierDismissible: false,
    barrierLabel: '订阅详情',
    barrierColor: Colors.black.withValues(
      alpha: MeridianColors.of(context).isDark ? 0.58 : 0.28,
    ),
    transitionDuration: reduced ? Duration.zero : MeridianMotion.modal,
    pageBuilder: (context, _, _) => SubscriptionDetails(
      profile: profile,
      manager: manager,
      reduced: reduced,
    ),
    transitionBuilder: (context, a, _, child) => FadeTransition(
      opacity: a.drive(CurveTween(curve: MeridianMotion.curve)),
      child: child,
    ),
  );
}

class SubscriptionDetails extends StatefulWidget {
  const SubscriptionDetails({
    super.key,
    required this.profile,
    required this.manager,
    required this.reduced,
  });
  final SubscriptionProfile profile;
  final ProfileManager manager;
  final bool reduced;
  @override
  State<SubscriptionDetails> createState() => _SubscriptionDetailsState();
}

class _SubscriptionDetailsState extends State<SubscriptionDetails>
    with WidgetsBindingObserver {
  SubscriptionProfile get profile => widget.profile;
  late final name = FlagNameController(text: profile.name);
  late final address = TextEditingController(text: profile.url);
  late final agent = TextEditingController(text: profile.userAgent);
  late final timeout = TextEditingController(text: '${profile.timeoutSeconds}');
  late final interval = TextEditingController(
    text: '${profile.updateIntervalMinutes}',
  );
  late bool auto = profile.autoUpdate, startup = profile.autoUpdateOnStart;
  bool advanced = false, reveal = false, saving = false, confirmDiscard = false;
  String? error;
  final form = GlobalKey<FormState>();
  bool get changed =>
      name.text.trim() != profile.name ||
      (profile.isRemote &&
          (address.text.trim() != profile.url ||
              agent.text.trim() != profile.userAgent ||
              timeout.text != '${profile.timeoutSeconds}' ||
              auto != profile.autoUpdate ||
              startup != profile.autoUpdateOnStart ||
              interval.text != '${profile.updateIntervalMinutes}'));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && reveal && mounted) {
      setState(() => reveal = false);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final ctrl in [name, address, agent, timeout, interval]) {
      ctrl.dispose();
    }
    super.dispose();
  }

  void edit() {
    if (saving) return;
    setState(() {
      error = null;
      confirmDiscard = false;
    });
  }

  void close() {
    if (saving) return;
    if (changed) {
      setState(() {
        confirmDiscard = true;
        reveal = false;
      });
    } else {
      Navigator.of(context).pop(false);
    }
  }

  Future<void> save() async {
    if (saving || !changed || confirmDiscard) return;
    if (profile.isRemote &&
        !advanced &&
        timeout.text != '${profile.timeoutSeconds}') {
      final seconds = int.tryParse(timeout.text) ?? 0;
      if (seconds < 3 || seconds > 120) {
        setState(() => advanced = true);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) form.currentState?.validate();
        });
        return;
      }
    }
    if (!form.currentState!.validate()) return;
    final remote = profile.isRemote;
    final pm = widget.manager;
    if (pm.getProfileById(profile.id) == null) {
      setState(() => error = '此配置已不存在，请关闭后重新选择。');
      return;
    }
    setState(() {
      saving = true;
      reveal = false;
      error = null;
    });
    try {
      await pm.editProfileMetadata(
        id: profile.id,
        name: name.text.trim(),
        url: remote ? address.text.trim() : null,
        userAgent: remote ? agent.text.trim() : null,
        timeoutSeconds: remote ? int.tryParse(timeout.text) : null,
        autoUpdate: remote ? auto : null,
        updateIntervalMinutes: remote && auto
            ? int.tryParse(interval.text)
            : null,
        autoUpdateOnStart: remote ? startup : null,
      );
      if (!mounted) return;
      if (pm.getProfileById(profile.id) == null) {
        setState(() => error = '此配置已不存在，请关闭后重新选择。');
        return;
      }
      Navigator.of(context).pop(true);
    } catch (_) {
      if (mounted) setState(() => error = '保存失败。修改仍在这里，请重试。');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Widget field(
    String title,
    TextEditingController controller, {
    String? suffix,
    String? Function(String)? validate,
    bool secret = false,
    bool numeric = false,
  }) {
    final c = MeridianColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: c.inkBody,
              fontWeight: FontWeight.w500,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 6),
          TextFormField(
            key: ValueKey(title),
            controller: controller,
            enabled: !saving,
            obscureText: secret && !reveal,
            enableSuggestions: false,
            autocorrect: false,
            enableIMEPersonalizedLearning: !secret,
            keyboardType: numeric
                ? TextInputType.number
                : secret
                ? TextInputType.url
                : TextInputType.text,
            inputFormatters: numeric
                ? [FilteringTextInputFormatter.digitsOnly]
                : null,
            onChanged: (_) => edit(),
            style: TextStyle(color: c.ink, fontSize: 14),
            validator: (value) => validate?.call((value ?? '').trim()),
            autovalidateMode: AutovalidateMode.onUserInteraction,
            decoration: InputDecoration(
              isDense: true,
              filled: true,
              fillColor: c.surfaceSubtle,
              contentPadding: const EdgeInsets.symmetric(
                vertical: 14,
                horizontal: 12,
              ),
              errorMaxLines: 2,
              suffixText: suffix,
              suffixStyle: TextStyle(color: c.inkMuted, fontSize: 13),
              suffixIcon: secret
                  ? IconButton(
                      tooltip: reveal ? '隐藏订阅地址' : '显示订阅地址',
                      icon: Icon(
                        reveal
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        size: 18,
                      ),
                      onPressed: saving
                          ? null
                          : () => setState(() => reveal = !reveal),
                    )
                  : null,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide.none,
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(8),
                borderSide: BorderSide(
                  color: c.accent.withValues(alpha: .6),
                  width: 1.5,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget body(MeridianColors c) {
    final ui = profile.userinfo;
    return Form(
      key: form,
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            field('名称', name, validate: (v) => v.isEmpty ? '请输入名称' : null),
            if (profile.isRemote) ...[
              field(
                '订阅地址',
                address,
                secret: true,
                validate: (v) {
                  if (v == profile.url) return null;
                  final uri = Uri.tryParse(v);
                  return uri != null &&
                          uri.host.isNotEmpty &&
                          ['http', 'https'].contains(uri.scheme)
                      ? null
                      : '请输入完整的 HTTP 或 HTTPS 订阅地址';
                },
              ),
              const SizedBox(height: 4),
              const Divider(),
              AccessRow(
                label: '定时自动更新',
                icon: Icons.schedule,
                value: auto,
                onTap: saving
                    ? null
                    : () => setState(() {
                        auto = !auto;
                        error = null;
                        confirmDiscard = false;
                      }),
              ),
              MeridianReveal(
                reduced: widget.reduced,
                open: auto,
                builder: () => field(
                  '更新间隔',
                  interval,
                  suffix: '分钟',
                  numeric: true,
                  validate: (v) =>
                      (int.tryParse(v) ?? 0) > 0 ? null : '请输入大于 0 的分钟数',
                ),
              ),
              AccessRow(
                label: '启动时更新',
                icon: Icons.power_settings_new,
                value: startup,
                onTap: saving
                    ? null
                    : () => setState(() {
                        startup = !startup;
                        error = null;
                        confirmDiscard = false;
                      }),
              ),
              const Divider(),
              InkWell(
                key: const ValueKey('advanced-metadata'),
                onTap: saving
                    ? null
                    : () => setState(() => advanced = !advanced),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(minHeight: 52),
                  child: Row(
                    children: [
                      Icon(Icons.tune, size: 20, color: c.inkMuted),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          '高级设置',
                          style: TextStyle(fontSize: 15, color: c.ink),
                        ),
                      ),
                      AnimatedRotation(
                        turns: advanced ? 0.5 : 0,
                        curve: MeridianMotion.curve,
                        duration: widget.reduced
                            ? Duration.zero
                            : MeridianMotion.feedback,
                        child: Icon(
                          Icons.expand_more,
                          size: 20,
                          color: c.inkMuted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              MeridianReveal(
                open: advanced,
                reduced: widget.reduced,
                builder: () => Column(
                  children: [
                    field('User-Agent', agent),
                    field(
                      '请求超时',
                      timeout,
                      numeric: true,
                      suffix: '秒',
                      validate: (v) {
                        final seconds = int.tryParse(v) ?? 0;
                        return seconds < 3 || seconds > 120
                            ? '请输入 3 至 120 秒'
                            : null;
                      },
                    ),
                  ],
                ),
              ),
            ],
            if (ui.hasAnyData)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: [
                    Text(
                      '剩余  ${ui.remainingDisplay}',
                      style: TextStyle(color: c.inkMuted, fontSize: 13),
                    ),
                    Text(
                      '到期  ${ui.expireDisplayWithStatus}',
                      style: TextStyle(
                        color: ui.isExpired == true ? c.danger : c.inkMuted,
                        fontSize: 13,
                      ),
                    ),
                  ],
                ),
              ),
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(error!, style: TextStyle(color: c.danger)),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final media = MediaQuery.of(context);
    final phone = media.size.width < 580;
    final button = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
    );
    final actions = Wrap(
      alignment: WrapAlignment.end,
      spacing: 8,
      runSpacing: 4,
      children: [
        if (confirmDiscard) ...[
          TextButton(
            onPressed: () => setState(() => confirmDiscard = false),
            child: const Text('继续编辑'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(false),
            style: FilledButton.styleFrom(
              backgroundColor: c.danger,
              shape: button,
            ),
            child: const Text('放弃修改'),
          ),
        ] else ...[
          TextButton(
            onPressed: saving ? null : close,
            style: TextButton.styleFrom(foregroundColor: c.inkBody),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: !changed || saving ? null : save,
            style: FilledButton.styleFrom(
              shape: button,
              minimumSize: const Size(80, 44),
            ),
            child: Text(saving ? '保存中…' : '保存'),
          ),
        ],
      ],
    );
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) close();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyS, control: true): save,
          const SingleActivator(LogicalKeyboardKey.escape): close,
        },
        child: Focus(
          autofocus: true,
          child: MediaQuery(
            data: media.copyWith(disableAnimations: widget.reduced),
            child: SafeArea(
              child: Padding(
                padding: media.viewInsets + EdgeInsets.all(phone ? 0 : 20),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: phone ? double.infinity : 528,
                    ),
                    child: Material(
                      color: c.surface,
                      clipBehavior: Clip.antiAlias,
                      borderRadius: BorderRadius.circular(phone ? 0 : 10),
                      child: Column(
                        mainAxisSize: phone
                            ? MainAxisSize.max
                            : MainAxisSize.min,
                        children: [
                          Padding(
                            padding: const EdgeInsets.fromLTRB(24, 12, 12, 12),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        profile.isRemote ? '订阅详情' : '配置详情',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          fontSize: 19,
                                          color: c.ink,
                                        ),
                                      ),
                                      Text(
                                        '${profile.sourceType.label}  ·  ${profile.proxyCount} 个节点  ·  ${profile.groupCount} 个代理组',
                                        style: TextStyle(
                                          color: c.inkMuted,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                HomeAction(
                                  '关闭',
                                  Icons.close,
                                  saving ? null : close,
                                ),
                              ],
                            ),
                          ),
                          const Divider(),
                          Flexible(
                            fit: phone ? FlexFit.tight : FlexFit.loose,
                            child: body(c),
                          ),
                          const Divider(),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 20,
                              vertical: 12,
                            ),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [Flexible(child: actions)],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
