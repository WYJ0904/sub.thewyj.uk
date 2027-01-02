import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../core/yaml_config_engine.dart';
import '../core/yaml_redaction_preview.dart';
import '../theme/meridian_theme.dart';
import 'common_ui.dart';
import 'home_controls.dart' show HomeAction;

/// Custom `TextEditingController` providing lightweight, flicker-free YAML
/// syntax highlighting and error-line marking without `code_forge` (FP-020).
class YamlHighlightController extends TextEditingController {
  YamlHighlightController({
    super.text,
    this.keyColor = const Color(0xFF3B82F6),
    this.stringColor = const Color(0xFF10B981),
    this.commentColor = const Color(0xFF6B7280),
    this.numberColor = const Color(0xFFF59E0B),
    this.markerColor = const Color(0xFF8B5CF6),
    this.errorBgColor = const Color(0x33EF4444),
  });

  Color keyColor;
  Color stringColor;
  Color commentColor;
  Color numberColor;
  Color markerColor;
  Color errorBgColor;
  Set<int> errorLines = const {};

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final base = style ?? const TextStyle();
    return buildYamlHighlightedSpan(
      text: value.text,
      baseStyle: base,
      keyColor: keyColor,
      stringColor: stringColor,
      commentColor: commentColor,
      numberColor: numberColor,
      markerColor: markerColor,
      errorLines: errorLines,
      errorBgColor: errorBgColor,
    );
  }
}

/// UI-only read model. Never the controller passed to save or validate.
class RedactedYamlController extends YamlHighlightController {
  YamlRedactedPreview? _preview;
  Map<int,int> _lineMap=const {};
  int? sourceLine(int line)=>_lineMap[line];
  int get redactions=>_preview?.redactedSpanCount??0;
  bool get available=>_preview?.canPreview==true&&_preview?.status==YamlPreviewStatus.ready;
  String get issue {
    final error=_preview?.errorMessage??'';
    if(error.isNotEmpty)return error;
    return switch(_preview?.status){
      YamlPreviewStatus.tooLarge=>'配置超出安全预览上限。',
      YamlPreviewStatus.empty=>'没有可预览的内容。',
      _=>'无法生成脱敏预览，请检查配置。',
    };
  }
  void load(String source){
    try{_preview=buildRedactedYamlPreview(source);}
    catch(_){_preview=null;}
    _lineMap=available?_preview!.lineMap:const {};
    text=available?_preview!.redactedYaml:'';
  }
}

/// Complete YAML editor panel with synchronized line numbers, live diagnostics,
/// search/replace, Tab-to-2-spaces indentation, and optional core validation.
class YamlEditorPanel extends StatefulWidget {
  const YamlEditorPanel({
    super.key,
    required this.controller,
    this.onChanged,
    this.onValidateWithCore,
    this.coreValidationResult = '',
    this.readOnly = false,
    this.linkedHeight,
  });

  final YamlHighlightController controller;
  final ValueChanged<String>? onChanged;
  final VoidCallback? onValidateWithCore;
  final String coreValidationResult;
  final bool readOnly;
  final double? linkedHeight;

  @override
  State<YamlEditorPanel> createState() => YamlEditorPanelState();
}

class YamlEditorPanelState extends State<YamlEditorPanel> {
  final ScrollController _editorScroll = ScrollController();
  final ScrollController _hScroll = ScrollController();
  final ScrollController _gutterScroll = ScrollController();
  final _findFocus=FocusNode();
  final _editorFocus=FocusNode();
  void openSearch(){
    if(!_showSearch)setState(()=>_showSearch=true);
    WidgetsBinding.instance.addPostFrameCallback((_){
      if(mounted&&_showSearch){
        _findFocus.requestFocus();
        _findCtrl.selection=TextSelection(baseOffset:0,extentOffset:_findCtrl.text.length);
      }
    });
  }
  final TextEditingController _findCtrl = TextEditingController();
  final TextEditingController _replaceCtrl = TextEditingController();

  YamlValidationResult _validation = const YamlValidationResult(
    isValid: true,
    diagnostics: [],
  );
  bool _showSearch = false;
  bool _softWrap = false;
  Timer? _debounce;
  String _cachedTextForWidth = '';
  double _cachedMaxLineWidth = 0.0;
  double _cachedFontSize = 0.0;
  double _cachedTextScale = 1.0;

  @override
  void initState() {
    super.initState();
    _editorScroll.addListener(_syncGutter);
    widget.controller.addListener(_onTextChanged);
    _runValidation(widget.controller.text);
  }

  @override
  void didUpdateWidget(covariant YamlEditorPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
      _cachedTextForWidth = '';
      _runValidation(widget.controller.text);
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _editorScroll.removeListener(_syncGutter);
    widget.controller.removeListener(_onTextChanged);
    _editorScroll.dispose();
    _hScroll.dispose();
    _gutterScroll.dispose();
    _findFocus.dispose();
    _editorFocus.dispose();
    _findCtrl.dispose();
    _replaceCtrl.dispose();
    super.dispose();
  }

  double _measureMaxLineWidth(
    String text,
    TextStyle style,
    TextScaler textScaler,
  ) {
    final fontSize = style.fontSize ?? 12.0;
    final scale = textScaler.scale(10.0) / 10.0;
    if (text == _cachedTextForWidth &&
        (fontSize - _cachedFontSize).abs() < 0.01 &&
        (scale - _cachedTextScale).abs() < 0.01) {
      return _cachedMaxLineWidth;
    }
    var longest = '';
    for (final line in text.split('\n')) {
      if (line.length > longest.length) longest = line;
    }
    var width = 0.0;
    if (longest.isNotEmpty) {
      final tp = TextPainter(
        text: TextSpan(text: longest, style: style),
        textDirection: TextDirection.ltr,
        textScaler: textScaler,
        maxLines: 1,
      )..layout();
      width = tp.width;
      tp.dispose();
    }
    _cachedTextForWidth = text;
    _cachedFontSize = fontSize;
    _cachedTextScale = scale;
    _cachedMaxLineWidth = width;
    return width;
  }

  void _ensureHorizontalCaretVisible(
    TextStyle style,
    TextScaler textScaler,
  ) {
    if (_softWrap || !_hScroll.hasClients) return;
    final sel = widget.controller.selection;
    if (!sel.isValid || sel.extentOffset < 0) return;
    final text = widget.controller.text;
    final offset = sel.extentOffset.clamp(0, text.length);
    final lineStart = offset==0?-1:text.lastIndexOf('\n', offset-1);
    final prefix = text.substring(lineStart == -1 ? 0 : lineStart + 1, offset);
    final tp = TextPainter(
      text: TextSpan(text: prefix, style: style),
      textDirection: TextDirection.ltr,
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final caretX = tp.width + 10.0;
    tp.dispose();
    final viewW = _hScroll.position.viewportDimension;
    final cur = _hScroll.offset;
    const pad = 28.0;
    if (caretX < cur + pad) {
      _hScroll.jumpTo((caretX - pad).clamp(0.0, _hScroll.position.maxScrollExtent));
    } else if (caretX > cur + viewW - pad) {
      _hScroll.jumpTo((caretX - viewW + pad).clamp(0.0, _hScroll.position.maxScrollExtent));
    }
  }

  void _syncGutter() {
    if (!_gutterScroll.hasClients || !_editorScroll.hasClients) return;
    final target = _editorScroll.offset.clamp(
      0.0,
      _gutterScroll.position.maxScrollExtent,
    );
    if ((_gutterScroll.offset - target).abs() > 0.5) {
      _gutterScroll.jumpTo(target);
    }
  }

  void _onTextChanged() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 180), () {
      if (!mounted) return;
      _runValidation(widget.controller.text);
      widget.onChanged?.call(widget.controller.text);
    });
    if (!_softWrap && mounted) {
      final style = monoStyle(context, size: 12, color: MeridianColors.of(context).ink)
          .copyWith(height: 18.2 / 12.0);
      final scaler = MediaQuery.textScalerOf(context);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _ensureHorizontalCaretVisible(style, scaler);
      });
    }
  }

  void _runValidation(String text) {
    if (widget.linkedHeight != null && widget.readOnly) {
      widget.controller.errorLines=const {};
      return;
    }
    final res = validateMihomoYaml(text);
    final errLines = <int>{
      for (final d in res.diagnostics)
        if (d.severity == YamlDiagnosticSeverity.error) d.line,
    };
    widget.controller.errorLines = errLines;
    if (mounted) setState(() => _validation = res);
  }

  void _jumpToLine(int line) {
    final lines = widget.controller.text.split('\n');
    final clamped = line.clamp(1, lines.length);
    var offset = 0;
    for (var i = 0; i < clamped - 1; i++) {
      offset += lines[i].length + 1;
    }
    widget.controller.selection = TextSelection.collapsed(offset: offset);
    if (_editorScroll.hasClients) {
      final lineHeight = MediaQuery.textScalerOf(context).scale(12.0) * (18.2 / 12.0);
      if (MediaQuery.disableAnimationsOf(context)) {
        _editorScroll.jumpTo(((clamped-3)*lineHeight).clamp(0.0,_editorScroll.position.maxScrollExtent));
        return;
      }
      _editorScroll.animateTo(
        ((clamped - 3) * lineHeight).clamp(0.0, _editorScroll.position.maxScrollExtent),
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOut,
      );
    }
  }

  void _insertTwoSpaces() {
    if (widget.readOnly) return;
    final sel = widget.controller.selection;
    final text = widget.controller.text;
    if (!sel.isValid) return;
    final next = text.replaceRange(sel.start, sel.end, '  ');
    widget.controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: sel.start + 2),
    );
  }

  void _replaceAll() {
    if (widget.readOnly) return;
    final find = _findCtrl.text;
    if (find.isEmpty) return;
    final next = widget.controller.text.replaceAll(find, _replaceCtrl.text);
    widget.controller.text = next;
    _runValidation(next);
  }

  void _nextMatch(){
    final query=_findCtrl.text;
    final raw=widget.controller.text;
    if(query.isEmpty)return;
    final end=widget.controller.selection.end.clamp(0,raw.length);
    var index=raw.indexOf(query,end);
    if(index<0)index=raw.indexOf(query);
    if(index<0){
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content:Text('未找到匹配内容')));
      return;
    }
    _editorFocus.requestFocus();
    _jumpToLine('\n'.allMatches(raw.substring(0,index)).length+1);
    widget.controller.selection=TextSelection(baseOffset:index,extentOffset:index+query.length);
  }

  Widget _linkedBar(MeridianColors c){
    Widget input(TextEditingController ctrl,String label)=>TextField(focusNode:ctrl==_findCtrl?_findFocus:null,controller:ctrl,style:monoStyle(context,size:13),autocorrect:false,enableSuggestions:false,enableIMEPersonalizedLearning:false,
      onSubmitted:(_)=>_nextMatch(),decoration:InputDecoration(hintText:label,isDense:true,filled:true,fillColor:c.surfaceSubtle,border:OutlineInputBorder(borderRadius:BorderRadius.circular(6),borderSide:BorderSide.none)));
    final preview=widget.controller;
    final stats=widget.readOnly?(preview is RedactedYamlController?'只读 · 已脱敏 ${preview.redactions} 处':'只读'):_validation.isValid?'语法通过 · ${_validation.proxyCount} 节点 · ${_validation.groupCount} 组 · ${_validation.ruleCount} 规则':'发现 ${_validation.errorCount} 个问题';
    return Column(children:[
       Row(children:[
        Expanded(child:Text(stats,style:TextStyle(color:c.inkMuted,fontSize:12))),
        HomeAction(widget.readOnly?'查找':'查找和替换',Icons.search,()=>setState(()=>_showSearch=!_showSearch)),
        HomeAction(_softWrap?'横向滚动':'自动换行',_softWrap?Icons.swap_horiz:Icons.wrap_text,()=>setState(()=>_softWrap=!_softWrap)),
        HomeAction(widget.readOnly?'复制脱敏预览':'复制完整原文',Icons.copy_outlined,()async{
         final messenger=ScaffoldMessenger.of(context);
         try{
          await Clipboard.setData(ClipboardData(text:widget.controller.text));
          if(mounted)messenger.showSnackBar(SnackBar(content:Text(widget.readOnly?'已复制脱敏预览':'已复制完整原文，请注意剪贴板安全。')));
         }catch(_){if(mounted)messenger.showSnackBar(const SnackBar(content:Text('未能复制，请重试。')));}
        }),
       ]),
       MeridianReveal(open:_showSearch,builder:()=>Padding(padding:const EdgeInsets.only(bottom:8),child:Column(children:[
         Row(children:[Expanded(child:input(_findCtrl,'查找')),HomeAction('下一个匹配项',Icons.arrow_downward,_nextMatch)]),
         if(!widget.readOnly)Row(children:[Expanded(child:input(_replaceCtrl,'替换为')),TextButton(onPressed:_replaceAll,child:const Text('全部替换'))]),
       ]))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    widget.controller
      ..keyColor = c.accent
      ..stringColor = c.ok
      ..commentColor = c.inkMuted
      ..numberColor = c.warn
      ..markerColor = isDark ? const Color(0xFFA78BFA) : const Color(0xFF7C3AED)
      ..errorBgColor = c.danger.withValues(alpha: 0.16);

    final lineCount = '\n'.allMatches(widget.controller.text).length + 1;
    final errorLines = widget.controller.errorLines;
    final preview=widget.controller;
    if(preview is RedactedYamlController&&!preview.available){
      return Padding(padding:const EdgeInsets.symmetric(vertical:20),child:Text(preview.issue,style:TextStyle(color:c.warn,fontSize:14)));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if(widget.linkedHeight!=null) _linkedBar(c) else
        Wrap(
          spacing: 6,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            _StatusChip(
              label: _validation.isValid
                  ? '语法通过 · ${_validation.proxyCount} 节点 / ${_validation.groupCount} 组 / ${_validation.ruleCount} 规则'
                  : '发现 ${_validation.errorCount} 个错误',
              color: _validation.isValid ? c.ok : c.danger,
            ),
            if (_validation.unknownTopLevelKeys.isNotEmpty)
              _StatusChip(
                label: '保留未知字段 ${_validation.unknownTopLevelKeys.length} 个',
                color: c.accent,
              ),
            MeridianButton(
              label: '查找/替换',
              icon: Icons.search,
              compact: true,
              onPressed: () => setState(() => _showSearch = !_showSearch),
            ),
            if (widget.onValidateWithCore != null)
              MeridianButton(
                label: '内核校验',
                icon: Icons.verified_outlined,
                compact: true,
                onPressed: widget.onValidateWithCore,
              ),
            MeridianButton(
              label: _softWrap ? '自动换行' : '横向滚动',
              icon: _softWrap ? Icons.wrap_text : Icons.swap_horiz,
              compact: true,
              onPressed: () => setState(() => _softWrap = !_softWrap),
            ),
            MeridianButton(
              label: '复制',
              icon: Icons.copy,
              compact: true,
              onPressed: () async {
                await Clipboard.setData(
                  ClipboardData(text: widget.controller.text),
                );
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('已复制到剪贴板')),
                  );
                }
              },
            ),
          ],
        ),

        if (widget.coreValidationResult.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            widget.coreValidationResult,
            style: monoStyle(context, size: 11, color: widget.coreValidationResult.contains('通过') ? c.ok : c.danger),
          ),
        ],

        if (widget.linkedHeight==null && _showSearch) ...[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 150, maxWidth: 200, minHeight: 30),
                child: TextField(
                  controller: _findCtrl,
                  style: monoStyle(context, size: 11.5, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '查找…',
                    hintStyle: TextStyle(fontSize: 11, color: c.inkMuted),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    filled: true,
                    fillColor: c.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(MeridianRadii.xs),
                      borderSide: BorderSide(color: c.hairline),
                    ),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(minWidth: 150, maxWidth: 200, minHeight: 30),
                child: TextField(
                  controller: _replaceCtrl,
                  style: monoStyle(context, size: 11.5, color: c.ink),
                  decoration: InputDecoration(
                    isDense: true,
                    hintText: '替换为…',
                    hintStyle: TextStyle(fontSize: 11, color: c.inkMuted),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                    filled: true,
                    fillColor: c.surfaceSubtle,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(MeridianRadii.xs),
                      borderSide: BorderSide(color: c.hairline),
                    ),
                  ),
                ),
              ),
              MeridianButton(
                label: '全部替换',
                compact: true,
                onPressed: widget.readOnly ? null : _replaceAll,
              ),
            ],
          ),
        ],

        const SizedBox(height: 8),

        _EditorHeight(height:widget.linkedHeight,
          child: Container(
            decoration: BoxDecoration(
              color: c.surfaceSubtle,
              borderRadius: BorderRadius.circular(MeridianRadii.md),
              border: widget.linkedHeight!=null?null:Border.all(
                color: _validation.isValid ? c.hairline : c.danger.withValues(alpha: 0.5),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!_softWrap) ...[
                  // Line number gutter (hidden during soft wrap to prevent drift)
                  Container(
                    width: 44,
                    color: c.surface,
                    child: ListView.builder(
                      controller: _gutterScroll,
                      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
                      itemCount: lineCount,
                      itemExtent:
                          MediaQuery.textScalerOf(context).scale(12.0) * (18.2 / 12.0),
                      itemBuilder: (context, idx) {
                        final ln = preview is RedactedYamlController?preview.sourceLine(idx+1):idx+1;
                        final isErr = errorLines.contains(ln);
                        return Text(
                          ln?.toString()??'—',
                          textAlign: TextAlign.right,
                          style: monoStyle(
                            context,
                            size: 11,
                            color: isErr ? c.danger : c.inkMuted,
                            weight: isErr ? FontWeight.w700 : FontWeight.w400,
                          ),
                        );
                      },
                    ),
                  ),
                  Container(width: 1, color: c.hairline),
                ],
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final editorStyle = monoStyle(context, size: 12, color: c.ink)
                          .copyWith(height: 18.2 / 12.0);
                      final scaler = MediaQuery.textScalerOf(context);
                      final field = CallbackShortcuts(
                        bindings: {
                          const SingleActivator(LogicalKeyboardKey.tab): _insertTwoSpaces,
                          const SingleActivator(LogicalKeyboardKey.escape): _editorFocus.unfocus,
                          if(widget.linkedHeight!=null)const SingleActivator(LogicalKeyboardKey.keyF,control:true):openSearch,
                          if(_showSearch)const SingleActivator(LogicalKeyboardKey.f3):_nextMatch,
                        },
                        child: TextField(
                          autocorrect:false,enableSuggestions:false,enableIMEPersonalizedLearning:false,
                          focusNode:_editorFocus,
                          controller: widget.controller,
                          scrollController: _editorScroll,
                          readOnly: widget.readOnly || widget.controller is RedactedYamlController,
                          maxLines: null,
                          expands: true,
                          textAlignVertical: TextAlignVertical.top,
                          style: editorStyle,
                          decoration: const InputDecoration(
                            contentPadding: EdgeInsets.all(10),
                            border: InputBorder.none,
                            isCollapsed: true,
                          ),
                        ),
                      );
                      if (_softWrap) {
                        return field;
                      }
                      final longestW = _measureMaxLineWidth(
                        widget.controller.text,
                        editorStyle,
                        scaler,
                      );
                      final contentWidth = math.max(
                        constraints.maxWidth,
                        longestW + 64.0,
                      );
                      return Scrollbar(
                        controller: _hScroll,
                        thumbVisibility: contentWidth > constraints.maxWidth + 1,
                        notificationPredicate: (n) => n.depth == 0,
                        child: SingleChildScrollView(
                          controller: _hScroll,
                          scrollDirection: Axis.horizontal,
                          physics: const ClampingScrollPhysics(),
                          child: SizedBox(
                            width: contentWidth,
                            height: constraints.maxHeight,
                            child: field,
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),

        // Diagnostics strip
        if (_validation.diagnostics.isNotEmpty) ...[
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 96),
            child: Container(
              decoration: BoxDecoration(
                color: c.surface,
                borderRadius: BorderRadius.circular(MeridianRadii.sm),
                border: Border.all(color: c.hairline),
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _validation.diagnostics.length,
                separatorBuilder: (_, _) => Divider(height: 1, color: c.hairline),
                itemBuilder: (context, i) {
                  final d = _validation.diagnostics[i];
                  final col = switch (d.severity) {
                    YamlDiagnosticSeverity.error => c.danger,
                    YamlDiagnosticSeverity.warning => c.warn,
                    YamlDiagnosticSeverity.info => c.accent,
                  };
                  return InkWell(
                    onTap: () => _jumpToLine(d.line),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                      child: Row(
                        children: [
                          Text(
                            'L${d.line}:${d.column}',
                            style: monoStyle(context, size: 10.5, weight: FontWeight.w600, color: col),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              d.message,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 11, color: c.inkBody),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ],
      ],
    );
  }
}

class _EditorHeight extends StatelessWidget{
 const _EditorHeight({required this.height, required this.child});
 final double? height;
 final Widget child;
 @override Widget build(BuildContext context)=>height==null?Expanded(child:child):SizedBox(height:height,child:child);
}

/// Unified diff preview with unknown-field preservation report.
class ConfigDiffPreview extends StatelessWidget {
  const ConfigDiffPreview({
    super.key,
    required this.diff,
  });

  final ConfigDiffSummary diff;

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            _StatusChip(label: '+${diff.addedCount} 行', color: c.ok),
            _StatusChip(label: '-${diff.removedCount} 行', color: c.danger),
            _StatusChip(
              label: '节点 ${_fmtDelta(diff.proxyDelta)} / 组 ${_fmtDelta(diff.groupDelta)} / 规则 ${_fmtDelta(diff.ruleDelta)}',
              color: c.accent,
            ),
            if (diff.preservedUnknownKeys.isNotEmpty)
              _StatusChip(
                label: '已保留未知字段: ${diff.preservedUnknownKeys.join(", ")}',
                color: c.ok,
              ),
            if (diff.droppedUnknownKeys.isNotEmpty)
              _StatusChip(
                label: '警告: 移除未知字段 ${diff.droppedUnknownKeys.join(", ")}',
                color: c.warn,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Expanded(
          child: Container(
            decoration: BoxDecoration(
              color: c.surfaceSubtle,
              borderRadius: BorderRadius.circular(MeridianRadii.md),
              border: Border.all(color: c.hairline),
            ),
            child: ListView.builder(
              itemCount: diff.lines.length,
              itemBuilder: (context, i) {
                final l = diff.lines[i];
                final bg = switch (l.kind) {
                  DiffLineKind.added => c.ok.withValues(alpha: 0.14),
                  DiffLineKind.removed => c.danger.withValues(alpha: 0.14),
                  _ => Colors.transparent,
                };
                final fg = switch (l.kind) {
                  DiffLineKind.added => c.ok,
                  DiffLineKind.removed => c.danger,
                  _ => c.inkBody,
                };
                final prefix = switch (l.kind) {
                  DiffLineKind.added => '+',
                  DiffLineKind.removed => '-',
                  _ => ' ',
                };
                return Container(
                  color: bg,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 1.5),
                  child: Text(
                    '$prefix ${l.text}',
                    style: monoStyle(context, size: 11, color: fg),
                  ),
                );
              },
            ),
          ),
        ),
      ],
    );
  }

  String _fmtDelta(int d) => d > 0 ? '+$d' : '$d';
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(MeridianRadii.xs),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: color),
      ),
    );
  }
}
