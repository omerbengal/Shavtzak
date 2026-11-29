import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/services/task_import_files.dart';
import '../../../../core/utils/mgr_task_export.dart';
import '../../../../core/utils/mgr_task_stats.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../../data/repositories/team_task_repository.dart';
import '../../../../domain/entities/team_member.dart';
import '../../../../domain/entities/team_task.dart';
import '../../../bloc/user_selection/user_selection_bloc.dart';
import '../../../bloc/user_selection/user_selection_state.dart';
import 'mgr_column_chart.dart';
import 'mgr_export_actions.dart';
import 'mgr_tasks_cubit.dart';
import 'mgr_tasks_table.dart';

/// The "משימות" tab of מסך מנהלים (29/11/2026): five cards of column charts
/// that cross-filter each other and the tasks table, an owner and a link
/// dropdown, and an Excel / image export per card and for the table. Read
/// only. Rules: `core/utils/mgr_task_stats.dart`.
class MgrTasksTab extends StatelessWidget {
  const MgrTasksTab({super.key});

  @override
  Widget build(BuildContext context) {
    final state = context.read<UserSelectionBloc>().state;
    if (state is! UserAuthenticated) return const SizedBox.shrink();
    return BlocProvider(
      create: (_) => MgrTasksCubit(context.read<TeamTaskRepository>(), state.user),
      child: MgrTasksView(viewer: state.user),
    );
  }
}

/// The explanation under each chart's title (the prototype's lines).
const Map<MgrChart, String> _chartNotes = {
  MgrChart.created: 'נוצרו בתקופה ועדיין לא נסגרו (פתוחה או בטיפול). מצטבר: "בשבוע" כולל את "היום"',
  MgrChart.statusUpdate: 'משימות פתוחות לפי העדכון האחרון ביומן',
  MgrChart.late: 'משימות פתוחות שעבר להן הדדליין, לפי כמה ימים',
  MgrChart.closed: 'סטטוס "בוצעה". מצטבר: "בשבוע" כולל את "היום"',
};

/// The chip's name of a selection: the card's name for the two halves of
/// "דחיפות", else the chart's.
String _chipName(MgrChart chart) =>
    chart == MgrChart.byUrgency || chart == MgrChart.highQuiet ? 'דחיפות' : chart.title;

class MgrTasksView extends StatelessWidget {
  const MgrTasksView({super.key, required this.viewer, this.files = const BrowserTaskImportFiles()});

  final TeamMember viewer;
  final TaskImportFiles files;

  /// From this width the table stands beside the cards.
  static const double wideBreakpoint = 980;
  static const double cardsWidth = 460;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<MgrTasksCubit, MgrTasksState>(
      builder: (context, state) {
        if (state.denied) {
          return const _Notice('אין לך עדיין הרשאה לראות את כל המשימות');
        }
        if (state.failed) return const _Notice('טעינת המשימות נכשלה');
        final board = state.board;
        if (board == null) return const Center(child: CircularProgressIndicator());
        final cubit = context.read<MgrTasksCubit>();
        final now = cubit.clock();
        return _Loaded(
          tasks: board.tasks,
          members: board.members,
          filter: state.filter,
          now: now,
          viewer: viewer,
          files: files,
        );
      },
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(text,
              key: const Key('mgr-notice'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 16, color: Color(0xFF616161))),
        ),
      );
}

class _Loaded extends StatelessWidget {
  const _Loaded({
    required this.tasks,
    required this.members,
    required this.filter,
    required this.now,
    required this.viewer,
    required this.files,
  });

  final List<TeamTask> tasks;
  final List<TeamMember> members;
  final MgrTaskFilter filter;
  final DateTime now;
  final TeamMember viewer;
  final TaskImportFiles files;

  /// Every link key in the tasks, with its name as "כל המשימות" shows it.
  Map<String, String> _linkNames() {
    final names = <String, String>{};
    for (final task in tasks) {
      final link = task.link;
      if (link == null) {
        names[mgrNoLinkKey] = noLinkLabel;
        continue;
      }
      if (link.type == TaskLinkType.event) {
        for (final event in task.events) {
          names['event:${event.id}'] = event.name;
        }
        names.putIfAbsent('event:${link.id}', () => task.event?.name ?? 'אירוע שנמחק');
      } else {
        names['${link.type.key}:${link.id}'] = teamTaskLinkLabel(task);
      }
    }
    return names;
  }

  /// Every owner of a task, by name.
  Map<String, String> _ownerNames() {
    final byId = {for (final m in members) m.id: m.name};
    final names = <String, String>{};
    for (final task in tasks) {
      for (final id in task.ownerIds) {
        names[id] = byId[id] ?? unknownMemberLabel;
      }
    }
    return names;
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<MgrTasksCubit>();
    final owners = _ownerNames();
    final links = _linkNames();
    final label = mgrFilterLabel(filter,
        ownerName: (id) => owners[id] ?? unknownMemberLabel, linkName: (key) => links[key] ?? '');
    final rows = mgrFilteredTasks(tasks, filter, now);
    final filtered = !filter.isEmpty;
    final tableTitle = filtered ? 'המשימות שבסינון (${rows.length})' : 'כל המשימות (${rows.length})';

    MgrExport cardExport(MgrCard card) => MgrExport(
        title: card.title, filterLabel: label, rows: mgrCardRows(card, tasks, filter, now));

    final filterBar = _FilterBar(
      owners: owners,
      links: links,
      filter: filter,
      count: rows.length,
      onOwner: cubit.setOwner,
      onLink: cubit.setLink,
      onClear: cubit.clear,
    );

    final cards = [
      for (final card in MgrCard.values)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: _CardView(
            card: card,
            tasks: tasks,
            filter: filter,
            now: now,
            onTap: cubit.toggle,
            exportButtons: MgrExportButtons(
                keyName: card.name, export: () => cardExport(card), now: now, files: files),
          ),
        ),
    ];

    final tableHead = Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(tableTitle,
                key: const Key('mgr-table-title'),
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
          MgrExportButtons(
            keyName: 'table',
            export: () => MgrExport(title: 'כל המשימות', filterLabel: label, rows: rows),
            now: now,
            files: files,
          ),
        ],
      ),
    );

    return LayoutBuilder(builder: (context, constraints) {
      final wide = constraints.maxWidth >= MgrTasksView.wideBreakpoint;
      final table = MgrTasksTable(
        rows: rows,
        now: now,
        canOpenInTasks: canManageTeamTasks(viewer),
        fillWidth: wide,
      );
      if (wide) {
        return Column(
          children: [
            filterBar,
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    key: const Key('mgr-cards-column'),
                    width: MgrTasksView.cardsWidth,
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(8, 8, 16, 16),
                      children: cards,
                    ),
                  ),
                  Expanded(
                    child: ListView(
                      key: const Key('mgr-table-column'),
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 16),
                      children: [tableHead, table],
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      }
      return Column(
        children: [
          filterBar,
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
              children: [
                const Padding(
                  padding: EdgeInsets.fromLTRB(4, 2, 4, 8),
                  child: Text(
                    'חמשת הכרטיסים אחד מתחת לשני, ומתחתיהם טבלת המשימות: גוללים למטה',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF9E9E9E)),
                  ),
                ),
                ...cards,
                tableHead,
                table,
              ],
            ),
          ),
        ],
      );
    });
  }
}

class _FilterBar extends StatelessWidget {
  const _FilterBar({
    required this.owners,
    required this.links,
    required this.filter,
    required this.count,
    required this.onOwner,
    required this.onLink,
    required this.onClear,
  });

  final Map<String, String> owners;
  final Map<String, String> links;
  final MgrTaskFilter filter;
  final int count;
  final void Function(String?) onOwner;
  final void Function(String?) onLink;
  final void Function(MgrChart) onClear;

  Widget _dropdown({
    required String keyName,
    required String all,
    required Map<String, String> items,
    required String? value,
    required void Function(String?) onChanged,
  }) {
    final sorted = items.entries.toList()..sort((a, b) => a.value.compareTo(b.value));
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFBDBDBD)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String?>(
          key: Key(keyName),
          value: items.containsKey(value) ? value : null,
          isDense: true,
          isExpanded: true,
          style: const TextStyle(fontSize: 14, color: Color(0xFF212121)),
          items: [
            DropdownMenuItem<String?>(value: null, child: Text(all)),
            for (final e in sorted)
              DropdownMenuItem<String?>(
                  value: e.key, child: Text(e.value, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: (v) {
            Logger.action('pick:$keyName', {'value': v});
            onChanged(v);
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = [
      for (final chart in MgrChart.values)
        if (filter.selected[chart] case final column?) (chart, column),
    ];
    return Material(
      color: Colors.white,
      elevation: 1,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1400),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: _dropdown(
                        keyName: 'mgr-filter-owner',
                        all: 'כל האחראים',
                        items: owners,
                        value: filter.ownerId,
                        onChanged: onOwner,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: _dropdown(
                        keyName: 'mgr-filter-link',
                        all: 'כל השיוכים',
                        items: links,
                        value: filter.linkKey,
                        onChanged: onLink,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      filter.isEmpty ? '$count משימות' : '$count משימות בסינון',
                      key: const Key('mgr-count'),
                      style: const TextStyle(fontSize: 13, color: Color(0xFF616161)),
                    ),
                  ],
                ),
                if (selected.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final (chart, column) in selected)
                        InputChip(
                          key: Key('mgr-chip-${chart.name}'),
                          label: Text('${_chipName(chart)}: ${chart.columns[column]}'),
                          labelStyle: const TextStyle(
                              color: Color(0xFF0D47A1), fontWeight: FontWeight.bold, fontSize: 13),
                          backgroundColor: const Color(0xFFE3F2FD),
                          side: const BorderSide(color: Color(0xFF1976D2)),
                          visualDensity: VisualDensity.compact,
                          onDeleted: () {
                            Logger.action('tap:mgrChipClear', {'chart': chart.name});
                            onClear(chart);
                          },
                          deleteIcon: const Icon(Icons.close, size: 16, color: Color(0xFF0D47A1)),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _CardView extends StatelessWidget {
  const _CardView({
    required this.card,
    required this.tasks,
    required this.filter,
    required this.now,
    required this.onTap,
    required this.exportButtons,
  });

  final MgrCard card;
  final List<TeamTask> tasks;
  final MgrTaskFilter filter;
  final DateTime now;
  final void Function(MgrChart chart, int column) onTap;
  final Widget exportButtons;

  static const _sub = TextStyle(fontSize: 12.5, color: Color(0xFF616161));

  Widget _chart(MgrChart chart) => MgrColumnChart(
        chart: chart,
        counts: mgrCounts(chart, tasks, filter, now),
        selected: filter.selected[chart],
        onTap: (column) {
          Logger.action('tap:mgrColumn', {'chart': chart.name, 'column': column});
          onTap(chart, column);
        },
      );

  @override
  Widget build(BuildContext context) {
    // A selection on the other kind of task (open vs closed) leaves this
    // card empty: say why.
    final off = filter.selected.keys.any((chart) => chart.onClosed != card.onClosed);
    final children = <Widget>[
      Row(
        children: [
          Expanded(
            child: Text(card.title,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
          ),
          exportButtons,
        ],
      ),
      const SizedBox(height: 4),
    ];
    switch (card) {
      case MgrCard.open:
        final total = mgrOpenTotal(tasks, filter, now);
        final others = filter.selected.keys.any((c) => c != MgrChart.created) ||
            filter.ownerId != null ||
            filter.linkKey != null;
        children.addAll([
          Text.rich(
            key: const Key('mgr-open-total'),
            TextSpan(children: [
              TextSpan(
                  text: '$total ',
                  style: const TextStyle(
                      fontSize: 30, fontWeight: FontWeight.bold, color: Color(0xFF1976D2))),
              TextSpan(
                  text: others ? 'משימות פתוחות בסינון' : 'משימות פתוחות בסך הכל',
                  style: const TextStyle(fontSize: 14, color: Color(0xFF616161))),
            ]),
          ),
          const SizedBox(height: 6),
          Text(MgrChart.created.title,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF424242))),
          Text(_chartNotes[MgrChart.created]!, style: _sub),
          const SizedBox(height: 6),
          _chart(MgrChart.created),
        ]);
      case MgrCard.urgency:
        Widget half(MgrChart chart) => Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Column(
                  children: [
                    SizedBox(
                      height: 34,
                      child: Text(chart.title,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                              fontSize: 13, fontWeight: FontWeight.bold, color: Color(0xFF424242))),
                    ),
                    _chart(chart),
                  ],
                ),
              ),
            );
        children.addAll([
          const Text('משימות פתוחות', style: _sub),
          const SizedBox(height: 6),
          IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                half(MgrChart.byUrgency),
                const VerticalDivider(width: 1, color: Color(0xFFE0E0E0)),
                half(MgrChart.highQuiet),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Text('בצד שמאל לא מופיעות גבוהות שעודכנו היום, כי הן מתקדמות', style: _sub),
        ]);
      default:
        final chart = card.charts.single;
        children.addAll([
          Text(_chartNotes[chart]!, style: _sub),
          const SizedBox(height: 6),
          _chart(chart),
        ]);
    }
    if (off) {
      children.add(Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Text(
          'יש סינון על ${card.onClosed ? 'משימות פתוחות' : 'משימות שנסגרו'}, ולכן הכרטיס הזה ריק',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 12, color: Color(0xFFC62828)),
        ),
      ));
    }
    return Opacity(
      opacity: off ? 0.45 : 1,
      child: Container(
        key: Key('mgr-card-${card.name}'),
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(12),
          boxShadow: const [BoxShadow(color: Color(0x2E000000), blurRadius: 3, offset: Offset(0, 1))],
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
      ),
    );
  }
}
