/// 原型全部使用模拟数据（RFC 5737 / 文档保留 IP 段），不操作真实系统代理、TUN 或 VPN。
enum ProxyDemoState {
  disconnected('未连接'),
  connecting('正在连接'),
  connected('已连接'),
  switching('切换节点'),
  failed('连接失败'),
  offline('无网络'),
  unknownExit('未知出口');

  const ProxyDemoState(this.label);
  final String label;
}

enum OutboundMode {
  rule('规则'),
  global('全局'),
  direct('直连');

  const OutboundMode(this.label);
  final String label;
}

/// 10 大独立功能页（并集覆盖 Clash Party 2.0.6 与 Clash Meta for Android v2.11.39）
enum NavTab {
  home('首页'),
  nodes('节点与代理组'),
  subscriptions('订阅与配置'),
  rules('规则及规则集'),
  connections('活跃连接'),
  networkDns('网络与 DNS'),
  overrides('配置覆写'),
  logs('日志与诊断'),
  settings('设置'),
  tools('高级工具');

  const NavTab(this.label);
  final String label;
}

/// Android 移动端底部导航 5 项入口
enum MobileRootTab {
  home('首页'),
  nodes('节点'),
  subscriptions('订阅'),
  connections('连接'),
  more('更多');

  const MobileRootTab(this.label);
  final String label;
}

class MockRegion {
  const MockRegion({
    required this.code,
    required this.name,
    required this.shortName,
    required this.mockIp,
    required this.city,
    required this.isp,
    required this.defaultNode,
    required this.baseLatencyMs,
  });

  final String code;
  final String name;
  final String shortName;
  final String mockIp;
  final String city;
  final String isp;
  final String defaultNode;
  final int baseLatencyMs;
}

/// 香港、台湾、澳门、中国使用完全独立名称与独立旗帜，不得合并或替换。
const List<MockRegion> kMockRegions = [
  MockRegion(
    code: 'HK',
    name: '香港',
    shortName: '香港',
    mockIp: '203.0.113.18',
    city: '香港 · 葵涌',
    isp: 'AS64512 模拟线路',
    defaultNode: '🇭🇰 香港 · 专线 01 ⚡',
    baseLatencyMs: 34,
  ),
  MockRegion(
    code: 'TW',
    name: '台湾',
    shortName: '台湾',
    mockIp: '198.51.100.24',
    city: '台北 · 信义',
    isp: 'AS64513 模拟线路',
    defaultNode: '🇹\uFE0F🇼 台湾 · 家宽 02 🎬',
    baseLatencyMs: 48,
  ),
  MockRegion(
    code: 'MO',
    name: '澳门',
    shortName: '澳门',
    mockIp: '192.0.2.36',
    city: '澳门 · 氹仔',
    isp: 'AS64514 模拟线路',
    defaultNode: '🇲🇴 澳门 · 直连 01',
    baseLatencyMs: 41,
  ),
  MockRegion(
    code: 'CN',
    name: '中国',
    shortName: '中国',
    mockIp: '198.51.100.12',
    city: '上海 · 浦东',
    isp: 'AS64511 模拟线路',
    defaultNode: '🇨🇳 中国 · 回国 01',
    baseLatencyMs: 22,
  ),
  MockRegion(
    code: 'JP',
    name: '日本',
    shortName: '日本',
    mockIp: '203.0.113.65',
    city: '东京 · 涩谷',
    isp: 'AS64515 模拟线路',
    defaultNode: '🇯🇵 日本 · 东京 03 🎮',
    baseLatencyMs: 62,
  ),
  MockRegion(
    code: 'US',
    name: '美国',
    shortName: '美国',
    mockIp: '198.51.100.91',
    city: '洛杉矶',
    isp: 'AS64516 模拟线路',
    defaultNode: '🇺🇸 美国 · 西岸 01 🤖',
    baseLatencyMs: 148,
  ),
  MockRegion(
    code: 'SG',
    name: '新加坡',
    shortName: '新加坡',
    mockIp: '192.0.2.104',
    city: '新加坡 · 裕廊',
    isp: 'AS64517 模拟线路',
    defaultNode: '🇸🇬 新加坡 · 优化 02 🚀',
    baseLatencyMs: 56,
  ),
  MockRegion(
    code: 'GB',
    name: '英国',
    shortName: '英国',
    mockIp: '203.0.113.142',
    city: '伦敦',
    isp: 'AS64518 模拟线路',
    defaultNode: '🇬🇧 英国 · 伦敦 01',
    baseLatencyMs: 189,
  ),
  MockRegion(
    code: 'DE',
    name: '德国',
    shortName: '德国',
    mockIp: '198.51.100.175',
    city: '法兰克福',
    isp: 'AS64519 模拟线路',
    defaultNode: '🇩🇪 德国 · 法兰克福 02',
    baseLatencyMs: 176,
  ),
  MockRegion(
    code: 'KR',
    name: '韩国',
    shortName: '韩国',
    mockIp: '192.0.2.208',
    city: '首尔',
    isp: 'AS64520 模拟线路',
    defaultNode: '🇰🇷 韩国 · 首尔 01',
    baseLatencyMs: 74,
  ),
];

class MockNode {
  const MockNode({
    required this.name,
    required this.regionCode,
    required this.protocol,
    required this.latencyMs,
    this.isUdp = true,
  });

  final String name;
  final String regionCode;
  final String protocol;
  final int latencyMs;
  final bool isUdp;
}

class MockProxyGroup {
  const MockProxyGroup({
    required this.name,
    required this.type,
    required this.nodes,
  });

  final String name;
  final String type;
  final List<MockNode> nodes;
}

const List<MockProxyGroup> kMockGroups = [
  MockProxyGroup(
    name: '⚡ 代理策略',
    type: '手动选择',
    nodes: [
      MockNode(name: '🇭🇰 香港 · 专线 01 ⚡', regionCode: 'HK', protocol: 'VLESS', latencyMs: 34),
      MockNode(name: '🇭🇰 香港 · 均衡 02 1️⃣', regionCode: 'HK', protocol: 'Trojan', latencyMs: 42),
      MockNode(name: '🇹\uFE0F🇼 台湾 · 家宽 02 🎬', regionCode: 'TW', protocol: 'Hysteria2', latencyMs: 48),
      MockNode(name: '🇲🇴 澳门 · 直连 01', regionCode: 'MO', protocol: 'Shadowsocks', latencyMs: 41),
      MockNode(name: '🇨🇳 中国 · 回国 01', regionCode: 'CN', protocol: 'VLESS', latencyMs: 22),
      MockNode(name: '🇯🇵 日本 · 东京 03 🎮', regionCode: 'JP', protocol: 'VLESS', latencyMs: 62),
      MockNode(name: '🇸🇬 新加坡 · 优化 02 🚀', regionCode: 'SG', protocol: 'AnyTLS', latencyMs: 56),
      MockNode(name: '🇰🇷 韩国 · 首尔 01', regionCode: 'KR', protocol: 'Trojan', latencyMs: 74),
      MockNode(name: '🇺🇸 美国 · 西岸 01 🤖', regionCode: 'US', protocol: 'VLESS', latencyMs: 148),
      MockNode(name: '🇬🇧 英国 · 伦敦 01', regionCode: 'GB', protocol: 'TUIC', latencyMs: 189),
      MockNode(name: '🇩🇪 德国 · 法兰克福 02', regionCode: 'DE', protocol: 'Shadowsocks', latencyMs: 176),
      MockNode(name: '🇺🇸 美国 · 备用 04 👩‍💻', regionCode: 'US', protocol: 'Trojan', latencyMs: -1, isUdp: false),
    ],
  ),
  MockProxyGroup(
    name: '🚀 自动优选',
    type: 'URL 测速',
    nodes: [
      MockNode(name: '🇭🇰 香港 · 专线 01 ⚡', regionCode: 'HK', protocol: 'VLESS', latencyMs: 34),
      MockNode(name: '🇨🇳 中国 · 回国 01', regionCode: 'CN', protocol: 'VLESS', latencyMs: 22),
      MockNode(name: '🇲🇴 澳门 · 直连 01', regionCode: 'MO', protocol: 'Shadowsocks', latencyMs: 41),
      MockNode(name: '🇹\uFE0F🇼 台湾 · 家宽 02 🎬', regionCode: 'TW', protocol: 'Hysteria2', latencyMs: 48),
      MockNode(name: '🇸🇬 新加坡 · 优化 02 🚀', regionCode: 'SG', protocol: 'AnyTLS', latencyMs: 56),
      MockNode(name: '🇯🇵 日本 · 东京 03 🎮', regionCode: 'JP', protocol: 'VLESS', latencyMs: 62),
    ],
  ),
  MockProxyGroup(
    name: '🎬 流媒体',
    type: '手动选择',
    nodes: [
      MockNode(name: '🇹\uFE0F🇼 台湾 · 家宽 02 🎬', regionCode: 'TW', protocol: 'Hysteria2', latencyMs: 48),
      MockNode(name: '🇯🇵 日本 · 东京 03 🎮', regionCode: 'JP', protocol: 'VLESS', latencyMs: 62),
      MockNode(name: '🇸🇬 新加坡 · 优化 02 🚀', regionCode: 'SG', protocol: 'AnyTLS', latencyMs: 56),
      MockNode(name: '🇭🇰 香港 · 专线 01 ⚡', regionCode: 'HK', protocol: 'VLESS', latencyMs: 34),
      MockNode(name: '🇺🇸 美国 · 西岸 01 🤖', regionCode: 'US', protocol: 'VLESS', latencyMs: 148),
    ],
  ),
];

class MockSubscription {
  const MockSubscription({
    required this.name,
    required this.provider,
    required this.usedGb,
    required this.totalGb,
    required this.expiresAt,
    required this.updatedAt,
    required this.nodeCount,
    required this.active,
  });

  final String name;
  final String provider;
  final double usedGb;
  final double totalGb;
  final String expiresAt;
  final String updatedAt;
  final int nodeCount;
  final bool active;

  double get remainingGb => (totalGb - usedGb).clamp(0, totalGb);
  double get usageRatio => totalGb == 0 ? 0 : (usedGb / totalGb).clamp(0, 1);
}

const List<MockSubscription> kMockSubscriptions = [
  MockSubscription(
    name: '主用模拟订阅',
    provider: 'example.invalid（演示源）',
    usedGb: 184.6,
    totalGb: 500.0,
    expiresAt: '2027-06-30',
    updatedAt: '今天 18:10',
    nodeCount: 28,
    active: true,
  ),
  MockSubscription(
    name: '备用演示配置',
    provider: 'backup.example.invalid',
    usedGb: 22.4,
    totalGb: 120.0,
    expiresAt: '2027-03-15',
    updatedAt: '昨天 21:44',
    nodeCount: 12,
    active: false,
  ),
  MockSubscription(
    name: '本地 YAML 草案',
    provider: 'local://demo-rules.yaml',
    usedGb: 0,
    totalGb: 0,
    expiresAt: '本地文件',
    updatedAt: '12-27 14:20',
    nodeCount: 6,
    active: false,
  ),
];

class MockRequestItem {
  const MockRequestItem({
    required this.host,
    required this.network,
    required this.rule,
    required this.chain,
    required this.process,
    required this.downKb,
    required this.upKb,
    required this.time,
  });

  final String host;
  final String network;
  final String rule;
  final String chain;
  final String process;
  final double downKb;
  final double upKb;
  final String time;
}

const List<MockRequestItem> kMockRequests = [
  MockRequestItem(
    host: 'api.github.com:443',
    network: 'TCP',
    rule: 'RuleSet(dev)',
    chain: '⚡ 代理策略 → 🇭🇰 香港 · 专线 01',
    process: 'Code.exe',
    downKb: 1420.5,
    upKb: 128.4,
    time: '19:26:12',
  ),
  MockRequestItem(
    host: 'cdn.example.invalid:443',
    network: 'QUIC',
    rule: 'GeoSite(global)',
    chain: '⚡ 代理策略 → 🇭🇰 香港 · 专线 01',
    process: 'chrome.exe',
    downKb: 3824.0,
    upKb: 96.2,
    time: '19:26:10',
  ),
  MockRequestItem(
    host: 'dns.alidns.com:443',
    network: 'TCP',
    rule: 'GeoIP(CN)',
    chain: '🇨🇳 直连 DIRECT',
    process: 'mihomo.exe',
    downKb: 14.2,
    upKb: 8.6,
    time: '19:26:08',
  ),
  MockRequestItem(
    host: 'fonts.gstatic.com:443',
    network: 'TCP',
    rule: 'Match',
    chain: '⚡ 代理策略 → 🇹\uFE0F🇼 台湾 · 家宽 02',
    process: 'chrome.exe',
    downKb: 642.8,
    upKb: 19.3,
    time: '19:26:04',
  ),
  MockRequestItem(
    host: 'telemetry.invalid:443',
    network: 'UDP',
    rule: 'DomainKeyword(reject)',
    chain: '拦截 REJECT',
    process: 'svchost.exe',
    downKb: 0.0,
    upKb: 0.0,
    time: '19:26:01',
  ),
  MockRequestItem(
    host: 'mirror.tuna.tsinghua.edu.cn:443',
    network: 'TCP',
    rule: 'GeoSite(CN)',
    chain: '🇨🇳 直连 DIRECT',
    process: 'flutter.bat',
    downKb: 5210.4,
    upKb: 64.1,
    time: '19:25:55',
  ),
];

class MockRuleItem {
  const MockRuleItem({
    required this.type,
    required this.payload,
    required this.policy,
    required this.hits,
  });

  final String type;
  final String payload;
  final String policy;
  final int hits;
}

const List<MockRuleItem> kMockRules = [
  MockRuleItem(type: 'RULE-SET', payload: 'reject-domain', policy: 'REJECT', hits: 142),
  MockRuleItem(type: 'RULE-SET', payload: 'applications', policy: 'DIRECT', hits: 86),
  MockRuleItem(type: 'DOMAIN-SUFFIX', payload: 'github.com', policy: '代理策略', hits: 318),
  MockRuleItem(type: 'RULE-SET', payload: 'private-cidr', policy: 'DIRECT', hits: 64),
  MockRuleItem(type: 'RULE-SET', payload: 'openai', policy: '代理策略', hits: 51),
  MockRuleItem(type: 'GEOSITE', payload: 'cn', policy: 'DIRECT', hits: 924),
  MockRuleItem(type: 'GEOIP', payload: 'CN', policy: 'DIRECT', hits: 214),
  MockRuleItem(type: 'MATCH', payload: '兜底规则', policy: '代理策略', hits: 109),
];

class MockRuleProvider {
  const MockRuleProvider({
    required this.name,
    required this.behavior,
    required this.format,
    required this.count,
    required this.updatedAt,
  });

  final String name;
  final String behavior;
  final String format;
  final int count;
  final String updatedAt;
}

const List<MockRuleProvider> kMockRuleProviders = [
  MockRuleProvider(name: 'reject-domain', behavior: 'domain', format: 'mrs', count: 48210, updatedAt: '今天 12:00'),
  MockRuleProvider(name: 'applications', behavior: 'classical', format: 'yaml', count: 184, updatedAt: '今天 12:00'),
  MockRuleProvider(name: 'private-cidr', behavior: 'ipcidr', format: 'mrs', count: 24, updatedAt: '昨天 20:00'),
  MockRuleProvider(name: 'openai', behavior: 'classical', format: 'yaml', count: 38, updatedAt: '今天 12:00'),
];

class MockOverrideItem {
  const MockOverrideItem({
    required this.name,
    required this.type,
    required this.scope,
    required this.enabled,
    required this.updatedAt,
  });

  final String name;
  final String type; // YAML / JS
  final String scope; // 全局 / 订阅级
  final bool enabled;
  final String updatedAt;
}

const List<MockOverrideItem> kMockOverrides = [
  MockOverrideItem(name: 'DNS 防泄漏基线模板', type: 'YAML', scope: '全局', enabled: true, updatedAt: '今天 18:05'),
  MockOverrideItem(name: '校园网测速并发限流脚本', type: 'JS', scope: '全局', enabled: true, updatedAt: '昨天 16:40'),
  MockOverrideItem(name: '自定义工作域名直连', type: 'YAML', scope: '订阅级', enabled: false, updatedAt: '12-26 11:12'),
];

class MockLogItem {
  const MockLogItem({
    required this.level,
    required this.time,
    required this.message,
  });

  final String level;
  final String time;
  final String message;
}

const List<MockLogItem> kMockLogs = [
  MockLogItem(
    level: 'INFO',
    time: '19:26:12',
    message: '[模拟] 原型界面已就绪（R2），未修改系统代理、TUN 或 VPN。',
  ),
  MockLogItem(
    level: 'INFO',
    time: '19:26:13',
    message: '[模拟] 当前默认内核占位：Mihomo v1.19.34（未接入真实进程）。',
  ),
  MockLogItem(
    level: 'DEBUG',
    time: '19:26:14',
    message: '[模拟] 旗帜球 GLSL 片元着色器初始化完成（逐像素球面光影）。',
  ),
  MockLogItem(
    level: 'WARN',
    time: '19:26:16',
    message: '[模拟] 节点「美国 · 备用 04」测速超时（示例异常状态）。',
  ),
  MockLogItem(
    level: 'ERROR',
    time: '19:26:19',
    message: '[模拟] 演示错误：握手超时（仅 UI 状态预览，无真实网络请求）。',
  ),
];

class MockTrafficRank {
  const MockTrafficRank(this.name, this.downMb, this.upMb);
  final String name;
  final double downMb;
  final double upMb;
}

const List<MockTrafficRank> kMockTrafficRanks = [
  MockTrafficRank('chrome.exe', 1248.4, 96.2),
  MockTrafficRank('Code.exe', 418.2, 54.8),
  MockTrafficRank('flutter.bat', 312.6, 18.4),
  MockTrafficRank('mihomo.exe', 42.1, 14.5),
];
