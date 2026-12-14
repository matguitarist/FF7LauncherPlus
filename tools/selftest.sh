#!/bin/zsh
# Runs the in-app self-test against a fresh store in /tmp. Exit code 0 when every check passed.
# APP_LANG=fr tools/selftest.sh runs it in French.
set -u
rm -rf ~/Library/Saved\ Application\ State/com.mathieuares.ff7launcherplus.savedState
store=/tmp/FF7LauncherPlus-self.store
rm -f $store $store-shm $store-wal ${store:r}.log
rm -rf ${store:r}-data ${store:r}-data-build
# The language goes before --selftest: AppKit reads "--selftest -AppleLanguages" as one setting.
lang_args=()
[ -n "${APP_LANG:-}" ] && lang_args=(-AppleLanguages "($APP_LANG)")
APP_STORE=$store "${INSTALL_DIR:-/Applications}/FF7LauncherPlus.app/Contents/MacOS/FF7LauncherPlus" $lang_args --selftest
