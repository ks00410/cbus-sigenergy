# Changelog


## [3.1.0] - 2026-12-30
### Changed
- Change-only writes: a User Parameter is written only when its value changed (each write is a bus event). About 7 of 33 writes a minute were unchanged (measured 2026-12-30). A new check in `test/test_sigenergy.lua` fails on 3.0.0.
