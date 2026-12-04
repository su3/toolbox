# toolbox

Utility scripts for App Store Connect and macOS app development workflows.

## Overview

| Directory | Purpose | Detailed Docs |
| --- | --- | --- |
| [`asc/`](asc/) | Batch-upload App Store screenshots and check Apple processing status via [`asc`](https://github.com/rorkai/App-Store-Connect-CLI) | [`asc/README.md`](asc/README.md) (Chinese) |
| [`reset_app/`](reset_app/) | Reset a non-sandboxed macOS app's local state, privacy permissions, and LaunchServices registrations by bundle ID | [`reset_app/README.md`](reset_app/README.md) (Chinese) |

## asc

Batch-uploads App Store screenshots from a directory tree (`upload-screenshots.sh`) and checks Apple's server-side processing status (`check-screenshots.sh`).

**Prerequisites:** `asc` and `jq` (`brew install asc jq`), configured `asc auth`, and an existing App Store version with target localizations already created.

**Directory layout:**

```text
screenshots/
└── <locale>/            # e.g. en-US, zh-Hans
    └── <device_type>/   # asc device type without APP_ (e.g. IPHONE_69, IPAD_PRO_3GEN_129, DESKTOP)
        ├── 01.png
        └── 02.png
```

**Usage:**

```bash
# Preview commands without deleting or uploading anything
APP_ID="6832185752" VERSION="1.0.0" SCREENSHOTS_DIR="/path/to/screenshots" DRY_RUN=1 ./asc/upload-screenshots.sh

# Upload screenshots (uses --replace to overwrite existing screenshots in each set)
APP_ID="6832185752" VERSION="1.0.0" SCREENSHOTS_DIR="/path/to/screenshots" ./asc/upload-screenshots.sh

# Check processing status once, or poll every 60 seconds until finished
APP_ID="6832185752" VERSION="1.0.0" ./asc/check-screenshots.sh
APP_ID="6832185752" VERSION="1.0.0" WATCH_INTERVAL=60 ./asc/check-screenshots.sh
```

- `upload-screenshots.sh` supports `.png`, `.jpg`, and `.jpeg`, moves to the next set once uploads reach `UPLOAD_COMPLETE` (reordering by filename if needed), and retries failed sets. Optional env vars: `MAX_SCREENSHOTS` (`10`), `SET_TIMEOUT_SECONDS` (`300`), `MAX_ATTEMPTS` (`3`), `POLL_INTERVAL` (`5`).
- `check-screenshots.sh` exits `0` when all screenshots are `COMPLETE`, `1` on any `FAILED` screenshot or query error, and `2` while screenshots are still processing.

## reset_app

Resets settings, caches, privacy permissions, and LaunchServices entries for a non-sandboxed macOS app. Affects macOS only (not iOS Simulator apps).

**Usage:**

Quit the target app first, then run:

```sh
./reset_app/reset_app.sh com.example.MyApp
```

**What it clears:**

- UserDefaults via `defaults delete`
- `~/Library/Caches/<APP_ID>`, `~/Library/HTTPStorages/<APP_ID>`, and `~/Library/Saved Application State/<APP_ID>.savedState`
- Privacy grants via `tccutil reset All`
- LaunchServices registrations (`lsregister -u`) for matching `.app` bundles to prevent macOS from reopening stale builds

It does not remove `.app` bundles, sandbox containers, Keychain items, or custom data directories.
