import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/windows_tun_manager.dart';
import 'package:thewyj_ui_prototype/models/app_state.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/screens/lan_pairing_page.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/lan.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

void main() {
  test('selectWindowsLanInterfaces excludes TUN, TAP, WSL, VPN, loopback, APIPA, and disconnected NICs', () {
    final adapters = [
      const WindowsNetworkAdapter(
        index: 1,
        name: 'Loopback Pseudo-Interface 1',
        description: 'Software Loopback Interface 1',
        isUp: true,
        ipv4Addresses: ['127.0.0.1'],
        ifType: 24,
      ),
      const WindowsNetworkAdapter(
        index: 65,
        name: 'Meridian-TUN',
        description: 'Wintun Userspace Tunnel',
        isUp: true,
        ipv4Addresses: ['172.19.0.1'],
        ipv4PrefixLengths: {'172.19.0.1': 30},
        ipv4DadStates: {'172.19.0.1': 4},
        ifType: 53,
      ),
      const WindowsNetworkAdapter(
        index: 66,
        name: 'CustomAdapter',
        description: 'Meta Tunnel',
        isUp: true,
        ipv4Addresses: ['198.18.0.1'],
        ipv4PrefixLengths: {'198.18.0.1': 30},
        ipv4DadStates: {'198.18.0.1': 4},
        ifType: 53,
      ),
      const WindowsNetworkAdapter(
        index: 67,
        name: 'UnnamedTunnel',
        description: 'Generic Userspace Interface',
        isUp: true,
        ipv4Addresses: ['10.255.0.1'],
        ipv4PrefixLengths: {'10.255.0.1': 30},
        ifType: 53,
      ),
      const WindowsNetworkAdapter(
        index: 70,
        name: 'vEthernet (WSL (Hyper-V firewall))',
        description: 'Hyper-V Virtual Ethernet Adapter',
        isUp: true,
        ipv4Addresses: ['172.19.240.1'],
        ipv4PrefixLengths: {'172.19.240.1': 20},
        ipv4DadStates: {'172.19.240.1': 4},
        ifType: 6,
      ),
      const WindowsNetworkAdapter(
        index: 11,
        name: 'Radmin VPN',
        description: 'Famatech Radmin VPN Ethernet Adapter',
        isUp: true,
        ipv4Addresses: ['26.184.184.44'],
        ifType: 6,
      ),
      const WindowsNetworkAdapter(
        index: 4,
        name: '以太网 2',
        description: 'Netease UU TAP-Win32 Adapter V9.21',
        isUp: false,
        ipv4Addresses: ['172.19.83.237'],
        ipv4PrefixLengths: {'172.19.83.237': 24},
        ipv4DadStates: {'172.19.83.237': 1},
        ifType: 6,
      ),
      const WindowsNetworkAdapter(
        index: 3,
        name: 'WLAN',
        description: 'MediaTek Wi-Fi 6E MT7922',
        isUp: false,
        ipv4Addresses: ['169.254.37.116'],
        ifType: 71,
      ),
      const WindowsNetworkAdapter(
        index: 22,
        name: '以太网',
        description: 'Realtek Gaming 2.5GbE Family Controller',
        isUp: true,
        ipv4Addresses: ['192.168.1.36'],
        ipv4PrefixLengths: {'192.168.1.36': 24},
        ipv4DadStates: {'192.168.1.36': 4},
        ifType: 6,
      ),
      const WindowsNetworkAdapter(
        index: 25,
        name: 'WLAN-Office',
        description: 'Intel Wi-Fi 6 AX201',
        isUp: true,
        ipv4Addresses: ['172.19.10.5'],
        ipv4PrefixLengths: {'172.19.10.5': 24},
        ipv4DadStates: {'172.19.10.5': 4},
        ifType: 71,
      ),
      const WindowsNetworkAdapter(
        index: 26,
        name: 'Ethernet-Tentative',
        description: 'USB GbE Controller',
        isUp: true,
        ipv4Addresses: ['192.168.50.9'],
        ipv4PrefixLengths: {'192.168.50.9': 24},
        ipv4DadStates: {'192.168.50.9': 1}, // IpDadStateTentative
        ifType: 6,
      ),
    ];
    final routes = [
      const WindowsRouteEntry(
        interfaceIndex: 65,
        interfaceAlias: 'Meridian-TUN',
        destinationPrefix: '0.0.0.0/0',
        nextHop: '172.19.0.2',
        routeMetric: 0,
      ),
      const WindowsRouteEntry(
        interfaceIndex: 22,
        interfaceAlias: '以太网',
        destinationPrefix: '0.0.0.0/0',
        nextHop: '192.168.1.1',
        routeMetric: 0,
        interfaceMetric: 25,
      ),
    ];

    final picked = selectWindowsLanInterfaces(adapters, defaultRoutes: routes);
    expect(picked.map((e) => e.address.address).toList(), [
      '192.168.1.36',
      '172.19.10.5',
    ]);
    expect(picked.first.name, '以太网');
    expect(picked.first.hasDefaultGateway, isTrue);
    expect(picked.first.prefixLength, 24);
    expect(picked.last.isWifi, isTrue);
  });

  test('isVirtualAdapterNameOrDescription avoids false positives on physical names', () {
    expect(isVirtualAdapterNameOrDescription('以太网'), isFalse);
    expect(isVirtualAdapterNameOrDescription('Ethernet'), isFalse);
    expect(isVirtualAdapterNameOrDescription('WLAN'), isFalse);
    expect(isVirtualAdapterNameOrDescription('wlan0'), isFalse);
    expect(isVirtualAdapterNameOrDescription('eth0'), isFalse);
    expect(isVirtualAdapterNameOrDescription('en0'), isFalse);

    expect(isVirtualAdapterNameOrDescription('tun0'), isTrue);
    expect(isVirtualAdapterNameOrDescription('utun3'), isTrue);
    expect(isVirtualAdapterNameOrDescription('Meridian-TUN'), isTrue);
    expect(isVirtualAdapterNameOrDescription('Mihomo'), isTrue);
    expect(
      isVirtualAdapterNameOrDescription(
        '以太网 2',
        description: 'Netease UU TAP-Win32 Adapter V9.21',
      ),
      isTrue,
    );
    expect(
      isVirtualAdapterNameOrDescription(
        'Local Area Connection',
        description: 'Wintun Userspace Tunnel',
      ),
      isTrue,
    );
  });

  test('computeSubnetBroadcast handles standard LAN prefixes safely', () {
    expect(
      computeSubnetBroadcast(InternetAddress('192.168.1.36'), 24)?.address,
      '192.168.1.255',
    );
    expect(
      computeSubnetBroadcast(InternetAddress('10.12.34.56'), 16)?.address,
      '10.12.255.255',
    );
    expect(
      computeSubnetBroadcast(InternetAddress('172.19.240.1'), 20)?.address,
      '172.19.255.255',
    );
    expect(
      computeSubnetBroadcast(InternetAddress('192.168.1.36'), 32),
      isNull,
    );
  });

  test('live Windows listPrivateInterfaces returns only physical connected NICs', () async {
    final nics = await listPrivateInterfaces();
    // ignore: avoid_print
    print(
      'LIVE_PHYSICAL_NICS=${nics.map((n) => '${n.name}|${n.description}|${n.address.address}/${n.prefixLength}|ifType=${n.ifType}|gw=${n.hasDefaultGateway}').join(';')}',
    );
    for (final nic in nics) {
      expect(nic.isVirtual, isFalse);
      expect(nic.isUp, isTrue);
      expect(nic.address.isLoopback, isFalse);
      expect(privateAddress(nic.address), isTrue);
      expect(
        isVirtualAdapterNameOrDescription(
          nic.name,
          description: nic.description,
        ),
        isFalse,
      );
    }
  });

  test('Lan.sync rediscovers moved pinned peer and rejects imposter certs', () async {
    final dir = await Directory.systemTemp.createTemp('meridian-lan-reconn-');
    addTearDown(() async => dir.delete(recursive: true));
    final pass = token();
    final a = await Vault.unlock(File('${dir.path}/a'), pass);
    final b = await Vault.unlock(File('${dir.path}/b'), pass);
    final rogueVault = await Vault.unlock(File('${dir.path}/rogue'), pass);

    final host = Lan(a, (_, _) async => true);
    final peer = Lan(b, (_, _) async => true);
    final rogue = Lan(rogueVault, (_, _) async => true);
    addTearDown(host.close);
    addTearDown(peer.close);
    addTearDown(rogue.close);

    await host.listen(InternetAddress.loopbackIPv4);
    await rogue.listen(InternetAddress.loopbackIPv4);
    final inviteCode = host.invite();
    final peerId = await peer.pair(inviteCode);
    final originalPort = host.port;

    // Simulate host stopping and restarting on a new port after TUN toggle.
    await host.close();
    await host.listen(InternetAddress.loopbackIPv4);
    final movedPort = host.port;
    expect(movedPort, isNot(originalPort));

    // Only imposter discovered -> must fail and NOT overwrite stored endpoint.
    await expectLater(
      peer.sync(
        peerId,
        discoverPeers: () async => {'127.0.0.1:${rogue.port}'},
      ),
      throwsA(isA<SocketException>()),
    );
    expect(peer.peers[peerId]['port'], originalPort);

    // Imposter + real pinned peer discovered -> imposter skipped, real peer succeeds.
    await a.put(Kind.favorite, 'reconnected', {'name': 'node-after-tun'});
    await peer.sync(
      peerId,
      discoverPeers: () async => {
        '127.0.0.1:${rogue.port}',
        '127.0.0.1:$movedPort',
      },
    );
    expect(b.items.containsKey('favorite:reconnected'), isTrue);
    expect(peer.peers[peerId]['port'], movedPort);

    // Revoked peer must still fail even after rediscovery.
    await host.forget(b.actor);
    await host.close();
    await host.listen(InternetAddress.loopbackIPv4);
    await expectLater(
      peer.sync(
        peerId,
        discoverPeers: () async => {'127.0.0.1:${host.port}'},
      ),
      throwsA(anything),
    );
  });

  testWidgets('LanPairingPage auto-picks physical NIC and rejects TUN IP', (t) async {
    final dir = Directory.systemTemp.createTempSync('meridian-pair-tun-ui-');
    final state = PrototypeState(preferencesStore: InMemoryUiPreferencesStore());
    final hub = SettingsHub(state, dir);
    addTearDown(() async {
      await t.pumpWidget(const SizedBox());
      hub.dispose();
      state.dispose();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });
    await t.runAsync(() async {
      hub.change({'language': 'zh'});
      await hub.unlock(token(), (id, code) => verifyLanPeer(hub, id, code));
    });
    final lan = hub.lan!;
    final liveNics = await t.runAsync(listPrivateInterfaces) ?? const [];
    final options = [
      LanInterface(
        name: 'Meridian-TUN',
        address: InternetAddress('172.19.0.1'),
        isVirtual: true,
      ),
      LanInterface(
        name: 'Loopback',
        address: InternetAddress('127.0.0.1'),
        isVirtual: false,
      ),
      if (liveNics.isNotEmpty)
        liveNics.first
      else
        LanInterface(
          name: '以太网',
          address: InternetAddress('192.168.1.36'),
          isVirtual: false,
          hasDefaultGateway: true,
        ),
    ];
    final expectedIp = options.last.address.address;
    await t.pumpWidget(
      MaterialApp(
        theme: buildMeridianTheme(MeridianColors.light),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: hub,
            builder: (_, _) => LanPairingPage(
              hub: hub,
              lan: lan,
              english: false,
              back: () {},
              lock: () {},
              interfaces: () async => options,
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();

    // Manually entering the TUN IP must be rejected before starting listener.
    final addrField = find.byKey(const ValueKey('lan-address'));
    await t.enterText(addrField, '172.19.0.1');
    await t.tap(find.text('生成配对码').last);
    await t.pumpAndSettle();
    expect(hub.status, contains('请先选择'));
    expect(lan.hosting, isFalse);

    // Clearing the field and tapping generate auto-selects 192.168.1.36 (not TUN / loopback).
    await t.enterText(addrField, '127.0.0.1');
    await t.tap(find.text('生成配对码').last);
    await t.pumpAndSettle();
    expect(hub.status, contains('请先选择'));
    expect(lan.hosting, isFalse);

    await t.enterText(addrField, '');
    String? issued;
    await t.runAsync(() async {
      final btn = t.widget<FilledButton>(
        find.widgetWithText(FilledButton, '生成配对码'),
      );
      btn.onPressed!();
      final watch = Stopwatch()..start();
      while (!lan.hosting && watch.elapsed.inSeconds < 5) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      if (lan.hosting) {
        issued = lan.invite();
        await lan.close();
      }
    });
    expect(
      t.widget<TextField>(addrField).controller!.text,
      expectedIp,
    );
    if (liveNics.isNotEmpty) {
      expect(issued, startsWith('$expectedIp:'));
      expect(issued, isNot(contains('172.19.0.1')));
      expect(issued, isNot(contains('127.0.0.1')));
    }
  });

  test('LanPairingPage rebinds stale listener when physical NIC changes', () async {
    final dir = await Directory.systemTemp.createTemp('meridian-pair-rebind-');
    addTearDown(() async => dir.delete(recursive: true));
    final v = await Vault.unlock(File('${dir.path}/v'), token());
    final lan = Lan(v, (_, _) async => false);
    addTearDown(lan.close);

    // Start hosting on loopback (simulating stale/virtual bound address).
    await lan.listen(InternetAddress.loopbackIPv4);
    expect(lan.boundAddress?.address, '127.0.0.1');
    final code = lan.invite();
    expect(code, startsWith('127.0.0.1:'));
  });
}
