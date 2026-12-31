import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../core/local_file_picker.dart';
import '../models/ui_preferences.dart';
import '../theme/meridian_theme.dart';
import '../widgets/common_ui.dart';

class FormIssue implements Exception {
  const FormIssue(this.message);
  final String message;
}

bool validWebUrl(String text) {
  final uri = Uri.tryParse(text);
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      !text.contains(RegExp(r'\s')) &&
      (!uri.hasPort || (uri.port > 0 && uri.port <= 65535));
}

Future<T?> openForm<T>(
  BuildContext context, {
  required String title,
  required List<Widget> Function(FormBody form) fields,
  String? action,
  FutureOr<T> Function(FormBody form)? submit,
  bool danger = false,
  double width = 520,
  bool reduced = false,
}) {
  return showMeridianModal<T>(
    context: context,
    maxWidth: width,
    maxHeightFactor: .91,
    reducedMotion:
        reduced ||
        MediaQuery.disableAnimationsOf(context) ||
        MeridianMotionScope.of(context) != MotionPreference.full,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: AuxFormView._(title, fields, action, submit, danger),
    ),
  );
}

class AuxFormView extends StatefulWidget {
  const AuxFormView._(
    this.title,
    this.fields,
    this.action,
    this.submit,
    this.danger,
  );
  final String title;
  final String? action;
  final bool danger;
  final List<Widget> Function(FormBody) fields;
  final FutureOr<Object?> Function(FormBody)? submit;
  @override
  FormBody createState() => FormBody();
}

class FormBody extends State<AuxFormView> with WidgetsBindingObserver {
  final _inputs = <String, TextEditingController>{};
  final _revealed = <String>{};
  String? _error;
  bool _busy = false;

  TextEditingController input(String id, [String initial = '']) =>
      _inputs.putIfAbsent(id, () => TextEditingController(text: initial));

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _revealed.isNotEmpty) {
      setState(_revealed.clear);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final c in _inputs.values) {
      c.dispose();
    }
    super.dispose();
  }

  void change(VoidCallback edit) {
    if (!mounted || _busy) return;
    setState(() {
      _error = null;
      edit();
    });
  }

  Future<void> _save() async {
    if (_busy || widget.submit == null) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.submit!(this);
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        Navigator.pop(context, result);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = e is FormIssue ? e.message : '操作未完成，请检查输入后重试。';
        });
      }
    }
  }

  Widget field(
    String id,
    String label, {
    String initial = '',
    int lines = 1,
    bool secret = false,
    TextInputType? keyboard,
    bool enabled = true,
    Widget? suffix,
    String? hint,
    ValueChanged<String>? onChanged,
    bool code = false,
  }) {
    final hidden = secret && !_revealed.contains(id);
    return TextField(
      key: ValueKey('field-$id'),
      controller: input(id, initial),
      autocorrect: false,
      enableSuggestions: false,
      enabled: enabled,
      keyboardType: keyboard,
      obscureText: hidden,
      minLines: lines == 1 ? 1 : 3,
      maxLines: lines,
      onChanged: (v) {
        if (_error != null) change(() {});
        onChanged?.call(v);
      },
      style: code ? monoStyle(context, size: 13) : null,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        alignLabelWithHint: lines > 1,
        suffixIcon: secret
            ? IconButton(
                tooltip: hidden ? '显示内容' : '隐藏内容',
                icon: Icon(
                  hidden
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 18,
                ),
                onPressed: () => change(() {
                  if (hidden) {
                    _revealed.add(id);
                  } else {
                    _revealed.remove(id);
                  }
                }),
              )
            : suffix,
      ),
    );
  }

  Widget note(String text, {bool warning = false}) {
    final c = MeridianColors.of(context);
    return Text(
      text,
      style: TextStyle(
        fontSize: 13,
        height: 1.45,
        color: warning ? c.warn : c.inkMuted,
      ),
    );
  }

  Widget choices<T>(Map<T, String> values, T current, ValueChanged<T> update) =>
      Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          for (final e in values.entries)
            ChoiceChip(
              label: Text(e.value, overflow: TextOverflow.ellipsis),
              selected: e.key == current,
              showCheckmark: false,
              materialTapTargetSize: MaterialTapTargetSize.padded,
              labelStyle: TextStyle(
                fontSize: 13,
                color: current == e.key
                    ? MeridianColors.of(context).accent
                    : MeridianColors.of(context).inkBody,
              ),
              selectedColor: MeridianColors.of(context).surfaceRaised,
              backgroundColor: MeridianColors.of(context).surface,
              side: BorderSide.none,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
              onSelected: (_) => change(() => update(e.key)),
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    final body = widget.fields(this);
    return PopScope(
      canPop: !_busy,
      child: Material(
        color: Colors.transparent,
        child: LayoutBuilder(
          builder: (context, box) {
            final actions = Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 4,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => Navigator.pop(context),
                  style: TextButton.styleFrom(minimumSize: const Size(64, 44)),
                  child: Text(widget.action == null ? '关闭' : '取消'),
                ),
                if (widget.action != null)
                  FilledButton(
                    key: const ValueKey('form-submit'),
                    onPressed: _busy || widget.submit == null ? null : _save,
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(84, 44),
                      backgroundColor: widget.danger ? c.danger : c.accent,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(8),
                      ),
                    ),
                    child: Text(_busy ? '处理中…' : widget.action!),
                  ),
              ],
            );
            final compact =
                box.maxHeight < 300 ||
                MediaQuery.textScalerOf(context).scale(14) > 20;
            final content = SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    widget.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: 6),
                  AbsorbPointer(
                    absorbing: _busy,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final w in body)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: w,
                          ),
                      ],
                    ),
                  ),
                  if (compact) ...[const SizedBox(height: 12), actions],
                ],
              ),
            );
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Flexible(child: content),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 4,
                    ),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(color: c.danger, fontSize: 13),
                      ),
                    ),
                  ),
                if (!compact) ...[
                  Divider(height: 1, color: c.hairline),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 10,
                    ),
                    child: actions,
                  ),
                ],
              ],
            );
          },
        ),
      ),
    );
  }
}

Widget yamlPathField(FormBody f) => f.field(
  'path',
  'YAML 文件路径',
  suffix: LocalFilePicker.isNativeDialogSupported
      ? IconButton(
          tooltip: '浏览文件',
          icon: const Icon(Icons.folder_open_outlined),
          onPressed: () async {
            final path = await LocalFilePicker.pickFile(title: '选择 YAML 配置');
            if (path != null && f.mounted) {
              f.change(() => f.input('path').text = path);
            }
          },
        )
      : null,
);
