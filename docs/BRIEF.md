# FF7 Launcher Plus

A native Apple silicon Mac launcher and mod manager for Final Fantasy VII: it builds the game's native port,
[GJ Materia](https://github.com/goodjoeth/gj-materia), on the player's own Mac from their own copy of the game,
then plays it with their mods. For one player who wants FF7 and its 7th Heaven mods without Wine.

Name in the UI: **FF7 Launcher Plus**. Folder, package and repo: `FF7LauncherPlus`. Bundle id:
`com.mathieuares.ff7launcherplus`. Name approved by the owner, 2026-12-12.

## Replaces
7th Heaven under Wine or CrossOver (SummonKit), and GJ Materia's own launcher. We keep its engine and don't write
our own: the engine is pinned to a tested commit plus a few small patches.

## Main jobs
1. **Set up once:** find my copy of FF7, check it, build the game on this Mac.
2. **Play:** one big Play button, with my profile's mods and settings; show the log if the game stops.
3. **Mod it:** browse the 7th Heaven catalog or add a file, turn mods on, order them, choose their options.

## Data
- **GameSource:** install folder (bookmark), where it was found, exe SHA-1, checked date. Read in place, never changed.
- **Engine:** recipe version, folder, built date. Shared by every profile.
- **Profile:** name, language, saves folder, settings, its mods (order, on or off, option values), last played, play time.
- **Mod:** name, author, version, catalog ID, file or folder, size, options, support (works, needs Windows code). One library, shared by profiles.

## Platforms
Mac only (Swift 6, SwiftUI, SwiftPM), Apple silicon, macOS 26 or later. The engine also exists for Android; not our job.

## Shape
One window with a sidebar: Play, Mods, Browse, Profiles, Log. Data in `~/Library/Application Support/FF7LauncherPlus`.
Internet only to fetch the pinned sources, the catalog and mods. No accounts in version one.

## System hooks
None in version one. Later: `iros://` links, Game Mode, a command line for agents.

## Reference
MMX, SM and Metroid Advance Launcher Plus for the build-on-your-Mac flow, Starseed for the mod list, 7th Heaven for
what mod authors expect. Research: `docs/research/engine.md`.

## Look
Native, dark first, accent Mako green. No Square Enix art ships in the app. English and French. _Decided by the agent._

## Not in version one
- FF8 and FF9. A shared "ModKit" waits until a second app needs it; our mod code stays in its own target until then.
- Mods that load Windows code (DLL or .NET plugins): the engine can't run them. We say so before the download.
- Making mods, RetroAchievements, iCloud saves, a prebuilt game download.

## Constraints
- The built game holds code made from the player's exe. Never commit, upload or share it, the exe, or the game's data.
- The engine is GPL-3.0. We ship patches to it, so this app is GPL-3.0 too. _Decided by the agent (house rule)._
- Its environment variables are test hooks, not a promise: only `EngineLaunch` may know them.
- Unofficial; not affiliated with Square Enix, GJ Materia, FFNx or Tsunamods. Credit and link them all.
