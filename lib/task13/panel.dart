import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../theme/meridian_theme.dart';
import '../screens/about_page.dart';
import '../screens/vault_unlock_page.dart';
import '../screens/settings_overview.dart';
import '../screens/node_traffic_preferences.dart';
import '../screens/device_preferences.dart';
import '../screens/backup_page.dart';
import '../screens/sync_overview.dart';
import '../screens/lan_pairing_page.dart';
import '../screens/webdav_page.dart';
import '../screens/local_library_page.dart';
import 'bridge.dart';
import 'records.dart';
import 'storage.dart' show check;

class ControlPanel extends StatefulWidget {
  const ControlPanel(this.hub, {super.key});
  final SettingsHub hub;
  @override
  State<ControlPanel> createState() => _ControlPanelState();
}

class _ControlPanelState extends State<ControlPanel> {
  SettingsHub get h => widget.hub;
  Vault get v => h.vault!;
  final fields = <String, TextEditingController>{};
  final selected = Kind.values.toSet();
  int page = 0;
  int libraryOrigin = 0;

  bool get en =>
      h.prefs['language'] == 'en' ||
      (h.prefs['language'] == 'system' &&
          Localizations.localeOf(context).languageCode == 'en' &&
          Platform.localeName.startsWith('en'));
  String t(String zh, String english) => en ? english : zh;
  TextEditingController field(String name) =>
      fields.putIfAbsent(name, TextEditingController.new);
  @override
  void dispose() {
    h.lan?.cancelInvite();
    for (final x in fields.values) {
      x.dispose();
    }
    super.dispose();
  }

  void go(int target) {
    h.lan?.cancelInvite();
    setState(() {
      if (target == 8) libraryOrigin = page;
      page = target;
      h.status = '';
    });
  }

  Future<void> saveNew(File f, List<int> bytes) async {
    check(f.path.isNotEmpty);
    await f.create(exclusive: true);
    try {
      await f.writeAsBytes(bytes, flush: true);
    } catch (_) {
      await f.delete();
      rethrow;
    }
  }

  void lockLibrary() {
    unawaited(h.perform(()async{
      for(final f in fields.values){f.clear();}
      await h.lock();
      return t('已锁定','Locked');
    }));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable:h,
    builder:(context,_)=>MeridianPanelMotion(
      view:(page, const {1,2,3,4,8}.contains(page) && h.vault==null),
      child:body(),
    ),
  );

  Widget body(){
      if(page==0){
        return SettingsOverview(hub:h,english:en,navigate:go,lock:lockLibrary);
      }
      if(page==5){
        return NodeTrafficPreferences(hub:h,english:en,back:()=>go(0),lock:lockLibrary);
      }
      if(page==6){
        return DevicePreferences(hub:h,english:en,back:()=>go(0),lock:lockLibrary);
      }
      if(page==1&&h.vault!=null){
        return BackupPage(key:ObjectKey(h.vault),hub:h,vault:v,selected:selected,back:()=>go(0),lock:lockLibrary,
          library:()=>go(8),saveNew:saveNew,english:en);
      }
      if(page==2&&h.vault!=null){
        return SyncOverview(key:ObjectKey(h.vault),hub:h,vault:v,english:en,navigate:go,lock:lockLibrary);
      }
      if(page==3&&h.vault!=null&&h.lan!=null){
        return LanPairingPage(key:ObjectKey(h.lan),hub:h,lan:h.lan!,english:en,back:()=>go(2),lock:lockLibrary);
      }
      if(page==4&&h.vault!=null){
        return WebDavPage(key:ObjectKey(h.vault),hub:h,field:field,english:en,back:()=>go(2),lock:lockLibrary);
      }
      if(page==8&&h.vault!=null){
        return LocalLibraryPage(key:ObjectKey(h.vault),hub:h,vault:v,english:en,back:()=>go(libraryOrigin),lock:lockLibrary,saveNew:saveNew);
      }
      if(page==7){
        return MeridianAboutPage(hub:h,english:en,back:()=>go(0),lock:lockLibrary);
      }
    final title=switch(page){
      1=>t('备份与恢复','Backup & restore'),
      2=>t('跨设备同步','Device sync'),
      3=>t('局域网配对','Pair over LAN'),
      4=>'WebDAV',
      _=>t('本机资料库','Local library'),
    };
    return VaultUnlockPage(key:ValueKey(page),hub:h,english:en,destination:title,
      back:()=>go(page==8?libraryOrigin:page==3||page==4?2:0));
  }
}
