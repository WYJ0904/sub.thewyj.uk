import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:thewyj_ui_prototype/core/profile_manager.dart';
import 'package:thewyj_ui_prototype/core/substore_engine.dart';
import 'package:thewyj_ui_prototype/screens/substore_workshop.dart';
import 'package:thewyj_ui_prototype/theme/meridian_theme.dart';

import '../tool/visual_preview.dart' show visualSample;

class _MemoryRecipes extends ProfileManager {
  _MemoryRecipes() : super(storageDir: '', enableAutoUpdateTimer: false);
  @override
  List<SubStoreRecipe> recipes = [];
  @override
  WorkshopPersistenceState workshopPersistenceState =
      const WorkshopPersistenceState();
  bool failRemote = false;
  @override
  Future<SubStoreRecipe> saveRecipe(SubStoreRecipe recipe) async {
    recipes = [...recipes.where((r) => r.id != recipe.id), recipe];
    return recipe;
  }

  @override
  Future<void> deleteRecipe(String id) async {
    recipes.removeWhere((r) => r.id == id);
  }

  @override
  RemoteSubStoreSettings remoteSubStore = const RemoteSubStoreSettings();
  @override
  Future<void> updateRemoteSubStoreSettings(
    RemoteSubStoreSettings next, {
    bool preserveExistingSealedToken = true,
  }) async {
    if (failRemote) {
      workshopPersistenceState = const WorkshopPersistenceState(
        remoteSubStore: WorkshopPersistenceEntry(
          status: WorkshopPersistenceStatus.failed,
          retainedPreviousState: true,
          errorCode: 'secure_storage_unavailable',
        ),
      );
      throw StateError('fixture-sensitive');
    }
    remoteSubStore = next;
  }
}

void main() {
  for (final compact in [true, false]) {
    testWidgets(
      'Workshop UI / local input, pipeline, privacy, reordering, cancellation $compact',
      (t) async {
        final pm = _MemoryRecipes();
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = Size(compact ? 360 : 1160, 860);
        addTearDown(() async {
          await t.pumpWidget(const SizedBox());
          pm.dispose();
          t.view.reset();
        });
        await t.pumpWidget(
          MaterialApp(
            theme: buildMeridianTheme(
              compact ? MeridianColors.dark : MeridianColors.light,
            ),
            home: Scaffold(
              body: SubStoreWorkshop(
                manager: pm,
                selected: null,
                onSelect: (_) {},
                onOpen: (_) {},
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        Future<void> press(Finder f) async {
          await t.ensureVisible(f);
          await t.tap(f);
          await t.pumpAndSettle();
        }

        Finder key(String id) => find.byKey(ValueKey(id));
        Future<void> accept() => press(key('workshop-accept'));
        await press(find.text('新建组合'));
        await t.enterText(key('组合名称'), 'Local');
        await accept();
        expect(pm.recipes.single.name, 'Local');
        await press(key('workshop-source'));
        await press(key('choice-来源类型'));
        await press(
          find.widgetWithText(
            CheckedPopupMenuItem<SubStoreSourceKind>,
            '内联文本/URI/YAML',
          ),
        );
        await t.enterText(key('来源别名'), 'Example');
        await t.enterText(key('粘贴 YAML、Base64 或分享链接'), visualSample);
        await accept();
        expect(pm.recipes.single.sources.single.inlineText, visualSample);
        await press(key('workshop-step'));
        await accept();
        await press(key('workshop-step'));
        await press(key('choice-处理方式'));
        await press(
          find.widgetWithText(
            CheckedPopupMenuItem<SubStoreOperatorType>,
            '节点去重',
          ),
        );
        await accept();
        final last = pm.recipes.single.operators.last;
        await press(key('actions-step-${last.id}'));
        await press(find.text('上移'));
        expect(pm.recipes.single.operators.first.id, last.id);
        await press(key('workshop-run'));
        expect(find.textContaining('6 → 6 个节点'), findsOneWidget);
        expect(find.textContaining('hk.example.invalid'), findsNothing);
        await press(find.text('查看原文'));
        expect(find.textContaining('hk.example.invalid'), findsOneWidget);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await t.pumpAndSettle();
        expect(find.textContaining('hk.example.invalid'), findsNothing);
        t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await press(key('help-预览格式'));
        expect(find.textContaining('仅影响本地预览'), findsOneWidget);
        expect(
          find.byType(CheckedPopupMenuItem<SubStoreOutputFormat>),
          findsNothing,
        );
        expect(
          pm.recipes.single.outputFormat,
          SubStoreOutputFormat.clashYamlFull,
        );
        await t.tapAt(const Offset(2, 2));
        await t.pumpAndSettle();
        await press(key('choice-预览格式'));
        await press(
          find.widgetWithText(
            CheckedPopupMenuItem<SubStoreOutputFormat>,
            'URI 分享链接列表',
          ),
        );
        expect(pm.recipes.single.outputFormat, SubStoreOutputFormat.uriList);
        expect(find.text('查看原文'), findsNothing);
        await press(find.byTooltip('组合操作'));
        await press(find.text('远端 API 设置'));
        expect(t.widget<TextField>(key('API Token（可选）')).obscureText, isTrue);
        await t.enterText(key('服务地址'), 'https://example.invalid');
        await accept();
        expect(pm.remoteSubStore.enabled, isFalse);
        expect(pm.remoteSubStore.baseUrl, 'https://example.invalid');
        expect(find.textContaining('未测试连接'), findsOneWidget);
        pm.failRemote = true;
        await press(find.byTooltip('组合操作'));
        await press(find.text('远端 API 设置'));
        await t.enterText(key('API Token（可选）'), 'test-only');
        await accept();
        expect(find.textContaining('系统安全存储不可用'), findsOneWidget);
        expect(find.textContaining('已保留上次设置'), findsOneWidget);
        expect(find.textContaining('fixture-sensitive'), findsNothing);
        expect(pm.remoteSubStore.apiToken, isEmpty);
        await press(find.byTooltip('组合操作'));
        await press(find.text('删除组合'));
        await press(find.text('取消'));
        expect(pm.recipes, hasLength(1));
        await press(find.byTooltip('组合操作'));
        await press(find.text('删除组合'));
        await press(find.text('确认删除'));
        expect(pm.recipes, isEmpty);
        expect(t.takeException(), isNull);
      },
    );
  }
}
