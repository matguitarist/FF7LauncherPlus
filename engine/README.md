# Engine patches

Applied to the pinned GJ Materia before the build (`docs/research/engine.md`). GPL-3.0, like the engine.
`build.sh` copies this folder into the app (`Contents/Resources/engine-patches`). The recipe (`BuildRecipe.swift`) lists them in
the order 00, 01, 03, then 02 after the setup. Changing a patch changes the recipe's fingerprint: bump `BuildRecipe.current.version`
and add the new fingerprint to `BuildToolsTests.known` in the same commit.

| Patch | Applies to | When | Does |
| --- | --- | --- | --- |
| `00-pin-nfsu2.patch` | the GJ Materia clone | right after the clone | pins the one dependency that followed `main` |
| `01-snowboard-thiscall.patch` | the GJ Materia clone | right after the clone | adds `thiscall_va_of`, ported from bhuiyah/ff7-recomp-android `b4afca96` |
| `02-ffnx-snowboard-hook.patch` | `external/FFNx` | after `tools/setup_mac.sh`, which resets that clone | uses it for the snowboard model hook |
| `03-fullscreen.patch` | the GJ Materia clone | right after the clone | `FF7_FULLSCREEN=1` starts in full screen when the launcher is skipped |
