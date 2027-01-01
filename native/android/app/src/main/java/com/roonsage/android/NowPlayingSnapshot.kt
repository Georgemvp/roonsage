package com.roonsage.android

/** What the web page tells the app about the song that is on: the payload of `syncNowPlaying`. */
data class NowPlayingSnapshot(
    val title: String,
    val artist: String,
    val zoneId: String,
    val zoneName: String,
    val isPlaying: Boolean,
    val ratingKey: String
) {
    companion object {
        private const val MAX_TEXT = 300

        /** Null when there is no title: nothing is playing, so there is nothing to show. */
        fun of(
            title: String?,
            artist: String?,
            zoneId: String?,
            zoneName: String?,
            isPlaying: Boolean,
            ratingKey: String?
        ): NowPlayingSnapshot? {
            val cleanTitle = clip(title)
            if (cleanTitle.isEmpty()) return null
            return NowPlayingSnapshot(
                title = cleanTitle,
                artist = clip(artist),
                zoneId = clip(zoneId),
                zoneName = clip(zoneName).ifEmpty { "Roon" },
                isPlaying = isPlaying,
                ratingKey = clip(ratingKey)
            )
        }

        private fun clip(text: String?): String = text.orEmpty().trim().take(MAX_TEXT)
    }
}
