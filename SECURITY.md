# Security Policy

## Reporting a Vulnerability

Please report security issues privately via GitHub Security Advisories (do not open a public issue containing exploit details or credentials).

## Threat Model & Protections

- **Network exposure:** The Analyzer (`:5766`) and Share Server (`:5767`) are designed for trusted LAN, Tailscale, or ZeroTier networks — do not expose them directly to the public internet without a TLS reverse proxy.
- **Authentication:** All endpoints except `/health` (including `/diagnostics`) require `X-RoonSage-Token` (or `?token=` for `/audio` and `/artwork`) using constant-time comparison and per-IP brute-force throttling (`429`).
- **Diagnostics privacy:** `/health` exposes only aggregate counts (never paths or tokens). `/diagnostics` is auth-gated, never returns tokens/secrets, and normalizes file paths, UUIDs, timestamps, and numbers when clustering recurring errors in rotated JSONL logs.
- **Browser isolation:** Wildcard CORS headers are disabled so arbitrary websites cannot read loopback endpoints from your browser.
- **Path traversal:** `/audio`, `/artwork`, and `/lyrics` accept only canonical `match_key` identifiers resolved server-side against `analyzer.db`.
- **Secrets at rest & in transit:** Device tokens are stored hashed (SHA-256). Synced settings seal credentials using AES-GCM (`SecretsEnvelope`) keyed by the requesting client token.
- **Updates & model downloads:** Release DMGs and CLAP model bundles are verified against published `SHA256SUMS.txt` checksums (when provided), and macOS updates additionally run `codesign --verify --deep --strict` before replacing the installed bundle.
