class EventAssignmentsShareData {
  final String eventName;
  final String dateLine;

  /// `התייצבות - 17:00`, '' without an assembly time.
  final String assemblyLine;

  /// The other times: audience, show start, show end, team end.
  final String timeLine;
  final String participantsLine;
  final String locationLine;
  final String eventNoteLine;

  /// `באירוע זה יש: …` (see eventItemsSentence), null when the event has none.
  final String? itemsLine;

  /// `תפקידים חסרים: 1 נהג | 3 צלם`, null when every quota is filled.
  final String? missingRolesLine;
  final List<EventAssignmentsShareSection> sections;

  const EventAssignmentsShareData({
    required this.eventName,
    required this.dateLine,
    this.assemblyLine = '',
    required this.timeLine,
    this.participantsLine = '',
    required this.locationLine,
    this.eventNoteLine = '',
    this.itemsLine,
    this.missingRolesLine,
    required this.sections,
  });

  /// The text that goes with the shared picture (WhatsApp message text):
  /// the event's name, then its day(s) and date(s) in Hebrew, e.g.
  /// `שיבוצים לטקס פתיחה` + newline + `יום שני 4 במאי` (a multi-day event:
  /// `יום חמישי 7 במאי - יום שבת 9 במאי`). No date line = the name only.
  String get shareText {
    final title = 'שיבוצים ל$eventName';
    final date = dateLine.trim();
    return date.isEmpty ? title : '$title\n$date';
  }

  /// The lines under the event's name:
  /// 1. day and date | assembly | location
  /// 2. audience | show start | show end | team end
  /// 3. participants
  /// Empty parts and lines are left out.
  List<String> get detailLines => [
        for (final line in [
          [dateLine, assemblyLine, locationLine]
              .where((part) => part.trim().isNotEmpty)
              .join(' | '),
          timeLine,
          participantsLine,
        ])
          if (line.trim().isNotEmpty) line,
      ];
}

class EventAssignmentsShareSection {
  final String title;
  final List<EventAssignmentsShareRow> rows;
  final List<EventAssignmentsShareSection> children;

  /// A label group's own colour (`AssignmentLabel.color`, "#RRGGBB"); null
  /// for role sections and for "ללא לייבל".
  final String? colorHex;

  const EventAssignmentsShareSection({
    required this.title,
    this.rows = const [],
    this.children = const [],
    this.colorHex,
  });

  bool get hasChildren => children.isNotEmpty;
}

class EventAssignmentsShareRow {
  final String memberName;

  /// The member's note (custom hours and/or the assignment note), shown
  /// right under the name.
  final String? noteText;

  /// Who this row is, and the number to call them on (the assignment's
  /// one-time phone, else their own, `assignmentCallTarget`). Only the
  /// "מי איתי" view calls.
  final String? memberId;
  final String? phoneNumber;

  /// The assignment this row stands for: a "שיבוץ מרובה" member's
  /// attendance is marked per assignment (see `isRowArrived`).
  final String? assignmentId;

  /// The name the call confirm shows when [phoneNumber] is the assignment's
  /// one-time phone and it has a one-time name; null = [memberName].
  final String? callName;

  /// The assignment's one-time contact's name (06/12/2026), shown under the
  /// member's name in every place the picture is drawn, the PNG included.
  /// Its number is never written: on screen the row's call icon calls it.
  final String? contactName;

  const EventAssignmentsShareRow({
    required this.memberName,
    this.noteText,
    this.memberId,
    this.phoneNumber,
    this.assignmentId,
    this.callName,
    this.contactName,
  });
}

enum EventAssignmentsGroupingMode {
  role,
  label,
}
