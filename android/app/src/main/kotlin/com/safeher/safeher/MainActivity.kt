package com.safeher.safeher

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.content.Intent
import android.os.Build
import android.view.KeyEvent
import android.app.KeyguardManager
import android.content.Context
import android.view.WindowManager
import android.app.NotificationManager
import android.app.NotificationChannel
import android.app.Notification
import android.media.AudioAttributes
import android.media.RingtoneManager
import android.net.Uri
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings

class MainActivity : FlutterActivity() {
    companion object {
        const val EXTRA_SOS_TRIGGER = "safeher.SOS_TRIGGER"
        const val EXTRA_SOS_SOURCE = "safeher.SOS_SOURCE"
    }

    private var channel: MethodChannel? = null
    private var mode = "off"
    private var selected = "volumeUp"
    private var downAt = 0L
    private var lastUp = 0L
    private var resumed = false

    // A trigger that arrived (via the background service) before Flutter was
    // ready to receive it. Flutter drains this with `consumePendingTrigger`.
    private var pendingTrigger: String? = null

    // Dart wires its handler, then drains once; until then a trigger sent with
    // invokeMethod would be lost on a cold start, so it waits as pending.
    private var dartReady = false

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "safeher/media")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "start" -> {
                        val intent = Intent(this, SosMediaService::class.java).apply {
                            action = SosMediaService.ACTION_START
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    }
                    "stop" -> {
                        startService(
                            Intent(this, SosMediaService::class.java).apply {
                                action = SosMediaService.ACTION_STOP
                            },
                        )
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
        // Privacy: keeps chats, PIN and SOS screens out of screenshots, screen
        // recordings and the recent-apps preview.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "safeher/secure")
            .setMethodCallHandler { call, result ->
                if (call.method == "set") {
                    if (call.arguments == true) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                    }
                    result.success(null)
                } else {
                    result.notImplemented()
                }
            }
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "safeher/shortcut")
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "configure" -> {
                    val key = call.argument<String>("key")
                    val requestedMode = call.argument<String>("mode")
                    if (key !in listOf("volumeUp", "volumeDown") ||
                        requestedMode !in listOf("off", "test", "armed")
                    ) {
                        result.error("invalid", "Invalid shortcut", null)
                    } else {
                        selected = key!!
                        mode = requestedMode!!
                        downAt = 0L
                        lastUp = 0L
                        result.success(null)
                    }
                }
                "startBackgroundArm" -> {
                    // key may be null: volume off, power and/or shake on.
                    val key = call.argument<String>("key")
                    val presses = call.argument<Int>("presses") ?: 3
                    val windowMs = (call.argument<Int>("windowMs") ?: 2000).toLong()
                    val power = call.argument<Boolean>("power") ?: false
                    val shake = call.argument<Boolean>("shake") ?: false
                    if (key != null && key !in listOf("volumeUp", "volumeDown")) {
                        result.error("invalid", "Invalid key", null)
                    } else {
                        val intent = Intent(this, SosTriggerService::class.java).apply {
                            action = SosTriggerService.ACTION_ARM
                            putExtra(SosTriggerService.EXTRA_KEY, key)
                            putExtra(SosTriggerService.EXTRA_PRESSES, presses)
                            putExtra(SosTriggerService.EXTRA_WINDOW_MS, windowMs)
                            putExtra(SosTriggerService.EXTRA_POWER, power)
                            putExtra(SosTriggerService.EXTRA_SHAKE, shake)
                        }
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            startForegroundService(intent)
                        } else {
                            startService(intent)
                        }
                        result.success(null)
                    }
                }
                "stopBackgroundArm" -> {
                    val intent = Intent(this, SosTriggerService::class.java).apply {
                        action = SosTriggerService.ACTION_DISARM
                    }
                    startService(intent)
                    result.success(null)
                }
                "consumePendingTrigger" -> {
                    dartReady = true
                    val had = pendingTrigger
                    pendingTrigger = null
                    result.success(had)
                }
                // "Display over other apps": lets the background service open
                // SafeHer the moment a shortcut fires.
                "canDrawOverlays" -> result.success(
                    Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
                        Settings.canDrawOverlays(this),
                )
                "openOverlaySettings" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        startActivity(
                            Intent(
                                Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:$packageName"),
                            ),
                        )
                    }
                    result.success(null)
                }
                // Battery optimisation can stop the service on many phones.
                "isIgnoringBattery" -> {
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    result.success(
                        Build.VERSION.SDK_INT < Build.VERSION_CODES.M ||
                            pm.isIgnoringBatteryOptimizations(packageName),
                    )
                }
                "requestIgnoreBattery" -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        try {
                            startActivity(
                                Intent(
                                    Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS,
                                    Uri.parse("package:$packageName"),
                                ),
                            )
                        } catch (_: Exception) {
                            startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        ensureSosAlertChannel()
        showOverLockIfTriggered(intent)
    }

    /**
     * The channel incoming SOS pushes use. Without it Android puts them in a
     * default-importance channel: no heads-up, often no sound.
     */
    private fun ensureSosAlertChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (mgr.getNotificationChannel("sos_alerts") != null) return
        val channel = NotificationChannel(
            "sos_alerts",
            "SOS from buddies",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            description = "A buddy needs help. Loud, on the lock screen."
            enableVibration(true)
            vibrationPattern = longArrayOf(0, 600, 300, 600, 300, 600)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            setSound(
                RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM),
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build(),
            )
        }
        mgr.createNotificationChannel(channel)
    }

    /** An SOS shortcut fired on a locked phone: show SafeHer over the lock. */
    private fun showOverLockIfTriggered(intent: Intent?) {
        if (intent?.getBooleanExtra(EXTRA_SOS_TRIGGER, false) != true) return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
        } else {
            @Suppress("DEPRECATION")
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON,
            )
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        showOverLockIfTriggered(intent)
        handleTriggerIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        handleTriggerIntent(intent)
    }

    override fun onPause() {
        resumed = false
        downAt = 0L
        lastUp = 0L
        super.onPause()
    }

    private fun handleTriggerIntent(intent: Intent?) {
        if (intent?.getBooleanExtra(EXTRA_SOS_TRIGGER, false) != true) return
        val source = intent.getStringExtra(EXTRA_SOS_SOURCE) ?: "volume"
        // Consume so a configuration change or revisit does not refire it.
        intent.removeExtra(EXTRA_SOS_TRIGGER)
        intent.removeExtra(EXTRA_SOS_SOURCE)
        (getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager)
            .cancel(SosTriggerService.TRIGGER_NOTIFICATION_ID)
        val ch = channel
        if (ch != null && resumed && dartReady) {
            ch.invokeMethod("backgroundSos", source)
        } else {
            pendingTrigger = source
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val locked = (getSystemService(Context.KEYGUARD_SERVICE) as KeyguardManager).isKeyguardLocked
        val key = if (selected == "volumeUp") KeyEvent.KEYCODE_VOLUME_UP else KeyEvent.KEYCODE_VOLUME_DOWN
        if (mode == "off" || !resumed || !hasWindowFocus() || locked || event.keyCode != key) {
            lastUp = 0L
            return super.dispatchKeyEvent(event)
        }
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) downAt = event.eventTime
        if (event.action == KeyEvent.ACTION_UP) {
            if (downAt != 0L && event.eventTime - downAt < 400 && !event.isCanceled) {
                if (lastUp != 0L && event.eventTime - lastUp <= 600) {
                    lastUp = 0L
                    if (mode == "test") mode = "off"
                    channel?.invokeMethod("doublePress", selected)
                } else lastUp = event.eventTime
            } else lastUp = 0L
            downAt = 0L
        }
        return true
    }
}
