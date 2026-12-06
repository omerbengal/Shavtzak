import 'package:flutter/material.dart';

/// The assignment's one-time contact ("איש קשר חד-פעמי לשיבוץ: name · phone",
/// see `oneTimeContactText`), the teal card the assignments screen has shown
/// for the one-time phone; the same card wherever an assignment is listed.
class OneTimeContactCard extends StatelessWidget {
  const OneTimeContactCard({super.key, required this.text, this.fontSize = 11});

  final String text;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: Colors.teal.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.teal.shade200),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.phone_android,
            size: fontSize + 3,
            color: Colors.teal.shade700,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: 'איש קשר חד-פעמי לשיבוץ: ',
                    style: TextStyle(
                      fontSize: fontSize,
                      fontWeight: FontWeight.w600,
                      color: Colors.teal.shade800,
                    ),
                  ),
                  TextSpan(
                    text: text,
                    style: TextStyle(
                      fontSize: fontSize,
                      color: Colors.teal.shade900,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
