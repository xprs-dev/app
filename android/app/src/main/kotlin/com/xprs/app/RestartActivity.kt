package com.xprs.app

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.os.Process
import android.util.Log

/**
 * Starts XPRS again from nothing: ends the app's process, then opens
 * [MainActivity].
 *
 * It runs in a process of its own (`android:process=":restart"` in the
 * manifest). An app cannot do this from inside: an Activity started by a
 * process on its way out may be put into that same process, and goes with it.
 * Used when the person changes profile (lib/profile/profile_restart.dart):
 * the core opens a profile's stores and its Reticulum identity once, when it
 * comes up, so the next profile needs a new process.
 */
class RestartActivity : Activity() {
    companion object {
        private const val TAG = "RestartActivity"
        private const val EXTRA_PID = "pid"

        /** Ends this process and opens the app again. */
        fun restart(context: Context) {
            // Stopped first: a START_STICKY service still running when its
            // process dies is brought back by Android, beside the new one.
            context.stopService(Intent(context, BgService::class.java))
            context.startActivity(
                Intent(context, RestartActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    .putExtra(EXTRA_PID, Process.myPid()),
            )
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val pid = intent.getIntExtra(EXTRA_PID, -1)
        Log.i(TAG, "restarting, old process $pid")
        // Not our own: launched without a pid it would end itself here.
        if (pid > 0 && pid != Process.myPid()) Process.killProcess(pid)
        startActivity(
            Intent(this, MainActivity::class.java)
                .setAction(Intent.ACTION_MAIN)
                .addCategory(Intent.CATEGORY_LAUNCHER)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK),
        )
        finish()
        Runtime.getRuntime().exit(0)
    }
}
