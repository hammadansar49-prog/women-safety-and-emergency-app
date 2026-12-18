package com.safeher.safeher

import android.app.Activity
import android.content.Intent
import android.os.Bundle

/**
 * A second launcher entry, "SafeHer SOS". Opening it starts the SOS (with the
 * usual countdown). Phones that let a button open an app — for example
 * Samsung's side key "double press → open app" — can point that at this
 * entry, so the button starts an SOS instead of the camera.
 */
class SosLaunchActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        startActivity(
            Intent(this, MainActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                putExtra(MainActivity.EXTRA_SOS_TRIGGER, true)
                putExtra(MainActivity.EXTRA_SOS_SOURCE, "launcher")
            },
        )
        finish()
    }
}
