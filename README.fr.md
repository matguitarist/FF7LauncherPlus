# FF7 Launcher Plus

> [English version](README.md)

Un lanceur et gestionnaire de mods pour Mac, pour Final Fantasy VII. Il compile le portage natif du jeu sur votre Mac
à partir de votre propre copie du jeu, puis le lance avec vos mods.

**En développement.** Il n’y a pas encore de version publiée, et rien à télécharger.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/play-dark.webp">
  <img src="docs/screenshots/play-light.webp" alt="FF7 Launcher Plus détectant les copies locales Steam et CrossOver de Final Fantasy VII">
</picture>

Non officiel : sans lien avec Square Enix, GJ Materia, FFNx ni Tsunamods. Il ne contient aucun fichier du jeu.

## Crédits

- [GJ Materia](https://github.com/goodjoeth/gj-materia), le portage natif que cette app compile.
- [FF7Recomp](https://github.com/bhuiyah/ff7-recomp-android), la recompilation dont il est issu.
- [FFNx](https://github.com/julianxhokaxhiu/FFNx), le moteur de rendu du jeu.
- [7th Heaven](https://github.com/tsunamods-codes/7th-Heaven) et [Tsunamods](https://github.com/tsunamods-codes), le gestionnaire de mods et le catalogue dont nous nous inspirons.

## Compilation

`./build.sh` demande macOS 26, un Mac Apple silicon et les outils de Xcode. Il installe `~/Applications/FF7LauncherPlus.app`.

## Licence

GPL-3.0, comme le moteur. Voir [LICENSE](LICENSE).
