# Kindle port

eAnki (this fork of KoboAnki) runs on a jailbroken Kindle with KOReader. The upstream release targets Kobo (hard-float
ARM, Nickel paths); this is the minimal set of changes to build and run it on Kindle hardware, and
what is known to work there.

Tested build: **Kindle Paperwhite 2 (6th gen, armel, 256 MB RAM), firmware 5.12.2.2, KOReader
v2025.10**.

## Source changes

| file | change |
|---|---|
| `koplugin/kanki.koplugin/kanki/settings.lua` | default data dir: `/mnt/onboard/.adds/kanki` on Kobo, `/mnt/us/kanki-data` when `/mnt/onboard` does not exist (Kindle). |
| `koplugin/kanki.koplugin/kanki/reviewer.lua` | `ScrollHtmlWidget:setTapScrollEnabled()` only exists in KOReader ≥ v2026.x. On older KOReader, override the widget's tap handler so taps propagate to the reviewer's `KankiTapCard` (swipe scrolling keeps working). |

Nothing else is required: the MediaTek "restart instead of exit" workaround is already gated on
`Device:isKobo()`, the Nickel reading-statistics screen degrades to "no data", and the NickelMenu
entry / `launch.sh` are Kobo-only and are dropped from the Kindle package.

## Building for Kindle

Kindle userland is **armel (soft-float)**; the Kobo build is `armv7-unknown-linux-musleabihf`.
Cross-build with the soft-float musl target:

```sh
rustup target add armv7-unknown-linux-musleabi
# zig 0.16.x, cargo-zigbuild, protoc on PATH
scripts/fetch-anki.sh                       # Anki 26.09.3 + patches/
cargo zigbuild --release --target armv7-unknown-linux-musleabi -p kanki -j 2
```

Verified output: `ELF 32-bit LSB executable, ARM, EABI5, statically linked`, ELF flags
`soft-float ABI`, `Tag_CPU_arch: v7`. (Upstream's `scripts/build-kobo.sh` hardcodes the hard-float
target; use the `cargo zigbuild` line above instead.)

Package layout (see `dist-kindle/` locally, not tracked):

```
kanki.koplugin/
  _meta.lua, main.lua
  kanki/*.lua
  bin/kanki            <- the armel build above
```

## Install

1. Copy `kanki.koplugin/` to `koreader/plugins/` on the Kindle (`/mnt/us/koreader/plugins`).
2. KOReader → ☰ → Anki → Log in (AnkiWeb). Data lands in `/mnt/us/kanki-data/`.
3. Deck list → tap a deck to review. Sync is two-way with AnkiWeb.

## Known limits on this hardware

- **KOReader version**: the plugin is written against KOReader v2026.07. On v2025.10 every newer
  widget API needs a shim (see `reviewer.lua`); upgrading KOReader on the device removes the issue.
  The Kindle PW2 build is still published upstream (`koreader-kindlepw2`).
- **No audio**: PW2 has no speaker, jack or Bluetooth. `kanki_html` strips `audio`/`video`/
  `[sound:]`/TTS tags, so cards render without them.
- **RAM**: 256 MB. Fine for ordinary collections; a very large deck or a heavy first media sync is
  the practical ceiling.
- **KOReader's own Wi-Fi UI** on Kindle needs the framework's `wifid`; with the "no framework"
  launcher, join the network from Kindle first.
- **Kobo-only features** are inert: Nickel reading statistics, the MediaTek reboot workaround,
  NickelMenu entry.
