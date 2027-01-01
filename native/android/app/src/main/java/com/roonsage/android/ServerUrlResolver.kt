package com.roonsage.android

import java.net.URI

/**
 * Pure Kotlin URL rules for the app (unit-tested): how an address is cleaned up, which
 * addresses may use plain http, and whether two addresses are the same origin.
 */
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

    /**
     * The origin of any http(s) address in one fixed spelling (scheme, lower-case host, explicit port),
     * or null for anything else (about:, data:, javascript:, a missing host). Two addresses are the
     * same origin exactly when this gives the same text for both.
     */
    fun originOf(url: String?): String? {
        val raw = url?.trim().orEmpty()
        if (raw.isEmpty()) return null
        return try {
            val uri = URI(raw)
            val scheme = uri.scheme?.lowercase() ?: return null
            if (scheme != "http" && scheme != "https") return null
            val host = uri.host?.lowercase() ?: return null
            if (host.isEmpty()) return null
            val port = if (uri.port != -1) uri.port else if (scheme == "https") 443 else 80
            "$scheme://$host:$port"
        } catch (_: Exception) {
            null
        }
    }

    fun sameOrigin(a: String?, b: String?): Boolean {
        val first = originOf(a) ?: return false
        return first == originOf(b)
    }

    /** True for an http or https address, the only kinds the app ever hands to another app. */
    fun isWebUrl(url: String?): Boolean = originOf(url) != null

    /**
     * Hosts that may be reached over plain http: this device, the home network, Tailscale
     * (100.64.0.0/10 and `*.ts.net`) and `.local` names. Everything else needs https.
     */
    fun isPrivateOrTailnetHost(origin: String): Boolean {
        val host = try {
            URI(origin).host?.lowercase().orEmpty()
        } catch (_: Exception) {
            return false
        }
        if (host.isEmpty()) return false
        if (host == "localhost" || host.endsWith(".local") || host.endsWith(".ts.net")) return true
        val v4 = parseIPv4(host)
        if (v4 != null) return isPrivateIPv4(v4[0], v4[1])
        if (host.startsWith("[") && host.endsWith("]")) return isPrivateIPv6(host.substring(1, host.length - 1))
        return false
    }

    /** What the app enforces (the network security config cannot list IP ranges): https anywhere, http only on private hosts. */
    fun isAcceptableServer(origin: String?): Boolean {
        val norm = originOf(origin) ?: return false
        return norm.startsWith("https://") || isPrivateOrTailnetHost(norm)
    }

    /** True when a request would go over plain http to a host that is not private. */
    fun isBlockedCleartext(url: String?): Boolean {
        val norm = originOf(url) ?: return false
        return norm.startsWith("http://") && !isPrivateOrTailnetHost(norm)
    }

    /** `http://host:port` for a host and port found on the network; IPv6 gets brackets, a zone id (`%wlan0`) is dropped. */
    fun originFor(host: String, port: Int): String? {
        val bare = host.substringBefore('%').trim()
        if (bare.isEmpty()) return null
        val shown = if (bare.contains(':')) "[$bare]" else bare
        val realPort = if (port in 1..65535) port else 5767
        return normalizeOrigin("http://$shown:$realPort")
    }

    private fun parseIPv4(host: String): IntArray? {
        val parts = host.split('.')
        if (parts.size != 4) return null
        val out = IntArray(4)
        for ((i, p) in parts.withIndex()) {
            if (p.isEmpty() || p.length > 3 || !p.all { it in '0'..'9' }) return null
            val n = p.toInt()
            if (n > 255) return null
            out[i] = n
        }
        return out
    }

    private fun isPrivateIPv4(first: Int, second: Int): Boolean =
        first == 10 ||
            first == 127 ||
            (first == 192 && second == 168) ||
            (first == 172 && second in 16..31) ||
            (first == 169 && second == 254) ||
            (first == 100 && second in 64..127)

    private fun isPrivateIPv6(literal: String): Boolean {
        val s = literal.lowercase()
        if (s == "::1") return true
        val firstGroup = s.substringBefore(':')
        // fc00::/7 (includes Tailscale's fd7a:...) and fe80::/10
        return firstGroup.startsWith("fc") || firstGroup.startsWith("fd") ||
            firstGroup.startsWith("fe8") || firstGroup.startsWith("fe9") ||
            firstGroup.startsWith("fea") || firstGroup.startsWith("feb")
    }

    fun candidateOrigins(primary: String?, fallback: String?): List<String> {
        val list = mutableListOf<String>()
        normalizeOrigin(primary)?.let { list.add(it) }
        normalizeOrigin(fallback)?.let { if (!list.contains(it)) list.add(it) }
        return list
    }
}
