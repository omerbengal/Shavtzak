import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/debug/logger.dart';
import '../../../core/utils/attendance_rules.dart';
import '../../../core/utils/israel_calendar.dart';
import '../../../domain/entities/event.dart';
import '../../../domain/entities/event_attendance.dart';

/// Self check-in on a member's own event card ("השיבוצים שלי", 03/12/2026,
/// Omer msg 8581): a "סימון הגעה" button from the event's assembly up to its
/// estimated team end, a confirm (no undo), then a green "הגעת ב-HH:mm" line.
/// A manager's mark shows the same line. Outside the window, unmarked: nothing.
/// The rules are [selfCheckInState]; the server checks them again.
///
/// A permanent member also gets, on its right, a small square 👮🏻 "פקח"
/// button in the same window (Omer msg 8641, icon chosen msg 8645), also
/// after he marked himself: [onOpenChecker] opens the event's marking list.
class SelfCheckInBar extends StatefulWidget {
  const SelfCheckInBar({
    super.key,
    required this.event,
    required this.mark,
    required this.onMark,
    this.wallNow,
    this.onOpenChecker,
  });

  final Event event;

  /// The member's attendance document for [event], if any (live).
  final EventAttendance? mark;

  /// Sends the mark (`attendance.selfMark`); throws with the reason to show.
  final Future<void> Function() onMark;

  /// Opens the "פקח" dialog; null = not a permanent member, no square.
  final VoidCallback? onOpenChecker;

  /// The Israel wall clock now; tests inject it.
  final DateTime Function()? wallNow;

  @override
  State<SelfCheckInBar> createState() => _SelfCheckInBarState();
}

class _SelfCheckInBarState extends State<SelfCheckInBar> {
  Timer? _timer;
  bool _sending = false;

  /// Marked here and not yet back from the stream.
  DateTime? _sentAt;

  DateTime _now() => widget.wallNow?.call() ?? IsraelCalendar.wallClock(DateTime.now());

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(SelfCheckInBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.mark?.arrived == true) _sentAt = null;
    if (oldWidget.event != widget.event) _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  /// Rebuilds when the button should appear or go.
  void _schedule() {
    _timer?.cancel();
    final now = _now();
    final next = nextSelfCheckInChange(widget.event, now);
    if (next == null) return;
    _timer = Timer(next.difference(now) + const Duration(seconds: 1), () {
      if (!mounted) return;
      setState(() {});
      _schedule();
    });
  }

  Future<void> _confirmAndMark() async {
    Logger.action('open:selfCheckInConfirm', {'eventId': widget.event.id});
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          title: const Text('סימון הגעה'),
          content: Text(
              'לסמן שהגעת ל${widget.event.name}?\nאחרי הסימון אי אפשר לבטל.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('ביטול'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('הגעתי'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;
    Logger.action('tap:selfCheckIn', {'eventId': widget.event.id});
    setState(() => _sending = true);
    try {
      await widget.onMark();
      if (!mounted) return;
      setState(() {
        _sending = false;
        if (widget.mark?.arrived != true) _sentAt = _now();
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _sending = false);
      ScaffoldMessenger.of(context)
        ..clearSnackBars()
        ..showSnackBar(SnackBar(
          content: Directionality(
            textDirection: TextDirection.rtl,
            child: Text(_reason(error)),
          ),
          backgroundColor: Colors.red,
        ));
    }
  }

  static String _reason(Object error) {
    final text = '$error'.replaceFirst('DatabaseException: ', '');
    // A Hebrew reason from the server is shown as is; anything else is generic.
    return RegExp(r'[֐-׿]').hasMatch(text) && !text.contains('Failed backend')
        ? text
        : 'הסימון לא נשמר, נסו שוב';
  }

  static String _two(int value) => value.toString().padLeft(2, '0');

  String _arrivedText(DateTime? markedAtWall) {
    if (markedAtWall == null) return 'הגעת';
    final event = widget.event;
    final multiDay = DateTime(event.endDate.year, event.endDate.month, event.endDate.day)
        .isAfter(DateTime(event.startDate.year, event.startDate.month, event.startDate.day));
    return 'הגעת ב-${multiDay ? '${markedAtWall.day}.${markedAtWall.month} ' : ''}'
        '${_two(markedAtWall.hour)}:${_two(markedAtWall.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final checker = widget.onOpenChecker;
    final inWindow = checker != null &&
        selfCheckInState(widget.event, null, _now()) == SelfCheckInState.open;
    if (!inWindow) return _buildMain(context);
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          // First child = the right side in RTL ("מצד ימין", msg 8641).
          Tooltip(
            message: 'סימון נוכחות לצוות',
            child: Material(
              key: const ValueKey('attendanceCheckerButton'),
              color: Colors.blue.shade50,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
                side: BorderSide(color: Colors.blue.shade300),
              ),
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: () {
                  Logger.action('open:attendanceChecker', {'eventId': widget.event.id});
                  checker();
                },
                child: const SizedBox(
                  width: 46,
                  height: 46,
                  child: Center(
                    child: Text('👮🏻', style: TextStyle(fontSize: 24)),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: _buildMain(context, top: 0)),
        ],
      ),
    );
  }

  Widget _buildMain(BuildContext context, {double top = 10}) {
    final mark = widget.mark;
    final state = _sentAt != null
        ? SelfCheckInState.arrived
        : selfCheckInState(widget.event, mark, _now());
    switch (state) {
      case SelfCheckInState.hidden:
        return const SizedBox.shrink();
      case SelfCheckInState.arrived:
        final markedAt = mark?.arrived == true && mark?.markedAt != null
            ? IsraelCalendar.wallClock(mark!.markedAt!)
            : _sentAt;
        return Padding(
          padding: EdgeInsets.only(top: top),
          child: Container(
            key: const ValueKey('selfCheckInArrived'),
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              color: Colors.green.shade50,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.green.shade300),
            ),
            child: Row(
              children: [
                Icon(Icons.check_circle, color: Colors.green.shade700, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _arrivedText(markedAt),
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: Colors.green.shade800,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      case SelfCheckInState.open:
        return Padding(
          padding: EdgeInsets.only(top: top),
          child: SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              key: const ValueKey('selfCheckInButton'),
              onPressed: _sending ? null : _confirmAndMark,
              icon: _sending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.how_to_reg, size: 20),
              label: const Text(
                'סימון הגעה',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade700,
                foregroundColor: Colors.white,
                disabledBackgroundColor: Colors.green.shade300,
                disabledForegroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
          ),
        );
    }
  }
}
