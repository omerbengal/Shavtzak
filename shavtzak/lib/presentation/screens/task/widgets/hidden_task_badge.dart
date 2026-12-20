import 'package:flutter/material.dart';

import '../../../../domain/entities/task_item.dart';
import '../task_style.dart';

/// The chip beside what is hidden, "מוסתרת" for a task and "מוסתר" for a
/// stage. Only the editing screen shows hidden ones.
class HiddenBadge extends StatelessWidget {
  const HiddenBadge.task({super.key}) : label = 'מוסתרת';

  const HiddenBadge.stage({super.key}) : label = 'מוסתר';

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
      decoration: BoxDecoration(
        color: TaskStyle.hiddenChip,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.visibility_off, size: 13, color: Colors.white),
          const SizedBox(width: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

/// The eye button that hides a task or shows it again. The icon is the
/// task's state, not the action (Omer, msg 6357): a plain eye = visible to
/// the team, a crossed-out eye = hidden. The tooltip names the action.
class HideTaskButton extends StatelessWidget {
  const HideTaskButton({
    super.key,
    required this.task,
    required this.onPressed,
    this.compact = false,
  });

  final TaskItem task;
  final VoidCallback onPressed;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      key: Key('task-hide-${task.id}'),
      tooltip: task.isHidden ? 'הצגה לצוות' : 'הסתרה מהצוות',
      visualDensity: compact ? VisualDensity.compact : null,
      icon: Icon(
        task.isHidden ? Icons.visibility_off : Icons.visibility,
        color: TaskStyle.hiddenChip,
      ),
      onPressed: onPressed,
    );
  }
}
