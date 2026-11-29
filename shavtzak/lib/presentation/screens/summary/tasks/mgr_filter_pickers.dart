import 'package:flutter/material.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/utils/mgr_task_stats.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../widgets/app_text_field.dart';
import '../../team_task/widgets/team_task_style.dart';

/// The two filters of the managers screen's tasks tab (Omer, msg 7355):
/// "אחראי" (several, with a search; a member with no task is shown greyed)
/// and "שיוך" (several, a fold per category: tick the whole category or
/// some of its events). Each change applies at once ([onChanged]).

/// The button in the filter bar that opens a picker.
class MgrFilterButton extends StatelessWidget {
  const MgrFilterButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
    this.permanent = false,
  });

  final String label;
  final bool active;
  final VoidCallback onTap;

  /// The label is one permanent member's name: the blue shield after it.
  final bool permanent;

  @override
  Widget build(BuildContext context) {
    final color = active ? const Color(0xFF0D47A1) : const Color(0xFF212121);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: active ? const Color(0xFFE3F2FD) : Colors.white,
          border: Border.all(color: active ? const Color(0xFF1976D2) : const Color(0xFFBDBDBD)),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(
          children: [
            Expanded(
              child: MemberNameText(
                  name: label,
                  permanent: permanent,
                  style: TextStyle(
                      fontSize: 14, color: color, fontWeight: active ? FontWeight.bold : null)),
            ),
            Icon(Icons.arrow_drop_down, color: color),
          ],
        ),
      ),
    );
  }
}

/// The owner button's label: "כל האחראים", the one name, or "אחראים (n)".
String mgrOwnersLabel(Set<String> ids, List<MgrOwnerChoice> choices) {
  if (ids.isEmpty) return 'כל האחראים';
  if (ids.length == 1) {
    return choices.where((c) => c.id == ids.first).firstOrNull?.name ?? unknownMemberLabel;
  }
  return 'אחראים (${ids.length})';
}

/// The link button's label: "כל השיוכים", the one name, or "שיוכים (n)".
String mgrLinksLabel(Set<String> keys, List<MgrLinkGroup> groups) {
  if (keys.isEmpty) return 'כל השיוכים';
  if (keys.length == 1) {
    for (final group in groups) {
      for (final option in group.options) {
        if (option.key == keys.first) return option.label;
      }
    }
  }
  return 'שיוכים (${keys.length})';
}

/// A dialog on a wide window, a sheet from the bottom on a phone.
Future<void> _showPicker(BuildContext context, Widget Function(BuildContext) body) {
  final wide = MediaQuery.sizeOf(context).width >= 700;
  if (wide) {
    return showDialog<void>(
      context: context,
      builder: (dialogContext) => Dialog(
        child: ConstrainedBox(
          constraints: BoxConstraints(
              maxWidth: 460, maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.85),
          child: Directionality(textDirection: TextDirection.rtl, child: body(dialogContext)),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (sheetContext) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(sheetContext).bottom),
      child: FractionallySizedBox(
        heightFactor: 0.85,
        child: Directionality(textDirection: TextDirection.rtl, child: body(sheetContext)),
      ),
    ),
  );
}

Widget _footer(BuildContext context, {required VoidCallback onClear}) => Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Row(
        children: [
          TextButton(
            key: const Key('mgr-picker-clear'),
            onPressed: onClear,
            child: const Text('ניקוי'),
          ),
          const Spacer(),
          FilledButton(
            key: const Key('mgr-picker-done'),
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('סיום'),
          ),
        ],
      ),
    );

Widget _title(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(text, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
    );

Future<void> showMgrOwnerPicker(
  BuildContext context, {
  required List<MgrOwnerChoice> choices,
  required Set<String> selected,
  required void Function(Set<String>) onChanged,
}) =>
    _showPicker(
      context,
      (sheetContext) => _OwnerPicker(choices: choices, selected: selected, onChanged: onChanged),
    );

class _OwnerPicker extends StatefulWidget {
  const _OwnerPicker({required this.choices, required this.selected, required this.onChanged});

  final List<MgrOwnerChoice> choices;
  final Set<String> selected;
  final void Function(Set<String>) onChanged;

  @override
  State<_OwnerPicker> createState() => _OwnerPickerState();
}

class _OwnerPickerState extends State<_OwnerPicker> {
  late Set<String> _selected = {...widget.selected};
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _set(Set<String> next) {
    setState(() => _selected = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final query = normalizeTeamTaskSearch(_search.text);
    final shown = [
      for (final choice in widget.choices)
        if (query.isEmpty || normalizeTeamTaskSearch(choice.name).contains(query)) choice,
    ];
    final others = [
      for (final c in shown)
        if (!c.permanent) c
    ];
    return Column(
      key: const Key('mgr-owner-picker'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('אחראים'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: AppTextField(
            key: const Key('mgr-owner-search'),
            controller: _search,
            decoration: const InputDecoration(
              hintText: 'חיפוש חבר צוות',
              prefixIcon: Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              for (final choice in shown.where((c) => c.permanent)) _row(choice),
              // Not permanent: one fold at the bottom, closed, with no
              // "select all" (Omer, msg 7372); a search hit opens it.
              if (others.isNotEmpty)
                ExpansionTile(
                  key: Key('mgr-owner-others-${_search.text}'),
                  initiallyExpanded:
                      _search.text.trim().isNotEmpty || others.any((c) => _selected.contains(c.id)),
                  title: Text('חברי צוות לא קבועים (${others.length})',
                      key: const Key('mgr-owner-others'),
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  children: [for (final choice in others) _row(choice)],
                ),
              if (shown.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('לא נמצא חבר צוות', textAlign: TextAlign.center),
                ),
            ],
          ),
        ),
        _footer(context, onClear: () => _set({})),
      ],
    );
  }

  Widget _row(MgrOwnerChoice choice) => CheckboxListTile(
        key: Key('mgr-owner-${choice.id}'),
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: _selected.contains(choice.id),
        onChanged: choice.hasTasks
            ? (on) {
                Logger.action('tap:mgrOwnerPick', {'id': choice.id, 'on': on});
                final next = {..._selected};
                if (on == true) {
                  next.add(choice.id);
                } else {
                  next.remove(choice.id);
                }
                _set(next);
              }
            : null,
        title: Row(
          children: [
            Flexible(
              // The blue shield of a permanent member, as in every
              // member list (Omer, msg 7365).
              child: MemberNameText(
                name: choice.name,
                permanent: choice.permanent,
                style: TextStyle(color: choice.hasTasks ? null : const Color(0xFF9E9E9E)),
              ),
            ),
            if (!choice.hasTasks) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: const Color(0xFFEEEEEE),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Text('אין משימות',
                    style: TextStyle(fontSize: 11, color: Color(0xFF757575))),
              ),
            ],
          ],
        ),
      );
}

Future<void> showMgrLinkPicker(
  BuildContext context, {
  required List<MgrLinkGroup> groups,
  required Set<String> selected,
  required void Function(Set<String>) onChanged,
}) =>
    _showPicker(
      context,
      (sheetContext) => _LinkPicker(groups: groups, selected: selected, onChanged: onChanged),
    );

class _LinkPicker extends StatefulWidget {
  const _LinkPicker({required this.groups, required this.selected, required this.onChanged});

  final List<MgrLinkGroup> groups;
  final Set<String> selected;
  final void Function(Set<String>) onChanged;

  @override
  State<_LinkPicker> createState() => _LinkPickerState();
}

class _LinkPickerState extends State<_LinkPicker> {
  late Set<String> _selected = {...widget.selected};

  /// The search (Omer, msg 7358): a fold whose name matches shows all of it;
  /// otherwise only its matching choices, under its head.
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  List<MgrLinkGroup> get _shown {
    final query = normalizeTeamTaskSearch(_search.text);
    if (query.isEmpty) return widget.groups;
    bool hit(String text) => normalizeTeamTaskSearch(text).contains(query);
    return [
      for (final group in widget.groups)
        if (hit(group.title))
          group
        else if (group.options.any((o) => hit(o.label)))
          MgrLinkGroup(group.title, [
            for (final o in group.options)
              if (hit(o.label)) o
          ]),
    ];
  }

  void _set(Set<String> next) {
    setState(() => _selected = next);
    widget.onChanged(next);
  }

  /// The fold head's box: ticked when all of it is, a dash when some.
  bool? _groupValue(MgrLinkGroup group) {
    final on = group.keys.where(_selected.contains).length;
    if (on == 0) return false;
    if (on == group.keys.length) return true;
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('mgr-link-picker'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _title('שיוך'),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: AppTextField(
            key: const Key('mgr-link-search'),
            controller: _search,
            decoration: const InputDecoration(
              hintText: 'חיפוש קטגוריה, אירוע או נושא',
              prefixIcon: Icon(Icons.search),
              isDense: true,
              border: OutlineInputBorder(),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Flexible(
          child: ListView(
            shrinkWrap: true,
            children: [
              if (_shown.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('לא נמצא שיוך', textAlign: TextAlign.center),
                ),
              for (final (i, group) in _shown.indexed)
                group.options.length == 1 && group.title == group.options.single.label
                    ? _topRow(group.options.single)
                    : ExpansionTile(
                        // A new key per search, so a match opens its fold.
                        key: Key('mgr-link-group-$i-${_search.text}'),
                        controlAffinity: ListTileControlAffinity.trailing,
                        initiallyExpanded:
                            _search.text.trim().isNotEmpty || group.keys.any(_selected.contains),
                        tilePadding: _headPadding,
                        title: Row(
                          children: [
                            Checkbox(
                              key: Key('mgr-link-group-box-$i'),
                              tristate: true,
                              value: _groupValue(group),
                              onChanged: (_) {
                                Logger.action('tap:mgrLinkGroup', {'group': group.title});
                                final all = _groupValue(group) == true;
                                _set(all
                                    ? ({..._selected}..removeAll(group.keys))
                                    : {..._selected, ...group.keys});
                              },
                            ),
                            Expanded(
                              child: Text(group.title,
                                  style: const TextStyle(fontWeight: FontWeight.bold)),
                            ),
                          ],
                        ),
                        childrenPadding: const EdgeInsetsDirectional.only(start: 24),
                        children: [for (final option in group.options) _option(option)],
                      ),
            ],
          ),
        ),
        _footer(context, onClear: () => _set({})),
      ],
    );
  }

  /// A choice with no fold ("ללא שיוך"): drawn exactly like a fold's head
  /// (same padding, box and bold title), so its box lines up with theirs
  /// (Omer, msg 7372: it sat to the left).
  Widget _topRow(MgrLinkOption option) => ListTile(
        key: Key('mgr-link-top-${option.key}'),
        contentPadding: _headPadding,
        title: Row(
          children: [
            Checkbox(
              key: Key('mgr-link-box-${option.key}'),
              value: _selected.contains(option.key),
              onChanged: (on) => _toggle(option.key, on),
            ),
            Expanded(
              child: Text(option.label, style: const TextStyle(fontWeight: FontWeight.bold)),
            ),
          ],
        ),
        onTap: () => _toggle(option.key, !_selected.contains(option.key)),
      );

  static const EdgeInsetsDirectional _headPadding = EdgeInsetsDirectional.only(start: 4, end: 12);

  void _toggle(String key, bool? on) {
    Logger.action('tap:mgrLinkPick', {'key': key, 'on': on});
    final next = {..._selected};
    if (on == true) {
      next.add(key);
    } else {
      next.remove(key);
    }
    _set(next);
  }

  Widget _option(MgrLinkOption option) => CheckboxListTile(
        key: Key('mgr-link-${option.key}'),
        dense: true,
        controlAffinity: ListTileControlAffinity.leading,
        value: _selected.contains(option.key),
        title: Text(option.label),
        onChanged: (on) {
          Logger.action('tap:mgrLinkPick', {'key': option.key, 'on': on});
          final next = {..._selected};
          if (on == true) {
            next.add(option.key);
          } else {
            next.remove(option.key);
          }
          _set(next);
        },
      );
}
