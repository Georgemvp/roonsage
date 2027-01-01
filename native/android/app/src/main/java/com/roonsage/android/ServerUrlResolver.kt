package com.roonsage.android

import java.net.URI

/** Pure Kotlin URL normalizer and LAN/Tailscale fallback helper (unit-tested). */
object ServerUrlResolver {
    fun normalizeOrigin(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty()) return null
        val withScheme = if (trimmed.startsWith("http://", ignoreCase = true) ||
            trimmed.startsWith("https://", ignoreCase = true)
        ) {
            trimmed
        } else {
            "http://$trimmed"
        }
        return try {
            val uri = URI(withScheme)
            val scheme = uri.scheme?.lowercase() ?: return null
            if (scheme != "http" && scheme != "https") return null
            val host = uri.host ?: return null
            if (host.isEmpty()) return null
            val portPart = if (uri.port != -1) ":${uri.port}" else ""
            "$scheme://$host$portPart"
        } catch (_: Exception) {
            null
        }
    }

    fun isPrivateOrTailnetHost(origin: String): Boolean {
        return try {
            val host = URI(origin).host?.lowercase().orEmpty()
            host == "localhost" ||
                host.endsWith(".local") ||
                host.endsWith(".ts.net") ||
                host.startsWith("10.") ||
                host.startsWith("192.168.") ||
                host.startsWith("127.") ||
                isRange172Private(host) ||
                isTailscaleCgnat(host)
        } catch (_: Exception) {
            false
        }
    }

    private fun isRange172Private(host: String): Boolean {
        val parts = host.split('.')
        if (parts.size != 4) return false
        val first = parts[0].toIntOrNull() ?: return false
        val second = parts[1].toIntOrNull() ?: return false
        return first == 172 && second in 16..31
    }

    private fun isTailscaleCgnat(host: String): Boolean {
        val parts = host.split('.')
        if (parts.size != 4) return false
        val first = parts[0].toIntOrNull() ?: return false
        val second = parts[1].toIntOrNull() ?: return false
        return first == 100 && second in 64..127
    }

    fun candidateOrigins(primary: String?, fallback: String?): List<String> {
        val list = mutableListOf<String>()
        normalizeOrigin(primary)?.let { list.add(it) }
        normalizeOrigin(fallback)?.let { if (!list.contains(it)) list.add(it) }
        return list
    }
}
