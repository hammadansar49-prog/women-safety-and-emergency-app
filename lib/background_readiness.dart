import 'package:flutter/material.dart';

import 'l10n.dart';
import 'sos_shortcut.dart';
import 'theme/tokens.dart';
import 'ui/design.dart';

/// The two phone settings that decide whether a shortcut can open SafeHer
/// instantly from the background: "display over other apps" and not being
/// battery-restricted. Shown in SOS settings with a button for each.
class BackgroundReadiness extends StatefulWidget {
  const BackgroundReadiness({super.key, required this.shortcut});
  final SosShortcut shortcut;

  @override
  State<BackgroundReadiness> createState() => _BackgroundReadinessState();
}

class _BackgroundReadinessState extends State<BackgroundReadiness>
    with WidgetsBindingObserver {
  bool? _overlay;
  bool? _battery;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Coming back from the phone's settings screen: read the new state.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final overlay = await widget.shortcut.canDrawOverlays();
    final battery = await widget.shortcut.isIgnoringBattery();
    if (mounted) {
      setState(() {
        _overlay = overlay;
        _battery = battery;
      });
    }
  }

  Widget _row({
    required IconData icon,
    required String title,
    required String detail,
    required bool? ok,
    required VoidCallback onFix,
  }) => RowCard(
    leading: IconChip(icon),
    title: title,
    detail: ok == true ? tr('Ready') : detail,
    trailing: ok == true
        ? Icon(Icons.check_circle_rounded, color: AppColors.success)
        : PillButton(label: tr('Allow'), filled: true, onTap: onFix),
  );

  @override
  Widget build(BuildContext context) {
    if (!widget.shortcut.supported) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _row(
          icon: Icons.open_in_new_rounded,
          title: tr('Open SafeHer instantly'),
          detail: tr(
            'Allow "display over other apps" so a shortcut opens SafeHer at once, even from the lock screen.',
          ),
          ok: _overlay,
          onFix: widget.shortcut.openOverlaySettings,
        ),
        _row(
          icon: Icons.battery_charging_full_rounded,
          title: tr('Keep SOS ready'),
          detail: tr(
            'Turn off battery restriction so the phone never stops the SOS shortcuts.',
          ),
          ok: _battery,
          onFix: widget.shortcut.requestIgnoreBattery,
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            tr(
              'Tip: on phones that let a button open an app (for example Samsung: Settings › Advanced features › Side button › Double press › Open app), choose "SafeHer SOS" to start an SOS with that button.',
            ),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ),
      ],
    );
  }
}

/// Placeholder for the AI safety assistant, which is not ready yet.
class AiComingSoonCard extends StatelessWidget {
  const AiComingSoonCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(18),
        color: AppColors.surface,
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: [
          const IconChip(Icons.auto_awesome_rounded),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr('SafeHer AI assistant'),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  tr('Smart help in an emergency.'),
                  style: theme.textTheme.bodySmall?.copyWith(fontSize: 12),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(99),
              color: AppColors.tint,
            ),
            child: Text(
              tr('Coming soon'),
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w800,
                color: AppColors.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
