#!/usr/bin/env bash
# Quintfold One-Line Installer & Uninstaller for macOS 14+
# Install:   curl -fsSL https://raw.githubusercontent.com/zeyanlikiny-jpg/quintfold/main/install.sh | bash
# Uninstall: curl -fsSL https://raw.githubusercontent.com/zeyanlikiny-jpg/quintfold/main/install.sh | bash -s -- --uninstall

set -euo pipefail

REPO="zeyanlikiny-jpg/quintfold"
APP_NAME="Quintfold.app"
INSTALL_PATH="/Applications/$APP_NAME"
BUNDLE_ID="com.kenny.quintfold"

info()  { printf "\033[1;34m==>\033[0m %s\n" "$*"; }
ok()    { printf "\033[1;32m✓\033[0m %s\n" "$*"; }
warn()  { printf "\033[1;33m!\033[0m %s\n" "$*"; }
error() { printf "\033[1;31m✗\033[0m %s\n" "$*" >&2; exit 1; }

if [ "$(uname -s)" != "Darwin" ]; then
    error "Quintfold 仅支持 macOS 系统 (Quintfold only supports macOS)."
fi

uninstall_quintfold() {
    info "正在卸载 Quintfold 并恢复系统默认手势..."
    killall Quintfold 2>/dev/null || true
    sleep 0.3

    if [ -d "$INSTALL_PATH" ]; then
        rm -rf "$INSTALL_PATH" 2>/dev/null || sudo rm -rf "$INSTALL_PATH"
    fi

    rm -f "$HOME/Library/LaunchAgents/${BUNDLE_ID}.plist" 2>/dev/null || true

    # Restore native macOS Spotlight Apps / Launchpad inward pinch
    defaults write com.apple.spotlight trackpadAppBrowseEnabled -bool true 2>/dev/null || true
    defaults write com.apple.dock showLaunchpadGestureEnabled -int 1 2>/dev/null || true
    defaults write com.apple.dock showDesktopGestureEnabled -bool true 2>/dev/null || true
    if [ -x /System/Library/PrivateFrameworks/SystemAdministration.framework/Versions/A/Resources/activateSettings ]; then
        /System/Library/PrivateFrameworks/SystemAdministration.framework/Versions/A/Resources/activateSettings -u 2>/dev/null || true
    fi

    ok "Quintfold 已完全卸载，系统触控板默认捏合手势已恢复。"
    exit 0
}

if [ "${1:-}" = "--uninstall" ] || [ "${1:-}" = "uninstall" ]; then
    uninstall_quintfold
fi

MACOS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [ "${MACOS_MAJOR:-0}" -lt 14 ]; then
    error "Quintfold 需要 macOS 14.0 (Sonoma) 或更高版本（当前系统: $(sw_vers -productVersion)）。"
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

ZIP_URL="https://github.com/${REPO}/releases/latest/download/Quintfold-universal.zip"
SUMS_URL="https://github.com/${REPO}/releases/latest/download/SHA256SUMS.txt"

info "正在从 GitHub Release 下载最新版 Quintfold (Apple Silicon + Intel 通用版)..."
curl -fL --progress-bar "$ZIP_URL" -o "$TMP_DIR/Quintfold-universal.zip"

if curl -fsSL "$SUMS_URL" -o "$TMP_DIR/SHA256SUMS.txt" 2>/dev/null; then
    EXPECTED_SHA="$(awk '/Quintfold-universal\.zip$/ {print $1; exit}' "$TMP_DIR/SHA256SUMS.txt")"
    if [ -n "$EXPECTED_SHA" ]; then
        ACTUAL_SHA="$(shasum -a 256 "$TMP_DIR/Quintfold-universal.zip" | awk '{print $1}')"
        if [ "$EXPECTED_SHA" != "$ACTUAL_SHA" ]; then
            error "SHA-256 校验未通过（期望 $EXPECTED_SHA，实际 $ACTUAL_SHA），已中止安装。"
        fi
        ok "SHA-256 完整性校验通过"
    fi
fi

info "正在解压并验证应用签名..."
ditto -x -k "$TMP_DIR/Quintfold-universal.zip" "$TMP_DIR/extracted"

if [ ! -d "$TMP_DIR/extracted/$APP_NAME" ]; then
    error "安装包内未找到 $APP_NAME。"
fi

codesign --verify --deep --strict "$TMP_DIR/extracted/$APP_NAME"

info "正在安装到 /Applications/$APP_NAME..."
killall Quintfold 2>/dev/null || true
killall AppHub 2>/dev/null || true
sleep 0.3

if [ -w "/Applications" ]; then
    rm -rf "$INSTALL_PATH" "/Applications/App集中.app"
    cp -R "$TMP_DIR/extracted/$APP_NAME" "$INSTALL_PATH"
    xattr -dr com.apple.quarantine "$INSTALL_PATH" 2>/dev/null || true
else
    warn "需要管理员权限写入 /Applications 目录："
    sudo rm -rf "$INSTALL_PATH" "/Applications/App集中.app"
    sudo cp -R "$TMP_DIR/extracted/$APP_NAME" "$INSTALL_PATH"
    sudo xattr -dr com.apple.quarantine "$INSTALL_PATH" 2>/dev/null || true
fi

info "正在启动 Quintfold..."
open "$INSTALL_PATH"

ok "Quintfold 已安装至 $INSTALL_PATH 并已启动！"
printf "   • 首次启动会自动打开「新手引导」，跟随动画开启辅助功能等权限即可。\n"
printf "   • 呼出方式：触控板五指/四指向内捏合，或按快捷键 ⌥ Option + Tab。\n"
