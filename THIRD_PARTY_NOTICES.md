# Third-party notices

RoonSage itself is available under the MIT License, see `LICENSE`. It contains or downloads the work of others below.

## GRDB.swift (included)

<https://github.com/groue/GRDB.swift>, MIT License

Copyright (C) 2015-2024 Gwendal Roué

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## CLAP model (optional, downloaded when you ask for it)

`larger_clap_music_and_speech` by LAION, <https://huggingface.co/laion/larger_clap_music_and_speech>, licensed under the Apache License, Version 2.0, <https://www.apache.org/licenses/LICENSE-2.0>. RoonSage converts the weights to Core ML format (`native/scripts/convert_clap_to_coreml.py`); the model is not changed otherwise. The accompanying tokenizer files (`vocab.json`, `merges.txt`) come from the same model.

## Bundled web fonts (OFL 1.1)

The bundled `RoonSageWebApp` self-hosts three variable fonts under the SIL Open Font License, Version 1.1 (<https://openfontlicense.org>), so the webapp renders cleanly offline without external font requests:

- **Instrument Sans** (`InstrumentSans-11aa49.woff2`) — body and UI text
- **Jost** (`Jost-80724b.woff2`) — display titles and hero numerals
- **Spline Sans Mono** (`SplineSansMono-850940.woff2`) — BPM, Camelot, cost, and telemetry readouts

## Ideas from SUB/WAVE

The mix fit (`MixFit.swift`), the sky, the listening screen and the DJ line follow ideas from [SUB/WAVE](https://github.com/perminder-klair/subwave), MIT License, Copyright (c) 2026 Parminder Klair. The code is written for RoonSage.

## Additional Swift & Runtime Dependencies

- **swift-nio** (<https://github.com/apple/swift-nio>) — Apache License 2.0 (HTTP server on Linux)
- **swift-crypto** (<https://github.com/apple/swift-crypto>) — Apache License 2.0 (HKDF/HMAC/AES-GCM on Linux)
- **ONNX Runtime** (<https://github.com/microsoft/onnxruntime>) — MIT License (optional Linux CLAP inference)
- **FFmpeg** (<https://ffmpeg.org>) — in the Docker image this is Ubuntu's `ffmpeg` package, which is built with GPL parts (GPL v2 or later). RoonSage starts it as a separate program and does not link it. The source is available from Ubuntu (`apt source ffmpeg`, or <https://packages.ubuntu.com/source/noble/ffmpeg>). The Mac app does not contain FFmpeg.
- **SQLite** (<https://www.sqlite.org>) — Public Domain (embedded FTS5/snapshot database in Docker image)

## Android app dependencies

The Android app (`native/android`) uses these libraries, all under the Apache License 2.0 (<https://www.apache.org/licenses/LICENSE-2.0>), except where noted:

- **AndroidX** core, appcompat, activity, lifecycle, webkit and security-crypto (`androidx.security:security-crypto` is a 1.1.0 alpha release; replacing it is planned)
- **Media3** session and common (lock screen and notification controls)
- **Guava** (Android flavor)
- **Material Components for Android**
- **kotlinx.coroutines**

The complete license text of the Apache License 2.0 is at the address above and is also included in each library's own package.

## Data from online services

Genres, metadata, biographies, lyrics context, listening trends, and weather (optional, user-enabled): [MusicBrainz](https://musicbrainz.org), [Deezer](https://www.deezer.com), [Wikipedia](https://www.wikipedia.org), [Discogs](https://www.discogs.com), [TheAudioDB](https://www.theaudiodb.com), [Genius](https://genius.com), [Last.fm](https://www.last.fm), [ListenBrainz](https://listenbrainz.org), and [Open-Meteo](https://open-meteo.com). RoonSage is an independent project. It is not made, approved or supported by these services, nor by Roon Labs or Plex. Roon is a trademark of Roon Labs, LLC.
