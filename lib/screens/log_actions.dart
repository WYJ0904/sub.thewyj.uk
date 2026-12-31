import 'package:material_ui/material_ui.dart';

import '../core/log_redactor.dart';
import 'aux_form.dart';

Future<void> editLogLimits(BuildContext context, LogStore store) async {
  const mib = 1024 * 1024;
  var memory = store.maxMemoryEntries;
  var bytes = store.maxDiskFileBytes;
  final originalMemory = memory;
  final originalBytes = bytes;
  await openForm<bool>(
    context,
    title: '日志容量上限',
    action: '应用',
    fields: (f) => [
      Text('内存保留 · $memory 条'),
      Slider(
        min: 500,
        max: 5000,
        divisions: 9,
        value: memory.toDouble().clamp(500, 5000),
        semanticFormatterCallback: (v) => '${v.round()} 条',
        onChanged: (v) => f.change(() => memory = v.round()),
      ),
      if (memory < store.entryCount)
        f.note('将移除最早的 ${store.entryCount - memory} 条内存记录。', warning: true),
      Text('单个文件 · ${_size(bytes)} MiB'),
      Slider(
        min: 1,
        max: 10,
        divisions: 9,
        value: (bytes / mib).clamp(1, 10),
        semanticFormatterCallback: (v) => '${v.round()} MiB',
        onChanged: (v) => f.change(() => bytes = v.round() * mib),
      ),
      f.note(
        '轮换保留 ${store.maxDiskFiles} 个文件，合计上限 ${_size(bytes * store.maxDiskFiles)} MiB。',
      ),
      f.note('仅对当前会话生效。'),
    ],
    submit: (_) {
      store.updateLimits(
        maxMemory: memory == originalMemory ? null : memory,
        maxFileBytes: bytes == originalBytes ? null : bytes,
      );
      return true;
    },
  );
}

String _size(int bytes) => (bytes / (1024 * 1024))
    .toStringAsFixed(2)
    .replaceFirst(RegExp(r'\.?0+$'), '');
String _date(DateTime d) => d.toIso8601String().substring(0, 10);
DateTime? _readDate(String raw) {
  final value = DateTime.tryParse(raw.trim());
  return value != null && _date(value) == raw.trim() ? value : null;
}

Future<DateTimeRange?> chooseTrafficRange(
  BuildContext context, {
  DateTime? start,
  DateTime? end,
  DateTime? now,
}) {
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  DateTime offset(int days) =>
      DateTime(today.year, today.month, today.day - days);
  final first = offset(365);
  final from = start == null ? offset(6) : DateUtils.dateOnly(start);
  final to = end == null ? today : DateUtils.dateOnly(end);
  String? editing;
  return openForm<DateTimeRange>(
    context,
    title: '自定义统计区间',
    action: '查看统计',
    width: 440,
    fields: (f) {
      final a = f.input('start', _date(from));
      final b = f.input('end', _date(to));
      final active = editing == 'start' ? a : b;
      final selected = _readDate(active.text);
      Widget date(String id, String label) => f.field(
        id,
        label,
        hint: 'YYYY-MM-DD',
        keyboard: TextInputType.datetime,
        suffix: IconButton(
          tooltip: '选择$label',
          icon: const Icon(Icons.calendar_today_outlined, size: 18),
          onPressed: () {
            FocusScope.of(f.context).unfocus();
            f.change(() => editing = editing == id ? null : id);
          },
        ),
      );
      return [
        Wrap(
          spacing: 8,
          children: [
            for (final n in [7, 30, 90])
              TextButton(
                onPressed: () => f.change(() {
                  editing = null;
                  a.text = _date(offset(n - 1));
                  b.text = _date(today);
                }),
                child: Text('近 $n 天'),
              ),
          ],
        ),
        date('start', '开始日期'),
        date('end', '结束日期'),
        if (editing != null) ...[
          f.note(editing == 'start' ? '选择开始日期' : '选择结束日期'),
          CalendarDatePicker(
            key: ValueKey(editing),
            initialDate:
                selected == null ||
                    selected.isAfter(today) ||
                    selected.isBefore(first)
                ? today
                : selected,
            firstDate: first,
            lastDate: today,
            currentDate: today,
            onDateChanged: (d) => f.change(() {
              active.text = _date(d);
              editing = null;
            }),
          ),
        ],
        f.note('可选 ${_date(first)} 至 ${_date(today)}，包含起止当天。'),
      ];
    },
    submit: (f) {
      final a = _readDate(f.input('start').text);
      final b = _readDate(f.input('end').text);
      if (a == null || b == null) {
        throw const FormIssue('请按 YYYY-MM-DD 填写有效日期。');
      }
      if (a.isAfter(b)) throw const FormIssue('开始日期不能晚于结束日期。');
      if (a.isBefore(first) || b.isAfter(today)) {
        throw const FormIssue('日期超出可选范围。');
      }
      return DateTimeRange(start: a, end: b);
    },
  );
}
