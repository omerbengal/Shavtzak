import 'package:flutter/material.dart';

import '../../../../core/utils/crud_action_result.dart';
import '../../../../core/utils/stage_duplicate.dart';
import '../../../../core/utils/task_schedule.dart';
import '../../../../core/utils/time_input_formatter.dart';
import '../../../../domain/entities/stage.dart';
import '../task_style.dart';
import 'edit_context.dart';
import 'edit_rules.dart';
import 'value_editors.dart';

/// Saves the copy on the chosen day and hours; null = no hour.
typedef StageDuplicateSave = Future<CrudActionResult> Function(
  DateTime day,
  String? start,
  String? end,
);

/// Asks for the copy's day and hours, starting from [stage]'s, then stays
/// open with a spinner until [onDuplicate] answers: true once it was saved,
/// false on "ביטול". A failure is shown in the window.
Future<bool> showStageDuplicateDialog(
  BuildContext context, {
  required Stage stage,
  required List<DateTime> days,
  required StageDuplicateSave onDuplicate,
}) async {
  final saved = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (context) => _StageDuplicateDialog(
      stage: stage,
      days: days,
      onDuplicate: onDuplicate,
    ),
  );
  return saved ?? false;
}

class _StageDuplicateDialog extends StatefulWidget {
  const _StageDuplicateDialog({
    required this.stage,
    required this.days,
    required this.onDuplicate,
  });

  final Stage stage;
  final List<DateTime> days;
  final StageDuplicateSave onDuplicate;

  @override
  State<_StageDuplicateDialog> createState() => _StageDuplicateDialogState();
}

class _StageDuplicateDialogState extends State<_StageDuplicateDialog> {
  // A stage left outside its event's days (the event moved) starts from the
  // first day: the copy may only sit on the event's own.
  late DateTime _day = widget.days.contains(widget.stage.date)
      ? widget.stage.date
      : widget.days.first;
  late StageTimes _times =
      (start: widget.stage.startTime ?? '', end: widget.stage.endTime ?? '');
  bool _isSaving = false;
  String? _error;

  Future<void> _save() async {
    // As the field itself does on leaving it: "9" is 09:00.
    final start = completePartialTime(_times.start);
    final end = completePartialTime(_times.end);
    final error = validateStageTimes(start, end);
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _isSaving = true;
      _error = null;
    });
    final result = await widget.onDuplicate(
      _day,
      start.isEmpty ? null : start,
      end.isEmpty ? null : end,
    );
    if (!mounted) return;
    if (result.isSuccess) {
      Navigator.of(context).pop(true);
      return;
    }
    setState(() {
      _isSaving = false;
      _error = result.message ?? 'השכפול נכשל. נסו שוב.';
    });
  }

  /// What happens to the tasks' times: they follow the start, when there is
  /// one on both sides.
  String get _shiftNote {
    if ((widget.stage.startTime ?? '').isEmpty) {
      return 'לשלב אין שעת התחלה, ולכן שעות ההתייצבות של המשימות לא יזוזו';
    }
    if (_times.start.isEmpty) {
      return 'בלי שעת התחלה, שעות ההתייצבות של המשימות לא יזוזו';
    }
    return 'שעות ההתייצבות של המשימות יזוזו באותו הפרש';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Directionality(
      textDirection: TextDirection.rtl,
      // A save in flight cannot be walked away from with the back button.
      child: PopScope(
        canPop: !_isSaving,
        child: AlertDialog(
          key: const Key('stage-duplicate-dialog'),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          scrollable: true,
          title: Text('שכפול השלב "${widget.stage.title}"'),
          content: AbsorbPointer(
            absorbing: _isSaving,
            child: SizedBox(
              width: 400,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const SizedBox(height: 4),
                  DropdownButtonFormField<DateTime>(
                    key: const Key('stage-duplicate-day'),
                    initialValue: _day,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'יום',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final day in widget.days)
                        DropdownMenuItem<DateTime>(
                          value: day,
                          // The open list is drawn above the dialog, outside
                          // its RTL wrapper, so it needs its own.
                          child: Directionality(
                            textDirection: TextDirection.rtl,
                            child: Text(editDayLabel(day)),
                          ),
                        ),
                    ],
                    onChanged: (day) => setState(() => _day = day ?? _day),
                  ),
                  const SizedBox(height: 16),
                  StageTimesEditor(
                    initial: _times,
                    onChanged: (next) => setState(() {
                      _times = next;
                      _error = null;
                    }),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    _shiftNote,
                    key: const Key('stage-duplicate-shift-note'),
                    style: TextStyle(
                      color: Colors.red.shade700,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      key: const Key('stage-duplicate-error'),
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: theme.colorScheme.error),
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              key: const Key('stage-duplicate-cancel'),
              onPressed:
                  _isSaving ? null : () => Navigator.of(context).pop(false),
              child: const Text('ביטול'),
            ),
            FilledButton(
              key: const Key('stage-duplicate-confirm'),
              onPressed: _isSaving ? null : _save,
              child: _isSaving
                  ? const SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('שכפול'),
            ),
          ],
        ),
      ),
    );
  }
}

/// After a stage was copied: the tasks whose times need a look. Stays open
/// until "הבנתי".
Future<void> showStageCopyReminder(
  BuildContext context,
  List<CopiedTaskCheck> toCheck,
) {
  final written = [
    for (final task in toCheck)
      if (task.timeTexts.isNotEmpty) task,
  ];
  final emptied = [
    for (final task in toCheck)
      if (task.emptiedTime != null) task,
  ];
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => Directionality(
      textDirection: TextDirection.rtl,
      child: PopScope(
        canPop: false,
        child: AlertDialog(
          key: const Key('stage-copy-reminder'),
          insetPadding:
              const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
          scrollable: true,
          title: const Text('השלב שוכפל ✅'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (written.isNotEmpty) ...[
                Text('${_inTasks(written.length)} כתובה שעה בתיאור, '
                    'והיא לא השתנתה:'),
                for (final task in written)
                  _ReminderLine(
                    title: task.title,
                    details: [for (final text in task.timeTexts) '"$text"'],
                  ),
              ],
              if (written.isNotEmpty && emptied.isNotEmpty)
                const SizedBox(height: 16),
              if (emptied.isNotEmpty) ...[
                Text('${_inTasks(emptied.length)} שעת ההתייצבות יצאה '
                    'מהיממה ונשארה ריקה:'),
                for (final task in emptied)
                  _ReminderLine(
                    title: task.title,
                    details: ['במקור ${ltr(task.emptiedTime!)}'],
                  ),
              ],
            ],
          ),
          actions: [
            FilledButton(
              key: const Key('stage-copy-reminder-ok'),
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('הבנתי'),
            ),
          ],
        ),
      ),
    ),
  );
}

String _inTasks(int count) =>
    count == 1 ? 'במשימה אחת' : 'ב-$count משימות';

/// "• יוגה: "מתחילה בשעה 08:00"".
class _ReminderLine extends StatelessWidget {
  const _ReminderLine({required this.title, required this.details});

  final String title;
  final List<String> details;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('• '),
            Expanded(
              child: Text.rich(TextSpan(children: [
                TextSpan(
                  text: '$title: ',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                TextSpan(
                  text: details.join('\n'),
                  style: const TextStyle(color: TaskStyle.editMuted),
                ),
              ])),
            ),
          ],
        ),
      );
}
