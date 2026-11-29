import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/services/task_import_files.dart';
import '../../../../core/utils/mgr_task_export.dart';
import '../../../../core/utils/mgr_task_stats.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../../data/repositories/team_task_repository.dart';
import '../../../../domain/entities/category.dart';
import '../../../../domain/entities/team_member.dart';
import '../../../../domain/entities/team_task.dart';
import '../../../bloc/team_task/team_task_bloc.dart';
import '../../../bloc/user_selection/user_selection_bloc.dart';
import '../../../bloc/user_selection/user_selection_state.dart';
import 'mgr_column_chart.dart';
import 'mgr_export_actions.dart';
import 'mgr_filter_pickers.dart';
import 'mgr_tasks_cubit.dart';
import 'mgr_tasks_table.dart';
import 'mgr_team_overview_image.dart';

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
    final repository = context.read<TeamTaskRepository>();
    return MultiBlocProvider(
      providers: [
        BlocProvider(create: (_) => MgrTasksCubit(repository, state.user)),
        // The tab's own tasks bloc: a row opens the task's real card, which
        // needs every task (also for a member with only "מסך מנהלים").
        BlocProvider(
          create: (_) => TeamTaskBloc(repository: repository, readAllForSummary: true)
            ..add(TeamTasksSubscribe(state.user)),
        ),
      ],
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
          categories: board.categories,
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
    required this.categories,
    required this.filter,
    required this.now,
    required this.viewer,
    required this.files,
  });

  final List<TeamTask> tasks;
  final List<TeamMember> members;
  final List<Category> categories;
  final MgrTaskFilter filter;
  final DateTime now;
  final TeamMember viewer;
  final TaskImportFiles files;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<MgrTasksCubit>();
    final owners = mgrOwnerChoices(tasks, members);
    final groups = mgrLinkGroups(tasks, categories);
    final ownerNames = {for (final o in owners) o.id: o.name};
    final linkNames = {
      for (final g in groups)
        for (final o in g.options) o.key: o.label,
    };
    final label = mgrFilterLabel(filter,
        ownerName: (id) => ownerNames[id] ?? unknownMemberLabel,
        linkName: (key) => linkNames[key] ?? '');
    final rows = mgrFilteredTasks(tasks, filter, now);
    final filtered = !filter.isEmpty;
    final tableTitle = filtered ? 'המשימות שבסינון (${rows.length})' : 'כל המשימות (${rows.length})';

    MgrExport cardExport(MgrCard card) => MgrExport(
        title: card.title, filterLabel: label, rows: mgrCardRows(card, tasks, filter, now));

    final filterBar = _FilterBar(
      owners: owners,
      groups: groups,
      filter: filter,
      count: rows.length,
      onOwners: cubit.setOwners,
      onLinks: cubit.setLinks,
      onClear: cubit.clear,
      onOverview: () => showMgrTeamOverview(
        context,
        overview: mgrTeamOverview(tasks, filter, now),
        members: members,
        // Only the two dropdowns shape this picture.
        filterLabel: mgrFilterLabel(MgrTaskFilter(ownerIds: filter.ownerIds, linkKeys: filter.linkKeys),
            ownerName: (id) => ownerNames[id] ?? unknownMemberLabel,
            linkName: (key) => linkNames[key] ?? ''),
        now: now,
      ),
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
    required this.groups,
    required this.filter,
    required this.count,
    required this.onOwners,
    required this.onLinks,
    required this.onClear,
    required this.onOverview,
  });

  final List<MgrOwnerChoice> owners;
  final List<MgrLinkGroup> groups;
  final MgrTaskFilter filter;
  final int count;
  final void Function(Set<String>) onOwners;
  final void Function(Set<String>) onLinks;
  final void Function(MgrChart) onClear;

  /// "תמונת מצב לצוות" (Omer, msg 7378).
  final VoidCallback onOverview;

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
                      child: MgrFilterButton(
                        key: const Key('mgr-filter-owner'),
                        label: mgrOwnersLabel(filter.ownerIds, owners),
                        active: filter.ownerIds.isNotEmpty,
                        permanent: filter.ownerIds.length == 1 &&
                            owners.any((o) => o.id == filter.ownerIds.first && o.permanent),
                        onTap: () {
                          Logger.action('open:mgrOwnerPicker');
                          showMgrOwnerPicker(context,
                              choices: owners, selected: filter.ownerIds, onChanged: onOwners);
                        },
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: MgrFilterButton(
                        key: const Key('mgr-filter-link'),
                        label: mgrLinksLabel(filter.linkKeys, groups),
                        active: filter.linkKeys.isNotEmpty,
                        onTap: () {
                          Logger.action('open:mgrLinkPicker');
                          showMgrLinkPicker(context,
                              groups: groups, selected: filter.linkKeys, onChanged: onLinks);
                        },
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
                const SizedBox(height: 6),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: OutlinedButton.icon(
                    key: const Key('mgr-overview-button'),
                    onPressed: onOverview,
                    icon: const Icon(Icons.groups_outlined, size: 18),
                    label: const Text('תמונת מצב לצוות'),
                    style: OutlinedButton.styleFrom(
                      visualDensity: const VisualDensity(vertical: -2),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                    ),
                  ),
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
            filter.ownerIds.isNotEmpty ||
            filter.linkKeys.isNotEmpty;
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
