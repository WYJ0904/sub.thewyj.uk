part of 'real_network_screen.dart';

extension _NetworkFields on _RealNetworkScreenState {
  Widget _draftField(
    BuildContext context,
    String key,
    String title,
    String raw,
    ValueChanged<String> commit, {
    required String? Function(String) error,
    String? summary,
    String? hint,
    bool number = false,
    bool multiline = false,
    bool sensitive = false,
  }) {
    final c = MeridianColors.of(context);
    return InkWell(
      key: ValueKey(key),
      borderRadius: BorderRadius.circular(6),
      onTap: () async {
        final original = _draftConfig;
        final result = await showMeridianModal<String>(
          context: context,
          maxWidth: 520,
          reducedMotion: accessReduced(context),
          builder: (ctx) => _NetworkValueEditor(
            title: title,
            value: raw,
            help: hint,
            number: number,
            multiline: multiline,
            validate: error,
            sensitive: sensitive,
          ),
        );
        if (!mounted ||
            result == null ||
            result == raw ||
            !identical(original, _draftConfig)) {
          return;
        }
        commit(result);
      },
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 52),
        child: Row(
          children: [
            const SizedBox(width: 32),
            Expanded(
              child: Text(
                title,
                style: TextStyle(fontSize: 14, color: c.inkBody),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Align(
                alignment: Alignment.centerRight,
                child: Text(
                  summary ?? (raw.isEmpty ? '未设置' : raw),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.right,
                  style: TextStyle(fontSize: 13, color: c.inkMuted),
                ),
              ),
            ),
            const SizedBox(width: 7),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: Icon(Icons.chevron_right, size: 18, color: c.inkMuted),
            ),
          ],
        ),
      ),
    );
  }
}

class _NetworkValueEditor extends StatefulWidget {
  const _NetworkValueEditor({
    required this.title,
    required this.value,
    required this.help,
    required this.number,
    required this.multiline,
    required this.validate,
    required this.sensitive,
  });
  final String title, value;
  final String? help;
  final bool number, multiline, sensitive;
  final String? Function(String) validate;

  @override
  State<_NetworkValueEditor> createState() => _NetworkValueEditorState();
}

class _NetworkValueEditorState extends State<_NetworkValueEditor>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    if (widget.sensitive) WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && mounted && revealed) {
      setState(() => revealed = false);
    }
  }

  late final input = TextEditingController(text: widget.value);
  String? error;
  bool revealed = false;
  @override
  void dispose() {
    if (widget.sensitive) WidgetsBinding.instance.removeObserver(this);
    input.dispose();
    super.dispose();
  }

  void submit() {
    final value = widget.sensitive && !widget.multiline
        ? input.text
        : input.text.trim();
    final issue = widget.validate(value);
    if (issue != null) {
      setState(() => error = issue);
      return;
    }
    Navigator.of(context).pop(value);
  }

  @override
  Widget build(BuildContext context) {
    final c = MeridianColors.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            HelpLabel(
              widget.title,
              widget.sensitive ? '' : widget.help ?? '',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: c.ink,
              ),
            ),
            if (widget.sensitive && widget.help != null) ...[
              const SizedBox(height: 6),
              Text(
                widget.help!,
                style: TextStyle(fontSize: 13, height: 1.5, color: c.inkMuted),
              ),
            ],
            const SizedBox(height: 16),
            if (widget.sensitive && widget.multiline && !revealed)
              TextButton.icon(
                icon: const Icon(Icons.visibility_outlined),
                label: const Text('显示并编辑明文'),
                onPressed: () => setState(() => revealed = true),
              )
            else
              TextField(
                obscureText: widget.sensitive && !revealed,
                enableIMEPersonalizedLearning: !widget.sensitive,
                controller: input,
                autofocus: true,
                autocorrect: false,
                enableSuggestions: false,
                minLines: widget.multiline ? 4 : 1,
                maxLines: widget.multiline ? 8 : 1,
                keyboardType: widget.number
                    ? TextInputType.number
                    : widget.multiline
                    ? TextInputType.multiline
                    : TextInputType.text,
                onSubmitted: widget.multiline ? null : (_) => submit(),
                onChanged: (_) {
                  if (error != null) setState(() => error = null);
                },
                style: monoStyle(context, size: 14),
                decoration: InputDecoration(
                  suffixIcon: widget.sensitive
                      ? HomeAction(
                          revealed ? '隐藏明文' : '显示密钥',
                          revealed
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined,
                          () => setState(() => revealed = !revealed),
                        )
                      : null,
                  filled: true,
                  fillColor: c.surfaceSubtle,
                  errorText: error,
                  errorMaxLines: 3,
                  contentPadding: const EdgeInsets.all(12),
                  border: OutlineInputBorder(
                    borderSide: BorderSide.none,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            const SizedBox(height: 16),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                if (!widget.sensitive || !widget.multiline || revealed)
                  FilledButton(onPressed: submit, child: const Text('更新草稿')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
