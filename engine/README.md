# Engine patches

Applied to the pinned GJ Materia before the build (`docs/research/engine.md`). GPL-3.0, like the engine.

| Patch | Applies to | When | Does |
| --- | --- | --- | --- |
| `00-pin-nfsu2.patch` | the GJ Materia clone | right after the clone | pins the one dependency that followed `main` |
| `01-snowboard-thiscall.patch` | the GJ Materia clone | right after the clone | adds `thiscall_va_of`, ported from bhuiyah/ff7-recomp-android `b4afca96` |
| `02-ffnx-snowboard-hook.patch` | `external/FFNx` | after `tools/setup_mac.sh`, which resets that clone | uses it for the snowboard model hook |
| `03-fullscreen.patch` | the GJ Materia clone | right after the clone | `FF7_FULLSCREEN=1` starts in full screen when the launcher is skipped |
