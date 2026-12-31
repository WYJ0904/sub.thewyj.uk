import 'package:flutter/widgets.dart';

/// Listen only to the values this subtree actually renders. Value records
/// give structural equality without delaying stream or interaction updates.
class UiSlice<T> extends StatefulWidget {
  const UiSlice({
    super.key,
    required this.listenable,
    required this.select,
    required this.builder,
    this.child,
  });
  final Listenable listenable;
  final T Function() select;
  final TransitionBuilder builder;
  final Widget? child;
  @override
  State<UiSlice<T>> createState() => _UiSliceState<T>();
}

class _UiSliceState<T> extends State<UiSlice<T>> {
  late T value;
  @override
  void initState() {
    super.initState();
    value = widget.select();
    widget.listenable.addListener(_update);
  }

  void _update() {
    if (!mounted) return;
    final next = widget.select();
    if (value == next) return;
    setState(() => value = next);
  }

  @override
  void didUpdateWidget(UiSlice<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listenable, widget.listenable)) {
      oldWidget.listenable.removeListener(_update);
      widget.listenable.addListener(_update);
    }
    value = widget.select();
  }

  @override
  void dispose() {
    widget.listenable.removeListener(_update);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, widget.child);
}
