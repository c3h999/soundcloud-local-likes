# LocalLikes for SoundCloud (iOS)

![iOS](https://img.shields.io/badge/iOS-15%2B-black?style=flat-square&logo=apple)
![Arch](https://img.shields.io/badge/arch-arm64-orange?style=flat-square)
![License](https://img.shields.io/badge/license-MIT-blue?style=flat-square)

**English** · [Русский](#русский)

Native iOS tweak (`.dylib`) that lets you import local audio files and full custom albums directly into SoundCloud's **Liked Tracks** and **Library → Albums** — visible only to you, stored locally on-device, with native playback and no SoundCloud server upload.

---

### Screenshots

<p align="center">
  <img src="docs/screenshots/likes.png" width="250" alt="Liked Tracks with LocalLikes" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/album.png" width="250" alt="Local Album in SoundCloud" />
  &nbsp;&nbsp;
  <img src="docs/screenshots/album-editor.png" width="250" alt="Album Creator & Track Reordering" />
</p>

---

### Features

- **Local Tracks in Liked Tracks** — import `MP3`, `M4A`, `WAV`, `FLAC`, `AAC` from the iOS Files app directly into your Likes (`CoreData` sync + sync-deletion protection).
- **Local Albums in Library → Albums** — batch-select multiple tracks, set exact track order via drag-and-drop (`≡`), pick release type (*Album / Single / Compilation*), and optionally mirror tracks to Likes.
- **Custom Artwork & Badges** — pick covers from Photos/Files or auto-extract embedded ID3 tags; optional vector cloud badge on artwork and native monochrome title glyphs (`⤓`, `◆`, `⌘`, or none).
- **Native Playback** — built-in localhost streaming (`HTTP 206` range seeking), waveform generation, Dynamic Island, and Lock Screen controls.
- **Safe Unlike & Restore** — unliking a local track removes it from Likes while keeping the file saved in the `⊕` menu for 1-tap restore.
- **Clean Integration** — `⊕` button matches SoundCloud's native UI and appears **only** in **Liked Tracks** (next to `↓`) and inside **your local albums** (next to `⋯`). Global shortcut: **2-finger double-tap**.
- **Standalone & Bilingual.**  Auto **EN / RU** interface.

### Installation

Download `LocalLikes.dylib` from [**Releases**](../../releases/latest) and inject it into your decrypted SoundCloud IPA (tested on SoundCloud `9.3.0`):

- **Sideloadly:** Advanced Options → *Inject dylibs/frameworks* → add `LocalLikes.dylib` → Start.
- **ESign / Feather / LiveContainer / TrollFools / Cyan:** Import `LocalLikes.dylib` into the SoundCloud app/IPA and sign/install.

No `Info.plist` edits or jailbreak required.

### Build from Source

Compile on macOS with Xcode Command Line Tools (or fork and run `.github/workflows/build.yml` on `macos-latest`):

```bash
xcrun --sdk iphoneos clang -arch arm64 -miphoneos-version-min=15.0 \
  -dynamiclib -fobjc-arc -O2 \
  -install_name "@executable_path/Frameworks/LocalLikes.dylib" \
  -framework Foundation -framework UIKit -framework CoreData \
  -framework AVFoundation -framework CoreMedia -framework CoreGraphics \
  -framework PhotosUI -framework UniformTypeIdentifiers -framework QuartzCore \
  Sources/LocalLikes.m -o LocalLikes.dylib
```

---

## Русский

Нативный iOS-твик (`LocalLikes.dylib`), который позволяет добавлять свои аудиофайлы и целые альбомы из «Файлов» напрямую в **«Понравившиеся»** и **«Библиотека → Альбомы»** в SoundCloud — без загрузки на серверы SoundCloud, без обхода АП, только локально для вас.

### Возможности

- **Локальные треки в «Понравившихся»** — импорт `MP3`, `M4A`, `WAV`, `FLAC`, `AAC` из «Файлов» с сохранением при синхронизации SoundCloud.
- **Локальные альбомы в «Библиотека → Альбомы»** — мультивыбор треков, перетаскивание (`≡`) для точного порядка `1, 2, 3...`, выбор типа (*Альбом / Сингл / Сборник*) и опция «Также добавить в Понравившиеся».
- **Обложки и метки** — выбор обложки из Фото/Файлов или автоподхват из ID3-тегов; отключаемый векторный значок облака на обложке и монохромная метка в названии (`⤓`, `◆`, `⌘` или без неё).
- **Нативное воспроизведение** — перемотка (`HTTP 206`), волна трека, Dynamic Island и экран блокировки работают штатно.
- **Снятие и возврат лайка** — при снятии лайка трек убирается из «Понравившихся», но остаётся в меню `⊕` (можно вернуть в 1 тап).
- **Ничего лишнего в интерфейсе** — кнопка `⊕` появляется **только** в **«Понравившихся»** (рядом с `↓`) и внутри **ваших локальных альбомов** (рядом с `⋯`). Быстрый вызов с любого экрана — **двойной тап двумя пальцами**.
- **Работает на чистом SoundCloud.** **Автоматический RU / EN интерфейс**.

### Установка

Скачайте готовый `LocalLikes.dylib` в разделе [**Releases**](../../releases/latest) и вшейте в IPA SoundCloud (проверено на версии `9.3.0`):

- **Sideloadly:** Advanced Options → *Inject dylibs/frameworks* → выберите `LocalLikes.dylib` → Start.
- **ESign / Feather / LiveContainer / TrollFools / Cyan:** добавьте `LocalLikes.dylib` в приложение/IPA и подпишите.

---

*Disclaimer: This repository contains only the open-source tweak code and compiled `.dylib`. No copyrighted SoundCloud IPA files are distributed.*
