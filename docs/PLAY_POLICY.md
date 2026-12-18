# Google Play policy notes

SafeHer asks for a few permissions that Play reviews by hand. Each is used
only for the SOS path, and each must be declared in the Play Console
(App content → Sensitive permissions) before a release is accepted.

| Permission | Why SafeHer needs it | Play Console declaration |
|---|---|---|
| `FOREGROUND_SERVICE_SPECIAL_USE` | Keeps the power-button / shake / volume SOS triggers armed while the app is closed. | Foreground service type "specialUse": explain *"personal-safety SOS trigger that must react to a button press while the screen is off"* and attach a short video of a power-button SOS. |
| `USE_FULL_SCREEN_INTENT` | Opens the SOS screen over the lock screen when a trigger fires or a buddy's SOS arrives. | On Android 14+ Play grants this only to calling and alarm apps. Choose "Other" and describe it as an emergency alert. If Play denies it, Android shows a heads-up notification instead; nothing breaks. |
| `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` | Stops the phone from killing the SOS trigger service. Requested only from the Settings → Background readiness card, never at start-up. | Acceptable-use case: "the core function is safety alerts that must arrive in real time". If rejected, remove the permission: the card already falls back to opening the system battery settings page. |
| `SYSTEM_ALERT_WINDOW` | Lets a trigger start the SOS screen from the background. | Not declared, but it is user-granted from Settings. Without it a full-screen notification is used. |
| `ACCESS_BACKGROUND_LOCATION` (not requested) | Live location runs inside the foreground service, so background location is not needed. | — |

Also required:

- **Data safety form**: location (shared only with approved buddies during
  an SOS or trip), contacts are not read, medical notes (optional, sent
  only inside an SOS), chat content (end-to-end encrypted).
- **Privacy policy URL** stating the above.
- The app never places a call or SMS by itself; it only opens the dialer or
  SMS app, so no `CALL_PHONE` / `SEND_SMS` permission is used.
