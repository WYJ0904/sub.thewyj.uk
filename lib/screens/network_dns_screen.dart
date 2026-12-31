import 'package:material_ui/material_ui.dart';

import '../models/app_state.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

/// 网络与 DNS 页面：
/// - Windows：系统代理（手动/PAC/绕过/UWP）、TUN（协议栈/strict-route/防火墙/服务）、DNS/Fake-IP/Hosts、Sniffer
/// - Android：原生 VPN Service 细项（绕过私网/DNS 劫持/IPv6/分应用/SSID 按需连接）、DNS/Sniffer
class NetworkDnsScreen extends StatefulWidget {
  const NetworkDnsScreen({
    super.key,
    required this.state,
    required this.isDesktopLayout,
  });

  final PrototypeState state;
  final bool isDesktopLayout;

  @override
  State<NetworkDnsScreen> createState() => _NetworkDnsScreenState();
}

class _NetworkDnsScreenState extends State<NetworkDnsScreen> {
  bool _fakeIp = true;
  bool _respectRules = false;
  bool _preferH3 = false;
  bool _sniffer = true;
  bool _strictRoute = true;
  bool _bypassLan = true;
  bool _dnsHijack = true;
  String _sysProxyMode = '手动';

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final padH = widget.isDesktopLayout ? 20.0 : 14.0;

    return ListView(
      padding: EdgeInsets.fromLTRB(padH, 12, padH, 24),
      children: [
        const MeridianPageHeader(title: '网络与 DNS'),
        const SizedBox(height: 12),

        if (widget.isDesktopLayout) ...[
          const SectionHeader(title: '系统代理（Clash Party sysproxy.tsx 对齐）'),
          const SizedBox(height: 6),
          HairlinePanel(
            padding: EdgeInsets.zero,
            radius: MeridianRadii.lg,
            child: Column(
              children: [
                _Row(
                  title: '系统代理开关',
                  subtitle: widget.state.systemProxyEnabled
                      ? '当前模拟监听 127.0.0.1:7890（未修改真实 WinINet）'
                      : '已关闭',
                  trailing: Switch(
                    value: widget.state.systemProxyEnabled,
                    onChanged: widget.state.setSystemProxy,
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: '代理模式',
                  subtitle: '支持手动代理、PAC 脚本与默认绕过列表编辑',
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final m in const ['手动', 'PAC'])
                        Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: _ChoicePill(
                            label: m,
                            selected: _sysProxyMode == m,
                            onTap: () => setState(() => _sysProxyMode = m),
                          ),
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: 'UWP 回环豁免工具',
                  subtitle: '将在 LIC-02 许可核验后评估替换为 CheckNetIsolation.exe',
                  trailing: MeridianButton(
                    label: '打开',
                    compact: true,
                    onPressed: () =>
                        widget.state.notifyMockAction('原型阶段不启动外部提权工具'),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 14),
          const SectionHeader(title: '虚拟网卡 TUN（Clash Party tun.tsx 对齐）'),
          const SizedBox(height: 6),
          HairlinePanel(
            padding: EdgeInsets.zero,
            radius: MeridianRadii.lg,
            child: Column(
              children: [
                _Row(
                  title: 'TUN 开关',
                  subtitle: 'HelperService 管理、自动路由、防火墙重置与排除网段',
                  trailing: Switch(
                    value: widget.state.tunEnabled,
                    onChanged: widget.state.setTun,
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: '协议栈',
                  subtitle: 'gVisor / Mixed / System / Mips',
                  trailing: Wrap(
                    spacing: 4,
                    children: [
                      for (final s in const ['gvisor', 'mixed', 'system', 'mips'])
                        _ChoicePill(
                          label: s,
                          selected: widget.state.tunStack == s,
                          onTap: () => widget.state.setTunStack(s),
                        ),
                    ],
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: '严格路由（strict-route）',
                  subtitle: '防止多网卡下 DNS 与流量绕过 TUN',
                  trailing: Switch(
                    value: _strictRoute,
                    onChanged: (v) => setState(() => _strictRoute = v),
                  ),
                ),
              ],
            ),
          ),
        ] else ...[
          const SectionHeader(title: 'Android 原生 VPN Service & 分应用代理（CMFA 对齐）'),
          const SizedBox(height: 6),
          HairlinePanel(
            padding: EdgeInsets.zero,
            radius: MeridianRadii.lg,
            child: Column(
              children: [
                _Row(
                  title: 'Android VPN 服务',
                  subtitle: '使用原生 VpnService，不照搬 Windows 系统代理开关',
                  trailing: Switch(
                    value: widget.state.androidVpnEnabled,
                    onChanged: widget.state.setAndroidVpn,
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: '绕过私有网段',
                  subtitle: '局域网直连',
                  trailing: Switch(
                    value: _bypassLan,
                    onChanged: (v) => setState(() => _bypassLan = v),
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: 'DNS 劫持',
                  subtitle: '截获 53 端口 DNS 查询交由核心处理',
                  trailing: Switch(
                    value: _dnsHijack,
                    onChanged: (v) => setState(() => _dnsHijack = v),
                  ),
                ),
                Divider(height: 1, color: c.hairline),
                _Row(
                  title: '分应用代理 / 按需 SSID 排除',
                  subtitle: '允许/排除选定应用、导入导出、电池优化引导',
                  onTap: () => widget.state.notifyMockAction('请在真实运行模式配置分应用代理'),
                ),
              ],
            ),
          ),
        ],

        const SizedBox(height: 14),
        const SectionHeader(title: 'DNS 解析与 Fake-IP（dns.tsx 对齐）'),
        const SizedBox(height: 6),
        HairlinePanel(
          padding: EdgeInsets.zero,
          radius: MeridianRadii.lg,
          child: Column(
            children: [
              _Row(
                title: 'Fake-IP 增强模式',
                subtitle: '198.18.0.1/16 · 含 Filter 与 Fallback Filter 配置入口',
                trailing: Switch(
                  value: _fakeIp,
                  onChanged: (v) => setState(() => _fakeIp = v),
                ),
              ),
              Divider(height: 1, color: c.hairline),
              _Row(
                title: 'DNS 遵循分流规则（respect-rules）',
                subtitle: '注：需关注 FP-002 全局模式下远程 DoH 回环风险',
                trailing: Switch(
                  value: _respectRules,
                  onChanged: (v) => setState(() => _respectRules = v),
                ),
              ),
              Divider(height: 1, color: c.hairline),
              _Row(
                title: '优先 HTTP/3（prefer-h3）',
                subtitle: 'DoH 上游优先尝试 QUIC/H3',
                trailing: Switch(
                  value: _preferH3,
                  onChanged: (v) => setState(() => _preferH3 = v),
                ),
              ),
              Divider(height: 1, color: c.hairline),
              _Row(
                title: '清空 DNS 缓存',
                subtitle: '调用核心 dns.clearCache',
                trailing: MeridianButton(
                  label: '清空',
                  compact: true,
                  onPressed: () =>
                      widget.state.notifyMockAction('已模拟清空 DNS 缓存'),
                ),
              ),
            ],
          ),
        ),

        const SizedBox(height: 14),
        const SectionHeader(title: '域名嗅探 Sniffer（sniffer.tsx 对齐）'),
        const SizedBox(height: 6),
        HairlinePanel(
          padding: EdgeInsets.zero,
          radius: MeridianRadii.lg,
          child: _Row(
            title: '启用流量嗅探（HTTP / TLS / QUIC）',
            subtitle: '强制/跳过域名列表、parse-pure-ip 与 override-destination',
            trailing: Switch(
              value: _sniffer,
              onChanged: (v) => setState(() => _sniffer = v),
            ),
          ),
        ),
      ],
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.title,
    required this.subtitle,
    this.trailing,
    this.onTap,
  });

  final String title;
  final String subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(fontSize: 13.5, color: c.ink)),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(fontSize: 11.5, color: c.inkMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            if (trailing != null)
              trailing!
            else if (onTap != null)
              Icon(Icons.chevron_right, size: 17, color: c.inkMuted),
          ],
        ),
      ),
    );
  }
}

class _ChoicePill extends StatelessWidget {
  const _ChoicePill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: selected ? c.accentSoft : c.surfaceSubtle,
          borderRadius: BorderRadius.circular(MeridianRadii.xs),
          border: Border.all(color: selected ? c.accent : c.hairline),
        ),
        child: Text(
          label,
          style: monoStyle(
            context,
            size: 11,
            weight: selected ? FontWeight.w600 : FontWeight.w400,
            color: selected ? c.accent : c.inkBody,
          ),
        ),
      ),
    );
  }
}
