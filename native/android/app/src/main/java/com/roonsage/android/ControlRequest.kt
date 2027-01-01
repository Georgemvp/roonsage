package com.roonsage.android

/** What the lock screen, headset and widget send to `POST /api/roon/control`. Pure, unit-tested. */
object ControlRequest {
    /** The actions the server knows (TransportService.Control). */
    val ACTIONS = setOf("play", "pause", "playpause", "next", "previous", "stop")

    /** The JSON body, or null when the action is unknown or no zone is known yet: the server answers 400 without a `zone_id`. */
    fun body(action: String, zoneId: String?): String? {
        val zone = zoneId?.trim().orEmpty()
        if (action !in ACTIONS || zone.isEmpty()) return null
        return """{"action":${JsonText.quote(action)},"zone_id":${JsonText.quote(zone)}}"""
    }

    /** The control address on a server origin, or null if the origin is not one the app may talk to. */
    fun url(origin: String?): String? {
        val clean = ServerUrlResolver.normalizeOrigin(origin) ?: return null
        if (!ServerUrlResolver.isAcceptableServer(clean)) return null
        return "$clean/api/roon/control"
    }

    /** The address of the playing songs on a server origin, or null if the origin is not one the app may talk to. */
    fun nowUrl(origin: String?): String? {
        val clean = ServerUrlResolver.normalizeOrigin(origin) ?: return null
        if (!ServerUrlResolver.isAcceptableServer(clean)) return null
        return "$clean/api/roon/now"
    }

    /** Origins to try, in order and without repeats: the one that worked last, then the saved ones. */
    fun origins(active: String?, primary: String?, fallback: String?): List<String> {
        val out = mutableListOf<String>()
        for (raw in listOf(active, primary, fallback)) {
            val clean = ServerUrlResolver.normalizeOrigin(raw) ?: continue
            if (clean !in out) out.add(clean)
        }
        return out
    }
}

/** Just enough JSON writing for one small body, so the logic needs no Android classes. */
object JsonText {
    fun quote(text: String): String {
        val sb = StringBuilder(text.length + 2)
        sb.append('"')
        for (c in text) {
            when {
                c == '"' -> sb.append("\\\"")
                c == '\\' -> sb.append("\\\\")
                c == '\n' -> sb.append("\\n")
                c == '\r' -> sb.append("\\r")
                c == '\t' -> sb.append("\\t")
                c < ' ' -> sb.append(String.format("\\u%04x", c.code))
                else -> sb.append(c)
            }
        }
        sb.append('"')
        return sb.toString()
    }
}
