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
- [V] Needs clang, git, python3 with capstone 5.0.7, pefile, CMake and Ninja.
- [U] Whether Apple's Command Line Tools alone are enough (tested with Xcode), and whether their older python3 works.
- [K] It runs a prebuilt `genie` from bx, and FFmpeg's configure needs a path without spaces (the script links around it).

## Running it
Layout: `<home>/game/` (`ff7_en.exe`, `data` link, `FFNx.toml`, `shaders/`, `save/`), and beside it
`mods/profile.xml`, `mods/7thHeaven.var`, `savestates/`, `keymap.txt`, `ff7.log`, `mods/hext_status.txt`.

| Variable | Does |
| --- | --- |
| `FF7_GAME_DIR`, `FF7_HOME` | the game folder, and the folder above it |
| `FF7_NO_LAUNCHER=1` | skips its launcher. This path hardcodes a window: full screen needs a patch to `src/mac/ff7_mac_main.mm` |
| `FF7_ASPECT` | 0 4:3, 1 stretched, 2 16:9, 3 16:10, 4 21:9 |
| `FF7_ICLOUD_DRIVE` | its iCloud folder; always point it inside our data so it never touches the player's |
| `FF7_QUICKBOOT`, `FF7_TEST_INPUT`, `FF7_PERF` | tests only: start a new game, press buttons, log the frame rate |

`FFNx.toml` `game_language`: 1 en, 2 fr, 3 de, 4 es.
`profile.xml`: `<Profile Language="en"><Mod Path="..." Enabled="false"><Option ID="x" Value="1"/></Mod></Profile>`.
The first mod wins; a mod's own load-order rules can move it.

## Known defects
- [V] Some letters overlap ("Followme") without a font mod. Its launcher writes a fixed
  `lang-*/kernel/window.bin` as a last mod called `fixes`; we need our own.
- [K] The snowboard crash, fixed upstream in `b4afca96c271a32c91d19f34c356ddc7b87912ab`: `thiscall_va_of` in
  `src/ffnx_bridge/guest_abi.h` and a changed hook in FFNx's `ff7_opengl.cpp`.

## Mods
- [K] 7th Heaven's catalogs: `7th-Heaven-Catalogs/releases/download/canary/qhimm.xml` and `sega.xml`, 118 mods.
  83 are direct links (`iros://Url/`), 35 are on Google Drive. They come as `.iro`, `.7z` or `.zip`.
- [V] Of the 29 we could read without downloading them whole, 2 need a Windows DLL (FFVII Job System, Job Restrictions).
- [V] `<FFNxConfig>` in a mod.xml changes FFNx settings, sometimes only for one option value.
