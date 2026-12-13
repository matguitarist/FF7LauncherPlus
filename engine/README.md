# Engine patches

Applied to the pinned GJ Materia before the build (`docs/research/engine.md`). GPL-3.0, like the engine.

| Patch | Applies to | Does |
| --- | --- | --- |
| `01-snowboard-thiscall.patch` | the GJ Materia clone | adds `thiscall_va_of`, ported from bhuiyah/ff7-recomp-android `b4afca96` |
| `02-ffnx-snowboard-hook.patch` | `external/FFNx`, after `tools/setup_mac.sh` (which resets that clone) | uses it for the snowboard model hook |
