import 'dart:async';

import 'package:flutter/material.dart';

import 'l10n.dart';

import 'social_controller.dart';
import 'theme/tokens.dart';
import 'ui/design.dart';

/// Safe-walk check-in: "SOS my buddies unless I confirm I'm safe within N
/// minutes". The timer itself lives in the app shell so it keeps running on
/// every tab; this card only sets and clears it.
class CheckInCard extends StatefulWidget {
  const CheckInCard({super.key, required this.social});
  final SocialController social;

  @override
  State<CheckInCard> createState() => _CheckInCardState();
}

class _CheckInCardState extends State<CheckInCard> {
  SocialController get social => widget.social;
  Timer? _tick;

  /// Redraws "N min left" while a check-in runs; the controller only
  /// notifies on changes, so the text would otherwise freeze.
  void _syncTick() {
    final running = social.checkInDue != null;
    if (running && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) setState(() {});
      });
    } else if (!running && _tick != null) {
      _tick!.cancel();
      _tick = null;
    }
  }

  @override
  void initState() {
    super.initState();
    social.addListener(_syncTick);
    _syncTick();
  }

  @override
  void dispose() {
    social.removeListener(_syncTick);
    _tick?.cancel();
    super.dispose();
  }

  static const _options = {15: '15 min', 30: '30 min', 60: '1 hour'};

  String _left(DateTime due) {
    final d = due.difference(DateTime.now());
    if (d.isNegative) return 'due now';
    if (d.inMinutes < 1) return 'under a minute left';
    return '${d.inMinutes} min left';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: social,
    builder: (context, _) {
      final theme = Theme.of(context);
      final due = social.checkInDue;
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(18),
          color: AppColors.surface,
          border: Border.all(color: AppColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const IconChip(Icons.timer_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        tr('Safe-walk check-in'),
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        due == null
                            ? tr('SOS starts if you do not check in on time.')
                            : '${tr('Check in by')} ${TimeOfDay.fromDateTime(due.toLocal()).format(context)} · ${_left(due)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            if (due == null)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final e in _options.entries)
                    PillButton(
                      label: tr(e.value),
                      tone: (AppColors.tint, AppColors.textMuted),
                      onTap: () => social.setCheckIn(Duration(minutes: e.key)),
                    ),
                ],
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  PillButton(
                    label: tr("I'm safe"),
                    filled: true,
                    onTap: () => social.setCheckIn(null),
                  ),
                  PillButton(
                    label: tr('+15 min'),
                    tone: (AppColors.tint, AppColors.textMuted),
                    onTap: () => social.setCheckIn(
                      due.difference(DateTime.now()) +
                          const Duration(minutes: 15),
                    ),
                  ),
                ],
              ),
          ],
        ),
      );
    },
  );
}
