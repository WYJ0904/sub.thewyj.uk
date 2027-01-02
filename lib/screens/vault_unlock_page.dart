import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../task13/bridge.dart';
import '../task13/storage.dart';
import '../theme/meridian_theme.dart';
import '../widgets/home_controls.dart';
import 'lan_pairing_page.dart' show verifyLanPeer;

class VaultUnlockPage extends StatefulWidget {
  const VaultUnlockPage({
    super.key,
    required this.hub,
    required this.destination,
    required this.english,
    required this.back,
  });
  final SettingsHub hub;
  final String destination;
  final bool english;
  final VoidCallback back;
  @override
  State<VaultUnlockPage> createState() => _VaultUnlockPageState();
}

class _VaultUnlockPageState extends State<VaultUnlockPage>
    with WidgetsBindingObserver {
  final pass = TextEditingController(), repeat = TextEditingController();
  final first = FocusNode(), second = FocusNode();
  final scroll = ScrollController();
  late bool existing = AtomicFile(widget.hub.file).exists;
  bool showPass = false;
  bool showRepeat = false;
  String error = '';
  String t(String zh, String en) => widget.english ? en : zh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void clear() {
    pass.clear();
    repeat.clear();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      clear();
      if (mounted && (error.isNotEmpty || showPass || showRepeat)) {
        setState(() {
          error = '';
          showPass = false;
          showRepeat = false;
        });
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    pass.dispose();
    repeat.dispose();
    first.dispose();
    second.dispose();
    scroll.dispose();
    super.dispose();
  }

  void back() {
    if (widget.hub.working) return;
    clear();
    widget.back();
  }

  void submit() {
    final owner = widget.hub;
    if (owner.working || owner.vault != null) return;
    final present = AtomicFile(owner.file).exists;
    if (present != existing) {
      clear();
      setState(() {
        existing = present;
        error = t(
          '资料库状态已变化，请重新确认。',
          'The library has changed. Check before continuing.',
        );
      });
      return;
    }
    final value = pass.text;
    if (value.runes.length < 12 || value.length > 1024) {
      setState(
        () => error = value.length > 1024
            ? t('口令过长。', 'Passphrase too long.')
            : t('请输入至少 12 个字符的口令。', 'Enter at least 12 characters.'),
      );
      first.requestFocus();
      return;
    }
    if (!existing && value != repeat.text) {
      setState(() => error = t('两次口令不一致。', 'Passphrases do not match.'));
      second.requestFocus();
      return;
    }
    FocusScope.of(context).unfocus();
    setState(() => error = '');
    final denied = t(
      '无法解锁。请核对口令，或检查资料库是否损坏。',
      'Cannot unlock. Check the passphrase and library integrity.',
    );
    final failed = t(
      '无法创建资料库，请检查本机存储。',
      'Unable to create the library. Check device storage.',
    );
    final io = t(
      '无法读写资料库，请检查存储权限。',
      'Cannot access the library. Check storage permissions.',
    );
    unawaited(
      owner.perform(() async {
        try {
          await owner.unlock(
            value,
            (peer, code) => verifyLanPeer(owner, peer, code),
          );
          clear();
        } on FileSystemException {
          if (mounted) setState(() => error = io);
        } catch (_) {
          if (mounted) setState(() => error = present ? denied : failed);
        }
        return '';
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context), busy = widget.hub.working;
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final muted = TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted);
    Widget input(bool confirm) {
      final label = confirm
          ? t('确认口令', 'Confirm passphrase')
          : t('本机口令', 'Local passphrase');
      return TextField(
        key: ValueKey(confirm ? 'vault-repeat' : 'vault-pass'),
        focusNode: confirm ? second : first,
        controller: confirm ? repeat : pass,
        enabled: !busy,
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        obscureText: confirm ? !showRepeat : !showPass,
        smartQuotesType: SmartQuotesType.disabled,
        smartDashesType: SmartDashesType.disabled,
        keyboardType: TextInputType.visiblePassword,
        textInputAction: !confirm && !existing
            ? TextInputAction.next
            : TextInputAction.done,
        onSubmitted: (_) {
          if (!confirm && !existing) {
            second.requestFocus();
          } else {
            submit();
          }
        },
        onChanged: (_) {
          if (error.isNotEmpty) setState(() => error = '');
        },
        style: TextStyle(fontSize: 15, color: c.ink),
        decoration: InputDecoration(
          hintText: label,
          hintStyle: TextStyle(fontSize: 14, color: c.inkMuted),
          prefixIcon: Icon(
            confirm ? Icons.check : Icons.key_outlined,
            size: 19,
            color: c.inkMuted,
          ),
          suffixIcon: IconButton(
            tooltip: (confirm ? showRepeat : showPass)
                ? t('隐藏口令', 'Hide passphrase')
                : t('显示口令', 'Show passphrase'),
            onPressed: busy
                ? null
                : () => setState(() {
                    if (confirm) {
                      showRepeat = !showRepeat;
                    } else {
                      showPass = !showPass;
                    }
                  }),
            icon: Icon(
              (confirm ? showRepeat : showPass)
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              size: 19,
              color: c.inkMuted,
            ),
          ),
          filled: true,
          fillColor: c.surfaceSubtle,
          contentPadding: const EdgeInsets.symmetric(
            vertical: 16,
            horizontal: 14,
          ),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: BorderSide.none,
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(7),
            borderSide: BorderSide(color: c.accent),
          ),
        ),
      );
    }

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) back();
      },
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): back},
        child: Focus(
          autofocus: true,
          child: LayoutBuilder(
            builder: (ctx, box) {
              final tall = box.maxHeight >= 560;
              return SizedBox.expand(
                child: SingleChildScrollView(
                  controller: scroll,
                  padding: EdgeInsets.fromLTRB(
                    wide ? 32 : 16,
                    wide ? 20 : 8,
                    wide ? 32 : 16,
                    24,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          HomeAction(
                            t('返回', 'Back'),
                            Icons.arrow_back,
                            busy ? null : back,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              widget.destination,
                              style: TextStyle(
                                color: c.ink,
                                fontSize: wide ? 20 : 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      SizedBox(
                        height: tall
                            ? (box.maxHeight * (existing ? 0.22 : 0.16)).clamp(
                                36.0,
                                144.0,
                              )
                            : 12,
                      ),
                      Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 374),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              if (tall) ...[
                                Icon(
                                  existing
                                      ? Icons.lock_outline_rounded
                                      : Icons.lock_open_rounded,
                                  size: 34,
                                  color: c.accent,
                                ),
                                const SizedBox(height: 16),
                              ],
                              Text(
                                existing
                                    ? t('解锁本机资料库', 'Unlock local library')
                                    : t('创建本机加密资料库', 'Create local library'),
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 21,
                                  color: c.ink,
                                ),
                              ),
                              const SizedBox(height: 9),
                              Text(
                                existing
                                    ? t(
                                        '请使用本机口令。备份文件和 WebDAV 可另设口令。',
                                        'Your local passphrase may differ from your backup and WebDAV passphrases.',
                                      )
                                    : t(
                                        '至少 12 个字符。口令无法重置，请妥善保管。',
                                        'Use at least 12 characters. The passphrase cannot be reset.',
                                      ),
                                textAlign: TextAlign.center,
                                style: muted,
                              ),
                              const SizedBox(height: 22),
                              input(false),
                              if (!existing) ...[
                                const SizedBox(height: 12),
                                input(true),
                              ],
                              if (error.isNotEmpty)
                                Semantics(
                                  liveRegion: true,
                                  child: Padding(
                                    padding: const EdgeInsets.only(top: 10),
                                    child: Text(
                                      error,
                                      style: muted.copyWith(color: c.danger),
                                    ),
                                  ),
                                ),
                              const SizedBox(height: 18),
                              FilledButton(
                                key: const ValueKey('vault-submit'),
                                style: FilledButton.styleFrom(
                                  minimumSize: const Size(120, 46),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(7),
                                  ),
                                ),
                                onPressed: busy ? null : submit,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    if (busy) ...[
                                      const SizedBox.square(
                                        dimension: 15,
                                        child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                    ],
                                    Flexible(
                                      child: Text(
                                        busy
                                            ? t('处理中…', 'Working…')
                                            : existing
                                            ? t('解锁', 'Unlock')
                                            : t('创建', 'Create'),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
