import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:uuid/uuid.dart';

import '../../../../core/utils/phone_input_formatter.dart';
import '../../../../core/utils/rtl_text_field_utils.dart';
import '../../../../core/utils/search_utils.dart';
import '../../../../core/utils/task_schedule.dart';
import '../../../../domain/entities/stage.dart';
import '../../../../domain/entities/subtask.dart';
import '../../../../domain/entities/team_member.dart';
import '../../../widgets/app_text_field.dart';
import '../../event/widgets/event_time_field.dart';
import '../task_style.dart';

/// The editors of the editing screen, one per kind of value. Each has the
/// shape of an `EditorBuilder`: it starts from a draft, reports every change,
/// and may ask to save.

const Uuid _uuid = Uuid();

/// A line of text, or several when [multiline]. A single line saves on
/// Enter; several save on Ctrl+Enter (Enter starts a new line).
class TextValueEditor extends StatefulWidget {
  const TextValueEditor({
    super.key,
    required this.initial,
    required this.onChanged,
    required this.onSubmit,
    this.multiline = false,
    this.hint,
  });

  final String initial;
  final ValueChanged<String> onChanged;
  final VoidCallback onSubmit;
  final bool multiline;
  final String? hint;

  @override
  State<TextValueEditor> createState() => _TextValueEditorState();
}

class _TextValueEditorState extends State<TextValueEditor> {
  // Keeps a click past the end of a line on that line.
  late final TextEditingController _controller =
      RtlTextEditingController(text: widget.initial);
  late final FocusNode _focus = createRtlCursorFixedFocusNode(_controller);

  @override
  void dispose() {
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // The browser's own field on the web (AppTextField); Flutter's, with the
    // RTL controller and focus node above, elsewhere.
    return AppTextField(
      key: const Key('edit-text'),
      controller: _controller,
      focusNode: _focus,
      autofocus: true,
      minLines: widget.multiline ? 2 : 1,
      maxLines: widget.multiline ? null : 1,
      keyboardType:
          widget.multiline ? TextInputType.multiline : TextInputType.text,
      textInputAction:
          widget.multiline ? TextInputAction.newline : TextInputAction.done,
      decoration: InputDecoration(
        isDense: true,
        hintText: widget.hint,
        border: const OutlineInputBorder(),
      ),
      onChanged: widget.onChanged,
      onSubmitted: widget.multiline ? null : (_) => widget.onSubmit(),
      onSubmitShortcut: widget.multiline ? widget.onSubmit : null,
    );
  }
}

/// An optional `HH:mm`, typed the way the event form's times are. '' is none.
class TimeValueEditor extends StatefulWidget {
  const TimeValueEditor({
    super.key,
    required this.initial,
    required this.onChanged,
    required this.label,
  });

  final String initial;
  final ValueChanged<String> onChanged;
  final String label;

  @override
  State<TimeValueEditor> createState() => _TimeValueEditorState();
}

class _TimeValueEditorState extends State<TimeValueEditor> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return EventTimeField(
      key: const Key('edit-time'),
      controller: _controller,
      label: widget.label,
      hint: 'לא חובה',
      logKey: 'editTime',
      onChanged: () => widget.onChanged(_controller.text.trim()),
      onTimeSet: (value) => widget.onChanged(value),
    );
  }
}

/// A stage's start and end, as one value.
typedef StageTimes = ({String start, String end});

class StageTimesEditor extends StatefulWidget {
  const StageTimesEditor({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final StageTimes initial;
  final ValueChanged<StageTimes> onChanged;

  @override
  State<StageTimesEditor> createState() => _StageTimesEditorState();
}

class _StageTimesEditorState extends State<StageTimesEditor> {
  late final TextEditingController _start =
      TextEditingController(text: widget.initial.start);
  late final TextEditingController _end =
      TextEditingController(text: widget.initial.end);

  void _report() =>
      widget.onChanged((start: _start.text.trim(), end: _end.text.trim()));

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 300),
      child: Row(
        children: [
          Expanded(
            child: EventTimeField(
              key: const Key('edit-start'),
              controller: _start,
              label: 'שעת התחלה',
              hint: 'לא חובה',
              logKey: 'editStageStart',
              onChanged: _report,
              onTimeSet: (_) => _report(),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: EventTimeField(
              key: const Key('edit-end'),
              controller: _end,
              label: 'שעת סיום',
              hint: 'לטווח שעות',
              logKey: 'editStageEnd',
              onChanged: _report,
              onTimeSet: (_) => _report(),
            ),
          ),
        ],
      ),
    );
  }
}

/// One of the event's days; picking one saves it.
class DayValueEditor extends StatelessWidget {
  const DayValueEditor({
    super.key,
    required this.initial,
    required this.days,
    required this.onChanged,
    required this.onSubmit,
  });

  final DateTime initial;
  final List<DateTime> days;
  final ValueChanged<DateTime> onChanged;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    final options = {...days, initial}.toList()..sort();
    return DropdownButton<DateTime>(
      key: const Key('edit-day'),
      value: initial,
      isDense: true,
      autofocus: true,
      items: [
        for (final day in options)
          DropdownMenuItem(
            value: day,
            child: Text(
              'יום ${hebrewWeekday(day)} ${day.day}/${day.month}',
              key: Key('edit-day-${day.month}-${day.day}'),
            ),
          ),
      ],
      onChanged: (day) {
        if (day == null) return;
        onChanged(day);
        onSubmit();
      },
    );
  }
}

/// Who a task is given to: the members assigned to the event, plus anyone
/// already on the task who no longer is, so they can be taken off.
class AssigneesEditor extends StatefulWidget {
  const AssigneesEditor({
    super.key,
    required this.initial,
    required this.offered,
    required this.current,
    required this.onChanged,
    this.emptyLabel = 'אין משובצים לאירוע זה',
    this.notOfferedLabel = 'כבר לא משובץ/ת לאירוע',
    this.maxWidth = 300,
    this.pickedFirst = false,
    this.showPermanentMark = false,
    this.foldNonPermanent = false,
  });

  /// The permanent members first, the others in one closed fold at the
  /// bottom, "חברי צוות לא קבועים (N)", as the managers screen's owner filter
  /// (Omer, msg 7770); a search or a picked member in it opens it.
  final bool foldNonPermanent;

  /// The picked members on top, a divider, then the rest; each part by name.
  final bool pickedFirst;

  /// The app's mark after a permanent team member's name.
  final bool showPermanentMark;

  /// How wide the editor grows; a form's field is wider than a cell.
  final double maxWidth;

  final List<String> initial;

  /// The event's assigned members, by name.
  final List<TeamMember> offered;

  /// Shown when nobody can be picked.
  final String emptyLabel;

  /// Under a member on the task who is not in [offered].
  final String notOfferedLabel;

  /// The task's assignees as they stand.
  final List<TeamMember> current;
  final ValueChanged<List<String>> onChanged;

  @override
  State<AssigneesEditor> createState() => _AssigneesEditorState();
}

class _AssigneesEditorState extends State<AssigneesEditor> {
  late final List<String> _picked = [...widget.initial];
  final TextEditingController _search = TextEditingController();
  late final FocusNode _searchFocus = createRtlCursorFixedFocusNode(_search);
  String _query = '';

  @override
  void dispose() {
    _searchFocus.dispose();
    _search.dispose();
    super.dispose();
  }

  void _toggle(String id, bool on) {
    // A search has done its job once its result is ticked: empty it and put
    // the cursor back (and a phone's keyboard up), ready for the next name,
    // as the task form's dropdown does.
    final wasSearching = _query.isNotEmpty;
    if (wasSearching) _search.clear();
    setState(() {
      if (on) {
        if (!_picked.contains(id)) _picked.add(id);
      } else {
        _picked.remove(id);
      }
      _query = '';
    });
    if (wasSearching) _searchFocus.requestFocus();
    widget.onChanged([..._picked]);
  }

  /// One checkbox row per member, the picked ones split from the rest by a
  /// line when [AssigneesEditor.pickedFirst].
  List<Widget> _rows(List<TeamMember> members, Set<String> offeredIds) => [
        for (final (i, member) in members.indexed) ...[
          if (widget.pickedFirst &&
              i > 0 &&
              _picked.contains(members[i - 1].id) &&
              !_picked.contains(member.id))
            const Divider(key: Key('edit-assignee-divider'), height: 8),
          CheckboxListTile(
            key: Key('edit-assignee-${member.id}'),
            dense: true,
            controlAffinity: ListTileControlAffinity.leading,
            title: widget.showPermanentMark && member.isPermanent
                ? Text.rich(TextSpan(children: [
                    TextSpan(text: member.name),
                    WidgetSpan(
                      alignment: PlaceholderAlignment.middle,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(start: 4),
                        child: Icon(Icons.verified_user, size: 12, color: Colors.blue.shade700),
                      ),
                    ),
                  ]))
                : Text(member.name),
            subtitle: offeredIds.contains(member.id) ? null : Text(widget.notOfferedLabel),
            value: _picked.contains(member.id),
            onChanged: (on) => _toggle(member.id, on ?? false),
          ),
        ],
      ];

  @override
  Widget build(BuildContext context) {
    final offeredIds = {for (final member in widget.offered) member.id};
    var members = [
      ...widget.offered,
      for (final member in widget.current)
        if (!offeredIds.contains(member.id)) member,
    ];
    if (widget.pickedFirst) {
      int byName(TeamMember a, TeamMember b) => a.name.compareTo(b.name);
      members = [
        ...members.where((m) => _picked.contains(m.id)).toList()..sort(byName),
        ...members.where((m) => !_picked.contains(m.id)).toList()..sort(byName),
      ];
    }
    final query = normalizeForSearch(_query.trim()).toLowerCase();
    final visible = query.isEmpty
        ? members
        : members
            .where((member) =>
                normalizeForSearch(member.name).toLowerCase().contains(query))
            .toList();
    final others = [
      if (widget.foldNonPermanent)
        for (final m in visible)
          if (!m.isPermanent) m,
    ];
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: widget.maxWidth),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppTextField(
            key: const Key('edit-assignee-search'),
            controller: _search,
            focusNode: _searchFocus,
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: const InputDecoration(
              isDense: true,
              hintText: 'חיפוש חבר צוות...',
              prefixIcon: Icon(Icons.search, size: 18),
              border: OutlineInputBorder(),
            ),
            onChanged: (value) => setState(() => _query = value),
          ),
          if (members.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(widget.emptyLabel),
            ),
          ConstrainedBox(
            constraints: const BoxConstraints(
              maxHeight: TaskStyle.editAssigneesMaxHeight,
            ),
            child: ListView(
              shrinkWrap: true,
              children: [
                ..._rows(widget.foldNonPermanent
                    ? [for (final m in visible) if (m.isPermanent) m]
                    : visible, offeredIds),
                if (widget.foldNonPermanent && others.isNotEmpty)
                  ExpansionTile(
                    key: Key('edit-assignee-others-$query'),
                    initiallyExpanded:
                        query.isNotEmpty || others.any((m) => _picked.contains(m.id)),
                    title: Text('חברי צוות לא קבועים (${others.length})',
                        key: const Key('edit-assignee-others'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    children: _rows(others, offeredIds),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Line {
  _Line({required this.id, required String text, this.isDone = false})
      : controller = TextEditingController(text: text) {
    focus = createRtlCursorFixedFocusNode(controller);
  }

  final String id;
  final bool isDone;
  final TextEditingController controller;
  late final FocusNode focus;

  void dispose() {
    focus.dispose();
    controller.dispose();
  }
}

/// A task's subtasks as an editable list. Enter adds a line under the
/// current one, Backspace on an empty line removes it, ✕ deletes, ⋮⋮
/// reorders. A line keeps its subtask's id, so a renamed subtask keeps its
/// tick; empty lines are left out.
class SubtasksEditor extends StatefulWidget {
  const SubtasksEditor({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final List<Subtask> initial;
  final ValueChanged<List<Subtask>> onChanged;

  @override
  State<SubtasksEditor> createState() => _SubtasksEditorState();
}

class _SubtasksEditorState extends State<SubtasksEditor> {
  late final List<_Line> _lines = [
    for (final subtask in widget.initial)
      _Line(id: subtask.id, text: subtask.title, isDone: subtask.isDone),
  ];

  @override
  void initState() {
    super.initState();
    // No caret on open: the editor is built a frame after the tap, and an
    // iPhone opens no keyboard for a field focused outside the tap itself.
    if (_lines.isEmpty) _lines.add(_Line(id: _uuid.v4(), text: ''));
  }

  @override
  void dispose() {
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  void _report() {
    widget.onChanged([
      for (final line in _lines)
        if (line.controller.text.trim().isNotEmpty)
          Subtask(
            id: line.id,
            title: line.controller.text.trim(),
            isDone: line.isDone,
          ),
    ]);
  }

  void _insertAfter(int index) {
    final line = _Line(id: _uuid.v4(), text: '');
    setState(() => _lines.insert(index + 1, line));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) line.focus.requestFocus();
    });
  }

  void _remove(int index, {bool focusPrevious = false}) {
    final line = _lines[index];
    setState(() => _lines.removeAt(index));
    if (focusPrevious && index > 0) _lines[index - 1].focus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) => line.dispose());
    _report();
  }


  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ReorderableListView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          buildDefaultDragHandles: false,
          itemCount: _lines.length,
          // `onReorder`, not the newer `onReorderItem`, which Flutter 3.41
          // lacks (the site was built with it until November 2026).
          // ignore: deprecated_member_use
          onReorder: (from, to) {
            // `to` counts the moved line still in place.
            final target = to > from ? to - 1 : to;
            setState(() => _lines.insert(target, _lines.removeAt(from)));
            _report();
          },
          itemBuilder: (context, index) {
            final line = _lines[index];
            // The lifted line is drawn in the app's overlay, outside this
            // screen's right-to-left: without its own direction it flipped
            // left-to-right while dragged.
            return Directionality(
              key: ObjectKey(line),
              textDirection: Directionality.of(context),
              child: Row(
                children: [
                  ReorderableDragStartListener(
                    index: index,
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(Icons.drag_indicator,
                          size: 18, color: TaskStyle.editFaint),
                    ),
                  ),
                  Expanded(
                    // Enter adds a line under this one and moves the caret
                    // there (the field keeps the focus until then, so an
                    // iPhone keeps its keyboard); Backspace on an empty line
                    // removes it.
                    child: AppTextField(
                      key: Key('edit-subtask-$index'),
                      controller: line.controller,
                      focusNode: line.focus,
                      textInputAction: TextInputAction.next,
                      submitKeepsFocus: true,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'תת-משימה',
                        border: InputBorder.none,
                      ),
                      onChanged: (_) => _report(),
                      onSubmitted: (_) => _insertAfter(index),
                      onBackspaceWhenEmpty: () {
                        if (_lines.length > 1) {
                          _remove(index, focusPrevious: true);
                        }
                      },
                    ),
                  ),
                  IconButton(
                    key: Key('edit-subtask-remove-$index'),
                    tooltip: 'מחיקה',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () => _remove(index),
                  ),
                ],
              ),
            );
          },
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const Key('edit-subtask-add'),
            onPressed: () => _insertAfter(_lines.length - 1),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('תת-משימה'),
          ),
        ),
      ],
    );
  }
}

class _ContactLine {
  _ContactLine(StageContact contact)
      : id = contact.id,
        name = TextEditingController(text: contact.name),
        phone = TextEditingController(text: contact.phone),
        role = TextEditingController(text: contact.role);

  final String id;
  final TextEditingController name;
  final TextEditingController phone;
  final TextEditingController role;

  bool get isBlank =>
      name.text.trim().isEmpty &&
      phone.text.trim().isEmpty &&
      role.text.trim().isEmpty;

  StageContact get contact => StageContact(
        id: id,
        name: name.text.trim(),
        phone: phone.text.trim(),
        role: role.text.trim(),
      );

  void dispose() {
    name.dispose();
    phone.dispose();
    role.dispose();
  }
}

/// A stage's contacts: name, phone and role each, ✕ to remove, and a line to
/// add one. Blank lines are left out.
class ContactsEditor extends StatefulWidget {
  const ContactsEditor({
    super.key,
    required this.initial,
    required this.onChanged,
  });

  final List<StageContact> initial;
  final ValueChanged<List<StageContact>> onChanged;

  @override
  State<ContactsEditor> createState() => _ContactsEditorState();
}

class _ContactsEditorState extends State<ContactsEditor> {
  late final List<_ContactLine> _lines = [
    for (final contact in widget.initial) _ContactLine(contact),
  ];

  @override
  void initState() {
    super.initState();
    if (_lines.isEmpty) {
      _lines.add(_ContactLine(StageContact(id: _uuid.v4(), name: '')));
    }
  }

  @override
  void dispose() {
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  void _report() => widget.onChanged([
        for (final line in _lines)
          if (!line.isBlank) line.contact,
      ]);

  Widget _field(
    TextEditingController controller,
    String hint,
    Key key, {
    bool phone = false,
    bool autofocus = false,
  }) {
    final decoration = InputDecoration(
      isDense: true,
      hintText: hint,
      border: const OutlineInputBorder(),
    );
    // A phone number stays Flutter's field, with its formatter; it reads
    // left to right, so its arrows already point right. Name and role are
    // the browser's own field on the web.
    if (!phone) {
      return AppTextField(
        key: key,
        controller: controller,
        autofocus: autofocus,
        decoration: decoration,
        onChanged: (_) => _report(),
      );
    }
    return TextField(
      key: key,
      controller: controller,
      autofocus: autofocus,
      keyboardType: TextInputType.phone,
      inputFormatters: [PhoneNumberTextInputFormatter()],
      decoration: decoration,
      onChanged: (_) => _report(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var index = 0; index < _lines.length; index++)
          Padding(
            key: ObjectKey(_lines[index]),
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: _field(
                      _lines[index].name, 'שם', Key('edit-contact-name-$index'),
                      autofocus: index == _lines.length - 1),
                ),
                const SizedBox(width: 6),
                Expanded(
                  flex: 3,
                  child: _field(_lines[index].phone, 'טלפון',
                      Key('edit-contact-phone-$index'),
                      phone: true),
                ),
                const SizedBox(width: 6),
                Expanded(
                  flex: 3,
                  child: _field(_lines[index].role, 'תפקיד',
                      Key('edit-contact-role-$index')),
                ),
                IconButton(
                  key: Key('edit-contact-remove-$index'),
                  tooltip: 'הסרה',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 16),
                  onPressed: () {
                    final line = _lines[index];
                    setState(() => _lines.removeAt(index));
                    WidgetsBinding.instance
                        .addPostFrameCallback((_) => line.dispose());
                    _report();
                  },
                ),
              ],
            ),
          ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            key: const Key('edit-contact-add'),
            onPressed: () => setState(() => _lines
                .add(_ContactLine(StageContact(id: _uuid.v4(), name: '')))),
            icon: const Icon(Icons.add, size: 16),
            label: const Text('איש קשר'),
          ),
        ),
      ],
    );
  }
}
