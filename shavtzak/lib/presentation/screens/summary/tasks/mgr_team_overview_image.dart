import 'package:flutter/material.dart';

import '../../../../core/debug/logger.dart';
import '../../../../core/utils/israel_calendar.dart';
import '../../../../core/utils/mgr_task_stats.dart';
import '../../../../core/utils/team_task_rules.dart';
import '../../../../domain/entities/team_member.dart';
import '../../../widgets/share_preview_dialog.dart';
import '../../team_task/widgets/team_task_style.dart';

/// "תמונת מצב לצוות" (Omer, msg 7378): the morning's per-member overview
/// picture, made from the live tasks at any moment, as ONE image.

const Color _navy = Color(0xFF1F3A5F);
const Color _lateColor = Color(0xFFD32F2F);
const Color _quietColor = Color(0xFFEF6C00);
const Color _highColor = Color(0xFFC2185B);

String _two(int n) => n.toString().padLeft(2, '0');

/// "dd/MM/yyyy HH:mm" on Israel's clock.
String mgrOverviewStamp(DateTime now) {
  final w = IsraelCalendar.wallClock(now);
  return '${_two(w.day)}/${_two(w.month)}/${w.year} ${_two(w.hour)}:${_two(w.minute)}';
}

Future<void> showMgrTeamOverview(
  BuildContext context, {
  required MgrTeamOverview overview,
  required List<TeamMember> members,
  required String filterLabel,
  required DateTime now,
}) {
  Logger.action('open:mgrTeamOverview', {'rows': overview.rows.length});
  return showDialog<void>(
    context: context,
    builder: (_) => SharePreviewDialog(
      card: MgrTeamOverviewImage(
          overview: overview, members: members, filterLabel: filterLabel, now: now),
      appBarTitle: 'תמונת מצב לצוות',
      filename: 'תמונת מצב לצוות ${mgrOverviewStamp(now).split(' ').first.replaceAll('/', '.')}.png',
      shareTitle: 'תמונת מצב לצוות',
      shareText: 'משימות פתוחות שמחכות לעדכון · ${mgrOverviewStamp(now)}',
      closeLogAction: 'tap:close:mgrTeamOverview',
      shareLogAction: 'tap:share:mgrTeamOverview',
      copyLogAction: 'tap:copy:mgrTeamOverview',
      autoStartShare: false,
      outputWidth: 1240,
    ),
  );
}

class MgrTeamOverviewImage extends StatelessWidget {
  const MgrTeamOverviewImage({
    super.key,
    required this.overview,
    required this.members,
    required this.filterLabel,
    required this.now,
  });

  final MgrTeamOverview overview;
  final List<TeamMember> members;
  final String filterLabel;
  final DateTime now;

  static const double width = 620;

  Widget _cell(int value, int max, Color color) {
    if (value == 0) {
      return const _Box(child: Text('-', style: TextStyle(color: Color(0xFFBBBBBB), fontSize: 16)));
    }
    final a = 0.08 + 0.42 * value / (max == 0 ? 1 : max);
    return _Box(
      color: color.withValues(alpha: a),
      child: Text('$value',
          style: TextStyle(
            fontSize: 16,
            color: a > 0.33 ? Colors.white : const Color(0xFF222222),
            fontWeight: a > 0.25 ? FontWeight.w700 : FontWeight.w500,
          )),
    );
  }

  Widget _head(String text, Color color) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13.5, height: 1.25, fontWeight: FontWeight.bold, color: color)),
      );

  @override
  Widget build(BuildContext context) {
    final byId = {for (final m in members) m.id: m};
    int maxOf(int Function(MgrOverviewRow) f) =>
        overview.rows.fold(0, (m, r) => f(r) > m ? f(r) : m);
    final maxLate = maxOf((r) => r.late);
    final maxQuiet = maxOf((r) => r.quiet);
    final maxHigh = maxOf((r) => r.high);
    const total = TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: _navy);
    const columns = {
      0: FlexColumnWidth(2.2),
      1: FlexColumnWidth(1.2),
      2: FlexColumnWidth(1.2),
      3: FlexColumnWidth(1),
      4: FlexColumnWidth(1),
    };

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Container(
        key: const Key('mgr-overview-image'),
        width: width,
        color: const Color(0xFFF2F3F5),
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
              decoration: BoxDecoration(color: _navy, borderRadius: BorderRadius.circular(14)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('משימות פתוחות שמחכות לעדכון',
                      style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 4),
                  Text('לפי חבר צוות · ${mgrOverviewStamp(now)} · $filterLabel',
                      key: const Key('mgr-overview-subtitle'),
                      style: const TextStyle(color: Color(0xD9FFFFFF), fontSize: 14)),
                ],
              ),
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration:
                  BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14)),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (overview.rows.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('אין משימות פתוחות שמחכות לעדכון', textAlign: TextAlign.center),
                    )
                  else
                    Table(
                      key: const Key('mgr-overview-table'),
                      columnWidths: columns,
                      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
                      children: [
                        TableRow(children: [
                          const Padding(
                            padding: EdgeInsets.only(bottom: 6),
                            child: Text('חבר צוות',
                                style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.bold)),
                          ),
                          _head('עבר הדדליין', _lateColor),
                          _head('בלי עדכון\nמעל 3 ימים', _quietColor),
                          _head('דחיפות\nגבוהה', _highColor),
                          _head('סה״כ\nמשימות', _navy),
                        ]),
                        for (final row in overview.rows)
                          TableRow(
                            key: ValueKey('mgr-overview-row-${row.id}'),
                            children: [
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 2),
                                child: MemberNameText(
                                  name: byId[row.id]?.name ?? unknownMemberLabel,
                                  permanent: byId[row.id]?.isPermanent ?? false,
                                  style: const TextStyle(
                                      fontSize: 16, fontWeight: FontWeight.w600, color: Color(0xFF222222)),
                                ),
                              ),
                              _cell(row.late, maxLate, _lateColor),
                              _cell(row.quiet, maxQuiet, _quietColor),
                              _cell(row.high, maxHigh, _highColor),
                              _Box(color: const Color(0xFFE8EEF6), child: Text('${row.total}', style: total)),
                            ],
                          ),
                        TableRow(
                          key: const ValueKey('mgr-overview-team'),
                          decoration: const BoxDecoration(
                            color: Color(0xFFF5F7FA),
                            border: Border(top: BorderSide(color: _navy, width: 2)),
                          ),
                          children: [
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 10),
                              child: Text('כל הצוות',
                                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                            ),
                            for (final v in [
                              overview.team.late,
                              overview.team.quiet,
                              overview.team.high,
                              overview.team.total,
                            ])
                              Text('$v', textAlign: TextAlign.center, style: total),
                          ],
                        ),
                      ],
                    ),
                  const SizedBox(height: 10),
                  const Text(
                    '• משימה נספרת בכל עמודה שמתאימה לה, ולכן סכום העמודות יכול להיות גדול מהסה״כ.\n'
                    '• סה״כ = משימות שונות. משימה עם כמה אחראים נספרת אצל כל אחד, ובשורת "כל הצוות" פעם אחת.\n'
                    '• בלי עדכון = אין עדכון ביומן, או שהיומן ריק ונספר מיצירת המשימה.',
                    style: TextStyle(fontSize: 12.5, color: Color(0xFF666666), height: 1.5),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Box extends StatelessWidget {
  const _Box({required this.child, this.color});
  final Widget child;
  final Color? color;

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.symmetric(horizontal: 1, vertical: 2),
        padding: const EdgeInsets.symmetric(vertical: 8),
        alignment: Alignment.center,
        decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(8)),
        child: child,
      );
}
