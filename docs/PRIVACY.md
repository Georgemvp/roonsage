# Privacy: what RoonSage sends, and where

RoonSage is a program you run yourself. There is no RoonSage account, no advertising and no tracking, and nothing is sent to the makers of RoonSage. Your music, the analysis, your listening history and what RoonSage learned about your taste stay on your own machine.

RoonSage is an independent project. It is not made, approved or supported by Roon Labs, and it is not affiliated with them. Roon is a trademark of Roon Labs, LLC, used here only to say which product RoonSage works with.

This page is the list that the store forms, the app descriptions and [SECURITY.md](../SECURITY.md) must agree with. Change it in the same commit as the code that sends something new.

## The server (Mac app and Docker)

| What is sent | To | When | Can you turn it off |
|---|---|---|---|
| Your request, the songs it can choose from and a short summary of your taste (plus season and weather when used) | The AI provider you chose (for example Mistral, OpenAI, Anthropic, Google) | Only when you make a mix or use the AI | Yes. With Ollama or Apple Intelligence on your own machine nothing leaves it |
| Artist, title and album | MusicBrainz, Deezer, TheAudioDB, Wikipedia, and with a key Discogs, Last.fm, Genius | Genres, popularity, biographies | Yes, per source or all at once |
| MusicBrainz id of an album | Cover Art Archive | To fetch a missing cover | With the lookups switch |
| Artist, title and album | LRCLIB | Background lookup of lyrics for songs without lyrics in the file | Yes |
| Names of artists you play | Deezer, MusicBrainz, ListenBrainz, Last.fm (and the AI) | Discover | Yes, turn discovery off |
| What you play | ListenBrainz, Last.fm | Only if you connect them | Yes |
| Your location | Open-Meteo | Only if you enter a place for the weather | Yes |
| A link that you paste | api.song.link | Only when you use "resolve link" | Do not use it |
| A request for the public feed | Pitchfork, NME, Stereogum, Resident Advisor | Only when you turn on news in Discover | Off by default |
| A version check | GitHub | Daily, by the Mac app | Yes |
| Library requests | Plex, if you connect it | Only if you connect it | Yes |
| The bug report | GitHub, or nowhere (you can save it as a file) | Only when you send it, after you have seen exactly what it holds | You choose each time |

The bug report holds the version, the system, the shell (`RoonSageAndroid` or `RoonSageiOS` and its version), the AI provider and model without any key, the last mix runs (step, seconds, error), and the last warnings of the log. Paths, tokens, keys and network addresses are removed first. The wish you typed and the song titles of a run are in it only when you tick the box.

## The phone apps

| App | What it sends | Where |
|---|---|---|
| Android | Everything goes to the server address you entered: the page, the controls for play, pause and next, the now-playing request that keeps the lock screen right. The device token is kept in the Android Keystore. The app looks for servers on your Wi-Fi (multicast DNS), which stays on your network. | Your server only |
| iPhone and iPad, web version | The same as Android. The token is kept in the Keychain. | Your server only |
| iPhone and iPad, native version | It talks to your Roon Core and your server. It also contains code that asks plex.tv to sign in to Plex (only if you connect Plex), LRCLIB for lyrics and Open-Meteo for the weather. The 15-second microphone clip of "Listen along" is sent to your own server, and only when you press the button. | Your server, and the three services named |

Neither app contains advertising, analytics or a crash reporter of a third party. Apple and Google may collect their own store statistics; that is outside RoonSage.

## Permissions

| Permission | Why |
|---|---|
| Local network (iOS), network state and multicast (Android) | To find your server on the Wi-Fi |
| Notifications (Android 13 and up) | For the lock screen and notification controls |
| Foreground service, media playback (Android) | The lock screen controls stay alive while music plays in Roon. Nothing plays on the phone itself in this mode |
| Microphone (iOS, native version) | Only for "Listen along", when you press the button |
| Vibration | Small taps on buttons |

## For the store forms

- Data safety (Google Play) and App Privacy (Apple): no data is collected by the developer. Data goes to the server that the user runs. Say that the native iPhone version also contacts plex.tv, LRCLIB and Open-Meteo from the device.
- Foreground service declaration (Play): type `mediaPlayback`, used for the lock screen and notification controls of the music that plays in the user's Roon zone. Show the user a song in a zone, lock the phone: the controls stay.
- Privacy policy link: publish this page (GitHub renders it) and use its address in both stores.
