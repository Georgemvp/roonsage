package com.roonsage.android

import java.util.Base64

/**
 * A file the page wants saved (CSV, calendar file, picture, bug report). A blob download does nothing in a
 * WebView, so the page hands the bytes to the bridge and the app opens the system "save as" screen.
 * Pure, unit-tested: the limits and the name cleaning live here.
 */
class SaveFileRequest private constructor(val name: String, val mime: String, val bytes: ByteArray) {
    companion object {
        const val MAX_BYTES = 8 * 1024 * 1024

        /** Null when the data is not valid base64 or is too large or empty. */
        fun of(name: String?, mime: String?, base64: String?): SaveFileRequest? {
            if (base64.isNullOrEmpty() || base64.length > MAX_BYTES * 4 / 3 + 8) return null
            val bytes = try {
                Base64.getDecoder().decode(base64)
            } catch (_: IllegalArgumentException) {
                return null
            }
            if (bytes.isEmpty() || bytes.size > MAX_BYTES) return null
            return SaveFileRequest(cleanName(name), cleanMime(mime), bytes)
        }

        /** No folders, no control characters, at most 100 characters; never empty. */
        fun cleanName(raw: String?): String {
            val base = raw.orEmpty().substringAfterLast('/').substringAfterLast('\\')
            val cleaned = base.filter { it >= ' ' && it != ':' && it != '*' && it != '?' && it != '"' && it != '<' && it != '>' && it != '|' }
                .trim().trimStart('.').take(100)
            return cleaned.ifEmpty { "roonsage-file" }
        }

        fun cleanMime(raw: String?): String {
            val text = raw.orEmpty().trim().lowercase()
            val ok = Regex("^[a-z0-9.+-]+/[a-z0-9.+-]+$").matches(text)
            return if (ok) text else "application/octet-stream"
        }
    }
}
