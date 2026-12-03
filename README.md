# kino-hw

Shared raw video frame interchange (`Kino::Video::Frame`: planar `NV12`, `I420`, and `RGBA8`) and direct pure-Crystal FFI hardware video acceleration (`Kino::HW`) for `kino`, `kino-mp4`, and future Kino video shards.

## Features

- **Universal Raw Video Interchange (`Kino::Video::Frame`)**: Planar `NV12` (hardware native), `I420`/`YUV420P` (software native), and `RGBA8` with per-plane strides, `BT.709`/`BT.601`/`BT.2020` limited/full-range metadata, and fast integer conversions (`#to_rgba`, `#to_nv12`, `#to_i420`).
- **Direct Crystal FFI Hardware Acceleration (`Kino::HW`)**:
  - **macOS / iOS**: Apple `VideoToolbox` + `CoreMedia` + `CoreVideo` (`VTDecompressionSession` for H.264 & HEVC to `NV12`; `VTCompressionSession` for H.264 & HEVC from `NV12`/`I420`/`RGBA8`).
  - **Linux / Windows**: Runtime hardware probe with clean fallback interface so higher-level crates (`kino`, `kino-mp4`) automatically fall back to pure-Crystal software codecs (`kino-h264`) when hardware decode/encode is unavailable.
- **Direct `IO` Streaming**: Supports both packetized container samples (AVCC/HVCC for `kino-mp4`, MKV, etc.) and Annex-B elementary streams directly over Crystal `IO`.
