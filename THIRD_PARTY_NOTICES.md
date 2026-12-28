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

## Data from online services

Genres and genre hierarchy: [MusicBrainz](https://musicbrainz.org). Popularity and genres: [Deezer](https://www.deezer.com). RoonSage is not made or endorsed by these services, nor by Roon Labs or Plex.
