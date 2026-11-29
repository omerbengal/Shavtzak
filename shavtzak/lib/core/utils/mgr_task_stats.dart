import 'package:equatable/equatable.dart';

import '../../domain/entities/category.dart';
import '../../domain/entities/event.dart';
import '../../domain/entities/team_member.dart';
import '../../domain/entities/team_task.dart';
import 'team_task_rules.dart';

/// Pure rules of the "משימות" tab in מסך מנהלים (29/11/2026, spec
/// docs/superpowers/specs/2026-11-29-mgr-screen-tasks-design.md): what every
/// chart counts, the cross-filter, the table's rows and order, and each
/// card's export rows. `now` is always injected; days are Israel calendar
/// days, as the chips of "כל המשימות".

/// One chart. The two halves of "דחיפות" are two charts.
enum MgrChart {
  created('כמות המשימות החדשות שנוצרו', ['היום', 'ב-3 ימים', 'בשבוע', 'בחודש']),
  statusUpdate('עדכון סטטוס',
      ['עודכנו היום', 'עודכנו בשבוע', 'עודכנו בחודש', 'בלי עדכון מעל שבוע', 'בלי עדכון מעל חודש']),
  byUrgency('כמה פתוחות מכל דחיפות', ['גבוהה', 'רגילה', 'נמוכה']),
  highQuiet('גבוהה, בלי עדכון ביומן', ['יום', '2-6 ימים', '7-29 ימים', '30 ומעלה']),
  late('עבר הדדליין', ['עד יום', '2-7 ימים', '8-14 ימים', '15-29 ימים', '30 ומעלה']),
  closed('משימות שנסגרו', ['היום', 'בשבוע', 'בחודש', 'ב-3 חודשים']);

  const MgrChart(this.title, this.columns);
  final String title;
  final List<String> columns;

  /// Counts closed ("בוצעה") tasks; every other chart counts open ones.
  bool get onClosed => this == closed;
}

/// One card of the tab, in Yuval's order (msg 7309).
enum MgrCard {
  open('משימות פתוחות', [MgrChart.created]),
  statusUpdate('עדכון סטטוס', [MgrChart.statusUpdate]),
  urgency('דחיפות', [MgrChart.byUrgency, MgrChart.highQuiet]),
  late('עבר הדדליין', [MgrChart.late]),
  closed('משימות שנסגרו', [MgrChart.closed]);

  const MgrCard(this.title, this.charts);
  final String title;
  final List<MgrChart> charts;

  bool get onClosed => this == closed;
}

bool _isOpen(TeamTask task) => task.status.isActive;

bool _isClosed(TeamTask task) => task.status == TeamTaskStatus.done && task.completedAt != null;

/// Israel days from [task]'s creation to today.
int _ageDays(TeamTask task, DateTime now) => israelDaysBetween(task.createdAt, now);

/// Whether [task] is in [column] of [chart] (the chart's base included: open
/// tasks, or done ones for [MgrChart.closed]).
bool mgrInColumn(MgrChart chart, int column, TeamTask task, DateTime now) {
  switch (chart) {
    case MgrChart.created:
      if (!_isOpen(task)) return false;
      final age = _ageDays(task, now);
      return age >= 0 && age <= const [0, 2, 6, 29][column];
    case MgrChart.statusUpdate:
      if (!_isOpen(task)) return false;
      final quiet = teamTaskDaysSinceActivity(task, now);
      return switch (column) {
        0 => quiet == 0,
        1 => quiet <= 6,
        2 => quiet <= 29,
        3 => quiet >= 7,
        _ => quiet >= 30,
      };
    case MgrChart.byUrgency:
      if (!_isOpen(task)) return false;
      return task.urgency ==
          const [TeamTaskUrgency.high, TeamTaskUrgency.normal, TeamTaskUrgency.low][column];
    case MgrChart.highQuiet:
      if (!_isOpen(task) || task.urgency != TeamTaskUrgency.high) return false;
      final quiet = teamTaskDaysSinceActivity(task, now);
      return switch (column) {
        0 => quiet == 1,
        1 => quiet >= 2 && quiet <= 6,
        2 => quiet >= 7 && quiet <= 29,
        _ => quiet >= 30,
      };
    case MgrChart.late:
      final late = teamTaskDaysLate(task, now);
      if (late == 0) return false;
      return switch (column) {
        0 => late == 1,
        1 => late >= 2 && late <= 7,
        2 => late >= 8 && late <= 14,
        3 => late >= 15 && late <= 29,
        _ => late >= 30,
      };
    case MgrChart.closed:
      if (!_isClosed(task)) return false;
      final days = israelDaysBetween(task.completedAt!, now);
      return days >= 0 && days <= const [0, 6, 29, 89][column];
  }
}

/// The keys a task's link answers to in the "כל השיוכים" dropdown: its link,
/// and every one of its events when it has several.
Set<String> mgrLinkKeys(TeamTask task) {
  final link = task.link;
  if (link == null) return const {mgrNoLinkKey};
  return {
    '${link.type.key}:${link.id}',
    for (final id in task.linkedEventIds) '${TaskLinkType.event.key}:$id',
  };
}

/// The dropdown key of the tasks with no link ("ללא שיוך").
const String mgrNoLinkKey = 'none';

/// The tab's filter: one selected column per chart, owners and links
/// (several of each, Omer msg 7355).
class MgrTaskFilter extends Equatable {
  /// Chart → its selected column.
  final Map<MgrChart, int> selected;

  /// Only the tasks any of these members owns; empty = everyone.
  final Set<String> ownerIds;

  /// Only the tasks with any of these link keys ([mgrLinkKeys]); empty =
  /// every link.
  final Set<String> linkKeys;

  const MgrTaskFilter({this.selected = const {}, this.ownerIds = const {}, this.linkKeys = const {}});

  static const MgrTaskFilter none = MgrTaskFilter();

  bool get isEmpty => selected.isEmpty && ownerIds.isEmpty && linkKeys.isEmpty;

  MgrTaskFilter copyWith({
    Map<MgrChart, int>? selected,
    Set<String>? ownerIds,
    Set<String>? linkKeys,
  }) =>
      MgrTaskFilter(
        selected: selected ?? this.selected,
        ownerIds: ownerIds ?? this.ownerIds,
        linkKeys: linkKeys ?? this.linkKeys,
      );

  /// Selects [column] of [chart]; the selected column again clears it.
  MgrTaskFilter toggle(MgrChart chart, int column) {
    final next = Map<MgrChart, int>.of(selected);
    if (next[chart] == column) {
      next.remove(chart);
    } else {
      next[chart] = column;
    }
    return copyWith(selected: next);
  }

  MgrTaskFilter clear(MgrChart chart) => copyWith(selected: Map.of(selected)..remove(chart));

  @override
  List<Object?> get props => [
        [for (final chart in MgrChart.values) selected[chart]],
        ownerIds.toList()..sort(),
        linkKeys.toList()..sort(),
      ];
}

bool _passesDropdowns(TeamTask task, MgrTaskFilter filter) =>
    (filter.ownerIds.isEmpty || task.ownerIds.any(filter.ownerIds.contains)) &&
    (filter.linkKeys.isEmpty || mgrLinkKeys(task).any(filter.linkKeys.contains));

/// [task] passes the dropdowns and every selection except those of [skip].
bool _passes(TeamTask task, MgrTaskFilter filter, DateTime now, {Set<MgrChart> skip = const {}}) {
  if (!_passesDropdowns(task, filter)) return false;
  for (final MapEntry(key: chart, value: column) in filter.selected.entries) {
    if (skip.contains(chart)) continue;
    if (!mgrInColumn(chart, column, task, now)) return false;
  }
  return true;
}

/// The count of each column of [chart]: the tasks passing the dropdowns and
/// every OTHER chart's selection (a chart's own selection only outlines it).
List<int> mgrCounts(MgrChart chart, List<TeamTask> tasks, MgrTaskFilter filter, DateTime now) {
  final passing = [
    for (final task in tasks)
      if (_passes(task, filter, now, skip: {chart})) task,
  ];
  return [
    for (var column = 0; column < chart.columns.length; column++)
      passing.where((task) => mgrInColumn(chart, column, task, now)).length,
  ];
}

/// The total under "משימות פתוחות": open tasks passing every selection but
/// the card's own chart, and the dropdowns.
int mgrOpenTotal(List<TeamTask> tasks, MgrTaskFilter filter, DateTime now) => tasks
    .where((task) => _isOpen(task) && _passes(task, filter, now, skip: {MgrChart.created}))
    .length;

/// The table's order: open first, then urgency (גבוהה, רגילה, נמוכה), then
/// the longest quiet first, then the title.
int compareMgrTasks(TeamTask a, TeamTask b, DateTime now) {
  final open = (_isOpen(a) ? 0 : 1) - (_isOpen(b) ? 0 : 1);
  if (open != 0) return open;
  final urgency = b.urgency.index - a.urgency.index;
  if (urgency != 0) return urgency;
  final quiet = teamTaskDaysSinceActivity(b, now) - teamTaskDaysSinceActivity(a, now);
  if (quiet != 0) return quiet;
  return a.title.compareTo(b.title);
}

List<TeamTask> _sorted(Iterable<TeamTask> tasks, DateTime now) =>
    tasks.toList()..sort((a, b) => compareMgrTasks(a, b, now));

/// The table's rows: every task passing the dropdowns and every selection
/// (no filter = every task, any status), in [compareMgrTasks] order.
List<TeamTask> mgrFilteredTasks(List<TeamTask> tasks, MgrTaskFilter filter, DateTime now) =>
    _sorted(tasks.where((task) => _passes(task, filter, now)), now);

/// The tasks a card stands for with nothing selected on it: every open task,
/// the late ones, or those done in the last 3 months.
bool _inCardBase(MgrCard card, TeamTask task, DateTime now) => switch (card) {
      MgrCard.late => teamTaskDaysLate(task, now) > 0,
      MgrCard.closed => mgrInColumn(MgrChart.closed, 3, task, now),
      _ => _isOpen(task),
    };

/// A card's export rows: the selected column(s) of its charts if any, else
/// every task the card stands for, under the dropdowns and the other cards'
/// selections; in [compareMgrTasks] order.
List<TeamTask> mgrCardRows(MgrCard card, List<TeamTask> tasks, MgrTaskFilter filter, DateTime now) {
  final own = card.charts.where(filter.selected.containsKey).toSet();
  return _sorted(
    tasks.where((task) {
      if (!_passes(task, filter, now)) return false;
      return own.isNotEmpty || _inCardBase(card, task, now);
    }),
    now,
  );
}

/// One choice of the "שיוך" filter: a link key and its name, "אירוע - X"
/// style (Omer, msg 7355).
class MgrLinkOption extends Equatable {
  const MgrLinkOption(this.key, this.label);
  final String key;
  final String label;

  @override
  List<Object?> get props => [key, label];
}

/// One fold of the "שיוך" filter: a category (its own tasks and its events),
/// or the events with no category, the topics, the pending events, "ללא שיוך".
class MgrLinkGroup extends Equatable {
  const MgrLinkGroup(this.title, this.options);
  final String title;
  final List<MgrLinkOption> options;

  /// Every key in it: ticking the fold's head ticks them all.
  Set<String> get keys => {for (final option in options) option.key};

  @override
  List<Object?> get props => [title, options];
}

/// The "שיוך" filter's folds, built from what the tasks are linked to: one
/// per category of [categories] (by name; "קטגוריה - X" first when tasks are
/// linked to the category itself, then its events by name), then "אירועים
/// בלי קטגוריה", "נושאים", "אירועים שעוד לא נוצרו" and "ללא שיוך". Empty
/// folds are left out.
List<MgrLinkGroup> mgrLinkGroups(List<TeamTask> tasks, List<Category> categories) {
  final categoryById = {for (final c in categories) c.id: c};
  final ownCategory = <String, String>{}; // category id -> name
  final eventsByCategory = <String, Map<String, String>>{}; // category id -> event id -> name
  final loose = <String, String>{};
  final topics = <String, String>{};
  final pending = <String, String>{};
  var none = false;
  void addEvent(Event event) {
    final category = categoryById[event.categoryId];
    if (category == null) {
      loose[event.id] = event.name;
    } else {
      (eventsByCategory[category.id] ??= {})[event.id] = event.name;
    }
  }

  for (final task in tasks) {
    final link = task.link;
    if (link == null) {
      none = true;
      continue;
    }
    switch (link.type) {
      case TaskLinkType.event:
        final events = {for (final e in task.events) e.id: e, if (task.event != null) task.event!.id: task.event!};
        for (final id in task.linkedEventIds) {
          final event = events[id];
          if (event != null) {
            addEvent(event);
          } else {
            loose[id] = 'אירוע שנמחק';
          }
        }
      case TaskLinkType.category:
        ownCategory[link.id] = task.category?.name ?? categoryById[link.id]?.name ?? 'קטגוריה שנמחקה';
      case TaskLinkType.topic:
        topics[link.id] = task.topic?.name ?? 'נושא שנמחק';
      case TaskLinkType.pendingEvent:
        pending[link.id] = task.pendingEvent?.name ?? 'אירוע שעוד לא נוצר';
    }
  }

  List<MgrLinkOption> sorted(Map<String, String> names, String type, String prefix) {
    final entries = names.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
    return [for (final e in entries) MgrLinkOption('$type:${e.key}', '$prefix - ${e.value}')];
  }

  final categoryIds = {...ownCategory.keys, ...eventsByCategory.keys}.toList()
    ..sort((a, b) => (categoryById[a]?.name ?? ownCategory[a] ?? '')
        .compareTo(categoryById[b]?.name ?? ownCategory[b] ?? ''));
  return [
    for (final id in categoryIds)
      MgrLinkGroup(categoryById[id]?.name ?? ownCategory[id]!, [
        if (ownCategory[id] case final name?) MgrLinkOption('category:$id', 'קטגוריה - $name'),
        ...sorted(eventsByCategory[id] ?? const {}, 'event', 'אירוע'),
      ]),
    if (loose.isNotEmpty) MgrLinkGroup('אירועים בלי קטגוריה', sorted(loose, 'event', 'אירוע')),
    if (topics.isNotEmpty) MgrLinkGroup('נושאים', sorted(topics, 'topic', 'נושא')),
    if (pending.isNotEmpty)
      MgrLinkGroup('אירועים שעוד לא נוצרו', sorted(pending, 'pendingEvent', 'אירוע שעוד לא נוצר')),
    if (none) const MgrLinkGroup('ללא שיוך', [MgrLinkOption(mgrNoLinkKey, 'ללא שיוך')]),
  ];
}

/// One choice of the "אחראי" filter.
class MgrOwnerChoice extends Equatable {
  const MgrOwnerChoice(this.id, this.name, {required this.hasTasks, this.permanent = false});
  final String id;
  final String name;

  /// A permanent team member (קבוע): the blue shield next to the name.
  final bool permanent;

  /// Owns at least one task; a member without one is shown greyed, not
  /// pickable (Omer, msg 7355).
  final bool hasTasks;

  @override
  List<Object?> get props => [id, name, hasTasks, permanent];
}

/// Every active, unarchived member by name, then the owners no longer on the
/// team ("חבר צוות לא ידוע").
List<MgrOwnerChoice> mgrOwnerChoices(List<TeamTask> tasks, List<TeamMember> members) {
  final owners = {for (final task in tasks) ...task.ownerIds};
  final team = [
    for (final m in members)
      if (m.isActive && !m.isArchived) MgrOwnerChoice(m.id, m.name,
            hasTasks: owners.contains(m.id), permanent: m.isPermanent),
  ]..sort((a, b) => a.name.compareTo(b.name));
  final known = {for (final m in members) m.id};
  return [
    ...team,
    for (final id in owners)
      if (!known.contains(id)) MgrOwnerChoice(id, unknownMemberLabel, hasTasks: true),
  ];
}

/// One line of the team overview picture: a member (or the whole team,
/// [id] '') and how many of their open tasks are in each column.
class MgrOverviewRow extends Equatable {
  const MgrOverviewRow(this.id, {this.late = 0, this.quiet = 0, this.high = 0, this.total = 0});
  final String id;

  /// Past the deadline.
  final int late;

  /// No log entry for more than [mgrOverviewQuietDays] days (an empty log
  /// counts from creation).
  final int quiet;

  /// High urgency.
  final int high;

  /// Tasks in at least one column, each once.
  final int total;

  @override
  List<Object?> get props => [id, late, quiet, high, total];
}

class MgrTeamOverview extends Equatable {
  const MgrTeamOverview(this.rows, this.team);
  final List<MgrOverviewRow> rows;

  /// "כל הצוות": every task once, also one with several owners.
  final MgrOverviewRow team;

  @override
  List<Object?> get props => [rows, team];
}

/// "בלי עדכון מעל 3 ימים": more than this many quiet days.
const int mgrOverviewQuietDays = 3;

/// "תמונת מצב לצוות" (Omer, msg 7378), the morning overview picture from live
/// data: the open tasks passing the אחראי and שיוך filters (not the charts'
/// selections), per owner: past deadline / no update for more than 3 days /
/// high urgency / total. A task counts in every column it fits and once in
/// the total; one fitting no column is left out, and so is a member with no
/// task left. With an owner filter only the picked members get a line.
/// Order: the largest total first, then late, quiet, high.
MgrTeamOverview mgrTeamOverview(List<TeamTask> tasks, MgrTaskFilter filter, DateTime now) {
  bool late(TeamTask t) => teamTaskDaysLate(t, now) > 0;
  bool quiet(TeamTask t) => teamTaskDaysSinceActivity(t, now) > mgrOverviewQuietDays;
  bool high(TeamTask t) => t.urgency == TeamTaskUrgency.high;
  final shown = [
    for (final t in tasks)
      if (_isOpen(t) && _passesDropdowns(t, filter) && (late(t) || quiet(t) || high(t))) t,
  ];
  MgrOverviewRow count(String id, Iterable<TeamTask> rows) => MgrOverviewRow(
        id,
        late: rows.where(late).length,
        quiet: rows.where(quiet).length,
        high: rows.where(high).length,
        total: rows.length,
      );
  final byOwner = <String, List<TeamTask>>{};
  for (final t in shown) {
    for (final id in t.ownerIds.toSet()) {
      if (filter.ownerIds.isNotEmpty && !filter.ownerIds.contains(id)) continue;
      (byOwner[id] ??= []).add(t);
    }
  }
  final rows = [for (final e in byOwner.entries) count(e.key, e.value)]
    ..sort((a, b) {
      for (final d in [b.total - a.total, b.late - a.late, b.quiet - a.quiet, b.high - a.high]) {
        if (d != 0) return d;
      }
      return a.id.compareTo(b.id);
    });
  return MgrTeamOverview(rows, count('', shown));
}
