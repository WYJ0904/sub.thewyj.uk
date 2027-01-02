import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/ui_terminology.dart';
import '../emoji/emoji.dart';
import '../models/app_state.dart';
import '../widgets/ui_slice.dart';
import '../widgets/window_close_prompt.dart';
import '../models/mock_data.dart';
import '../screens/home_screen.dart';
import '../screens/logs_screen.dart';
import '../screens/more_screen.dart';
import '../screens/network_dns_screen.dart';
import '../screens/nodes_screen.dart';
import '../screens/overrides_screen.dart';
import '../screens/real_connections_screen.dart';
import '../screens/real_data_screens.dart'
    hide RealRulesScreen, RealConnectionsScreen, RealLogsScreen;
import '../screens/real_home_screen.dart';
import '../screens/real_logs_screen.dart';
import '../screens/real_network_screen.dart';
import '../screens/real_nodes_screen.dart';
import '../screens/real_overrides_screen.dart';
import '../screens/real_rules_screen.dart';
import '../screens/real_subscriptions_screen.dart';
import '../screens/requests_screen.dart';
import '../screens/rules_screen.dart';
import '../screens/settings_screen.dart';
import '../screens/subscriptions_screen.dart';
import '../screens/tools_screen.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';
import '../widgets/debug_panel.dart';
import '../widgets/meridian_logo.dart';

/// Task 06 双端自适应外壳（支持简洁 / 专业双模式，零功能删减）：
/// - Windows 专业模式（默认）：可折叠左侧 10 页完整导航 + 快捷键 `Ctrl+1..0` / `Ctrl+B` / `Ctrl+Shift+M` / `Ctrl+Shift+D`
/// - Windows 简洁模式：精简左侧 5 项核心直达（首页 / 节点 / 订阅 / 连接 / 更多），通过「更多」完整访问全部 10 大功能页
/// - Android 简洁模式（默认）与专业模式：底部 5 项高频导航（首页 / 节点 / 订阅 / 连接 / 更多），随时一键切换模式
class AppShell extends StatefulWidget {
  const AppShell({
    super.key,
    required this.state,
    this.openDebugOnStart = false,
    this.openProviders = false,
  });

  final PrototypeState state;
  final bool openDebugOnStart;
  final bool openProviders;

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  // Reparent the same page across desktop/mobile layouts so a window
  // resize cannot reset a nested route, search text or in-memory draft.
  final _pageSwitcher = GlobalKey();
  bool _moreOpen = false;
  ToolDestination? _tool;
  void _openTool(ToolDestination destination) {
    _tool = destination;
    widget.state.setTab(destination.tab);
    if (widget.state.currentTab != destination.tab) _tool = null;
  }
  NavTab _lastObservedTab = NavTab.home;

  @override
  void initState() {
    super.initState();
    _lastObservedTab = widget.state.currentTab;
    widget.state.addListener(_onStateChanged);
    if (widget.openDebugOnStart) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showDebugPanel(context, widget.state);
      });
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onStateChanged);
    super.dispose();
  }

  void _onStateChanged() {
    var shouldSetState = false;
    if (widget.state.currentTab != _lastObservedTab) {
      _lastObservedTab = widget.state.currentTab;
      if (_tool?.tab != _lastObservedTab) _tool = null;
      if (_moreOpen) {
        _moreOpen = false;
        shouldSetState = true;
      }
    }
    if (shouldSetState && mounted) {
      setState(() {});
    }
  }

  static const List<NavTab> _desktopTabs = [
    NavTab.home,
    NavTab.nodes,
    NavTab.subscriptions,
    NavTab.rules,
    NavTab.connections,
    NavTab.networkDns,
    NavTab.overrides,
    NavTab.logs,
    NavTab.settings,
    NavTab.tools,
  ];

  IconData _iconOf(NavTab tab, bool selected) => switch (tab) {
    NavTab.home => selected ? Icons.home : Icons.home_outlined,
    NavTab.nodes => selected ? Icons.hub : Icons.hub_outlined,
    NavTab.subscriptions => selected ? Icons.layers : Icons.layers_outlined,
    NavTab.rules => selected ? Icons.rule : Icons.rule_outlined,
    NavTab.connections => selected ? Icons.cable : Icons.cable_outlined,
    NavTab.networkDns => selected ? Icons.dns : Icons.dns_outlined,
    NavTab.overrides => selected ? Icons.extension : Icons.extension_outlined,
    NavTab.logs => selected ? Icons.article : Icons.article_outlined,
    NavTab.settings => selected ? Icons.settings : Icons.settings_outlined,
    NavTab.tools => selected ? Icons.build : Icons.build_outlined,
  };

  Widget _buildPage(bool isDesktop) {
    if (_moreOpen) {
      return MoreScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
        onOpen: (tab) {
          if (!mounted || !_moreOpen) return;
          if (widget.state.currentTab == tab) {
            setState(() => _moreOpen = false);
          } else {
            widget.state.setTab(tab);
          }
        },
        onBack: () {
          if (mounted && _moreOpen) setState(() => _moreOpen = false);
        },
      );
    }
    if (widget.state.isRealMode && widget.state.coreSession != null) {
      return switch (widget.state.currentTab) {
        NavTab.home => RealHomeScreen(
          state: widget.state,
          isDesktopLayout: isDesktop,
        ),
        NavTab.nodes => RealNodesScreen(
          openProviders: widget.openProviders,
          state: widget.state,
          isDesktopLayout: isDesktop,
        ),
        NavTab.subscriptions =>
          widget.state.profileManager != null
              ? RealSubscriptionsScreen(
                  state: widget.state,
                  openWorkshop: _tool == ToolDestination.workshop,
                  isDesktopLayout: isDesktop,
                )
              : RealPendingFeatureScreen(
                  title: '订阅管理',
                  description: '订阅管理器尚未初始化。',
                  isDesktopLayout: isDesktop,
                ),
        NavTab.rules =>
          widget.state.profileManager != null
              ? RealRulesScreen(state: widget.state, isDesktopLayout: isDesktop, openGeo: _tool == ToolDestination.geo)
              : RealPendingFeatureScreen(
                  title: '规则与资源',
                  description: '规则管理器尚未初始化。',
                  isDesktopLayout: isDesktop,
                ),
        NavTab.connections => RealConnectionsScreen(
          state: widget.state,
          isDesktopLayout: isDesktop,
        ),
        NavTab.logs => RealLogsScreen(
          state: widget.state,
          initialTab:
              _tool == ToolDestination.diagnostics || widget.state.isSimpleMode
              ? 2
              : 0,
          isDesktopLayout: isDesktop,
        ),
        NavTab.overrides =>
          widget.state.profileManager != null
              ? RealOverridesScreen(
                  state: widget.state,
                  isDesktopLayout: isDesktop,
                )
              : RealPendingFeatureScreen(
                  title: '配置覆写',
                  description: '覆写管理器尚未初始化。',
                  isDesktopLayout: isDesktop,
                ),
        NavTab.settings => SettingsScreen(
          state: widget.state,
          isDesktopLayout: isDesktop,
        ),
        NavTab.tools => ToolsScreen(
          state: widget.state,
          openTool: _openTool,
          isDesktopLayout: isDesktop,
        ),
        NavTab.networkDns => RealNetworkScreen(
          state: widget.state,
          openController: _tool == ToolDestination.controller,
          isDesktopLayout: isDesktop,
        ),
      };
    }
    return switch (widget.state.currentTab) {
      NavTab.home => HomeScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.nodes => NodesScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.subscriptions => SubscriptionsScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.rules => RulesScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.connections => RequestsScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.networkDns => NetworkDnsScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.overrides => OverridesScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.logs => LogsScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.settings => SettingsScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
      NavTab.tools => ToolsScreen(
        state: widget.state,
        isDesktopLayout: isDesktop,
      ),
    };
  }

  MobileRootTab _activeRootTab() {
    if (_moreOpen) return MobileRootTab.more;
    return switch (widget.state.currentTab) {
      NavTab.home => MobileRootTab.home,
      NavTab.nodes => MobileRootTab.nodes,
      NavTab.subscriptions => MobileRootTab.subscriptions,
      NavTab.connections => MobileRootTab.connections,
      _ => MobileRootTab.more,
    };
  }

  void _onSelectRootTab(MobileRootTab tab) {
    setState(() {
      if (tab == MobileRootTab.more) {
        _moreOpen = true;
      } else {
        _moreOpen = false;
        widget.state.setTab(switch (tab) {
          MobileRootTab.home => NavTab.home,
          MobileRootTab.nodes => NavTab.nodes,
          MobileRootTab.subscriptions => NavTab.subscriptions,
          MobileRootTab.connections => NavTab.connections,
          MobileRootTab.more => NavTab.tools,
        });
      }
    });
  }

  void _cycleTheme() {
    final next = switch (widget.state.themeMode) {
      ThemeMode.system => ThemeMode.light,
      ThemeMode.light => ThemeMode.dark,
      ThemeMode.dark => ThemeMode.system,
    };
    widget.state.setThemeMode(next);
  }

  String _themeLabel() => switch (widget.state.themeMode) {
    ThemeMode.system => '跟随系统',
    ThemeMode.light => '浅色',
    ThemeMode.dark => '深色',
  };

  IconData _themeIcon() => switch (widget.state.themeMode) {
    ThemeMode.system => Icons.brightness_auto_outlined,
    ThemeMode.light => Icons.light_mode_outlined,
    ThemeMode.dark => Icons.dark_mode_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    return UiSlice(
      listenable: state,
      select: () => (state.currentTab, state.uiMode, state.themeMode, state.sidebarCollapsed,
        state.motionPreference, state.isRealMode, state.coreSession, state.profileManager),
      builder: (context, _) {
        final c = MeridianColors.of(context);
        final size = MediaQuery.sizeOf(context);
        final width = size.width;
        final isMobilePlatform =
            defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS;
        final isDesktop =
            width >= 760 && (!isMobilePlatform || size.shortestSide >= 600);
        final autoCollapse = width < 960;
        final collapsed = isDesktop && (autoCollapse || state.sidebarCollapsed);
        final level = MeridianMotionScope.of(context);
        final reducedMotion = level.isReducedOrOff;
        final animDuration = level.isOff
            ? Duration.zero
            : reducedMotion
            ? MeridianMotion.reducedFeedback
            : MeridianMotion.feedback;

        void jumpTab(NavTab tab) {
          if (_moreOpen) setState(() => _moreOpen = false);
          state.setTab(tab);
        }

        final isSecondaryTab =
            state.currentTab == NavTab.rules ||
            state.currentTab == NavTab.networkDns ||
            state.currentTab == NavTab.overrides ||
            state.currentTab == NavTab.logs ||
            state.currentTab == NavTab.settings ||
            state.currentTab == NavTab.tools;
        final canRootPop = isDesktop || (!_moreOpen && state.currentTab == NavTab.home);

        return PopScope(
          canPop: canRootPop,
          onPopInvokedWithResult: (popped, _) {
            if (popped || isDesktop) return;
            if (_moreOpen) {
              setState(() => _moreOpen = false);
            } else if (isSecondaryTab) {
              setState(() => _moreOpen = true);
            } else if (state.currentTab != NavTab.home) {
              state.setTab(NavTab.home);
            }
          },
          child: CallbackShortcuts(
            bindings: {
              if (_moreOpen)
                const SingleActivator(LogicalKeyboardKey.escape): () => setState(() => _moreOpen = false),
              const SingleActivator(LogicalKeyboardKey.keyB, control: true):
                  state.toggleSidebar,
              const SingleActivator(
                LogicalKeyboardKey.keyM,
                control: true,
                shift: true,
              ): state.toggleUiMode,
              const SingleActivator(
                LogicalKeyboardKey.keyD,
                control: true,
                shift: true,
              ): () =>
                  showDebugPanel(context, state),
              const SingleActivator(
                LogicalKeyboardKey.digit1,
                control: true,
              ): () =>
                  jumpTab(NavTab.home),
              const SingleActivator(
                LogicalKeyboardKey.digit2,
                control: true,
              ): () =>
                  jumpTab(NavTab.nodes),
              const SingleActivator(
                LogicalKeyboardKey.digit3,
                control: true,
              ): () =>
                  jumpTab(NavTab.subscriptions),
              const SingleActivator(
                LogicalKeyboardKey.digit4,
                control: true,
              ): () =>
                  jumpTab(NavTab.rules),
              const SingleActivator(
                LogicalKeyboardKey.digit5,
                control: true,
              ): () =>
                  jumpTab(NavTab.connections),
              const SingleActivator(
                LogicalKeyboardKey.digit6,
                control: true,
              ): () =>
                  jumpTab(NavTab.networkDns),
              const SingleActivator(
                LogicalKeyboardKey.digit7,
                control: true,
              ): () =>
                  jumpTab(NavTab.overrides),
              const SingleActivator(
                LogicalKeyboardKey.digit8,
                control: true,
              ): () =>
                  jumpTab(NavTab.logs),
              const SingleActivator(
                LogicalKeyboardKey.digit9,
                control: true,
              ): () =>
                  jumpTab(NavTab.settings),
              const SingleActivator(
                LogicalKeyboardKey.digit0,
                control: true,
              ): () =>
                  jumpTab(NavTab.tools),
            },
            child: Focus(
              autofocus: true,
              child: Scaffold(
                backgroundColor: c.canvas,
                body: Stack(
                  children: [
                    if (isDesktop)
                      SafeArea(
                        bottom: false,
                        child: Row(
                          children: [
                            _DesktopSidebar(
                              state: state,
                              collapsed: collapsed,
                              reducedMotion: reducedMotion,
                              tabs: _desktopTabs,
                              moreOpen: _moreOpen,
                              activeRoot: _activeRootTab(),
                              onSelectRoot: _onSelectRootTab,
                              onSelectDesktopTab: jumpTab,
                              iconOf: _iconOf,
                              themeLabel: _themeLabel(),
                              themeIcon: _themeIcon(),
                              onCycleTheme: _cycleTheme,
                            ),
                            Container(width: 1, color: c.hairline),
                            Expanded(
                              child: AnimatedSwitcher(
                                key: _pageSwitcher,
                                duration: animDuration,
                                switchInCurve: MeridianMotion.curve,
                                transitionBuilder: _pageTransition,
                                child: KeyedSubtree(
                                  key: ValueKey(
                                    _moreOpen ? 'more' : state.currentTab==NavTab.settings?'settings':'${state.uiMode.name}_${_moreOpen}_${state.currentTab.name}',
                                  ),
                                  child: KeyedSubtree(key:ValueKey(state.currentTab),child:_buildPage(true)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      )
                    else
                      Column(
                        children: [
                          Expanded(
                            child: SafeArea(
                              bottom: false,
                              child: AnimatedSwitcher(
                                key: _pageSwitcher,
                                duration: animDuration,
                                switchInCurve: MeridianMotion.curve,
                                transitionBuilder: _pageTransition,
                                child: KeyedSubtree(
                                  key: ValueKey(
                                    _moreOpen ? 'more' : state.currentTab==NavTab.settings?'settings':'${state.uiMode.name}_${_moreOpen}_${state.currentTab.name}',
                                  ),
                                  child: KeyedSubtree(key:ValueKey(state.currentTab),child:_buildPage(false)),
                                ),
                              ),
                            ),
                          ),
                          _MobileBottomBar(
                            current: _activeRootTab(),
                            isPro: state.isProMode,
                            onSelect: _onSelectRootTab,
                          ),
                        ],
                      ),
                    if(defaultTargetPlatform==TargetPlatform.windows && state.coreSession!=null)
                      WindowClosePrompt(core:state.coreSession!),
                    UiSlice(
                      listenable:state,
                      select:()=>state.toastMessage,
                      builder: (context, _) => state.toastMessage.isEmpty
                          ? const SizedBox.shrink()
                          : Positioned(
                              right: isDesktop ? 20 : 14,
                              bottom: isDesktop
                                  ? 16
                                  : 70 + MediaQuery.paddingOf(context).bottom,
                              child: Semantics(
                                liveRegion: true,
                                child: Material(
                                  color: c.ink,
                                  borderRadius: BorderRadius.circular(
                                    MeridianRadii.sm,
                                  ),
                                  child: InkWell(
                                    borderRadius: BorderRadius.circular(
                                      MeridianRadii.sm,
                                    ),
                                    onTap: state.clearToast,
                                    child: Container(
                                      constraints: BoxConstraints(
                                        maxWidth: isDesktop ? 360 : width - 28,
                                      ),
                                      padding: const EdgeInsets.fromLTRB(
                                        12,
                                        6,
                                        4,
                                        6,
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          Flexible(
                                            child: EmojiText(
                                              state.toastMessage,
                                              emojiSize: 13,
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: c.canvas,
                                              ),
                                            ),
                                          ),
                                          const SizedBox(width: 4),
                                          IconButton(
                                            tooltip: '关闭提示',
                                            visualDensity: VisualDensity.compact,
                                            constraints: const BoxConstraints(
                                              minWidth: 28,
                                              minHeight: 28,
                                            ),
                                            padding: EdgeInsets.zero,
                                            onPressed: state.clearToast,
                                            icon: Icon(
                                              Icons.close,
                                              size: 14,
                                              color: c.canvas,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

Widget _pageTransition(Widget child, Animation<double> animation) =>
    FadeTransition(
      opacity: animation,
      // Attach the incoming list before scroll/hover updates reach the
      // Windows accessibility bridge, even on the zero-opacity frame.
      alwaysIncludeSemantics: true,
      child: IgnorePointer(
        ignoring: animation.status == AnimationStatus.reverse,
        child: child,
      ),
    );

class _DesktopSidebar extends StatelessWidget {
  const _DesktopSidebar({
    required this.state,
    required this.collapsed,
    required this.reducedMotion,
    required this.tabs,
    required this.moreOpen,
    required this.activeRoot,
    required this.onSelectRoot,
    required this.onSelectDesktopTab,
    required this.iconOf,
    required this.themeLabel,
    required this.themeIcon,
    required this.onCycleTheme,
  });

  final PrototypeState state;
  final bool collapsed;
  final bool reducedMotion;
  final List<NavTab> tabs;
  final bool moreOpen;
  final MobileRootTab activeRoot;
  final ValueChanged<MobileRootTab> onSelectRoot;
  final ValueChanged<NavTab> onSelectDesktopTab;
  final IconData Function(NavTab, bool) iconOf;
  final String themeLabel;
  final IconData themeIcon;
  final VoidCallback onCycleTheme;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final isSimple = state.isSimpleMode;

    return AnimatedContainer(
      duration: reducedMotion
          ? Duration.zero
          : const Duration(milliseconds: 180),
      curve: Curves.easeInOutCubic,
      width: collapsed ? 64 : 212,
      color: c.sidebar,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedContainer(
            duration: reducedMotion ? Duration.zero : MeridianMotion.layout,
            curve: Curves.easeInOutCubic,
            height: 80,
            padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 20),
            alignment: collapsed ? Alignment.center : Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const MeridianLogo(size: 32),
                if (!collapsed) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Meridian',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w600,
                            color: c.ink,
                            height: 1.05,
                          ),
                        ),
                        if (!state.isRealMode)
                          Text(
                            '${state.uiMode.shortLabel}模式 · 模拟',
                            style: TextStyle(fontSize: 11, color: c.inkMuted),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 4),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              children: isSimple
                  ? [
                      for (final root in MobileRootTab.values)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: _RailItem(
                            label: root == MobileRootTab.more
                                ? '更多功能'
                                : switch (root) {
                                    MobileRootTab.home => NavTab.home.label,
                                    MobileRootTab.nodes => '节点',
                                    MobileRootTab.subscriptions => '订阅',
                                    MobileRootTab.connections =>
                                      UiTerminology.connectionsNav(
                                        simple: true,
                                      ),
                                    MobileRootTab.more => '更多功能',
                                  },
                            icon: switch (root) {
                              MobileRootTab.home =>
                                activeRoot == root
                                    ? Icons.home
                                    : Icons.home_outlined,
                              MobileRootTab.nodes =>
                                activeRoot == root
                                    ? Icons.hub
                                    : Icons.hub_outlined,
                              MobileRootTab.subscriptions =>
                                activeRoot == root
                                    ? Icons.layers
                                    : Icons.layers_outlined,
                              MobileRootTab.connections =>
                                activeRoot == root
                                    ? Icons.cable
                                    : Icons.cable_outlined,
                              MobileRootTab.more =>
                                activeRoot == root
                                    ? Icons.grid_view
                                    : Icons.grid_view_outlined,
                            },
                            selected: activeRoot == root,
                            collapsed: collapsed,
                            onTap: () => onSelectRoot(root),
                          ),
                        ),
                    ]
                  : [
                      for (final (idx, tab) in tabs.indexed)
                        Padding(
                          padding: EdgeInsets.only(
                            bottom: 2,
                            top: const [3, 5, 8].contains(idx) ? 16 : 0,
                          ),
                          child: _RailItem(
                            label: !state.isRealMode
                                ? tab.label
                                : switch (tab) {
                                    NavTab.nodes => "节点",
                                    NavTab.subscriptions => "订阅",
                                    NavTab.rules => "规则",
                                    NavTab.connections => "连接",
                                    NavTab.networkDns => "网络与 DNS",
                                    _ => tab.label,
                                  },
                            icon: iconOf(
                              tab,
                              !moreOpen && state.currentTab == tab,
                            ),
                            selected: !moreOpen && state.currentTab == tab,
                            collapsed: collapsed,
                            shortcut: 'Ctrl + ${(idx + 1) % 10}',
                            onTap: () => onSelectDesktopTab(tab),
                          ),
                        ),
                      _RailItem(
                        label: '更多功能',
                        icon: moreOpen ? Icons.grid_view : Icons.grid_view_outlined,
                        selected: moreOpen,
                        collapsed: collapsed,
                        onTap: () => onSelectRoot(MobileRootTab.more),
                      ),
                    ],
            ),
          ),
          Divider(height: 1, color: c.hairline),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (collapsed)
                  _RailItem(
                    label: '切换为${state.isProMode ? "简洁" : "专业"}模式 (^⇧M)',
                    icon: state.isProMode
                        ? Icons.view_quilt_outlined
                        : Icons.space_dashboard_outlined,
                    selected: false,
                    collapsed: true,
                    onTap: state.toggleUiMode,
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: UiModeToggle(
                      value: state.uiMode,
                      onChanged: state.setUiMode,
                      compact: true,
                      reducedMotion: reducedMotion,
                      expand: true,
                    ),
                  ),
                if (state.currentTab != NavTab.home || !state.isRealMode)
                  _RailItem(
                    label: themeLabel,
                    icon: themeIcon,
                    selected: false,
                    collapsed: collapsed,
                    onTap: onCycleTheme,
                  ),
                const SizedBox(height: 2),
                _RailItem(
                  label: collapsed ? '展开' : '收起导航',
                  icon: collapsed ? Icons.chevron_right : Icons.chevron_left,
                  selected: false,
                  collapsed: collapsed,
                  shortcut: '^B',
                  onTap: state.toggleSidebar,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _RailItem extends StatelessWidget {
  const _RailItem({
    required this.label,
    required this.icon,
    required this.selected,
    required this.collapsed,
    required this.onTap,
    this.shortcut,
  });

  final String label;
  final IconData icon;
  final bool selected;
  final bool collapsed;
  final VoidCallback onTap;
  final String? shortcut;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Tooltip(
      message: [label, ?shortcut].join('    '),
      child: Semantics(
        selected: selected,
        button: true,
        label: collapsed ? label : null,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(6),
            child: AnimatedContainer(
              duration: MeridianMotion.duration(context),
              curve: MeridianMotion.curve,
              constraints: const BoxConstraints(minHeight: 40),
              padding: EdgeInsets.symmetric(
                horizontal: collapsed ? 0 : 12,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: selected ? c.surfaceRaised : Colors.transparent,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Row(
                mainAxisAlignment: collapsed
                    ? MainAxisAlignment.center
                    : MainAxisAlignment.start,
                children: [
                  Icon(icon, size: 19, color: selected ? c.accent : c.inkMuted),
                  if (!collapsed) ...[
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: selected
                              ? FontWeight.w600
                              : FontWeight.w400,
                          color: selected ? c.ink : c.inkBody,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MobileBottomBar extends StatelessWidget {
  const _MobileBottomBar({
    required this.current,
    required this.isPro,
    required this.onSelect,
  });

  final MobileRootTab current;
  final bool isPro;
  final ValueChanged<MobileRootTab> onSelect;

  IconData _icon(MobileRootTab tab, bool active) => switch (tab) {
    MobileRootTab.home => active ? Icons.home : Icons.home_outlined,
    MobileRootTab.nodes => active ? Icons.hub : Icons.hub_outlined,
    MobileRootTab.subscriptions =>
      active ? Icons.layers : Icons.layers_outlined,
    MobileRootTab.connections => active ? Icons.cable : Icons.cable_outlined,
    MobileRootTab.more => active ? Icons.grid_view : Icons.grid_view_outlined,
  };

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final bottomInset = MediaQuery.paddingOf(context).bottom;
    return Container(
      padding: EdgeInsets.only(
        top: 5,
        bottom: bottomInset > 0 ? bottomInset : 7,
      ),
      decoration: BoxDecoration(
        color: c.sidebar,
        border: Border(top: BorderSide(color: c.hairline, width: 1)),
      ),
      child: Row(
        children: [
          for (final tab in MobileRootTab.values)
            Expanded(
              child: Semantics(
                button: true,
                selected: tab == current,
                label: tab.label,
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    onTap: () => onSelect(tab),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 46),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              _icon(tab, tab == current),
                              size: 20,
                              color: tab == current ? c.accent : c.inkMuted,
                            ),
                            const SizedBox(height: 3),
                            Text(
                              tab.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: tab == current
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: tab == current ? c.accent : c.inkMuted,
                                height: 1.05,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
