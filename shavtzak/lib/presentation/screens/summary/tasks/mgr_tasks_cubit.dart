import 'dart:async';

import 'package:equatable/equatable.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/utils/mgr_task_stats.dart';
import '../../../../data/repositories/team_task_repository.dart';
import '../../../../domain/entities/team_member.dart';

/// What the "משימות" tab of מסך מנהלים shows: the live board (null while
/// loading), the tab's filter, and whether reading was refused.
class MgrTasksState extends Equatable {
  final TeamTaskBoard? board;
  final MgrTaskFilter filter;

  /// The Firestore rule refused the whole collection (before the rules
  /// deploy that gives "מסך מנהלים" read access).
  final bool denied;

  /// Loading failed for another reason.
  final bool failed;

  const MgrTasksState({
    this.board,
    this.filter = MgrTaskFilter.none,
    this.denied = false,
    this.failed = false,
  });

  bool get loading => board == null && !denied && !failed;

  MgrTasksState copyWith({TeamTaskBoard? board, MgrTaskFilter? filter, bool? denied, bool? failed}) =>
      MgrTasksState(
        board: board ?? this.board,
        filter: filter ?? this.filter,
        denied: denied ?? this.denied,
        failed: failed ?? this.failed,
      );

  @override
  List<Object?> get props => [board, filter, denied, failed];
}

/// Streams every team task for the managers screen (read only: nothing here
/// writes) and holds the cross-filter.
class MgrTasksCubit extends Cubit<MgrTasksState> {
  final DateTime Function() clock;
  StreamSubscription<TeamTaskBoard>? _subscription;

  MgrTasksCubit(TeamTaskRepository repository, TeamMember viewer, {DateTime Function()? clock})
      : clock = clock ?? DateTime.now,
        super(const MgrTasksState()) {
    _subscription = repository.watchSummaryBoard(viewer).listen(
      (board) {
        if (!isClosed) emit(state.copyWith(board: board, denied: false, failed: false));
      },
      onError: (Object error) {
        if (isClosed) return;
        final denied = error is FirebaseException && error.code == 'permission-denied';
        emit(state.copyWith(denied: denied, failed: !denied));
      },
    );
  }

  void toggle(MgrChart chart, int column) => emit(state.copyWith(filter: state.filter.toggle(chart, column)));

  void clear(MgrChart chart) => emit(state.copyWith(filter: state.filter.clear(chart)));

  void setOwners(Set<String> ownerIds) =>
      emit(state.copyWith(filter: state.filter.copyWith(ownerIds: ownerIds)));

  void setLinks(Set<String> linkKeys) =>
      emit(state.copyWith(filter: state.filter.copyWith(linkKeys: linkKeys)));

  @override
  Future<void> close() async {
    await _subscription?.cancel();
    return super.close();
  }
}
