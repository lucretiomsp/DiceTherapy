# Vendored DaisySP

- Source: https://github.com/electro-smith/DaisySP (main repo, MIT licence; see `LICENSE`)
- Commit: `2c72eaf9eac5fc0dca1919d65d606da907832618` (2026-09-28)
- Files are copied unmodified, keeping DaisySP's `Source/` layout.

| File | Used for |
|---|---|
| `Utility/dsp.h` | shared helpers (`fclamp`, `mtof`, ...) |
| `Synthesis/oscillator.{h,cpp}` | Phase 1 test tone; band-limited oscillators of the Phase 4 voices (`Kernel/DspBits.hpp` `Osc`) |
| `Control/adsr.{h,cpp}` | Phase 1 test tone envelope |

Only take files from the main (MIT) repo. Do **not** copy anything from DaisySP-LGPL.
To add a module: copy it from the same commit (or update all files to a new commit and note it here).
