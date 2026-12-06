import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/debug/logger.dart';
import '../../core/utils/one_time_contact.dart';

/// A call target is a small tap target, so a tap first names who is about to
/// be called ("להתקשר ל…?", as the "מי איתי" popup has done since it got its
/// call rows); the call itself is one big button. Several targets (a member
/// whose assignments carry different one-time contacts) = a list to pick
/// from, where the pick is the confirm.
Future<void> confirmAndCall(
  BuildContext context,
  List<CallTarget> targets, {
  String? logId,
}) async {
  if (targets.isEmpty) return;
  final CallTarget? chosen;
  if (targets.length == 1) {
    final target = targets.single;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('confirm-call'),
          title: Text('להתקשר ל${target.name}?'),
          content: Directionality(
            textDirection: TextDirection.ltr,
            child: Text(target.phone, style: const TextStyle(fontSize: 18)),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('ביטול'),
            ),
            FilledButton.icon(
              key: const Key('confirm-call-button'),
              onPressed: () => Navigator.of(context).pop(true),
              icon: const Icon(Icons.phone),
              label: const Text('התקשר'),
            ),
          ],
        ),
      ),
    );
    chosen = ok == true ? target : null;
  } else {
    chosen = await showDialog<CallTarget>(
      context: context,
      builder: (context) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          key: const Key('choose-call'),
          title: const Text('למי להתקשר?'),
          contentPadding: const EdgeInsets.symmetric(vertical: 8),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final target in targets)
                ListTile(
                  key: Key('call-target-${target.phone}'),
                  leading: Icon(Icons.phone, color: Colors.blue.shade700),
                  title: Text(target.name),
                  subtitle: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: Text(
                      target.phone,
                      textDirection: TextDirection.ltr,
                    ),
                  ),
                  onTap: () => Navigator.of(context).pop(target),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('ביטול'),
            ),
          ],
        ),
      ),
    );
  }
  if (chosen == null) return;
  Logger.action('tap:callPhone', {
    if (logId != null) 'memberId': logId,
    'oneTime': chosen.oneTime,
  });
  final uri = Uri(scheme: 'tel', path: chosen.phone);
  if (await canLaunchUrl(uri)) {
    await launchUrl(uri);
  }
}
