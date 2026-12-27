# Shiori · 栞

[下载 Shiori（iPhone / Mac）](https://github.com/Astrolithia/Aidoku/releases/latest) · [版本与构建](docs/mac-dmg.md) · [备份](docs/mac-backup.md) · [WebDAV](docs/webdav-sync.md) · [Bangumi 追踪](docs/bangumi.md) · [漫画图像增强](docs/image-enhancement.md) · [识别文字与查词](docs/page-ocr.md) · [生词本与笔记](docs/vocabulary-notes.md) · [Komga 书库](docs/komga.md) · [Kavita 书库](docs/kavita.md)

Shiori 是本分支的独立阅读器，原名 Aidoku+（iPhone）和 AidokuMac（Mac）。升级请保留旧数据，iPhone 使用原签名身份和应用标识覆盖安装，不要先卸载。下方的原版 Aidoku 截图、TestFlight 和 AltStore 链接不适用于 Shiori。

## Aidoku (upstream)

A free and open source manga reading application for iOS, iPadOS, and macOS.

<p>
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/library-noframe.png" width="25%" alt="Library">
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/source-noframe.png" width="25%" alt="Source">
	<img src="https://raw.githubusercontent.com/Aidoku/Website/refs/heads/main/static/images/reader-noframe.png" width="25%" alt="Reader">
</p>

## Features

- No ads
- Local file reading (CBZ)
- Built-in reading service providers (Komga, Kavita, Suwayomi)
- WASM external source system
- Downloads
- Tracker integration (AniList, MyAnimeList, etc.)
- OCR dictionary lookup

## Installation

For detailed installation instructions, check out [the website](https://aidoku.app).

### TestFlight

To join the TestFlight, you will need to join the [Aidoku Discord](https://discord.gg/kh2PYT8V8d).

### AltStore

We have an AltStore repo that contains the latest releases ipa. You can copy the [direct source URL](https://raw.githubusercontent.com/Aidoku/Aidoku/altstore/apps.json) and paste it into AltStore. Note that AltStore PAL is not supported.

### Manual Installation

The latest ipa file will always be available from the [releases page](https://github.com/Aidoku/Aidoku/releases). Nightly ipas are also built on each commit, but it's not recommended to use these since they may have in-progress changes that could cause issues when updating later.

### Shiori (Astrolithia fork)

On an Apple silicon Mac with Xcode 27 or later selected, run from this checkout:

```sh
./scripts/build-mac-dmg.sh
./scripts/build-ios-mobile-ipa.sh
```

Both Release schemes use `Shiori.xcconfig`. The scripts save `Shiori-<version>-macOS.dmg` (macOS 27+) and `Shiori-<version>-iOS.ipa` (unsigned, iOS 26+) in `~/Downloads`. Pass a fresh output directory for test builds; existing files with different contents are never overwritten.

The DMG contains the app and an Applications link. The app is ad-hoc signed for personal use, not notarized. The script verifies the disk image and the mounted app's signature and entitlements; it does not run the app or install anything. Xcode build output is cached in `~/Library/Caches/AidokuMac-dmg`.

### Offline Mac acceptance fixture

For a separate, sandboxed Debug app with a repeatable synthetic shelf, see
[the shelf acceptance guide](docs/shelf-acceptance.md). It never launches the normal app.

## Contributing

Aidoku is still in a beta phase, and there are a lot of planned features and fixes. If you're interested in contributing, I'd first recommend checking with me on [Discord](https://discord.gg/kh2PYT8V8d) in the app development channel.

This repo (excluding translations) is licensed under [GPLv3](https://github.com/Aidoku/Aidoku/blob/main/LICENSE), but contributors must also sign the project [CLA](https://gist.github.com/Skittyblock/893952ff23f0df0e5cd02abbaddc2be9). Essentially, this just gives me (Skittyblock) the ability to distribute Aidoku via TestFlight/the App Store, but others must obtain an exception from me in order to do the same. Otherwise, GPLv3 applies and this code can be used freely as long as the modified source code is made available.

### Translations

Interested in translating Aidoku? We use [Weblate](https://hosted.weblate.org/engage/aidoku/) to crowdsource translations, so anyone can create an account and contribute!

Translations are licensed separately from the app code, under [Apache 2.0](https://spdx.org/licenses/Apache-2.0.html).

### macOS community source authentication

`AidokuMac` uses the pinned [AidokuMacRunner](https://github.com/Astrolithia/AidokuMacRunner)
product for its optional per-source Wasm settings store. The iOS target still uses
upstream AidokuRunner. For 再漫画, a successful login uses a bearer token kept in
memory; quitting, signing out, or an expired token requires signing in again.
The app does not retain the password for automatic renewal.
