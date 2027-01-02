import 'dart:convert';

import '../core/log_redactor.dart';
import '../task13/records.dart';

class LibraryLabels {
  const LibraryLabels(this.english);
  final bool english;
  String t(String zh, String en) => english ? en : zh;
  String label(RecordItem item) {
    if (item.kind == Kind.setting) {
      const zh = {
        'theme': '主题',
        'motion': '动效',
        'language': '设置页语言',
        'unit': '网速单位',
        'defaultMode': '默认代理模式',
        'autoBest': '自动选优',
        'failover': '故障切换',
        'oldConnections': '旧连接策略',
        'testTarget': '测速目标',
        'testTimeout': '测速超时',
        'concurrency': '并发数',
      };
      const en = {
        'theme': 'Theme',
        'motion': 'Motion',
        'language': 'Language',
        'unit': 'Speed unit',
        'defaultMode': 'Default mode',
        'autoBest': 'Automatic selection',
        'failover': 'Failover',
        'oldConnections': 'Existing connections',
        'testTarget': 'Test target',
        'testTimeout': 'Timeout',
        'concurrency': 'Concurrency',
      };
      return (english ? en : zh)[item.id] ?? t('通用设置', 'General setting');
    }
    final name = item.value?['name']?.toString() ?? '';
    if (name.isEmpty ||
        name.contains('://') ||
        name.contains('\\') ||
        name.startsWith('/')) {
      return kindTitle(item.kind, english: english);
    }
    return LogRedactor.sanitizeError(name);
  }

  static String kindTitle(Kind kind, {bool english = false}) {
    if (!english) return kind.title;
    return switch (kind) {
      Kind.subscription => 'Subscriptions',
      Kind.yaml => 'Local YAML',
      Kind.rules => 'Rules and sets',
      Kind.override => 'YAML overrides',
      Kind.favorite => 'Favorites',
      Kind.selection => 'Group preferences',
      Kind.setting => 'General settings',
      Kind.resource => 'Resources',
    };
  }

  String display(RecordItem item) {
    if (item.deleted) return t('删除', 'Delete');
    if (item.kind == Kind.setting) {
      final value = item.value?['value'];
      return switch (value) {
        true => t('开启', 'On'),
        false => t('关闭', 'Off'),
        'light' => t('浅色', 'Light'),
        'dark' => t('深色', 'Dark'),
        'system' => t('跟随系统', 'System'),
        'full' => t('标准', 'Normal'),
        'reduced' => t('减少', 'Reduced'),
        'off' => t('关闭', 'Off'),
        'zh' => '简体中文',
        'en' => 'English',
        'rule' => t('规则', 'Rule'),
        'global' => t('全局', 'Global'),
        'direct' => t('直连', 'Direct'),
        'closeAll' => t('断开旧连接', 'Close'),
        'reset' => t('重置解析', 'Reset DNS'),
        'keep' => t('保留连接', 'Keep'),
        _ =>
          item.id == 'testTimeout'
              ? '$value ms'
              : item.id == 'testTarget' &&
                    value is int &&
                    value >= 0 &&
                    value < 3
              ? const ['Google', 'Cloudflare', 'Apple'][value]
              : value.toString(),
      };
    }
    return const JsonEncoder.withIndent('  ').convert(item.value);
  }
}
