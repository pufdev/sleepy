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
