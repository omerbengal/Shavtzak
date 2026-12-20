import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';

/// Every size and colour of the tasks screens, kept together so that tuning
/// the look after trying it on a phone is a one-line change.
abstract final class TaskStyle {
  // Status colours, from the mockups.
  static const Color late = Color(0xFFE53935);
  static const Color lateLight = Color(0xFFFFEBEE);
  static const Color lateDark = Color(0xFFC62828);
  static const Color soon = Color(0xFFFB8C00);
  static const Color soonLight = Color(0xFFFFF3E0);
  static const Color soonDark = Color(0xFFBF360C);
  static const Color done = Color(0xFF43A047);
  static const Color doneLight = Color(0xFFE8F5E9);
  static const Color doneDark = Color(0xFF2E7D32);
  static const Color current = AppTheme.primary;
  static const Color currentLight = Color(0xFFE3F2FD);

  /// The viewer's own things: their assignee chip, their count on a stage.
  static const Color mine = Color(0xFF1565C0);

  /// The pencil and the bin, as they have always been.
  static const Color edit = Colors.blue;
  static const Color delete = Colors.red;

  static const Color rest = Color(0xFFE0E0E0);
  static const Color chip = Color(0xFFEEEEEE);
  static const Color neutralText = Color(0xFF616161);
  static const Color faintText = Color(0xFF9E9E9E);

  // A hidden task, as a manager sees it: a grey "מוסתרת" chip on a grey row
  // (Omer, 25/11/2026: "רקע אפור - שיהיה ברור שהן מוסתרות").
  static const Color hiddenChip = Color(0xFF757575);
  static const Color hiddenRow = Color(0xFFE0E0E0);

  // Under a hidden stage's tasks; lighter than its heading, so a task hidden
  // on its own still stands out among them.
  static const Color hiddenStageWell = Color(0xFFF0F0F0);

  // The day calendar.
  static const double hourHeight = 56;
  static const double hourLabelWidth = 40;

  /// How far each hour's line reaches into the label column.
  static const double hourTickLength = 10;

  /// The box an hour's label is centred in, on its line.
  static const double hourLabelBoxHeight = 14;
  static const double minBlockHeight = 30;

  /// The empty strip under a start-only stage's text, where its block fades
  /// out instead of ending at a time it does not have.
  static const double openEndFadeHeight = 18;

  /// The height a squashed stretch of empty hours shrinks to.
  static const double squashedGapHeight = 24;

  /// How long an empty stretch must be before it squashes.
  static const int squashFromMinutes = 120;

  /// The line either side of a day's name on the phone's calendar.
  static const Color dayDividerLine = Color(0xFFBDBDBD);
  static const double outlineWidth = 2.5;
  static const double fadedOpacity = 0.35;
  static const double focusTopMargin = 8;

  // The low sheet, as shares of the screen's height.
  static const double sheetMaxSize = 0.92;

  /// The sheet opens all the way up.
  static const double sheetInitialSize = sheetMaxSize;

  /// Where it rests when dragged down part way, before it closes.
  static const double sheetHalfSize = 0.5;

  /// How long the sheet takes to slide up as it opens.
  static const Duration sheetSlideDuration = Duration(milliseconds: 350);
  static const double sheetCloseBelow = 0.12;

  /// How long the late banner stays green once all is ticked, and how long
  /// it then takes to fold away.
  static const Duration lateClearHold = Duration(seconds: 2);
  static const Duration lateFoldDuration = Duration(milliseconds: 250);

  // Layout.
  static const double wideBreakpoint = 1000;
  static const double readableWidth = 640;

  /// The sheet on a wide window: centred, no wider than this.
  static const double wideSheetWidth = 960;

  // Text and small parts.
  static const double filterFontSize = 13;
  static const double rowTitleSize = 15;
  static const double rowMetaSize = 12.5;

  /// A subtask's title in a row's list of subtasks.
  static const double subtaskSize = 14;

  /// The gap above an update line under a task.
  static const double updateLineGap = 4;
  static const double stripHeight = 6;
  static const double timeColumnWidth = 52;

  /// The grey box an assignee update sits in.
  static const Color updateBox = Color(0x0A000000);

  /// The arrow that opens and folds a task's subtasks.
  static const double foldArrowSize = 22;

  /// How long a start-only stage is taken to run when laying out the day:
  /// the minutes that draw [minBlockHeight] at [hourHeight].
  static int minBlockMinutes(double hourHeight) =>
      (minBlockHeight / hourHeight * 60).ceil();

  // The calendar's blocks (Task 9).
  static const double blockTitleSize = 13;
  static const double blockMetaSize = 11.5;
  static const double blockRadius = 6;
  static const double blockGap = 2;
  static const double allDayBlockWidth = 160;
  static const double lateEdgeWidth = 3;

  /// The green a block fills with, from the left, as its tasks get done.
  static const Color blockDoneFill = Color(0xFFC8E6C9);

  /// The row of the mine badge and the count, under a block's details.
  static const double blockBadgeRowHeight = 22;

  static const double hourLabelSize = 11;
  static const double nowLineWidth = 2;
  static const double nowPillHeight = 18;

  // The wide sheet's table (Task 11).
  static const double tableTickWidth = 40;
  static const double tableTimeWidth = 76;
  static const int tableTitleFlex = 5;
  static const int tableAssigneesFlex = 4;
  static const double tableSubtasksWidth = 72;

  /// Room for the pencil and the bin, at the end of a manager's rows.
  static const double tableActionsWidth = 144;
  static const double tableHeaderSize = 12.5;
  static const double tableCellGap = 8;
  static const double tableRowVerticalPadding = 8;
  static const double lateMarkSize = 12;

  // "המשימות שלי": a card per stage, its tinted header above white task rows.
  /// The header of a stage that is neither highlighted nor all done.
  static const Color stageHeader = Color(0xFFF0F3F7);
  static const Color stageCard = Colors.white;
  static const Color stageCardBorder = rest;
  static const double stageCardRadius = 12;
  static const double stageCardBorderWidth = 1;

  /// The highlighted stage's card border, drawn stronger.
  static const double stageCardCurrentBorderWidth = 1.5;
  static const double stageCardGap = 10;
  static const double stageCardInset = 12;

  /// The line between the header and the tasks, and between the tasks.
  static const Color stageCardDivider = Color(0xFFEEEEEE);

  // ---- the editing screen ("עריכה") ----
  static const Color editPage = Color(0xFFF5F7FB);
  static const Color editCard = Colors.white;
  // The stage's own part (title, day, times, details): light blue, so it reads
  // apart from its tasks (white cards on grey) below it.
  static const Color editCardHeader = Color(0xFFE6F0FC);
  static const Color editCardHeaderLine = Color(0xFFC9DCF4);
  static const Color editCardEdge = Color(0xFF2196F3);
  static const Color editDropTarget = Color(0xFFCFE3FA);

  /// Where a dragged task will land among its neighbours, and the frame of
  /// a value a dragged value would be copied onto.
  static const Color editDropLine = Color(0xFF1E6FD9);
  static const Color editHighlight = Color(0xFFFFF8E1);
  static const Color editHover = Color(0x142196F3);
  static const Color editLabel = Color(0xFF9CA3AF);
  static const Color editMuted = Color(0xFF6B7280);
  static const Color editFaint = Color(0xFFC4C9D1);
  static const Color editRowLine = Color(0xFFF2F4F7);
  static const Color editTaskLine = Color(0xFFE3E7ED);
  static const Color editRowStripe = Color(0xFFF7F9FC);
  // A stage's tasks sit in a tinted well, each task a white card in it.
  static const Color editTaskWell = Color(0xFFEFF2F7);
  static const Color editTaskCard = Colors.white;
  static const Color editTaskCardBorder = Color(0xFFD9DFE7);
  static const List<BoxShadow> editTaskCardShadow = [
    BoxShadow(color: Color(0x0F1F2937), blurRadius: 3, offset: Offset(0, 1)),
  ];
  // The well's margin plus the card's padding: the header lines up with it.
  static const double editTaskCardMargin = 12;
  static const double editTaskCardPadding = 10;
  static const double editTaskCardGap = 8;
  static const List<BoxShadow> editCardShadow = [
    BoxShadow(color: Color(0x0F000000), blurRadius: 3, offset: Offset(0, 1)),
    BoxShadow(color: Color(0x0A000000), blurRadius: 16, offset: Offset(0, 4)),
  ];
  static const List<BoxShadow> editRing = [
    BoxShadow(color: Color(0xFF2196F3), spreadRadius: 2),
    BoxShadow(color: Color(0x222196F3), spreadRadius: 5),
  ];
  static const double editMaxWidth = 1280;

  /// The assignments quick view's picture is at most this wide on screen
  /// (it is drawn 1080 wide and shrunk); a phone is narrower anyway.
  static const double assignmentsPictureMaxWidth = 720;

  /// The quick view's ✕: phone / wide window.
  static const double assignmentsCloseIcon = 24;
  static const double assignmentsCloseIconWide = 36;
  static const double editCardRadius = 14;
  // The frame round a whole stage card.
  static const Color editStageBorder = Color(0xFF111827);
  static const double editStageBorderWidth = 2;
  static const double editCardEdgeWidth = 5;
  static const double editCardGap = 16;
  static const double editRadius = 6;
  static const double editPencilSize = 14;
  static const double editLabelWidth = 72;
  static const double editHandleWidth = 22;
  static const double editTimeWidth = 88;
  // While a task is dragged, holding it this close to the list's top or
  // bottom scrolls the list, faster nearer the edge.
  static const double editDragEdge = 80;
  static const double editDragMaxSpeed = 3000; // px per second
  static const double editMenuWidth = 36;
  static const double editAvatarSize = 26;
  static const double editAssigneesMaxHeight = 280;
  static const Duration editHighlightFor = Duration(seconds: 2);

  /// A value's padding: roomier on a phone, where a finger taps it.
  static EdgeInsets editValuePadding({required bool wide}) => wide
      ? const EdgeInsets.symmetric(horizontal: 6, vertical: 3)
      : const EdgeInsets.symmetric(horizontal: 6, vertical: 7);

  /// The assignees' initial circles, a colour per member that stays put.
  static const List<Color> editAvatarColors = [
    Color(0xFF5C7CFA),
    Color(0xFFF08C00),
    Color(0xFF12B886),
    Color(0xFFE64980),
    Color(0xFF7950F2),
    Color(0xFF1098AD),
    Color(0xFFD9480F),
    Color(0xFF2F9E44),
  ];

  static Color editAvatarColor(String memberId) {
    var hash = 0;
    for (final unit in memberId.codeUnits) {
      hash = (hash * 31 + unit) & 0x7fffffff;
    }
    return editAvatarColors[hash % editAvatarColors.length];
  }
}
