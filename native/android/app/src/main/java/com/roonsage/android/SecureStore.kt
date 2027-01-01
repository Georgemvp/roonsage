package com.roonsage.android

import android.content.Context
import androidx.security.crypto.EncryptedSharedPreferences
import androidx.security.crypto.MasterKey

/** Hardware-backed Keystore preferences for tokens and server profiles. */
class SecureStore(context: Context) {
    private val prefs by lazy {
        val masterKey = MasterKey.Builder(context.applicationContext)
            .setKeyScheme(MasterKey.KeyScheme.AES256_GCM)
            .build()
        EncryptedSharedPreferences.create(
            context.applicationContext,
            "roonsage_secure_prefs",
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

    var deviceToken: String
        get() = prefs.getString(KEY_TOKEN, "").orEmpty()
        set(value) { prefs.edit().putString(KEY_TOKEN, value).apply() }

    companion object {
        private const val KEY_PRIMARY = "primary_origin"
        private const val KEY_FALLBACK = "fallback_origin"
        private const val KEY_TOKEN = "device_token"
    }
}
