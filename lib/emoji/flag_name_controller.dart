import 'package:material_ui/material_ui.dart';

import 'emoji_renderer.dart';
import 'emoji_tokenizer.dart';

/// Display-only projection for names. Never rewrites the controller value,
/// the selection, the IME range or the text used for copy and save.
class FlagNameController extends TextEditingController {
  FlagNameController({super.text});

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    TextStyle? style,
    required bool withComposing,
  }) {
    final base = super.buildTextSpan(
      context: context,
      style: style,
      withComposing: withComposing,
    );
    if (!text.contains('\ud83c')) return base;
    final children = <InlineSpan>[];
    final height = MediaQuery.textScalerOf(context).scale(style?.fontSize ?? 14);
    var hasFlag = false;
    // Keep the original composing style and do not combine partial input
    // across the IME boundary.
    for (final run in base.children?.cast<TextSpan>() ?? [base]) {
      for (final token in EmojiTokenizer.tokenize(run.text ?? '')) {
        final code = token.regionCode;
        if (!token.isFlag || code == null) {
          children.add(TextSpan(text: token.text, style: run.style));
          continue;
        }
        hasFlag = true;
        children.add(
          WidgetSpan(
            alignment: PlaceholderAlignment.middle,
            child: FlagIconWidget(
              code: code,
              width: height * 4 / 3,
              height: height,
            ),
          ),
        );
        // A WidgetSpan uses one UTF-16 slot. Combining grapheme joiners
        // fill the remaining slots without adding visible characters or
        // splitting the flag into extra arrow-key stops in the paragraph.
        children.add(TextSpan(text: '\u034f' * (token.text.length - 1)));
      }
    }
    return hasFlag ? _NameSpan(base, children) : base;
  }
}

class _NameSpan extends TextSpan {
  _NameSpan(this.original, List<InlineSpan> spans)
    : super(style: original.style, children: spans);

  final TextSpan original;

  @override
  void computeToPlainText(
    StringBuffer buffer, {
    bool includeSemanticsLabels = true,
    bool includePlaceholders = true,
  }) => original.computeToPlainText(
    buffer,
    includeSemanticsLabels: includeSemanticsLabels,
    includePlaceholders: includePlaceholders,
  );

  @override
  void computeSemanticsInformation(
    List<InlineSpanSemanticsInformation> collector, {
    Locale? inheritedLocale,
    bool inheritedSpellOut = false,
  }) => original.computeSemanticsInformation(
    collector,
    inheritedLocale: inheritedLocale,
    inheritedSpellOut: inheritedSpellOut,
  );
}
