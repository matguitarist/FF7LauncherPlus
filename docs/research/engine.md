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
| Snowboard crash | [V] 2026-12-14: not seen in the part played; [U] the end of the run. The Icicle Inn run starts and plays on every try (four starts, three plays of 2 to 3 minutes of course, 60 FPS, no `FAULT`, no error in `ff7.log`). The end of the run and the field after it were not reached (the course takes longer than our 3-minute test limit). A person with a controller still has to finish one |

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
  GJ Materia's own launcher defaults both to 100, so does a profile (S-007). 25 was a test value; only the live test sets it.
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

## Display and sound keys (S-007)
[K] from the template's comments and GJ Materia's launcher (`src/mac/launcher/Core.swift`, `Views.swift`); [V] 2026-12-13 live on a scratch copy.
| Setting | FFNx.toml / environment |
| --- | --- |
| Shape 4:3, 16:9, 16:10, 21:9 | `aspect_ratio` 0, 2, 3, 4 and `FF7_ASPECT` the same; `enable_uncrop` false for 4:3, true for the others. "Stretched" (1) is left out. 21:9 also has `ff7r_wide_width`, which the template lacks; GJ Materia's launcher writes 1138 and we leave it alone [U] |
| Resolution | `internal_resolution_scale`: 0 automatic, then multiples of 640 by 480; we offer 1 to 4 as GJ Materia's launcher does |
| Frame rate | `ff7_fps_limiter`: 0 original, 1 standard (fixes the pacing bugs), 2 battles at 30, 3 60. GJ Materia's launcher also has 4 (120, experimental); the template doesn't list it, so we don't offer it |
| Full screen | `FF7_FULLSCREEN=1`; `fullscreen` in the file stays false |
| Volumes | `external_music_volume`, `external_sfx_volume`, 0 to 100, clamped |
| Language | `game_language` 1 to 4; only a language the copy has |
- [V] Windowed 4:3 in English ("C'mon newcomer. Follow me.") and full screen 16:9 in French (« Viens par ici, le nouveau. Suis-moi. ») from two profiles run one after the other:
  each had its own `game/save`, and nothing in your copy was written. Each run was captured at 5 s steps for 45 s.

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
  `src/ffnx_bridge/guest_abi.h` and a changed hook in FFNx's `ff7_opengl.cpp`. [V] 2026-12-14 with patches 01 and 02 built here (S-023, windowed 4:3, volume 25):
  - The run is started by field `snow` (Icicle Inn, id 654): its line `playgam` runs "Be careful!", WAIT, then MINIGAME to `hyou1`.
    That needs bits 0 to 6 of story byte `0x82` (bank 1, save offset `0xBA4 + 0x82`) set and bit 7 clear; the game sets bit 7 at the start and the byte reads 255 afterwards
    (save05 slot 7 holds 0, slot 8 holds 255). The script runs when Cloud steps onto the line, not on a button.
  - A save edited to field 654, x -47, y 3470, triangle 39, byte `0x82` = 127 reaches it: step off the line and back, press OK on "Be careful!", hold Up. The save's own state was
    only reachable by hand through the Elena fight, Gast's house and a man who blocks the path.
  - Save format (checksum checked on slots 7 and 8 of save05 before any edit, and the game accepted the edited saves): slot checksum = CRC-16 (poly 0x1021, start 0xFFFF, bytes 4 to 0x10F3, not reflected), complemented, stored as u16 little endian in bytes 0 to 1.
    Field saves hold the field id at `0xB96` (module 1 at `0xB94`), then x, y as s16 at `0xB9A`, `0xB9C`, the triangle at `0xB9E` and the direction at `0xBA0`.
  - Three plays, from the first frame to 2:15, 2:24 and 2:51 on the course clock before we stopped each (by pid): Cloud on the board in front of the mountain, speed and time counters running,
    snow slopes, snowmen, balloons, the ice tunnel, the purple canyon, the pine forest and the wooden fences all drawn. Steady 60.0 FPS, 20 to 36% of a core, one frame of 25 to 27 ms
    at the start of each play. Nothing misdrawn that we saw (tree trunks are blocky when Cloud is close, as in the original textures). A saved state cannot be made inside the minigame
    ("the game is between scenes"), so each play started from the field.
  - Not checked: the end of the run and the field after it, a controller, the Wonder Square game (the kid at its cabinet only answers "I'm not quitting", an unlocked cabinet was not found).

## Mods
- [K] 7th Heaven's catalogs: `7th-Heaven-Catalogs/releases/download/canary/qhimm.xml` and `sega.xml`, 118 mods.
  83 are direct links (`iros://Url/`), 35 are on Google Drive. They come as `.iro`, `.7z` or `.zip`.
- [V] Catalog structure (read from the two real files, 109 + 9 entries): `<Catalog><Mods><Mod>` with `ID` (a GUID), `Author`, `Link` (the mod's web page), `Name`, `Category`, `Description`, `Tags/string`, and `LatestVersion` with several `Link` (tried in order), `Version`, `ReleaseDate`, `PreviewImage` (can be empty), `ReleaseNotes`, `DownloadSize` in kilobytes. Link kinds seen: `iros://Url/https$host/path` (a path may hold spaces), `iros://GDrive/<id>`. 7th Heaven's versions are decimal numbers, and a mod in two catalogs keeps the newer one (its Catalog.cs).
- [V] Downloads: a Google Drive file comes from `https://drive.usercontent.google.com/download?id=<id>&export=download&confirm=t`; a large file can answer with a page holding a form (`id`, `export`, `confirm`, `uuid`) to send again, and a popular one with a quota page. Live, the smallest Drive mod of the catalog downloaded this way, paused and resumed. A page in place of a file is told by its first bytes (not by Content-Type). URLSession, through DownloadKit, resumes with Range and If-Range from a part file kept on disk.
- [V] Of the 29 we could read without downloading them whole, 2 need a Windows DLL (FFVII Job System, Job Restrictions).
- [V] `<FFNxConfig>` in a mod.xml changes FFNx settings, sometimes only for one option value.
- [V] .iro (read from the engine's iro.cpp and checked against the user's iro.py on the real test mods, all stored entries): header "IROS", version, flags, directory offset; versions 0x10000 to 0x10002. Entries are stored (0), LZS (1) or LZMA (2: decoded size, props length, props, raw LZMA1 stream). `flags & 0xFF0000` marks an obfuscated entry, which the engine refuses. Our LZS and LZMA decoders are checked only against vectors made with Python and in-code encoders: no real mod we have uses them.
- [V] Mod layouts: Nino's .7z files each hold one .iro; Enhanced Stock UI's .7z has mod.xml at its root plus a `7h/` folder; Mac-made zips carry `__MACOSX/` and `._*` entries, and `tar` fails on them ("Failed to restore metadata: File exists") where `ditto` does not.
- [V] The game reorders the profile's mods when it starts (mods.cpp): going through the mods that are on in the list's order, each is moved just below its `After` mods, then just above its `Before` mods, when it isn't already. The first mod wins. EngineLaunch writes the list already in that order, and says what it moved in the log, so what the player sees is what wins. "Fix Order" is a stable sort that makes the game's pass a no-op; rules that loop are reported, not looped. `Before` in mod.xml means this mod goes above (earlier in the list than) the other.
- [V] FFNxConfig: each child element of `<FFNxConfig>` is one FFNx.toml key; an attribute with a number (`enhanced="2"`) means the entry applies only while the option of that name has that value. 7th Heaven sets only keys the template has, in the template's type. GJ Materia's launcher writes a string that isn't a number or a boolean quoted, so `<hext_patching_path enhanced="2">null</hext_patching_path>` of Enhanced Stock UI becomes `hext_patching_path = "null"`. We apply the mods that are on lowest first (the top mod wins), over our own values and under the player's explicit ones (frame rate, shape and uncrop, volumes, language, a resolution that isn't Automatic); `fullscreen` and any path leaving the mod or game folder are refused.
- [V] Option IDs are lower case in profile.xml and compared without case. A `<Compatibility><Setting>` of one mod can set another mod's option (up to 8 passes); we mirror that to decide which FFNx entries apply, and the game does it again itself.
- [V] profile.xml takes absolute paths to a mod's .iro or folder. A mod with no `<ModFolder>` applies its root. FFVII Job System has `<LoadLibrary>FFVIIJobs.dll</LoadLibrary>`: Windows code, which the launcher won't switch on.

### Checking a mod before download (verified for S-015)

- A mod's .iro directory sits near the start: header (16 bytes, directory offset at 12), then the entry records; reading it in 64 KB pieces is enough, a mod's size does not matter. A zip's directory is read from the last 64 KB plus the central directory; mod.xml is then one small ranged read.
- Windows code shows as LoadLibrary, LoadAssembly, LoadPlugin or LoadPrograms in mod.xml, or a .dll or .asi in the file list. Three real .iro mods from the Tsunamods catalog were read within a few hundred KB each (live self-test).
- A server that answers 200 to a Range request sends the whole file: we cancel at once and say "no ranges". .7z and .rar can't be listed by ranges.
