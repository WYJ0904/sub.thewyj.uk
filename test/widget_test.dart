import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/main.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';

void main() {
  testWidgets('Windows R2 home exposes independent SysProxy/TUN/Mode and NO demo bar', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final state = PrototypeState(
      initialThemeMode: ThemeMode.dark,
      initialState: ProxyDemoState.connected,
      initialRegionCode: 'HK',
    );
    await tester.pumpWidget(TheWyjPrototypeApp(state: state));
    await tester.pump();

    expect(find.text('系统代理'), findsOneWidget);
    expect(find.text('虚拟网卡 TUN'), findsOneWidget);
    expect(find.text('代理模式'), findsOneWidget);
    expect(find.text('规则'), findsWidgets);
    expect(find.text('全局'), findsOneWidget);
    expect(find.text('直连'), findsOneWidget);
    expect(find.text('模拟数据'), findsOneWidget);
    // Formal home must NOT include the old debug/demo strip
    expect(find.text('状态演示'), findsNothing);
    expect(find.text('快速地区切换（点击演示 360° 旋转）'), findsNothing);
  });

  testWidgets('Mobile S25+ R2 home uses Android VPN Service and 5 bottom tabs', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(412, 892);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final state = PrototypeState(
      initialThemeMode: ThemeMode.light,
      initialState: ProxyDemoState.connected,
      initialRegionCode: 'TW',
    );
    await tester.pumpWidget(TheWyjPrototypeApp(state: state));
    await tester.pump();

    expect(find.text('Android VPN 服务'), findsOneWidget);
    // Android must NOT mechanically copy Windows System Proxy switch
    expect(find.text('系统代理'), findsNothing);
    expect(find.text('首页'), findsWidgets);
    expect(find.text('节点'), findsOneWidget);
    expect(find.text('订阅'), findsOneWidget);
    expect(find.text('连接'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);
  });

  testWidgets('Desktop narrow 960x640 R2 layout renders cleanly without overflow', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(960, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.reset());

    final state = PrototypeState(
      initialThemeMode: ThemeMode.light,
      initialState: ProxyDemoState.connected,
      initialRegionCode: 'MO',
    );
    await tester.pumpWidget(TheWyjPrototypeApp(state: state));
    await tester.pump();
    expect(find.text('系统代理'), findsOneWidget);
    expect(find.text('虚拟网卡 TUN'), findsOneWidget);
  });
}
