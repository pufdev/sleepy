<img src="Sleepy/Support/Assets.xcassets/AppIcon.appiconset/AppIcon-256.png" alt="Sleepy app icon" width="112">

# Sleepy

Sleepy is a macOS menu bar app that shuts down your Mac after a timer. The timer pauses while your Mac is asleep. Requires macOS 15 or later on an Intel or Apple Silicon Mac.

## Install

**Direct download:** Download `Sleepy-<version>.zip` from the [latest GitHub release](https://github.com/pufdev/sleepy/releases/latest), unzip it, and move `Sleepy.app` to **Applications**.

**Homebrew:**

```sh
brew install --cask pufdev/tap/sleepy
```

Open Sleepy from **Applications**. If macOS blocks the first launch, go to **System Settings → Privacy & Security**, choose **Open Anyway**, then confirm **Open**. See [Apple’s instructions](https://support.apple.com/en-us/102445).

When you first choose a timer, allow Sleepy to control `loginwindow` so it can shut down your Mac. You can change this under **System Settings → Privacy & Security → Automation**.

For unattended shutdown, enable **Force-quit apps if needed** in the Sleepy menu before starting a timer. At expiry, Sleepy asks ordinary apps in your session to quit and gives them 20 seconds to close. Any of those apps still running may be force-quit and lose unsaved work. This setting is off by default, and macOS can still prevent shutdown.

## Logo artwork

Edit [artwork/Sleepy.svg](artwork/Sleepy.svg), then run `python3 scripts/generate-logo-assets.py` to update the app icon and both menu bar variants. The script requires `rsvg-convert` from librsvg.
