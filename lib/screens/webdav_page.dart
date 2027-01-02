import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../task13/bridge.dart';
import '../task13/dav.dart';
import '../theme/meridian_theme.dart';
import '../widgets/preference_rows.dart';

class WebDavPage extends StatefulWidget {
  const WebDavPage({
    super.key,
    required this.hub,
    required this.field,
    required this.english,
    required this.back,
    required this.lock,
  });
  final SettingsHub hub;
  // Owned by ControlPanel. Its existing lock handler clears the whole draft.
  final TextEditingController Function(String) field;
  final bool english;
  final VoidCallback back, lock;

  @override
  State<WebDavPage> createState() => _WebDavPageState();
}

class _WebDavPageState extends State<WebDavPage> with WidgetsBindingObserver {
  SettingsHub get hub => widget.hub;
  String t(String zh, String en) => widget.english ? en : zh;
  String value(String key) => widget.field(key).text;
  String? problem;
  late bool showFields;
  final _revealed = <String>{};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    showFields = hub.cloud == null || value('url').isNotEmpty;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted) {
      widget.field('password').clear();
      widget.field('phrase').clear();
      if (_revealed.isNotEmpty) setState(_revealed.clear);
    }
  }

  void invalidate() {
    if (hub.cloud == null) return;
    hub.cloud = null;
    if (hub.target == 'dav') {
      hub.target = null;
      hub.schedule(0);
    }
  }

  void edited(String _) {
    if (problem == null && hub.cloud == null && hub.status.isEmpty) return;
    final verified = hub.cloud != null;
    invalidate();
    setState(() => problem = null);
    hub.status = verified
        ? t('连接信息已修改，请重新测试。', 'Details changed. Test the connection again.')
        : '';
    hub.changed();
  }

  void testConnection() {
    if (hub.working) return;
    FocusScope.of(context).unfocus();
    final owner = hub;
    final vault = owner.vault;
    if (vault == null) return;
    final uri = Uri.tryParse(value('url').trim());
    final folder = value('folder').trim();
    final user = value('user');
    final password = value('password');
    final phrase = value('phrase');
    String? error;
    if (uri == null ||
        !uri.isScheme('https') ||
        uri.host.isEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        uri.userInfo.isNotEmpty) {
      error = t(
        '请输入 HTTPS 服务器地址，不要包含账号、密码或查询参数。',
        'Enter an HTTPS server URL without credentials, query or fragment.',
      );
    } else if (folder.isEmpty) {
      error = t('请填写同步目录。', 'Enter a sync folder.');
    } else if (user.trim().isEmpty || user.contains(':') || password.isEmpty) {
      error = t(
        '请填写有效的用户名和 WebDAV 密码。',
        'Enter a valid username and WebDAV password.',
      );
    } else if (phrase.runes.length < 12) {
      error = t(
        '加密口令至少需要 12 个字符。',
        'Use at least 12 characters for the passphrase.',
      );
    }
    setState(() => problem = error);
    if (error != null || uri == null) return;
    final success = t(
      '服务器可访问。测试未写入文件。',
      'Server accessible. The test wrote no files.',
    );
    final invalid = t(
      '请检查服务器地址和同步目录格式。',
      'Check your server address and folder format.',
    );
    unawaited(
      owner.perform(() async {
        final WebDav client;
        try {
          client = WebDav(
            vault,
            uri,
            folder,
            user,
            password,
            phrase,
            english: widget.english,
          );
        } catch (_) {
          return invalid;
        }
        try {
          await client.test();
        } catch (_) {
          if (mounted && identical(owner.vault, vault)) invalidate();
          rethrow;
        }
        if (!identical(owner.vault, vault)) return '';
        owner.cloud = client;
        return success;
      }),
    );
  }

  void sync() {
    final owner = hub;
    if (owner.working || owner.cloud == null) return;
    FocusScope.of(context).unfocus();
    unawaited(
      owner.perform(() async {
        owner.schedule(0);
        owner.target = 'dav';
        return owner.synchronize();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final busy = hub.working;
    final verified = hub.cloud != null;
    final note = TextStyle(fontSize: 13, height: 1.55, color: c.inkMuted);
    Widget input(
      String id,
      String label,
      String hint,
      IconData icon, {
      bool secret = false,
    }) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: TextStyle(
            color: c.ink,
            fontSize: 14,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 7),
        TextField(
          key: ValueKey('dav-$id'),
          controller: widget.field(id),
          onChanged: edited,
          enabled: !busy,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          obscureText: secret && !_revealed.contains(id),
          keyboardType: id == 'url'
              ? TextInputType.url
              : secret
              ? TextInputType.visiblePassword
              : TextInputType.text,
          textInputAction: id == 'phrase'
              ? TextInputAction.done
              : TextInputAction.next,
          style: TextStyle(fontSize: 14, color: c.ink),
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: c.surfaceSubtle,
            prefixIcon: Icon(icon, size: 18, color: c.inkMuted),
            suffixIcon: secret
                ? IconButton(
                    tooltip: _revealed.contains(id)
                        ? t('隐藏', 'Hide')
                        : t('显示', 'Show'),
                    onPressed: busy
                        ? null
                        : () => setState(() {
                            if (!_revealed.add(id)) _revealed.remove(id);
                          }),
                    icon: Icon(
                      _revealed.contains(id)
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                      size: 18,
                      color: c.inkMuted,
                    ),
                  )
                : null,
            hintStyle: TextStyle(fontSize: 14, color: c.inkMuted),
            hintText: hint,
            contentPadding: const EdgeInsets.symmetric(
              vertical: 15,
              horizontal: 12,
            ),
            border: OutlineInputBorder(
              borderSide: BorderSide.none,
              borderRadius: BorderRadius.circular(7),
            ),
          ),
        ),
      ],
    );
    Widget pair(Widget first, Widget second) => LayoutBuilder(
      builder: (ctx, box) {
        if (box.maxWidth < 650 || MediaQuery.textScalerOf(ctx).scale(14) > 18) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [first, const SizedBox(height: 16), second],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: first),
            const SizedBox(width: 22),
            Expanded(child: second),
          ],
        );
      },
    );
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(7),
    );
    Widget primary(String label, VoidCallback action) => FilledButton(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(92, 44),
      ),
      onPressed: busy ? null : action,
      child: Text(label),
    );
    return PreferenceLayout(
      showHeaderStatus: false,
      hub: hub,
      title: 'WebDAV',
      back: widget.back,
      lock: widget.lock,
      page: 4,
      english: widget.english,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 14, bottom: 6),
          child: Text(
            t(
              '仅连接证书有效的 HTTPS 服务器。锁定资料库后会清除登录信息。',
              'Use HTTPS with a valid certificate. Lock the library to clear credentials.',
            ),
            style: note,
          ),
        ),
        if (showFields || !verified) ...[
          PreferenceSection(
            t('服务器与账号', 'Server and account'),
            helpKey: const ValueKey("dav-help"),
            help: t(
              '测试连接只检查服务器是否可访问。首次同步时会读取已有数据，或在服务器上创建同步目录和加密文件。',
              'Testing checks access only. The first sync reads existing data or creates the folder and encrypted file on the server.',
            ),
            first: true,
          ),
          const SizedBox(height: 10),
          pair(
            input(
              'url',
              t('服务器地址', 'Server URL'),
              'https://example.org/dav/',
              Icons.link,
            ),
            input(
              'folder',
              t('同步目录', 'Sync folder'),
              t('例如 sync', 'e.g. sync'),
              Icons.folder_outlined,
            ),
          ),
          const SizedBox(height: 18),
          pair(
            input(
              'user',
              t('用户名', 'Username'),
              t('服务器账号', 'Server username'),
              Icons.person_outline,
            ),
            input(
              'password',
              t('WebDAV 密码', 'WebDAV password'),
              t('账号密码或应用专用密码', 'Account or app password'),
              Icons.lock_outline,
              secret: true,
            ),
          ),
          const SizedBox(height: 14),
          PreferenceSection(
            t('客户端加密', 'Client-side encryption'),
            help: t(
              '各台设备请使用同一个独立口令，与 WebDAV 登录密码分开。',
              'Use the same separate passphrase on all devices, distinct from your WebDAV password.',
            ),
          ),
          const SizedBox(height: 10),
          input(
            'phrase',
            t('加密口令', 'Encryption passphrase'),
            t('至少 12 个字符', 'At least 12 characters'),
            Icons.key_outlined,
            secret: true,
          ),
        ] else ...[
          PreferenceSection(
            t('本次解锁期间已验证服务器', 'Server verified for this session'),
            first: true,
            help: t(
              '测试连接只检查服务器是否可访问。首次同步时会读取已有数据，或在服务器上创建同步目录和加密文件。',
              'Testing checks access only. The first sync reads existing data or creates the folder and encrypted file on the server.',
            ),
          ),
          if (hub.cloud != null) ...[
            Builder(
              builder: (_) {
                final u = Uri.tryParse(value('url').trim());
                final f = value('folder').trim();
                final host = u != null && u.host.isNotEmpty
                    ? '${u.scheme}://${u.host}${u.hasPort ? ":${u.port}" : ""}'
                    : '';
                final summary = [
                  if (host.isNotEmpty) host,
                  if (f.isNotEmpty) f,
                ].join('  ·  ');
                if (summary.isEmpty) return const SizedBox.shrink();
                return Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: Text(summary, style: note),
                );
              },
            ),
          ],
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              onPressed: busy ? null : () => setState(() => showFields = true),
              child: Text(t('修改连接', 'Edit connection')),
            ),
          ),
        ],
        const SizedBox(height: 5),
        if (problem != null || hub.status.isNotEmpty)
          Semantics(
            liveRegion: true,
            child: Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                problem ?? hub.status,
                style: problem == null ? note : note.copyWith(color: c.danger),
              ),
            ),
          ),
        const SizedBox(height: 12),
        if (busy) const LinearProgressIndicator(minHeight: 2),
        const SizedBox(height: 6),
        Wrap(
          spacing: 10,
          runSpacing: 8,
          children: [
            if (verified) primary(t('立即同步', 'Sync now'), sync),
            if (!verified)
              primary(t('测试连接', 'Test connection'), testConnection)
            else if (showFields && value('url').isNotEmpty)
              TextButton(
                style: TextButton.styleFrom(
                  shape: shape,
                  minimumSize: const Size(80, 44),
                ),
                onPressed: busy ? null : testConnection,
                child: Text(t('重新测试', 'Test again')),
              ),
          ],
        ),
      ],
    );
  }
}
