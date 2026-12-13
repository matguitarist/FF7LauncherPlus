# The engine: GJ Materia

Tested on an M4 Mac, 2026-12-12. [V] checked by running it, [K] from its code or docs, [U] not yet known.

## What it is
[K] Static recompilation of `ff7_en.exe` (1.02 US) to C, with FFNx on bgfx's Metal renderer. GPL-3.0. Mac port of
bhuiyah/ff7-recomp-android. Pinned: `7e530059e5adec02449da6e5c3ff330a68998675` (v1.4).
Every dependency is pinned by its scripts except `nfsu2-recompiled` (follows `main`); tested at
`71d6c7f8ce08b7797ad09ab1071a3b6073756bc6`. Our recipe must pin it.

## Results
| Check | Result |
| --- | --- |
| Build by the app | [V] 2026-12-12, M4, nothing else running, tools already there: 12 min 42 s (libraries 62 s, toolkits 131 s, translating 54 s, FFmpeg 39 s, shaders 192 s, compiling 275 s). The kept game is 157 MB without its .dSYM; it links only macOS libraries and has `ff7_en.sha1`. \`codesign --verify\` says "code has no resources", as it does for the build's own app: the signature is the linker's ad-hoc one |
| Build | [V] 10 min 38 s with `tools/build_mac.sh <install>`. The folder takes 6.2 GB, the app 513 MB |
| Speed | [V] 60 FPS after loading in the first field and first battle, about 20% of one core. Start-up has one 3 s stall |
| Without its launcher | [V] runs from a settings file and mod list we wrote |
| Mods | [V] NinoStyle Chibi, NinoStyle Battle and Enhanced Stock UI together, 35 hext files, 0 errors. Gameplay Tweaks loads, but its options are all off by default, so its changes are untested |
| French | [V] the title menu. Dialogue untested |
| Opening movie | [V] plays, on a full core. Sound and smoothness need a person |
| Snowboard crash | [V] upstream's fix builds here. [U] whether it stops the crash: needs a save near Icicle Inn |

## The game's files
[K] Steam's 2026 release (app 3837340): `ff7/resources/ff7_1.02/ff7_en` and `ff7/workingdir/data`, with
`lang-en`, `-fr`, `-de`, `-es` and `-ja`. The exe must be 32-bit, image base 0x400000, entry 0x40B6E0, importing
`AF3DN.P`. On a Mac it is usually inside a CrossOver bottle's Steam. Older releases aren't supported [U].

## Building
Tested from nothing on 2026-12-12 with Apple's Command Line Tools only, our pinned tools, and no Homebrew. [V]
- Command Line Tools are enough, without Xcode. Their python3 (3.9.6) works, in a venv with capstone 5.0.7's wheel.
  The scripts fetch pefile themselves.
- The app's `BuildTools` does this itself (2026-12-12, [V] with `APP_SELFTEST_TOOLS=1`): CMake and Ninja unpacked from their pinned
  archives, capstone installed with `pip --no-index --no-deps` from the checked wheel, all run under a from-scratch environment
  (HOME, TMPDIR, LANG, PATH, DEVELOPER_DIR, CMAKE_IGNORE_PREFIX_PATH). Command Line Tools alone are enough.
- PATH is our venv, Ninja and CMake, then `/usr/bin:/bin:/usr/sbin:/sbin`. `DEVELOPER_DIR` was the Command Line Tools.
- The steps, in order: clone at the pin; patches 00, 01, 03; `tools/fetch_deps_mac.sh`; `tools/setup_mac.sh`; patch 02 in
  `external/FFNx`; write `external/.setup-mac-done`; `tools/build_mac.sh <install>`.
  The marker is `cat tools/setup_mac.sh patches/*/*.patch tools/ffnx_edit_mac.py | shasum | cut -c1-16`. Without the
  right one, `build_mac.sh` runs the setup again and undoes patch 02.
- Time: libraries 40 s, toolkits 5 min 30, translating, FFmpeg and shaders 5 min 20, compiling 6 min 20. 18 min in all,
  with another build running on the Mac.
- The result links only macOS libraries. The 513 MB app holds FFNx's settings files and shaders in
  `Contents/Resources/ffnx`, so the 6.1 GB source folder can go. It also holds `ff7_en.sha1`, the SHA-1 of the exe it was
  made from, and `7thHeaven.var`. Its `.dSYM` (in `Contents/MacOS`) isn't needed to play.
- [K] The scripts run a prebuilt `genie` from bx. The build path can't hold a space or a colon: with a space the
  script makes a `~/.gjmateria` link, so we build in `~/Library/Caches/FF7LauncherPlus`.

## Running it
Layout: `<home>/game/` (`ff7_en.exe`, `data` link, `FFNx.toml`, `shaders/`, `save/`), and beside it
`mods/profile.xml`, `mods/7thHeaven.var`, `savestates/`, `keymap.txt`, `ff7.log`, `mods/hext_status.txt`.

| Variable | Does |
| --- | --- |
| `FF7_GAME_DIR`, `FF7_HOME` | the game folder, and the folder above it |
| `FF7_NO_LAUNCHER=1` | skips its launcher. The game never reopens its launcher in this mode |
| `FF7_FULLSCREEN=1` | starts in full screen. Ours, from patch 03 [V] |
| `FF7_ASPECT` | 0 4:3, 1 stretched, 2 16:9, 3 16:10, 4 21:9 |
| `FF7_ICLOUD_DRIVE` | its iCloud folder; always point it inside our data so it never touches the player's |
| `FF7_QUICKBOOT`, `FF7_TEST_INPUT`, `FF7_PERF` | tests only: start a new game, press buttons, log the frame rate |

`FFNx.toml` `game_language`: 1 en, 2 fr, 3 de, 4 es.
`profile.xml`: `<Profile Language="en"><Mod Path="..." Enabled="false"><Option ID="x" Value="1"/></Mod></Profile>`.
The first mod wins; a mod's own load-order rules can move it. A relative `Path` is relative to the folder of
`profile.xml`; a folder with no `mod.xml` is a mod whose files all apply. `mods/fixes` (relative path `fixes`) is our font fix,
always the last entry. [V] the log says `[mods] 1 mod(s), 4 game paths replaced`.

How the app runs it (S-005, `EngineLaunch`) [V] 2026-12-12, M4, on a scratch copy of the 2026 Steam release:
- It runs `Contents/MacOS/GJ Materia` directly, from `<profile>/game/`, with only the variables above plus HOME, TMPDIR, LANG,
  USER and PATH. `FFNx.toml` is the template in `Contents/Resources/ffnx` with our keys set; the engine reads it from its own folder.
- `external_music_volume` and `external_sfx_volume` take 0 to 100 (template); the template's own value is -1 ("find it out").
  We set 25 as asked; GJ Materia's own launcher defaults to 100.
- The engine writes `ff7.log` beside `game/` itself and keeps the run before as `ff7.prev.log`; its output needs no pipe.
- Windowed, `FF7_QUICKBOOT=newgame`: the Midgar station scene after about 15 s, the first dialogue after about 40 s. In English
  it reads "Follow me." with its space; in French the box reads "Viens par ici, le nouveau. Suis-moi.". Full screen works the same
  (`FF7_FULLSCREEN=1`), with the introduction logo first. 60 FPS, about 25% of a core.
- Nothing in your copy of FF7 is written: no file there was newer after six runs (two sessions).
- How a run ends: killed from outside, the process ends by signal 9. Asked to quit (`NSRunningApplication.terminate()`, which is what
  Cmd-Q does), it ends with status 0 after about a second, with or without `game exited (0)` in its log. The app calls a run
  unexpected when it ends by a signal we didn't send, with a status other than 0, or within 10 s without a clean line in the log.
  A fault in the engine itself ends with status 128 + signal (`ff7_crash.c`).
- Gatekeeper and codesign raised no objection to the kept game, which is built here and signed by the linker (ad hoc).

## Profiles and saves
[V] 2026-12-13, self-test on a fake game and a fake copy of FF7 (unit tests for the files):
- The game's own state is `<profile>/game/save/` and `<profile>/savestates/`; a backup is a zip with those two folders at its root. [U] whether the engine keeps
  anything else worth backing up (`keymap.txt` comes with S-020).
- `game/data` is a symbolic link into your copy of FF7. `FileManager.copyItem` copies it as a link, and `trashItem` moves the folder with the link inside,
  so duplicating and deleting a profile never reach your copy (checked by listing every file's date before and after).
- A game that ended while the launcher was closed leaves `running.json`; its play time is taken up to the last write of `ff7.log` or `game/FFNx.log`.

## Known defects
- [V] This release gives m, M, w and W a width of 8 pixels in `window.bin` where the font draws 11, so some letters overlap ("Followme") without a font mod. We
  write a fixed `lang-*/kernel/window.bin` as a last mod called `fixes` (`FontFix`, after GJ Materia's own in `src/mac/launcher/Core.swift`, GPL-3.0). [V] "Follow me." reads correctly with it.
- [V] Asking the game to quit while it draws (`NSApp terminate`) can make its game thread fault in `Renderer::show` ("pointer being freed
  was not allocated") while the process is exiting. The log then ends with a `FAULT` dump and the process still ends with status 0. Seen in
  three of the four quits we looked at. It did no harm that we saw, but Show Log after a Stop can show it.
- [K] The snowboard crash, fixed upstream in `b4afca96c271a32c91d19f34c356ddc7b87912ab`: `thiscall_va_of` in
  `src/ffnx_bridge/guest_abi.h` and a changed hook in FFNx's `ff7_opengl.cpp`.

## Mods
- [K] 7th Heaven's catalogs: `7th-Heaven-Catalogs/releases/download/canary/qhimm.xml` and `sega.xml`, 118 mods.
  83 are direct links (`iros://Url/`), 35 are on Google Drive. They come as `.iro`, `.7z` or `.zip`.
- [V] Of the 29 we could read without downloading them whole, 2 need a Windows DLL (FFVII Job System, Job Restrictions).
- [V] `<FFNxConfig>` in a mod.xml changes FFNx settings, sometimes only for one option value.
