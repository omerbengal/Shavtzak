import 'package:equatable/equatable.dart';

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

/// The tab's filter: one selected column per chart, an owner and a link.
class MgrTaskFilter extends Equatable {
  /// Chart → its selected column.
  final Map<MgrChart, int> selected;

  /// Only the tasks this member owns; null = everyone.
  final String? ownerId;

  /// Only the tasks with this link key ([mgrLinkKeys]); null = every link.
  final String? linkKey;

  const MgrTaskFilter({this.selected = const {}, this.ownerId, this.linkKey});

  static const MgrTaskFilter none = MgrTaskFilter();

  bool get isEmpty => selected.isEmpty && ownerId == null && linkKey == null;

  MgrTaskFilter copyWith({
    Map<MgrChart, int>? selected,
    String? Function()? ownerId,
    String? Function()? linkKey,
  }) =>
      MgrTaskFilter(
        selected: selected ?? this.selected,
        ownerId: ownerId != null ? ownerId() : this.ownerId,
        linkKey: linkKey != null ? linkKey() : this.linkKey,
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
        ownerId,
        linkKey,
      ];
}

bool _passesDropdowns(TeamTask task, MgrTaskFilter filter) =>
    (filter.ownerId == null || task.ownerIds.contains(filter.ownerId)) &&
    (filter.linkKey == null || mgrLinkKeys(task).contains(filter.linkKey));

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
