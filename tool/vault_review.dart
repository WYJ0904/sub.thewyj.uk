// Explicit isolated sample vault. Never load a real profile or device credential.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/emoji/emoji.dart';
import 'package:thewyj_ui_prototype/models/mock_data.dart';
import 'package:thewyj_ui_prototype/models/ui_preferences.dart';
import 'package:thewyj_ui_prototype/task13/bridge.dart';
import 'package:thewyj_ui_prototype/task13/records.dart';
import 'package:thewyj_ui_prototype/task13/storage.dart' show token;

import 'package:thewyj_ui_prototype/screens/lan_pairing_page.dart'
    show verifyLanPeer;

import 'nodes_preview.dart' show ReviewBackend, ReviewState;
import 'settings_preview.dart' show SettingsPreview;

Future<void> main() => runVaultReview();
Future<void> runVaultReview({int page = 1}) async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  await EmojiRenderer.initialize();
  final state = ReviewState(ReviewBackend(), reviewTab: NavTab.settings);
  state.setUiMode(
    Platform.isAndroid ? UiMode.simple : UiMode.pro,
    persist: false,
  );
  state.clearToast();
  if (Platform.isWindows) await state.coreSession!.initializeTask10Services();
  final dir = await Directory.systemTemp.createTemp('meridian-vault-preview-');
  final hub = SettingsHub(state, dir);
  hub.change({'language': 'zh', 'theme': 'light'});
  await hub.unlock(token(), (peer, code) => verifyLanPeer(hub, peer, code));
  await hub.collect({Kind.setting, Kind.favorite});
  if (page == 8) {
    await hub.vault!.put(Kind.selection, 'review', {
      'name': '手动选择',
      'node': '示例节点',
    });
    await hub.vault!.put(Kind.resource, 'review', {
      'name': 'sample.txt',
      'bytes': 'TWVyaWRpYW4=',
    });
  }
  if (page == 2) {
    final peer = await Vault.unlock(
      File('${dir.path}/sample-peer.wyj'),
      token(),
    );
    await peer.put(Kind.setting, 'theme', {'value': 'dark'});
    final local = hub.vault!;
    await local.merge(peer.delta(local.summary));
  }
  runApp(SettingsPreview(state: state, headline: '受控资料库 · 仅使用临时样例'));
  await binding.endOfFrame;
  InkWell? target;
  void visit(Element e) {
    final w = e.widget;
    if (w is InkWell &&
        w.key == ValueKey(page > 2 ? 'settings-go-2' : 'settings-go-$page')) {
      target = w;
    }
    e.visitChildren(visit);
  }

  binding.rootElement!.visitChildren(visit);
  target?.onTap?.call();
  if (page > 2) {
    await binding.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    InkWell? link;
    void navigate(Element e) {
      final w = e.widget;
      if (w is InkWell && w.key == ValueKey('sync-link-$page')) link = w;
      e.visitChildren(navigate);
    }

    binding.rootElement!.visitChildren(navigate);
    link?.onTap?.call();
  }
}
