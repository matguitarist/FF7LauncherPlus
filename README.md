# FF7 Launcher Plus

> [Version française](README.fr.md)

A Mac launcher and mod manager for Final Fantasy VII. It builds the game's native port on your Mac from your own
copy of the game, then plays it with your mods.

**In development.** There is no release yet, and nothing to download.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/play-dark.webp">
  <img src="docs/screenshots/play-light.webp" alt="FF7 Launcher Plus detecting local Steam and CrossOver copies of Final Fantasy VII">
</picture>

Unofficial: not affiliated with Square Enix, GJ Materia, FFNx or Tsunamods. It ships no game files.

## Credits

- [GJ Materia](https://github.com/goodjoeth/gj-materia), the native port this app builds.
- [FF7Recomp](https://github.com/bhuiyah/ff7-recomp-android), the recompilation it comes from.
- [FFNx](https://github.com/julianxhokaxhiu/FFNx), the game's renderer.
- [7th Heaven](https://github.com/tsunamods-codes/7th-Heaven) and [Tsunamods](https://github.com/tsunamods-codes), the mod manager and catalog we learn from.

## Build

`./build.sh` needs macOS 26, Apple silicon, and Xcode's tools. It installs `/Applications/FF7LauncherPlus.app` (`INSTALL_DIR=<folder> ./build.sh` installs elsewhere).

## License

GPL-3.0, like the engine. See [LICENSE](LICENSE).
