import 'mihomo_models.dart';

/// Meridian V2.0 双模式术语映射表（纯展示层，零副作用）。
///
/// - 专业模式（`simple == false`）：完整保留 V1.5.3 既有标准技术名称。
/// - 简洁模式（`simple == true`）：使用负责人已确认的易懂命名。
///   保留「节点」「订阅」「规则」「全局」等通用术语，绝不自创替代词。
abstract final class UiTerminology {
  /// 出站模式显示名。
  static String outboundMode(MihomoMode mode, {required bool simple}) =>
      switch (mode) {
        MihomoMode.rule => '规则',
        MihomoMode.global => '全局',
        MihomoMode.direct => simple ? '不代理' : '直连',
      };

  /// 首页直连标题。
  static String directTitle({required bool simple}) =>
      simple ? '不代理' : '直连模式';

  /// Windows 系统代理名称。
  static String systemProxy({required bool simple}) =>
      simple ? '应用网络管理' : '系统代理';

  /// Windows 系统代理透明帮助角标说明。
  static const String systemProxyHelp =
      '接管浏览器和大多数常用应用的联网，不修改其他设备设置。';

  /// Windows TUN 虚拟网卡名称。
  static String tun({required bool simple}) =>
      simple ? '接管设备网络' : '虚拟网卡 TUN';

  /// Windows TUN 透明帮助角标说明。
  static const String tunHelp =
      '让这台电脑上所有应用的联网都按规则处理，首次开启可能需要系统授权。';

  /// Android VPN 透明帮助角标说明。
  static const String androidVpnHelp =
      '通过系统 VPN 安全地接管本机应用联网，开启时可能需要点选授权。';

  /// 不使用代理（直连）透明帮助角标说明。
  static const String directHelp = '所有流量直接联网，不经过代理节点。';

  /// 活跃连接页面名称。
  static String connectionsTitle({required bool simple}) =>
      simple ? '正在联网的应用' : '活跃连接';

  /// 桌面侧栏中的连接入口名称。
  static String connectionsNav({required bool simple}) =>
      simple ? '正在联网的应用' : '连接';

  /// 日志与诊断页面名称。
  static String logsTitle({required bool simple}) =>
      simple ? '智能诊断' : '日志与诊断';

  /// 网络与 DNS 页面名称。
  static String networkTitle({required bool simple}) =>
      simple ? '网络设置' : '网络与 DNS';

  /// 订阅添加动作名称。
  static String addSubscription({required bool simple}) =>
      simple ? '添加订阅' : '导入订阅';

  /// 订阅来源区分标签。
  static String profileSourceLabel({
    required bool isRemote,
    required bool simple,
  }) => isRemote ? (simple ? '远程订阅' : '远程 URL') : '本地配置';

  /// 一键恢复推荐设置标题。
  static const String restoreRecommendedTitle = '恢复推荐网络设置';

  /// 一键恢复推荐设置说明（明确与恢复出厂设置区分）。
  static const String restoreRecommendedNote =
      '仅恢复联网方式、路由与自动 DNS 设置，保留全部订阅、节点、收藏、同步记录、历史数据与账户配置。';
}
