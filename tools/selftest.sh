#!/bin/zsh
# Runs the in-app self-test against a fresh store in /tmp. Exit code 0 when every check passed.
set -u
rm -rf ~/Library/Saved\ Application\ State/com.mathieuares.ff7launcherplus.savedState
store=/tmp/FF7LauncherPlus-self.store
rm -f $store $store-shm $store-wal ${store:r}.log
rm -rf ${store:r}-data ${store:r}-data-build
APP_STORE=$store ~/Applications/FF7LauncherPlus.app/Contents/MacOS/FF7LauncherPlus --selftest
