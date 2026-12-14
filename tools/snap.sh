#!/bin/zsh
# Snapshots of every page in light and dark, with seed data, on a fresh test store.
# Usage: tools/snap.sh            all pages
#        APP_SNAPSHOT_PAGES=all,settings tools/snap.sh
#        APP_LANG=en tools/snap.sh   in English (default: the Mac's language)
set -u
app="${INSTALL_DIR:-/Applications}/FF7LauncherPlus.app/Contents/MacOS/FF7LauncherPlus"
store=/tmp/FF7LauncherPlus-test.store
shots=/tmp/FF7LauncherPlus-shots
# A crashed run leaves saved window state, and the next launch would wait on a "reopen windows?" alert.
rm -rf ~/Library/Saved\ Application\ State/com.mathieuares.ff7launcherplus.savedState
# Seed data only fills an empty store, so start from nothing.
rm -f $store $store-shm $store-wal ${store:r}.log
rm -rf ${store:r}-data
rm -rf $shots
lang_args=()
[ -n "${APP_LANG:-}" ] && lang_args=(-AppleLanguages "($APP_LANG)")
APP_STORE=$store APP_SEED=1 APP_SNAPSHOT=$shots $app $lang_args
