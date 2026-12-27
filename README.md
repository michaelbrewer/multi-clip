---
title: MultiClip
platform: macOS 14+
license: MIT
---

# MultiClip

**A fast, native macOS clipboard manager and CLI (`mclip`) that pastes plain text by default, saves copied screenshots to a browsable folder, and hides sensitive cards & keys in the viewer until you reveal them.**

Built in pure Swift with **zero third-party dependencies** (AppKit, SwiftUI, Carbon, CryptoKit, SQLite3) and **zero Accessibility or Device Control permissions** — selecting a clip loads your clipboard cleanly for native <kbd>⌘V</kbd>.

![MultiClip menu bar popover and mclip CLI](https://cdn.jsdelivr.net/gh/michaelbrewer/multi-clip@e159f31/docs/screenshots/social-preview.png)

## Why MultiClip?

- **Multi-item history & instant search (<kbd>⌥⇧V</kbd>)** — Captures plain text, rich text (RTF/HTML), images/screenshots, and Finder files in a fast local SQLite store with search, type filters (`All`, `Text`, `Images`, `Files`, `Pinned`), and pinning.
- **Plain-text default, formatting on demand** — Saves original RTF/HTML into history first, then strips live clipboard formatting so everyday <kbd>⌘V</kbd> stays clean — while <kbd>⇧↩</kbd> (or `mclip use 0 --rich`) still restores full formatting when you want it, with a per-app allowlist (`excludedPlainTextApps`).
- **Browsable copied images folder** — Every copied image or screenshot is auto-saved as a `.png` in `~/Pictures/MultiClip` (configurable), so you can pick it directly in any web or app upload dialog (`NSOpenPanel`), drag thumbnails straight out of the popover, reveal in Finder, or copy its path (for <kbd>⌘⇧G</kbd> in file dialogs, or via `mclip path`).
- **Automatic PII & secret masking (ON by default)** — Hides Luhn+IIN-validated credit cards, US SSNs, PEM private keys, AWS Access Key IDs & labeled AWS secrets/session tokens, Stripe/GitHub/OpenAI/Anthropic/Slack/Google API keys, JWTs, and database URI passwords in the clipboard viewer and `mclip list`/`search` until you click the eye icon (or pass `--reveal`), while clicking or pasting still copies the real value cleanly.
- **Configurable limits & auto-expiry** — Set max item count, TTL expiry hours, max disk budget (MB), and max single-item size (MB). Pinned items are exempt from expiry and pruning.
- **First-class CLI (`mclip`)** — Shares the exact same SQLite database, images folder, and JSON settings (live-reloaded by `MultiClip.app`).
- **Zero Accessibility permissions** — Selecting an item writes cleanly to the system pasteboard for native <kbd>⌘V</kbd>, so you never have to grant Accessibility or Device Control permissions.

## Install

### Option 1 — Build from Source (Recommended)

Requires **macOS 14+** and **Xcode / Swift 5.10+**.

```bash
git clone https://github.com/michaelbrewer/multi-clip.git
cd multi-clip
swift test
./scripts/bundle.sh --install
open /Applications/MultiClip.app
```

`bundle.sh` builds `MultiClip.app` and `mclip`, signs the bundle (using your local signing certificate or ad-hoc `-`), installs `/Applications/MultiClip.app`, and links `mclip` to `/usr/local/bin/mclip` (or `~/.local/bin/mclip` if `/usr/local/bin` isn't writable — ensure `~/.local/bin` is on your `PATH`).

### Option 2 — Homebrew Cask

Install both `MultiClip.app` and `mclip` via this repository's Homebrew Cask ([Casks/multi-clip.rb](Casks/multi-clip.rb)):

```bash
brew tap michaelbrewer/multi-clip https://github.com/michaelbrewer/multi-clip
brew install --cask multi-clip
xattr -dr com.apple.quarantine /Applications/MultiClip.app
```

Clearing the quarantine flag is needed while release DMGs are ad-hoc signed (not notarized with a paid Apple Developer ID).

### Option 3 — GitHub Releases DMG

Download `MultiClip-<version>.dmg` from [Releases](https://github.com/michaelbrewer/multi-clip/releases), drag **MultiClip.app** into `/Applications`, and launch it. To use the CLI, symlink `/Applications/MultiClip.app/Contents/MacOS/mclip` into `/usr/local/bin` or `~/.local/bin`.

> [!NOTE]
> If a release DMG is ad-hoc signed (not notarized with a paid Apple Developer ID), macOS Gatekeeper may quarantine it and report that the app is damaged. Either build from source above or remove the quarantine attribute after copying to `/Applications`:
> ```bash
> xattr -dr com.apple.quarantine /Applications/MultiClip.app
> ```

### Hotkey & macOS Permissions

- **Global hotkey:** Press <kbd>⌥⇧V</kbd> anywhere to toggle the menu bar popover. Use <kbd>↑</kbd>/<kbd>↓</kbd> to navigate, <kbd>↩</kbd> to load onto your clipboard for native <kbd>⌘V</kbd>, <kbd>⇧↩</kbd> to load with original rich formatting, and <kbd>Esc</kbd> to close.
- **Pasteboard access (macOS 15.4+):** Grant **Always Allow** for MultiClip once in **System Settings → Privacy & Security** so background monitoring runs without prompts.
- **No Accessibility / Device Control permissions required:** MultiClip never synthesizes keystrokes or inspects other apps.

## CLI Examples (`mclip`)

```bash
# Copy text, images, or Finder file references
echo "hello" | mclip copy
mclip copy "quick snippet"
mclip copy --image ./screenshot.png
mclip copy --file ./report.pdf

# Paste latest or indexed item (0 = newest, #ID = specific item)
mclip paste                  # plain text (or raw PNG bytes when piped: mclip paste > out.png)
mclip paste 1                # previous item
mclip paste 0 --rich         # original HTML/RTF
mclip path                   # path to latest copied image or file

# Browse, search, restore, pin
mclip list -n 15
mclip list --reveal          # show masked PII/secrets in output
mclip list --type image --json
mclip search "invoice"
mclip use 2                  # load item 2 onto live clipboard
mclip use 0 --rich           # restore with original formatting
mclip use 0 --file           # load copied image as a Finder file reference
mclip use 0 --path           # load copied image/file path as plain text
mclip pin 0
mclip stats

# Settings (live-reloaded by MultiClip.app)
mclip config
mclip config set plainTextDefault false
mclip config set excludedPlainTextApps com.apple.Notes,com.microsoft.Word
mclip config set maskSensitiveData true
mclip config set expiryHours 24
mclip config set maxItems 500
mclip config set maxStorageMB 500
mclip open-images
```

## Privacy & Security

- **100% local, zero telemetry** — All history stays on your Mac in `~/Library/Application Support/MultiClip/` (`0700` directory with `0600` `history.sqlite3` and `config.json`) and `~/Pictures/MultiClip/`.
- **Zero Accessibility permissions** — MultiClip only reads and writes `NSPasteboard`; it never requests Accessibility, Input Monitoring, or Automation permissions.
- **Automatic PII & secret masking (ON by default)** — `SensitiveDataMasker` detects credit cards (Luhn + IIN validated), US SSNs, PEM private keys, AWS Access Key IDs (`AKIA`/`ASIA`) & labeled `AWS_SECRET_ACCESS_KEY`/`AWS_SESSION_TOKEN`, Stripe/GitHub/OpenAI/Anthropic/Slack/Google API keys, JWTs, and database URI passwords (`postgres`, `mysql`, `mongodb`, `redis`). Detected items are masked in the menu bar viewer, search queries, and `mclip list`/`search` (including `--json`) until you explicitly click Reveal (which auto-hides on close) or pass `--reveal` — while clicking, `mclip use`, and `mclip paste` still copy the real value. Because copy/paste and reveal remain functional, the underlying value is stored locally in `0600` SQLite (subject to your auto-expiry TTL). Toggleable via Settings or `mclip config set maskSensitiveData false`.
- **Pasteboard markers & password managers** — Automatically skips `org.nspasteboard.ConcealedType`, `TransientType`, `AutoGeneratedType`, 1Password/text-expander transient markers, and common password managers (`1Password`, `Bitwarden`, `Apple Passwords`, `Keychain Access`, `KeePassXC`) by default, with optional Universal Clipboard filtering (`ignoreRemoteClipboard`).

## Packaging & Release

```bash
# Native DMG + SHA-256
./scripts/bundle.sh --dmg

# Universal (arm64 + x86_64) signed & notarized DMG
SIGN_IDENTITY="Developer ID Application: Your Name (TEAMID)" \
NOTARY_PROFILE="your-notarytool-profile" \
./scripts/bundle.sh --universal --dmg
```

Tagging `v<version>` matching `VERSION` triggers [.github/workflows/release.yml](.github/workflows/release.yml) to run `swift test`, build a universal DMG (`dist/MultiClip-<version>.dmg` + `.sha256`), and publish a GitHub Release.

## Architecture

| Path | Role |
| --- | --- |
| `Sources/MultiClipCore/` | Shared library: SQLite WAL store, `PasteboardService` & monitor, `SensitiveDataMasker`, JSON config |
| `Sources/MultiClipApp/` | Menu bar SwiftUI/AppKit app (`NSPopover`, global <kbd>⌥⇧V</kbd> Carbon hotkey, Settings) |
| `Sources/mclip/` | First-class CLI sharing the same SQLite database, images folder, and JSON config |
| `Tests/MultiClipCoreTests/` | Unit tests for storage, pruning, pasteboard handling, and PII masking |
| `scripts/bundle.sh` | Builds, signs, installs `MultiClip.app` + `mclip`, and packages `.dmg` releases |
| `Casks/multi-clip.rb` | Homebrew Cask for installing `MultiClip.app` and `mclip` |

## License

MIT — see [LICENSE](LICENSE).
