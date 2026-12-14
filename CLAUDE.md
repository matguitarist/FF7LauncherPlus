# FF7 Launcher Plus (`FF7LauncherPlus`)

A native Apple silicon Mac launcher in SwiftUI that builds Final Fantasy VII's native port, GJ Materia, on the player's
own Mac from their own copy of the game, then plays it with their mods and profiles. Unofficial.

Shared rules for my Mac apps (build and check, design rules, skills, git):
@~/.claude/mac-app-conventions.md

Shared rules for how every project is laid out and named:
@~/.claude/project-layout.md

## Layout

- `Sources/FF7LauncherPlus/` the app. `App.swift` has the window, menus and `AppModel`; `Store.swift` has the data folder and the log.
- `Sources/FF7LauncherPlusKit/` the logic with no SwiftUI: `Profile`, `GameSource`, `GameCheck`, `GameFinder`, and the build:
  `BuildRecipe.swift` (pins, patches, fingerprint; bump `version` with any change), `BuildTools.swift` (Command Line Tools,
  CMake, Ninja, capstone venv, the child's PATH and environment), `GameBuilder.swift` (the build: clone, patches, scripts,
  checks, the swap into `<data>/Engine/<version>/`), `BuildProgress.swift` (steps, weights, parsing build_mac.sh's output),
  `BuildFiles.swift` (`SafeRemove`, `BuildLog`, `EngineInfo`). Tests in `Tests/FF7LauncherPlusKitTests/`, with a fake engine
  and fake scripts (`GameBuilderTests.swift`).
- Rebuild (S-021): `EngineUpgrade` in the Kit (`isOffered`: only a game from an OLDER recipe, by `BuildRecipe.compare`, which compares dotted numbers number by number; `removeObsolete`: after a good rebuild deletes older `Engine/<version>` folders with `SafeRemove`, only those with a valid `engine.json`, never one a running game's executable is in, never a newer one) and `BuildRecipe.whatChanged` (English and French, not in the fingerprint). In the app: `upgradeAvailable`, `pendingEngine` (a rebuild that finishes while a game runs is used once it has ended) and `removeOldEngines` on `AppModel`; Play works while a rebuild runs; the card is `UpgradeCard` in `BuildCard.swift`. The self-test fakes the tools with `AppModel.builderOverride` (`SelfTestUpgrade.swift`).
- `EngineLaunch.swift` (the only file that knows the engine's variables and folder layout: prepares `<data>/Profiles/<id>/`, writes
  `FFNx.toml` with `FFNxConfig`, `mods/profile.xml` with `ModList`, starts the game), `FontFix.swift` (the font-width fix and its gzip),
  `GameProcess.swift` (`ProcessIdentity`, `RunRecord` in `running.json`, `GameStop`, `RunEnding`) in the Kit.
- `ProfileSaves.swift` in the Kit: `ProfileSaves` (backups of `game/save` and `savestates`, restore, keep 20, built on LauncherKit's `SaveBackup`),
  `ProfileLibrary` (duplicate with `ProfileFiles`, move to the Trash) and `RunRecovery` (play time of a game that ended while the launcher was closed).
  Import Saves (S-022): `SaveFile` (reads a PC save file: 65109 bytes, magic 71 73 27 06, 15 slots of 0x10F4 bytes with a CRC-16 each; never traps), `SaveImport` (gathers save files from files, folders to depth 4 and .zip/.7z/.rar like `ModAdder`, at most 100, archives under 200 MB, only regular files, staging always deleted; `Plan` picks the game numbers; `apply` copies the profile's `game/save` whole in a staging folder beside it, adds the files, reads them back, and swaps with `ProfileSaves.swap`; savestates and `game/data` are never touched) and `SaveFixture` (made-up save files for tests, snapshots and the self-test; never commit a real save). In the app: `ImportSavesSheet.swift` and the `importSaves` functions next to `restoreSaves` (refused while the game runs, backs up first as "before import").
  `ProfilesModel.swift` (profiles on `AppModel`: the one Play uses, new, rename, duplicate, delete, backups) and `ProfilesPage.swift` (LauncherKitUI's
  `ProfilesTable`, the Profile menu, the dialogs and `SaveBackupsSheet`). A profile's backups are in its own folder (`Backups/`), so they go to the Trash with it.
- Display, sound and language are fields of `Profile` (full screen, shape, resolution, frame rate, volumes 0 to 100, language). `EngineLaunch.ffnxEdits`
  turns them into key edits of `FFNx.toml` (and `FF7_ASPECT`) at Play; every other key stays as the template has it. Settings tabs Display and Sound
  (`ProfileSettings.swift`) change the profile Play uses. The default volume is 100, as in GJ Materia's own launcher; only the live test uses 25.
- Controls (S-020): `KeyMap` in the Kit (pure, Codable: 16 buttons, a key belongs to one button, Esc and F1 refused, `fileText` is nil for the standard keys, `parse` reads the engine's file like the engine) and `Profile.keyMap` / `Profile.rumble` (rumble defaults to Off, what the engine does without a line). `EngineLaunch.writeControls` writes or removes `keymap.txt` and sets only the `rumble=` line of `boosters.txt` at Play (it is the only file that knows those names). In the app: `ControlsSettings.swift` (the tab, `KeyCapture` with its monitor that is removed whenever waiting ends, `KeyPress.classify`) and `KeyNames.swift` (key names from the current layout with UCKeyTranslate, refreshed on a layout change). The live check is `APP_SELFTEST_CONTROLS=1 FF7_INSTALL_PATH=<scratch copy> FF7_ENGINE_PATH=<kept game> APP_STORE=/tmp/x.store FF7LauncherPlus --selftest` (one run, windowed at volume 25; ff7.log must say `keymap.txt: 16 buttons` and `[rumble] light`).
- `Sources/FF7LauncherPlus/BuildModel.swift` and `BuildCard.swift` the build's state on `AppModel` and its card on the Play page.
  `PlayModel.swift` (Play, Stop, the run's end, the default profile) and `PlayCard.swift` (Play button, running, notices, the compact copy card).
  `build.sh` copies `engine/patches` to `Contents/Resources/engine-patches`.
- `Sources/FF7Mods/` (no SwiftUI, no dependency on the Kit; own tests in `Tests/FF7ModsTests/`): `IroArchive` (reads .iro up to 0x10002 with `pread`, never whole in memory), `LZS` and `LZMA` (our own bounds-checked decoders), `XMLTree` (tolerant mod.xml reader), `ModInfo`, `ModCondition`, `ModContent`, `ModOrder` (the game's reordering, problems, Fix Order), `ModOptions` (option values after other mods' settings, which option another turns off), `ModFFNx` (a mod's FFNxConfig as key edits; `EngineLaunch.writeConfig` applies them).
  In the Kit: `ModLibrary.swift` (`<data>/Mods/<id>/` with `info.json` and `mod.iro` or `content/`), `ModAdder.swift` (file, folder, .7z, .zip, .rar into a staging folder, then an atomic move; zips go through ArchiveKit's `Zip` because tar fails on the `__MACOSX` AppleDouble entries of Mac-made zips), `ModFixture.swift` (made-up mods for tests and snapshots).
  Catalog (S-013): `ModCatalog`, `ModVersion` in FF7Mods (parse both catalogs, merge, search, version compare as 7th Heaven does; no network); in the Kit `ModNetwork` (the generic User-Agent, ephemeral session, http and https only), `CatalogStore` (fetch at most every 6 hours or on Refresh, ETag, the last copy that parsed, per catalog), `CatalogPictures` (lazy, https only, downsized, capped cache), `LocalWebServer` (127.0.0.1 server for tests and the self-test) and `CatalogFixture` (made-up entries). In the app: `BrowseModel.swift` and `BrowsePage.swift`. Refresh is ⌘R on Browse only (Play keeps ⌘R elsewhere).
  Downloads (S-014): `ModLink` in FF7Mods (reads `iros://Url`, `GDrive`, `Mega`, `ExternalUrl` links; only http and https are ever fetched or opened; Drive's large-file form), `ModDownloads` in the Kit (an actor: two at a time, pause, resume, cancel, partial files and `job.json` in `<data>/Downloads/<catalog ID>/` that come back paused after a quit, free-space check, a page in place of a file is a failure, then `ModAdder` with a `CatalogRef` and the download is deleted). In the app: `DownloadsModel.swift`; Get, progress and the failure words are `DownloadControls` in `BrowsePage.swift`.
  Check before download (S-015): `ZipDirectory` (a zip's directory and one entry by ranges), `WindowsCode` and `IroArchive.init(size:read:)` (reads the directory in pieces) in FF7Mods; `ModChecker` in the Kit (HTTP range reads of an .iro or .zip, 8 MB in all, .7z, .rar and servers without ranges are "Couldn't check", cached in `<data>/Catalog/checks.json` by catalog ID and version, only for the selected mod; the real files replace the guess after a download). In the app: `CheckLine` in `BrowsePage.swift`, `checkSelected` in `BrowseModel.swift`. We never say "compatible".
  Updates (S-016): `ModVersion` compares as 7th Heaven does; `UpdatesModel.swift` in the app (`updates` from the cached catalog read at launch, no network; Update and Update All reuse S-014's downloads with kind `.update`, which wait for the game and replace in place); `RowUpdate` and `UpdateSection` in `ModsPage.swift`.
  In the app: `ModsModel.swift` (the library on `AppModel`) and `ModsPage.swift` (list, inspector, Mods menu).
- Storage (S-024): `DataLocation` (where the data folder is, kept in the app's preferences; a test run has its own suite; a chosen folder that is missing is never made again), `DataMove` (copy to a hidden staging folder, check every file, look again for anything written meanwhile, rename, switch the setting, and only then delete the old folder) and `StorageUsage` (sizes, Clear) in the Kit; `DataModel.swift`, `StorageSettings.swift` and `DriveMissingPage.swift` in the app. Nothing may write in the data folder while `isMoving`: a new action that writes there has to check it.
- `engine/` our patches to the pinned engine (`engine/README.md`).
- `docs/` the brief (`BRIEF.md`), stories (`STORIES.md`), words (`GLOSSARY.md`) and research (`research/engine.md`).
- Shared kits: `AppShellKit`, `LauncherKit`, `LogKit`, `ProcessKit`, `ArchiveKit`, `DownloadKit`, `FileKit`,
  `AppTestKit`, `SteamKit`, and `Sparkle`.
- `Package.swift` a Swift package. There is no Xcode project.
- `build.sh` builds, signs, and installs `/Applications/FF7LauncherPlus.app`. `INSTALL_DIR=<folder>` (also read by `tools/selftest.sh` and `tools/snap.sh`) installs and runs from another folder: use `INSTALL_DIR=~/Library/Developer/FF7LauncherPlus/app` while working, because the player's own copy may be running. This app installs in `/Applications`, not `~/Applications` like the shared convention says, at the owner's choice.
- Release: `tools/release.sh <version>` (settings in `release.conf`, version in `Info.plist.in`). Use the `mac-release` skill.

## App rules

- The engine is GJ Materia, pinned to a commit (`docs/research/engine.md`). We patch it a little; we don't rewrite it.
- Only a type called `EngineLaunch` may know the engine's environment variables. They are test hooks, not a promise.
- Never commit, copy out or upload `ff7_en.exe`, the game's data, or anything the build generates.
- Never commit a mod, a picture from one, or anything from the test mods folder (`~/Library/Developer/FF7LauncherPlus/test-mods`). Tests build their own small archives in code (`ModFixture`).
- Never change or move the file the player adds as a mod: the library holds a copy (a clone when the volume allows).
- Never write inside the player's FF7 folder. Read it in place. `game/data` in a profile is a link into it: copy it as a link, never follow it (duplicate, delete, backup, restore).
- Rename, duplicate, delete and restore are refused while that profile's game runs. A test run's "Trash" is `<data>/Trash`, never the real one.
- Words come from `docs/GLOSSARY.md`, in English and French.
- GPL-3.0, like the engine.

## Checks specific to this app

- Never test against the real data in `~/Library/Application Support/FF7LauncherPlus/`.
- A real build is env-gated: `APP_SELFTEST_BUILD=1 FF7_INSTALL_PATH=<a scratch copy of FF7> APP_STORE=/tmp/x.store FF7LauncherPlus --selftest`
  (10 to 20 minutes, about 7 GB in the test data). Never point it at a CrossOver bottle. `APP_SELFTEST_TOOLS=1` only downloads the tools.
- The real game on screen is env-gated: `APP_SELFTEST_PLAY=1 FF7_INSTALL_PATH=<scratch copy> FF7_ENGINE_PATH=<folder with GJ Materia.app and engine.json> LIVE_SHOTS=<folder outside the repo> APP_STORE=/tmp/x.store FF7LauncherPlus --selftest`
  (a window opens; three runs of under a minute: 16:9 full screen in French with profile "Wide", 4:3 windowed in English with profile "Classic", and a kill; captures are only looked at, never committed). Without it the self-test plays a fake game.
- The snowboard run (S-023), by hand, never committed: copy `~/Library/Developer/FF7LauncherPlus/test-saves/snowboard-start.ff7` to `<home>/game/save/save00.ff7` (and save01 to save09; a scratch home as in the live test, `data` linked to the scratch FF7) and start the engine with
  `FF7_NO_LAUNCHER=1 FF7_PERF=1 FF7_QUICKBOOT=continue FF7_TEST_INPUT="31:0008:350,31.9:0004:700,33.5:2000:150,36:2000:150,40:0001:170000"` (step off the line and back, OK on "Be careful!", hold Up). The course clock should run past 2 minutes at 60 FPS with no `FAULT` in `ff7.log`; capture the window by pid and delete the captures. Stop it by pid under 3 minutes.
- A real pack of saves is read only, env-gated: `FF7_TEST_SAVES=<folder with save00.ff7 to save09.ff7> [FF7_TEST_SAVES_ARCHIVE=<the same pack as a .7z>] swift test --scratch-path ~/Library/Developer/FF7LauncherPlus/test-build --filter realPack`
  (143 saves, none damaged, the archive gives the same ten files; with the owner's pack in `~/Library/Developer/FF7LauncherPlus/test-saves`). Nothing is written there.
- An imported save in the real game is env-gated: `APP_SELFTEST_IMPORT=1 FF7_INSTALL_PATH=<scratch copy> FF7_ENGINE_PATH=<kept game> FF7_TEST_SAVE=<one save file> [FF7_TEST_SAVE_INTO=<1 to 10>] LIVE_SHOTS=<folder outside the repo> APP_STORE=/tmp/x.store FF7LauncherPlus --selftest`
  (one run of under a minute: the file is imported into a new profile through the sheet's own functions, windowed at volume 25, started with `FF7_QUICKBOOT=continue`, which loads game 1: use `FF7_TEST_SAVE_INTO=1` unless the file is `save00.ff7`; captures are only looked at, then deleted).
- The real game with real mods is env-gated: `APP_SELFTEST_MODS=1 FF7_INSTALL_PATH=<scratch copy> FF7_ENGINE_PATH=<kept game> FF7_TEST_MODS=<folder of the test mods> LIVE_SHOTS=<folder outside the repo> APP_STORE=/tmp/x.store FF7LauncherPlus --selftest`
  (two runs of under two minutes each, windowed 16:9 at volume 25: four mods added through the library, then the same profile with every mod off; delete the captures after looking). Test mods are never committed.
- The real catalogs and two small real downloads are env-gated: `APP_SELFTEST_LIVE=1 APP_STORE=/tmp/x.store FF7LauncherPlus --selftest` (reads both catalogs, gets the smallest direct mod and the smallest Google Drive mod, pauses and resumes one, checks three .iro mods by range, then deletes them). The rest of the self-test uses a local server on 127.0.0.1 and no internet.
- A move to another disk is env-gated, with a small disk image you make and detach: `APP_SELFTEST_MOVE=/Volumes/<image>` (add `APP_SELFTEST_MOVE_SMALL=1` for one under 200 MB), then eject it and run `APP_SELFTEST_MISSING=1 APP_SELFTEST_KEEP_LOCATION=1`.
- While working, test what changed and shoot only its pages (`APP_SNAPSHOT_PAGES=storage-sizes,drive-missing tools/snap.sh`). The full set below, in both languages, is for a release.
- Run `swift test --scratch-path ~/Library/Developer/FF7LauncherPlus/test-build`, `./build.sh`, `tools/selftest.sh`,
  `tools/l10n-check.sh`, `tools/grid-lint.sh`, `tools/snap.sh`, and `swift tools/check-layout.swift /tmp/FF7LauncherPlus-shots/*-layout.json`.
