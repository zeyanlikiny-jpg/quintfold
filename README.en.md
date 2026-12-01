<div align="center">

<img src="docs/images/app-icon.png" width="112" height="112" alt="Quintfold Icon" />

# Quintfold

**Five fingers in — every window right in front of you.**  
A native macOS Liquid Glass app, multi-display window, and browser-tab switcher built for heavy multitasking and parallel AI coding workflows.  
**100% Free & Open Source (MIT) · Pure Local Native App · Zero Ads, Zero Subscriptions**

[![Platform](https://img.shields.io/badge/macOS-14.0%2B-0A84FF?style=flat-square&logo=apple&logoColor=white)](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest)
[![Arch](https://img.shields.io/badge/Arch-Apple%20Silicon%20%26%20Intel-30D158?style=flat-square)](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest)
[![Swift](https://img.shields.io/badge/Swift-5.10%20%C2%B7%20Liquid%20Glass-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Release](https://img.shields.io/badge/Release-v1.0.0-5E5CE6?style=flat-square)](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest)
[![License](https://img.shields.io/badge/License-MIT-64D2FF?style=flat-square)](LICENSE)

[**Download Universal DMG**](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest/download/Quintfold-1.0.0-universal.dmg) · [**One-Line Install**](#-quick-install) · [**Features**](#-features) · [**简体中文文档**](README.md)

</div>

<br />

![Quintfold Hero Panel](docs/images/hero-panel.png)

---

## ⚡ Quick Install

Supports **macOS 14.0 (Sonoma) and later** (including native Liquid Glass on macOS 26 Tahoe), shipped as a **Universal Binary** for both **Apple Silicon (M1–M5)** and **Intel** Macs.

### Option 1: One-Line Terminal Install (Recommended)

Downloads the latest Universal Release, verifies its SHA-256 checksum and code signature, installs `/Applications/Quintfold.app` cleanly without browser quarantine popups, and launches the animated Getting Started guide:

```bash
curl -fsSL https://raw.githubusercontent.com/zeyanlikiny-jpg/quintfold/main/install.sh | bash
```

### Option 2: Download `.dmg` Installer

1. Download [**Quintfold-1.0.0-universal.dmg**](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest/download/Quintfold-1.0.0-universal.dmg) from [**Releases**](https://github.com/zeyanlikiny-jpg/quintfold/releases/latest).
2. Open the DMG and drag **`Quintfold.app`** into **`Applications`**.
3. If macOS Gatekeeper warns on first launch after a browser download, either click **Open Anyway** under **System Settings → Privacy & Security**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Quintfold.app && open /Applications/Quintfold.app
   ```

### Option 3: Build from Source

```bash
git clone https://github.com/zeyanlikiny-jpg/quintfold.git
cd quintfold
bash scripts/build_app.sh
open "/Applications/Quintfold.app"
```

---

## ✨ Features

### 1. Native 4/5-Finger Trackpad Pinch (Preserves Show Desktop)
- Reads raw trackpad touch frames directly via `MultitouchSupport.framework`, filtering out 4-finger desktop swipes and Mission Control gestures with zero false triggers.
- **Pinch inward with 4 or 5 fingers** (or press **`⌥ Option + Tab`**) to summon the floating glass hub right over any desktop or full-screen app.
- **Spread outward / click outside / press `Esc`** to close immediately.
- Precisely disables only macOS's conflicting inward Spotlight Apps / Launchpad pinch while **keeping native 4/5-finger outward spread ("Show Desktop")** completely intact.

### 2. Multi-Display & Multi-Space Window + Browser Tab Switching with Live Previews

![Window & Browser Tab Live Preview](docs/images/window-tab-preview.png)

- **Per-window switching across all displays & Spaces**: Hover any multi-window app for `0.3s` (or click its window-count badge) to list every open window with display & Space labels (`Studio Display · Current Desktop`, `Desktop 2`, `Full Screen`), and jump straight to that window.
- **Two-level Browser Tabs (`Window → Tabs`)**: Reads tab titles and URLs from Safari, Chrome, Edge, Brave, Comet, Arc, Firefox, and more. Close tabs inline or right-click a browser tile to open a **New Window / New Incognito Window** on the current Space.
- **120ms Spring Hover Preview Card**: Hover any window or tab row to slide out a crisp live window preview (or cached tab snapshot stored strictly in memory).

### 3. Pinned Favorites + Scripts / Folders + MRU Running Apps
- Drag running apps up into **Pinned** (`⌘1–9` instant switch), reorder freely, or drag back down to unpin.
- Drop `.command` / `.sh` scripts, project folders, or files straight from Finder into **Pinned** — click once to run a script in Terminal or open a folder in Finder.
- **Running** shows real desktop apps ordered by Most Recently Used (MRU), filtering out background helpers.

### 4. Instant Type-to-Search, Light / Dark Liquid Glass & Bilingual UI

![Instant Search & Light Mode](docs/images/search-and-light.png)

- Start typing immediately after summoning to search open windows, browser tabs, URLs, pinned scripts/folders, and installed apps (supports English, Chinese, and Pinyin initials). Press `Return` to jump straight to the top match.
- Swipe left/right with two fingers on the trackpad to switch between `All / Pinned / Running / Windows / Apps`.
- Switch seamlessly between **Light / Dark / Automatic** appearance (`◐`) and **English / 简体中文** (`⋯ → 语言 Language`).

### 5. Interactive Animated Onboarding Guide

![Onboarding Guide](docs/images/onboarding-guide.png)

- Launches automatically on first run with looping visual animations, live permission checkmarks, and an interactive gesture playground.

---

## 🧹 Clean Uninstall

Removes `/Applications/Quintfold.app` and restores macOS's default 5-finger pinch gesture:

```bash
curl -fsSL https://raw.githubusercontent.com/zeyanlikiny-jpg/quintfold/main/install.sh | bash -s -- --uninstall
```

---

## 📄 License

Released under the [MIT License](LICENSE).
