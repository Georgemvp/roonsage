# Multi-arch Swift-on-Linux build for RoonSage Server (amd64 + arm64)
# Includes: Unified AI WebApp + Library Analyzer + Roon Core Bridge + ffmpeg + ONNX Runtime CLAP
FROM swift:6.0-noble AS builder
ARG TARGETARCH
ARG ORT_VERSION=1.20.1

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl libsqlite3-dev pkg-config tar \
 && rm -rf /var/lib/apt/lists/*

# Install official Microsoft ONNX Runtime C API headers + shared library matching TARGETARCH
ARG ORT_X64_SHA256=67db4dc1561f1e3fd42e619575c82c601ef89849afc7ea85a003abbac1a1a105
ARG ORT_ARM64_SHA256=ae4fedbdc8c18d688c01306b4b50c63de3445cdf2dbd720e01a2fa3810b8106a
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) ORT_ARCH="x64"; ORT_SHA256="${ORT_X64_SHA256}" ;; \
      arm64) ORT_ARCH="aarch64"; ORT_SHA256="${ORT_ARM64_SHA256}" ;; \
      *) echo "Unsupported TARGETARCH: ${TARGETARCH}"; exit 1 ;; \
    esac; \
    curl -fsSL "https://github.com/microsoft/onnxruntime/releases/download/v${ORT_VERSION}/onnxruntime-linux-${ORT_ARCH}-${ORT_VERSION}.tgz" -o /tmp/ort.tgz; \
    echo "${ORT_SHA256}  /tmp/ort.tgz" | sha256sum -c -; \
    mkdir -p /tmp/ort; \
    tar -xzf /tmp/ort.tgz -C /tmp/ort --strip-components=1; \
    cp -a /tmp/ort/include/. /usr/local/include/; \
    cp -a /tmp/ort/lib/libonnxruntime.so* /usr/local/lib/; \
    ldconfig; \
    rm -rf /tmp/ort /tmp/ort.tgz

# Build SQLite with FTS5 + SNAPSHOT enabled (Ubuntu noble's libsqlite3 omits sqlite3_snapshot_* needed by GRDB)
ARG SQLITE_VERSION=3480000
ARG SQLITE_YEAR=2025
ARG SQLITE_SHA256=d9a15a42db7c78f88fe3d3c5945acce2f4bfe9e4da9f685cd19f6ea1d40aa884
RUN set -eux; \
    apt-get update && apt-get install -y --no-install-recommends gcc unzip; \
    rm -rf /var/lib/apt/lists/*; \
    curl -fsSL "https://www.sqlite.org/${SQLITE_YEAR}/sqlite-amalgamation-${SQLITE_VERSION}.zip" -o /tmp/sqlite.zip; \
    echo "${SQLITE_SHA256}  /tmp/sqlite.zip" | sha256sum -c -; \
    unzip -q /tmp/sqlite.zip -d /tmp; \
    mkdir -p /opt/roonsage-sqlite/lib; \
    gcc -O2 -fPIC -shared -Wl,-soname,libsqlite3.so.0 \
      -DSQLITE_ENABLE_FTS5 \
      -DSQLITE_ENABLE_SNAPSHOT \
      -DSQLITE_ENABLE_COLUMN_METADATA \
      -DSQLITE_ENABLE_RTREE \
      -DSQLITE_ENABLE_UNLOCK_NOTIFY \
      -DSQLITE_THREADSAFE=1 \
      -DSQLITE_DQS=0 \
      /tmp/sqlite-amalgamation-${SQLITE_VERSION}/sqlite3.c \
      -lpthread -ldl -lm \
      -o /opt/roonsage-sqlite/lib/libsqlite3.so.0; \
    ln -sf libsqlite3.so.0 /opt/roonsage-sqlite/lib/libsqlite3.so; \
    rm -rf /tmp/sqlite.zip /tmp/sqlite-amalgamation-${SQLITE_VERSION}

WORKDIR /src
COPY native/RoonProtocol ./native/RoonProtocol
COPY native/RoonSage ./native/RoonSage

# Ensure empty Resources dir exists so SwiftPM `resources: [.copy("Resources")]` succeeds without macOS .mlpackage files
RUN mkdir -p native/RoonSage/Sources/CLAPEngine/Resources

RUN --mount=type=cache,target=/src/native/RoonSage/.build \
    mkdir -p /out && \
    LIBRARY_PATH=/opt/roonsage-sqlite/lib:/usr/local/lib \
    swift build --package-path native/RoonSage -c release --product roonsage-server \
      -Xlinker -L/opt/roonsage-sqlite/lib \
      -Xlinker -L/usr/local/lib \
      -Xlinker -rpath -Xlinker /opt/roonsage-sqlite/lib \
      -Xlinker -rpath -Xlinker /usr/local/lib \
      -Xlinker --allow-shlib-undefined && \
    cp native/RoonSage/.build/release/roonsage-server /out/ && \
    cp -a native/RoonSage/.build/release/*.resources /out/

FROM swift:6.0-noble-slim AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates curl ffmpeg libsqlite3-0 tzdata \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY --from=builder /usr/local/lib/libonnxruntime.so* /usr/local/lib/
COPY --from=builder /opt/roonsage-sqlite/lib/libsqlite3.so* /opt/roonsage-sqlite/lib/
RUN ldconfig
COPY --from=builder /out/ /usr/local/bin/
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh

ENV HOME=/data \
    XDG_DATA_HOME=/data \
    XDG_CONFIG_HOME=/data/config \
    ROONSAGE_DATA_DIR=/data \
    ROONSAGE_MUSIC_DIR=/music \
    ROONSAGE_PLAYLIST_DIR=/playlists \
    ROONSAGE_PORT=5767 \
    ROONSAGE_ANALYZER_PORT=5766 \
    ROONSAGE_LIBRARY_MODE=roon \
    ROONSAGE_TRUST_HOME_NETWORK=false \
    ROONSAGE_AUTO_START=true

RUN groupadd --system --gid 10001 roonsage \
 && useradd --system --uid 10001 --gid roonsage --home-dir /data --shell /usr/sbin/nologin roonsage \
 && mkdir -p /data /music /playlists \
 && chown -R roonsage:roonsage /data /music /playlists
USER roonsage
VOLUME ["/data", "/music", "/playlists"]
EXPOSE 5767 5766

HEALTHCHECK --interval=30s --timeout=5s --start-period=20s --retries=3 \
  CMD curl -fsS "http://127.0.0.1:${ROONSAGE_PORT}/api/livez" || exit 1

ENTRYPOINT ["/usr/local/bin/docker-entrypoint.sh", "/usr/local/bin/roonsage-server"]
