import 'dart:async';

import 'package:flutter/material.dart';

import 'l10n.dart';
import 'package:url_launcher/url_launcher.dart';

import 'call_controller.dart';
import 'chat_screen.dart';
import 'medical_info.dart';
import 'social_controller.dart';
import 'theme/tokens.dart';
import 'ui/design.dart';

/// What a buddy sees when someone they protect sends an SOS: who, how long
/// ago, where they last were, and a one-tap way to call the emergency number.
/// SafeHer never dials for you; the call button only opens the dialer.
class IncomingSosScreen extends StatefulWidget {
  const IncomingSosScreen({
    super.key,
    required this.social,
    required this.eventId,
    this.calls,
  });

  final SocialController social;
  final String eventId;

  /// Opens the sender's live camera and microphone, when they are sharing.
  final CallController? calls;

  @override
  State<IncomingSosScreen> createState() => _IncomingSosScreenState();
}

class _IncomingSosScreenState extends State<IncomingSosScreen>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ping = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  )..repeat();
  Timer? _tick;
  bool _autoSeen = false;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(
      const Duration(seconds: 1),
      (_) => mounted ? setState(() {}) : null,
    );
  }

  @override
  void dispose() {
    _ping.dispose();
    _tick?.cancel();
    super.dispose();
  }

  String _ago(DateTime since) {
    final d = DateTime.now().difference(since);
    if (d.inSeconds < 60) return '${d.inSeconds < 0 ? 0 : d.inSeconds}s ago';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    return '${d.inHours} h ago';
  }

  Future<void> _call() async {
    final ok = await launchUrl(Uri(scheme: 'tel', path: '15'));
    if (!ok && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(tr('Could not open the phone dialer.'))),
      );
    }
  }

  /// Opens the sender's live camera, and says so when it cannot be reached
  /// instead of leaving the button looking broken.
  Future<void> _watch(String streamId) async {
    await widget.calls!.watchSos(streamId);
    final problem = widget.calls!.error;
    if (problem != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(problem)));
    }
  }

  Future<void> _openMap(double lat, double lng) => launchUrl(
    Uri.parse('https://www.google.com/maps/search/?api=1&query=$lat,$lng'),
    mode: LaunchMode.externalApplication,
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.social,
    builder: (context, _) {
      final event = widget.social.visibleEvents
          .where((e) => e.id == widget.eventId)
          .firstOrNull;
      final theme = Theme.of(context);
      if (event == null) {
        return Scaffold(
          backgroundColor: Colors.transparent,
          body: Center(
            child: Text(tr('This alert is no longer available.'),
                style: theme.textTheme.bodyLarge),
          ),
        );
      }
      final sender = widget.social.person(event.senderId);
      final active = event.status == LocalSosStatus.active;
      // Opening the alert (from the notification or the app) tells the
      // sender at once that it was seen. The event may only arrive after the
      // screen opened, so this runs on the first build that has it.
      if (active && !_autoSeen) {
        _autoSeen = true;
        final id = event.id;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => widget.social.respondToSos(id, 'seen'),
        );
      }
      final hasPoint = event.lastLat != null && event.lastLng != null;
      // No location update for 10 minutes: the phone may be off, out of
      // battery or out of signal. The SOS stays open; only the sender ends it.
      final lastHeard = event.lastLocationAt ?? event.createdAt;
      final signalLost =
          active &&
          DateTime.now().difference(lastHeard) > const Duration(minutes: 10);
      return Scaffold(
        backgroundColor: Colors.transparent,
        body: HeaderPage(
          headerHeight: 330,
          overlap: 30,
          bottomPadding: 40,
          animate: false,
          header: Column(
            children: [
              Row(
                children: [
                  HeaderBack(onTap: () => Navigator.of(context).maybePop()),
                  const Spacer(),
                  _StatusPill(active: active),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: 118,
                height: 118,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    if (active)
                      AnimatedBuilder(
                        animation: _ping,
                        builder: (context, _) => Container(
                          width: 72 + 46 * _ping.value,
                          height: 72 + 46 * _ping.value,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: AppColors.primary.withValues(
                              alpha: 0.28 * (1 - _ping.value),
                            ),
                          ),
                        ),
                      ),
                    AvatarDot(name: sender.name, size: 72),
                  ],
                ),
              ),
              const SizedBox(height: 2),
              Text(
                active
                    ? '${sender.name} ${tr('needs help')}'
                    : '${sender.name} ${tr('ended the SOS')}',
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Started ${_ago(event.createdAt)}',
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
          children: [
            if (signalLost) ...[
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(18),
                  color: AppColors.primary.withValues(alpha: 0.12),
                  border: Border.all(color: AppColors.primary),
                ),
                child: Row(
                  children: [
                    const Icon(Icons.signal_cellular_connected_no_internet_0_bar),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        '${tr('Connection lost')} · ${tr('last update')} ${_ago(lastHeard)}. '
                        '${tr('Call them or the police now.')}',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
            ],
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(18),
                color: AppColors.surface,
                border: Border.all(color: AppColors.border),
              ),
              child: Row(
                children: [
                  const IconChip(Icons.location_on_outlined),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          active ? tr('Last known location') : tr('Ended here'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontSize: 15,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          hasPoint
                              ? '${event.lastLat!.toStringAsFixed(5)}, ${event.lastLng!.toStringAsFixed(5)}'
                              : tr('Location unavailable. Waiting for a connection.'),
                          style: theme.textTheme.bodySmall,
                        ),
                      ],
                    ),
                  ),
                  if (hasPoint)
                    PillButton(
                      label: tr('Map'),
                      onTap: () => _openMap(event.lastLat!, event.lastLng!),
                    ),
                ],
              ),
            ),
            if (widget.social.alertMedical[event.id] != null) ...[
              const SizedBox(height: 12),
              MedicalInfoCard(text: widget.social.alertMedical[event.id]!),
            ],
            const SizedBox(height: 16),
            if (active) ...[
              _Answer(
                response: widget.social.myResponses[event.id],
                name: sender.name,
                onAnswer: (r) => widget.social.respondToSos(event.id, r),
              ),
              const SizedBox(height: 10),
            ],
            if (active && widget.calls != null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: BerryButton(
                  label: tr('Watch live camera'),
                  icon: Icons.videocam_rounded,
                  // On this side the event id is already the sender's event
                  // plus this account, which is exactly the live stream's id.
                  onTap: () => _watch(event.id),
                ),
              ),
            BerryButton(label: tr('Call 15'), onTap: _call),
            const SizedBox(height: 10),
            OutlinedPill(
              label: 'Message ${sender.name}',
              onTap: () => Navigator.of(context).push(
                SafeRoute<void>(
                  builder: (_) =>
                      ChatScreen(social: widget.social, friendId: sender.id),
                ),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              tr('SafeHer only opens your phone dialer. You choose whether to call.'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      );
    },
  );
}

/// Lets the sender know someone saw the alert, or is on the way.
class _Answer extends StatelessWidget {
  const _Answer({
    required this.response,
    required this.name,
    required this.onAnswer,
  });
  final String? response;
  final String name;
  final ValueChanged<String> onAnswer;

  @override
  Widget build(BuildContext context) {
    if (response == 'coming') {
      return Text(
        '$name can see you are on your way.',
        textAlign: TextAlign.center,
        style: Theme.of(context).textTheme.bodyMedium,
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BerryButton(
          label: tr("I'm on my way"),
          icon: Icons.directions_run_rounded,
          onTap: () => onAnswer('coming'),
        ),
        const SizedBox(height: 10),
        if (response == null)
          OutlinedPill(label: tr('I have seen this'), onTap: () => onAnswer('seen'))
        else
          Text(
            '$name can see you have seen this.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodySmall,
          ),
      ],
    );
  }
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.active});
  final bool active;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(99),
      color: active
          ? AppColors.primary
          : (AppColors.light ? Colors.white : AppColors.surface),
    ),
    child: Text(
      active ? tr('LIVE') : tr('ENDED'),
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w800,
        letterSpacing: 1,
        color: active ? Colors.white : AppColors.textMuted,
      ),
    ),
  );
}
