# FF7 Launcher Plus — Stories

"The game" is what we build from the player's copy. Words: `docs/GLOSSARY.md`. Facts about the engine: `docs/research/engine.md`.

## M1 Core loop (0.1.0)

### S-001 A window to build on
As the player, I open FF7 Launcher Plus and see Play, Mods, Browse, Profiles and Log in the sidebar, in English or French.
Screens: play, mods, browse, profiles, log, settings-*
Acceptance:
- [unit] `FF7LauncherPlusKit` has `Profile` and `GameSource`, and both survive a round trip through JSON.
- [self] The store opens in /tmp, writes a log line, and refuses to run without `APP_STORE` in /tmp.
- [snap] Every page and Settings tab passes the grid and l10n checks, light and dark.
UX:
- Flow: open → Play shows "Choose Your Copy of FF7"; Mods, Browse and Profiles say what will be there
- Surface: sidebar pages
- States: empty states only
- Words: "Play" / « Jouer », "Browse" / « Parcourir »
- Access: ⌘1 to ⌘5 switch pages
Status: done

### S-002 Find and check my copy of FF7
As the player, the app finds FF7 in Steam or a CrossOver bottle, or I choose its folder, and it tells me whether it will work.
Screens: play
Depends: S-001
Acceptance:
- [unit] Accepts the 1.02 US exe by its header (32-bit, entry 0x40B6E0, imports AF3DN.P) and names what is wrong otherwise: wrong version, missing data folder, not FF7.
- [unit] Finds app 3837340 in Mac Steam folders and in every CrossOver bottle, with fake folders.
- [self] Choosing a folder saves it; nothing inside it is written.
- [live] Finds the owner's copy in their CrossOver bottle.
- [snap] Found, not found and wrong version, light and dark.
UX:
- Flow: Play page → copies found are listed → Use This Copy, or Choose Folder… → checked → Build Game
- Surface: inline on the Play page
- States: looking; found; none found; "This is a different version of FF7. You need the 2026 Steam release."
- Words: "Choose Folder…" / « Choisir un dossier… », "Use This Copy" / « Utiliser cette copie »
- Access: Return uses the selected copy; drop a folder anywhere on the page
Status: done

### S-003 Get the build tools
As the player, the app gets everything the build needs, so I never install Homebrew or Python packages.
Screens: build
Depends: S-001
Acceptance:
- [unit] CMake, Ninja and capstone are pinned and checked by SHA-256; a wrong file is refused. (pefile has no tool of its own: the engine's scripts fetch a pinned one.)
- [unit] Missing Command Line Tools gives an error that says how to install them.
- [unit] The build's PATH has our tools and the system, never Homebrew.
- [live] The tools download and run on this Mac; record in the research whether Command Line Tools alone are enough.
UX:
- Flow: part of Build Game; no step of its own
- Surface: first step in the build progress
- States: Command Line Tools missing → "Install Apple's Command Line Tools" with Install
- Words: "Getting the build tools" / « Récupération des outils de compilation »
- Access: the step is read out by VoiceOver when it changes
Status: done

### S-004 Build the game on my Mac
As the player, I click Build Game, follow its progress, and get a game ready to play.
Screens: build
Depends: S-002, S-003
Acceptance:
- [unit] The recipe pins GJ Materia and `nfsu2-recompiled` to commits; changing a pin or patch changes the recipe version.
- [unit] Our patches (snowboard fix, full screen) apply to the pinned sources, or the build stops and names the patch.
- [unit] Asks for 15 GB free before starting. Cancel stops every process it started; a failed build keeps the last good game.
- [unit] Sources and generated code are deleted after a good build.
- [live] Builds from the owner's copy and links only macOS libraries.
- [snap] Building, failed and done, light and dark.
UX:
- Flow: Build Game → steps with a bar and time left → "Ready to play" → Play
- Surface: inline on the Play page; keeps going on other pages
- States: building; canceled; failed with Show Log and Try Again; not enough space
- Words: "Build Game" / « Compiler le jeu », "About 15 minutes" / « Environ 15 minutes »
- Access: Escape never cancels a build; Cancel asks first
Status: done

### S-005 Play the game
As the player, I press Play and FF7 starts; if it crashes, I see what happened.
Screens: play, log-sheet
Depends: S-004
Acceptance:
- [unit] `EngineLaunch` writes the profile's home folder, settings file and mod list, and keeps `FF7_ICLOUD_DRIVE` inside our data.
- [unit] The font fix is the last mod in every list.
- [self] Playing twice is refused; Stop ends only the game we started; play time is added.
- [live] Starts in a window and in full screen, and "Follow me." reads correctly without mods.
- [snap] Ready, playing, and stopped unexpectedly.
UX:
- Flow: Play (⌘R) → game opens → quit the game → play time updates
- Surface: Play page; the log opens in a sheet
- States: ready; playing with Stop; "FF7 stopped unexpectedly" with Show Log
- Words: "Play" / « Jouer », "Stop" / « Arrêter »
- Access: ⌘R plays
Status: done

### S-006 Profiles with their own saves
As the player, I keep profiles with separate saves, and my saves are backed up.
Screens: profiles, saves
Depends: S-005
Acceptance:
- [unit] Create, rename, duplicate and delete; a deleted profile goes to the Trash.
- [unit] A dated backup is made before each Play when saves changed; restoring backs up the current saves first.
- [unit] Duplicating copies saves, savestates, settings and the mods list, and copies `game/data` as a link; deleting and duplicating never follow it.
- [unit] Backups keep the newest 20; none is made without saves or when nothing changed; a game that ended while the launcher was closed adds its time up to its log's last write.
- [self] Two profiles never share a save folder.
- [self] Rename, duplicate, delete and restore are refused while that profile's game runs; a backup that fails stops Play and offers Play Anyway.
- [snap] The Profiles page and the Save Backups sheet.
UX:
- Flow: Profiles → New Profile (⌘N) → name → Return → selected on the Play page
- Surface: sidebar page; backups in a sheet
- States: one profile at first, "My Game"; no backups yet
- Words: "New Profile" / « Nouveau profil », "Save Backups…" / « Sauvegardes de secours… »
- Access: Return renames, ⌘D duplicates, ⌘⌫ deletes
Status: done

### S-007 Display, sound and language
As the player, I choose full screen, shape, resolution, volumes and the game's language for a profile.
Screens: settings-display, settings-sound
Depends: S-005
Acceptance:
- [unit] Settings change only their own keys in `FFNx.toml`; everything else in the file stays.
- [unit] English, French, German and Spanish map to 1 to 4; a language missing from the copy is not offered.
- [unit] Music and effects volume default to 100 (GJ Materia's launcher), old profile JSON gets the defaults, and values out of range are clamped.
- [live] Full screen, 16:9 and French work in the game; so do 4:3 in a window and English; two profiles keep separate save folders.
- [snap] Both tabs, light and dark.
UX:
- Flow: Settings › Display → change → used at the next Play
- Surface: Settings tabs
- States: "Takes effect the next time you play" while the game runs
- Words: "Game Language" / « Langue du jeu », "Full Screen" / « Plein écran »
- Access: standard form controls
Status: done

## M2 Mods (0.2.0)

### S-010 Add a mod from a file
As the player, I drop an .iro, .7z, .zip or folder on the app and it joins my library.
Screens: mods
Depends: S-006
Acceptance:
- [unit] Reads mod.xml, name, version and picture from an .iro, with stored, LZS and LZMA files.
- [unit] Archives can't write outside their folder; the same mod again updates it.
- [snap] Empty, one mod, many mods.
UX:
- Flow: Add Mod… (⌘O, toolbar +), or drop files anywhere in the window → progress in the list → the mod appears, selected, off in every profile but the current one, where it is on
- Surface: the Mods page, a list with an inspector for the selected mod
- States: empty "No Mods Yet" with Add Mod… and Browse; adding; "This file isn't a FF7 mod." and why; an update keeps order, on or off, and options
- Words: "Add Mod…" / « Ajouter un mod… », "Remove Mod" / « Retirer le mod »
- Access: ⌘O adds, ⌘⌫ removes after asking, the file goes to the Trash
Status: done

### S-011 Turn mods on and order them
As the player, I switch mods on for a profile and drag them into order.
Screens: mods
Depends: S-010
Acceptance:
- [unit] The list becomes `profile.xml` in order, the higher mod first.
- [unit] Order rules and conflicts in mod.xml are shown before Play.
- [live] NinoStyle Chibi, NinoStyle Battle and Enhanced Stock UI play together.
UX:
- Flow: switch in the row → on for this profile; drag a row, or ⌥⌘↑ and ⌥⌘↓ → new order → used at the next Play
- Surface: inline in the Mods list, with the profile's name and picker above it
- States: a problem shows in the row ("Needs X", "Doesn't work with X", "Must be above X") and Play says how many, without blocking
- Words: "Higher mods win" / « Les mods du haut l'emportent », "Fix Order" / « Corriger l'ordre »
- Access: Space switches the selected mod; every move is announced and can be undone
Status: done

### S-012 Choose a mod's options
As the player, I choose a mod's options with its own descriptions and pictures.
Screens: mod-options
Depends: S-011
Acceptance:
- [unit] Values are kept per profile; options that depend on another follow it.
- [unit] A mod's `FFNxConfig` changes settings only while it is on, and never the player's own choice on disk.
UX:
- Flow: select a mod → its options in the inspector → change → saved at once, used at the next Play
- Surface: inspector of the Mods page
- States: no options; an option that another one turns off is dimmed and says which; "Takes effect the next time you play" while the game runs
- Words: "Options" / « Options », "Use Defaults" / « Valeurs par défaut »; a mod's own names and descriptions stay as its author wrote them
- Access: switches and pickers, with the description read as help; a preview picture has the choice's name as its label
Status: done

### S-013 Browse the 7th Heaven catalog
As the player, I search the catalog by name and category and read about a mod.
Screens: browse
Depends: S-001
Acceptance:
- [unit] Reads both catalogs and keeps the last good copy for offline use.
- [snap] List, details, offline.
UX:
- Flow: Browse in the sidebar → catalog list → type in the search field or pick a category → select a mod → read about it in the inspector
- Surface: the Browse page, a list with an inspector, like Mods; search in the toolbar (⌘F), category and sort (Name, Newest, Size) beside it
- States: loading; list; nothing found, with Clear Search; offline "Showing the catalog from <date>" with Try Again; no copy and offline, with Try Again
- Words: "Browse" / « Parcourir », "Catalog" / « Catalogue », "Open Web Page" / « Ouvrir la page web »; a mod's own text stays as its author wrote it
- Access: rows read name, author, size and state; the catalog is fetched only when the page opens or on Refresh (⌘R)
Status: done

### S-014 Download a mod from the catalog
As the player, I click Get and the mod downloads into my library.
Screens: browse
Depends: S-010, S-013
Acceptance:
- [unit] Direct and Google Drive links, the latter with its large-file page; others open in the browser.
- [self] Downloads resume and cancel; a broken file never joins the library.
UX:
- Flow: Get → progress in the row and the inspector → the mod joins the library, off in every profile → Show in Mods
- Surface: inline on Browse; downloads go on when the page changes, and the sidebar's Browse row counts them
- States: Get (with size); waiting; downloading, with Pause and Cancel; paused, with Resume; adding; In Library; failed, with why and Try Again; "Open Web Page" when the link needs a browser, then "drop the file here"
- Words: "Get" / « Obtenir », "In Library" / « Dans la bibliothèque », "Pause" / « Pause », "Resume" / « Reprendre »
- Access: progress is announced at the start and the end, not at every percent; quitting keeps what was downloaded
Status: done

### S-015 Know what won't work before I download it
As the player, I see which mods need Windows code before I get them.
Screens: browse, mods
Depends: S-010, S-013
Acceptance:
- [unit] Finds DLL and plugin mods from mod.xml and the file list, without downloading the whole mod when the server allows it.
- [unit] A mod we couldn't check says so; it is never called compatible.
UX:
- Flow: select a mod in Browse → we check it → the answer shows above Get, before the download
- Surface: one line in the inspector, and a mark in the row once known
- States: checking; "Needs Windows code; FF7 Launcher Plus can't run it" (Get stays, as a secondary button); "No Windows code found"; "Couldn't check before downloading", and why
- Words: never "compatible" or "works": we only say what we found
- Access: a symbol and words, never color alone
Status: done

### S-016 Update my mods
As the player, I see which mods have a newer version and update them, keeping my options.
Screens: mods
Depends: S-014
Acceptance:
- [unit] Compares catalog versions as 7th Heaven does (1.596 against 1.6).
UX:
- Flow: Mods shows "Update" on rows with a newer version → Update, or Update All → download → files replaced, order, on or off and options kept
- Surface: inline in the Mods list and inspector, with the two versions ("1.5 → 1.6") and the release notes
- States: up to date (nothing shown); update available; updating; failed, the old version still there; while the game runs, "Updates after you quit the game"
- Words: "Update" / « Mettre à jour », "Update All" / « Tout mettre à jour »
- Access: never updates by itself; the count is read with the sidebar's Mods row
Status: done

## M3 Comfort (0.3.0)

### S-020 Controls
As the player, I set the keyboard keys and the controller's rumble for a profile.
The engine has no file for the controller's buttons: they are changed in the game, under Config > Controller, and the tab says so.
Screens: settings-controls
Depends: S-007
Acceptance:
- [unit] Reads and writes the engine's `keymap.txt`; the standard keys write no file, and a key belongs to one button only.
- [unit] A profile saved before this story still opens, with the standard keys; duplicating a profile keeps its keys.
- [self] Changing a key writes it at the next Play, for that profile only; Reset puts the standard keys back.
- [live] The game logs that it read the changed keys.
- [manual] The owner plays with a changed key, and feels the rumble on a controller.
UX:
- Flow: Settings → Controls → Change on a button's row → "Press a key…" → the key is set. Add gives a second key; Reset to Standard puts all back
- Surface: a Settings tab, Controls, after Sound, with the same profile header
- Sections: Move (Up, Down, Left, Right); Buttons (OK ○, Cancel ×, Menu △, Square □, L1, R1, L2, R2, L3, R3, Select, Start); Controller (Rumble: Off, Light, Strong)
- States: standard; changed (the row has its own reset); waiting for a key; a key moved from another button ("K was OK. OK still has Return."); a button left with no key (said in orange on its row); a key that can't be used (Esc, F1, or with ⌘); while the game runs, "Takes effect the next time you play"
- Words: "Controls" / « Commandes », "Change" / « Modifier », "Add" / « Ajouter », "Reset to Standard" / « Rétablir les touches standard », "Rumble" / « Vibrations », "Press a key…" / « Appuyez sur une touche… »
- Access: key names follow the Mac's keyboard layout (a key is a place on the keyboard, and its letter differs on a French one); VoiceOver reads "OK, Return or K"; Esc stops waiting; waiting ends when the tab or window closes
Status: todo

### S-021 Rebuild when there's a better recipe
As the player, I'm told when a newer tested build exists and rebuild in one click, keeping everything.
Screens: play
Depends: S-004
Acceptance:
- [unit] Compares recipe versions; saves, mods and profiles are untouched.
- [unit] The old game stays and plays until the new one passes its checks; it is deleted only after that, and never while it runs.
- [self] With an older game, Play works and the card offers the new one; a failed or canceled rebuild leaves Play as it was.
UX:
- Flow: Play shows a quiet card under the Play button, "A newer tested build is available" → Rebuild → the same progress as the first build → "Ready to play"
- Surface: inline on the Play page, below Play, never in front of it; nothing pops up and nothing builds by itself
- States: up to date (nothing shown); available, with one line on what changed, the time and the space needed; rebuilding (Play still works with the old game); failed or canceled ("Your last working game wasn't changed"); ready; while the game runs, the finished build waits for it to end
- Words: "A newer tested build is available" / « Une nouvelle version testée du jeu est disponible », "Rebuild" / « Recompiler », "Your saves, mods and profiles stay as they are." / « Vos sauvegardes, vos mods et vos profils ne changent pas. »
- Access: Play keeps Return; Rebuild is a secondary button
Status: done

### S-022 Import saves
As the player, I bring PC saves (from Steam, 7th Heaven or a downloaded pack) into a profile.
Screens: profiles, import-saves
Depends: S-006
Acceptance:
- [unit] Copies the save files and leaves the originals alone; a file, a folder, a .zip, a .7z and a .rar all work.
- [unit] Reads what each file holds (saves used, level, place, time) and tells an empty slot from a damaged one by its checksum.
- [unit] Never overwrites without a save backup made first; if the backup or one copy fails, the profile's saves are as they were.
- [self] Import into an empty profile keeps the file numbers; into a used one, taken numbers go to a free one.
- [live] An imported save loads in the game.
UX:
- Flow: Profiles → Import Saves… → choose files, a folder or an archive (or drop them on the sheet) → a list of the save files found → Import → "Imported 10 files with 143 saves."
- Surface: a sheet on the Profiles page, for the selected profile, named in the title; also in the Profile menu and the row's context menu
- Row: checkbox, "Game 6" (the game's own number: save05.ff7 is Game 6), "15 saves, the latest at Icicle Inn, level 43, 21:14" (latest = longest play time), and a menu "Into" with Game 1 to Game 10; a taken one reads "Game 6 (replaces 3 saves)"
- Defaults: the same number when it is free, else the first free one, else the row is off. Two rows can't go into the same one
- States: nothing chosen yet (drop zone); reading; nothing found ("No FF7 saves here. They are files named save00.ff7 to save09.ff7."); a damaged save ("2 of 15 saves are damaged. The game will say so when you load them."); a file with nothing usable (off, can't be turned on); replaces something (says the current saves are backed up first); while the game runs, refused as restore is; failed, nothing changed
- Words: "Import Saves…" / « Importer des sauvegardes… », "Game 6" / « Partie 6 », "Into" / « Vers », "Import" / « Importer »
- Access: every row is one element for VoiceOver with its state; Return imports, Escape cancels
Status: done

### S-023 Get past the snowboard
As the player, I finish the Icicle Inn snowboard run without a crash.
Screens: none
Depends: S-005
Acceptance:
- [live] The run starts and plays for over 2 minutes of course time at 60 FPS without a crash. Checked 2026-12-14 with scripted keys (`docs/research/engine.md`).
- [manual] The owner finishes the run and reaches the field after it. Not done yet.
Status: todo

### S-024 Space used, and moving the data folder
As the player, I see what takes space and move the data to another disk.
Screens: settings-general
Depends: S-004
Acceptance:
- [self] The move keeps every file and can be canceled.
- [unit] The old folder is deleted only after every file is copied and checked; a move that stops halfway (a full disk, a drive pulled out, a quit) leaves the old folder in use and whole.
- [unit] Links are moved as links and never followed: your copy of FF7 is not copied.
- [self] When the drive with the data isn't connected, the app says so and waits: it never starts over with an empty folder.
UX:
- Flow: Settings → General → Storage shows the sizes → Move… → choose a folder → "Move 9 GB to Games?" → progress with Cancel → done, with the new place shown
- Surface: a Storage section in Settings > General; the missing-drive state is on the Play page
- Rows: Game, Mods, Profiles and saves, Downloads and build files, and the total; Show in Finder; Clear for downloads and build files only, which asks first
- States: counting; moving; canceled; failed (why, and that nothing was lost); not enough room (how much is needed); a folder that can't be used (inside the data folder, inside your copy of FF7, read-only, an iCloud folder); drive not connected ("Connect “Games”, then click Try Again", or Use a New Folder, which asks first); refused while the game runs, a build runs or a mod downloads
- Words: "Storage" / « Stockage », "Move…" / « Déplacer… », "Downloads and build files" / « Téléchargements et fichiers de compilation »
- Access: progress is read by VoiceOver; sizes in the Mac's own units
Status: todo

## M4 First public release (1.0.0)

### S-030 App icon
As the player, I recognize the app by its icon.
Screens: none
Depends: S-001
Acceptance:
- [manual] Reviewed in every look with `tools/icon_review.sh`.
Status: todo

### S-031 Signed, notarized release with updates
As the owner, I ship the app with `tools/release.sh`.
Screens: settings-updates
Depends: S-030
Acceptance:
- [manual] `tools/release.sh 1.0.0 --check` passes.
Status: todo

## Later
- Walk and run with the controller's stick (the engine's analogue controls).
- Import saves from a PlayStation memory card; find the Steam release's own saves by itself (where the 2026 release keeps them is unknown).
- `iros://` links from the web open in the app.
- Boosters (speed, no encounters) and save states from the app.
- RetroAchievements through AchievementsKit.
- A shared ModKit, when a second app needs it.

## Dropped
- Our own engine: GJ Materia already runs well.
- Wine and 7th Heaven itself (SummonKit's way): the native game replaces it.
