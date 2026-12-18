import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme/tokens.dart';
import 'ui/design.dart';

class SosShortcut extends ChangeNotifier {
  SosShortcut({
    required this.onSos,
    required this.selectedKey,
    this.backgroundPresses = 3,
    this.backgroundWindowMs = 2000,
  }) {
    if (supported) {
      _channel.setMethodCallHandler(_receive);
      // A trigger may have arrived via the background service while the app
      // was killed; drain it once the handler is wired.
      _drainPendingTrigger();
    }
  }
  /// Called with where the trigger came from: 'volume', 'power', 'shake',
  /// 'launcher' (the "SafeHer SOS" app entry) or 'inApp' (volume test path).
  final void Function(String source) onSos;
  final _channel = const MethodChannel('safeher/shortcut');
  bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  String selectedKey;

  /// How many rapid presses of [selectedKey] fire the background trigger.
  /// A double press is easy to hit by accident while changing volume, so the
  /// background pattern needs more presses than the in-app test.
  final int backgroundPresses;
  final int backgroundWindowMs;

  bool testing = false;
  bool tested = false;
  bool enabled = false;
  String? error;
  bool _disposed = false;

  Future<void> _receive(MethodCall call) async {
    // Fired by the foreground-service detector while the app is backgrounded
    // or the phone is locked. The app decides start-vs-cancel from SOS state,
    // so the hidden cancel gesture is never surfaced here.
    if (call.method == 'backgroundSos') {
      // The service is only armed for triggers the user switched on.
      onSos(call.arguments is String ? call.arguments as String : 'volume');
      return;
    }
    if (call.method != 'doublePress' || call.arguments != selectedKey) return;
    if (testing) {
      testing = false;
      tested = true;
      await _configure('off');
      if (!_disposed) notifyListeners();
    } else if (enabled) {
      onSos('volume');
    }
  }

  Future<void> _drainPendingTrigger() async {
    try {
      final had = await _channel.invokeMethod<Object?>('consumePendingTrigger');
      if (had is String && !_disposed) onSos(had);
    } catch (_) {
      // Older builds without the method: ignore.
    }
  }

  /// Power-button (3 presses) and shake triggers, kept by the background
  /// service alongside the volume key.
  bool powerEnabled = false;
  bool shakeEnabled = false;

  Future<void> setTriggers({required bool power, required bool shake}) async {
    if (power == powerEnabled && shake == shakeEnabled) return;
    powerEnabled = power;
    shakeEnabled = shake;
    await _armBackground(enabled);
  }

  /// Sign out: nothing may start an SOS for an account that is gone.
  Future<void> disarmAll() async {
    enabled = false;
    powerEnabled = false;
    shakeEnabled = false;
    await _configure('off');
    await _armBackground(false);
  }

  /// "Display over other apps", which lets a shortcut open SafeHer at once.
  Future<bool> canDrawOverlays() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('canDrawOverlays') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> openOverlaySettings() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('openOverlaySettings');
    } catch (_) {}
  }

  Future<bool> isIgnoringBattery() async {
    if (!supported) return true;
    try {
      return await _channel.invokeMethod<bool>('isIgnoringBattery') ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestIgnoreBattery() async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('requestIgnoreBattery');
    } catch (_) {}
  }

  Future<void> _armBackground(bool volumeOn) async {
    if (!supported) return;
    final any = volumeOn || powerEnabled || shakeEnabled;
    try {
      if (any) {
        await _channel.invokeMethod('startBackgroundArm', {
          'key': volumeOn ? selectedKey : null,
          'presses': backgroundPresses,
          'windowMs': backgroundWindowMs,
          'power': powerEnabled,
          'shake': shakeEnabled,
        });
      } else {
        await _channel.invokeMethod('stopBackgroundArm');
      }
    } catch (_) {
      // Surface through `error`; foreground detection still works.
      error = 'Background SOS service could not start on this device.';
    }
  }

  Future<void> _configure(String mode) async {
    if (!supported) return;
    try {
      await _channel.invokeMethod('configure', {
        'key': selectedKey,
        'mode': mode,
      });
      error = null;
    } catch (_) {
      enabled = false;
      testing = false;
      tested = false;
      error = 'Shortcut could not be configured on this device.';
    }
  }

  Future<void> select(String key) async {
    enabled = false;
    testing = false;
    tested = false;
    selectedKey = key;
    await _configure('off');
    await _armBackground(false);
    if (!_disposed) notifyListeners();
  }

  Future<void> test() async {
    enabled = false;
    tested = false;
    testing = true;
    await _configure('test');
    if (!_disposed) notifyListeners();
  }

  Future<void> enable(bool value) async {
    enabled = supported && tested && value;
    testing = false;
    await _configure(enabled ? 'armed' : 'off');
    // Mirror the state into the background service so the shortcut also works
    // while SafeHer is backgrounded or the phone is locked.
    await _armBackground(enabled);
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    if (supported) {
      // The background service is deliberately left running: closing the
      // screen (back button, swipe away) must not switch off the shortcuts.
      _channel.setMethodCallHandler(null);
      _configure('off');
    }
    super.dispose();
  }
}

class ShortcutSettings extends StatelessWidget {
  const ShortcutSettings({
    super.key,
    required this.shortcut,
    required this.onSelect,
  });
  final SosShortcut shortcut;
  final ValueChanged<String> onSelect;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: shortcut,
    builder: (context, _) {
      final theme = Theme.of(context);
      final keyName = shortcut.selectedKey == 'volumeUp'
          ? 'Volume Up'
          : 'Volume Down';
      return Container(
        margin: const EdgeInsets.only(bottom: 10),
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
                const IconChip(Icons.smartphone_rounded),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Volume key shortcut',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Double press $keyName to start an SOS',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                if (shortcut.supported)
                  SoftSwitch(
                    value: shortcut.enabled,
                    label: 'Enable shortcut',
                    onChanged: shortcut.tested ? shortcut.enable : null,
                  ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                for (final entry in const {
                  'volumeUp': 'Volume Up',
                  'volumeDown': 'Volume Down',
                }.entries) ...[
                  PillButton(
                    label: entry.value,
                    filled: shortcut.selectedKey == entry.key,
                    tone: shortcut.selectedKey == entry.key
                        ? null
                        : (AppColors.tint, AppColors.textMuted),
                    onTap: () {
                      shortcut.select(entry.key);
                      onSelect(entry.key);
                    },
                  ),
                  const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 12),
            Text(
              'When enabled, a background service also watches for ${shortcut.backgroundPresses} quick presses so SOS can start while the phone is locked. The same presses quietly stop an active SOS.',
              style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
            ),
            if (!shortcut.supported)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  'Save your preference here. Test and enable it in the Android app.',
                  style: theme.textTheme.bodySmall,
                ),
              ),
            if (shortcut.supported) ...[
              const SizedBox(height: 10),
              Text(
                shortcut.testing
                    ? 'Press the selected volume button twice quickly. This test will not send SOS.'
                    : shortcut.tested
                    ? 'Button test passed while the app is open.'
                    : 'Test the button before enabling. Repeat after restarting the app.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerLeft,
                child: PillButton(
                  label: shortcut.testing ? 'Cancel test' : 'Test shortcut',
                  onTap: shortcut.testing
                      ? () => shortcut.enable(false)
                      : shortcut.test,
                ),
              ),
            ],
            if (shortcut.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  shortcut.error!,
                  style: TextStyle(color: AppColors.danger),
                ),
              ),
          ],
        ),
      );
    },
  );
}
