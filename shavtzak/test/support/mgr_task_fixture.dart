import 'package:shavtzak/domain/entities/team_task.dart';

import 'team_task_fixtures.dart';

/// The fixture of the managers screen's tasks tab: one task per edge.
final now = DateTime.utc(2026, 11, 15, 10); // 12:00 in Israel
DateTime ago(int days) => now.subtract(Duration(days: days));

List<TeamTask> fixture() => [
      buildTeamTask(id: 'a', deadline: '2026-11-14', createdAt: ago(40)),
      buildTeamTask(
          id: 'b',
          deadline: '2026-11-08',
          createdAt: ago(3),
          urgency: TeamTaskUrgency.high,
          assigneeIds: ['m1', 'm2']),
      buildTeamTask(id: 'c', deadline: '2026-11-07', createdAt: ago(0)),
      buildTeamTask(id: 'd', deadline: '2026-11-01', createdAt: ago(6), urgency: TeamTaskUrgency.high),
      buildTeamTask(id: 'e', deadline: '2026-10-31', createdAt: ago(7), urgency: TeamTaskUrgency.low),
      buildTeamTask(id: 'f', deadline: '2026-10-17', createdAt: ago(29), urgency: TeamTaskUrgency.high),
      buildTeamTask(id: 'g', deadline: '2026-10-16', createdAt: ago(30), urgency: TeamTaskUrgency.high),
      buildTeamTask(id: 'h', createdAt: ago(1), urgency: TeamTaskUrgency.high),
      buildTeamTask(id: 'i', status: TeamTaskStatus.done, completedAt: now, createdAt: ago(5)),
      buildTeamTask(id: 'j', status: TeamTaskStatus.done, completedAt: ago(89), createdAt: ago(100)),
      buildTeamTask(id: 'k', status: TeamTaskStatus.done, completedAt: ago(90), createdAt: ago(100)),
      buildTeamTask(id: 'l', status: TeamTaskStatus.cancelled, createdAt: ago(0), deadline: '2026-11-01'),
    ];

