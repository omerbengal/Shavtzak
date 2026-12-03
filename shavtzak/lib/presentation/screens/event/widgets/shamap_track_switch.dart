import 'package:flutter/material.dart';

/// The event form's switch "להתריע על שינויים בשיבוצים". When the event's
/// category tracks שמ"פ changes ([byCategory], Omer, msg 8697) the category
/// wins: the switch shows on, greyed and untouchable, with
/// "מופעל מהקטגוריה". The event keeps its own [value] underneath, for when
/// the category's switch goes off.
class ShamapTrackSwitch extends StatelessWidget {
  final bool value;
  final bool byCategory;
  final ValueChanged<bool> onChanged;

  const ShamapTrackSwitch({
    super.key,
    required this.value,
    required this.byCategory,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SwitchListTile(
      key: const Key('event-form-track-shamap'),
      title: const Text('להתריע על שינויים בשיבוצים'),
      subtitle: Text(
        byCategory
            ? 'מופעל מהקטגוריה'
            : 'מעכשיו כל שינוי לחבר צוות לא קבוע יופיע במסך "שינויים לשמ"פ"',
      ),
      value: byCategory || value,
      onChanged: byCategory ? null : onChanged,
      // Locked on: a clearly "on" grey switch with a lock in the thumb, so it
      // does not read as off (the theme's disabled colours look the same
      // either way).
      trackColor: byCategory ? WidgetStatePropertyAll(Colors.grey.shade500) : null,
      trackOutlineColor: byCategory ? WidgetStatePropertyAll(Colors.grey.shade500) : null,
      thumbColor: byCategory ? const WidgetStatePropertyAll(Colors.white) : null,
      thumbIcon: byCategory
          ? WidgetStatePropertyAll(Icon(Icons.lock, size: 14, color: Colors.grey.shade600))
          : null,
    );
  }
}
