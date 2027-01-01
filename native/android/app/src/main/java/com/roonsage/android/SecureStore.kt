package com.roonsage.android

import android.content.Context
import android.content.SharedPreferences
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/**
 * Keystore-backed preferences for the device token and the server addresses.
 * Nothing in here is ever written to a log, and the backup rules leave this file out of backups.
 */
class SecureStore(context: Context) {
    private val appContext = context.applicationContext

    private val prefs: SharedPreferences by lazy { open() }

    private fun open(): SharedPreferences {
        return try {
            create()
        } catch (_: Exception) {
            // An unreadable file (the Keystore key is gone after a restore or a reset): start clean. The
            // worst case is that the person pairs this device again.
            appContext.deleteSharedPreferences(FILE)
            create()
        }
    }

    private fun create(): SharedPreferences {
        val masterKey = MasterKey.Builder(appContext)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        return EncryptedSharedPreferences.create(
            appContext,
            FILE,
            masterKey,
            EncryptedSharedPreferences.PrefKeyEncryptionScheme.AES256_SIV,
            EncryptedSharedPreferences.PrefValueEncryptionScheme.AES256_GCM
        )
    }

    var primaryOrigin: String
        get() = prefs.getString(KEY_PRIMARY, "").orEmpty()
        set(value) { prefs.edit().putString(KEY_PRIMARY, ServerUrlResolver.normalizeOrigin(value).orEmpty()).apply() }

    var fallbackOrigin: String
        get() = prefs.getString(KEY_FALLBACK, "").orEmpty()
        set(value) { prefs.edit().putString(KEY_FALLBACK, ServerUrlResolver.normalizeOrigin(value).orEmpty()).apply() }

    /** The address that answered last; the lock-screen and widget controls try it first. */
    var activeOrigin: String
        get() = prefs.getString(KEY_ACTIVE, "").orEmpty()
        set(value) { prefs.edit().putString(KEY_ACTIVE, ServerUrlResolver.normalizeOrigin(value).orEmpty()).apply() }

    var deviceToken: String
        get() = prefs.getString(KEY_TOKEN, "").orEmpty()
        set(value) { prefs.edit().putString(KEY_TOKEN, value.trim()).apply() }

    var askedNotificationPermission: Boolean
        get() = prefs.getBoolean(KEY_ASKED_NOTIFICATIONS, false)
        set(value) { prefs.edit().putBoolean(KEY_ASKED_NOTIFICATIONS, value).apply() }

    companion object {
        private const val FILE = "roonsage_secure_prefs"
        private const val KEY_PRIMARY = "primary_origin"
        private const val KEY_FALLBACK = "fallback_origin"
        private const val KEY_ACTIVE = "active_origin"
        private const val KEY_TOKEN = "device_token"
        private const val KEY_ASKED_NOTIFICATIONS = "asked_notifications"
    }
}
