# Tapper App Store Assets

Generated from captures in `fastlane/screenshots/en-US` on 2026-11-26.

**This directory is generated — do not edit it by hand.** Every run replaces
its entire contents. Captions, palettes, and sizes live in `Marketing/copy.json`.

## Contents

| Folder | Size | Pixels | Status | Requirement |
| --- | --- | --- | --- | --- |
| `iPhone-6.9-plain/` | iPhone with Dynamic Island (large display), bare | `1320x2868` | rendered (4) | Optional: smaller iPhone sizes are scaled from it, and it replaces the iPhone with Face ID (large) 6.5-inch set. |
| `iPhone-6.9-showcase/` | iPhone with Dynamic Island (large display), captioned | `1320x2868` | rendered (4) | Optional: smaller iPhone sizes are scaled from it, and it replaces the iPhone with Face ID (large) 6.5-inch set. |
| `iPhone-6.3-plain/` | iPhone with Dynamic Island (medium display), bare | `1206x2622` | rendered (4) | Required: App Store Connect needs at least one screenshot for this display. |
| `iPhone-6.3-showcase/` | iPhone with Dynamic Island (medium display), captioned | `1206x2622` | rendered (4) | Required: App Store Connect needs at least one screenshot for this display. |
| `iPhone-Duo-outer-plain/` | iPhone Duo outer display, bare | `1398x2034` | rendered (4) | Required from April 2027 for apps built with the iOS 27.1 SDK or later. Uploading it adds the "made for iPhone Duo" badge. |
| `iPhone-Duo-outer-showcase/` | iPhone Duo outer display, captioned | `1398x2034` | rendered (4) | Required from April 2027 for apps built with the iOS 27.1 SDK or later. Uploading it adds the "made for iPhone Duo" badge. |
| `iPhone-Duo-inner-plain/` | iPhone Duo inner display, bare | `2007x2853` | **missing** | Required from April 2027 for apps built with the iOS 27.1 SDK or later. Captured by hand into AppStoreSimulatorCaptures/: see "iPhone Duo inner screen" in docs/SCREENSHOTS.md. |
| `iPhone-Duo-inner-showcase/` | iPhone Duo inner display, captioned | `2007x2853` | **missing** | Required from April 2027 for apps built with the iOS 27.1 SDK or later. Captured by hand into AppStoreSimulatorCaptures/: see "iPhone Duo inner screen" in docs/SCREENSHOTS.md. |
| `iPad-13-previews/` | iPad 13-inch, captioned | `2064x2752` | rendered (3) | Required because Tapper runs on iPad; other iPad sizes are scaled from it. |

`AppIcon-1024.png` is copied from the app icon asset catalog. Every image is
saved without an alpha channel, which App Store Connect requires.

## Refreshing

```sh
bundle exec fastlane screenshots   # capture on every device, then render
bundle exec fastlane marketing     # re-render from existing captures
```

The iPhone Duo inner display cannot be captured automatically; see
`docs/SCREENSHOTS.md`.
