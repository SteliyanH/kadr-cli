# Changelog

All notable changes to kadr-cli are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/), and this project adheres to [Semantic Versioning](https://semver.org/).

## [0.2.0] - 2026-12-01

### Added

- **`kadr render <file>`** exports a video described in a file. It takes two
  kinds:
  - **A project file** (`"kadr": 1`): JSON for writing by hand, by a script or
    by an agent. Times are in seconds, paths are relative to the file, and each
    key maps onto one kadr modifier. Reading is strict: an unknown key, a wrong
    type or a missing file is an error at its place, such as `clips[0]: unknown
    key "trimm". Did you mean "trim"?`. The format is in docs/project-file.md.
  - **A kadr-persistence document**, including a Kadr Studio project. It
    renders exactly as the app would. Media that isn't at the path the document
    names is found by file name next to the document or in a `--media` folder.
- **`kadr render --check`** reads the file and finds its media without
  rendering, then says what would be rendered.

## [0.1.0] - 2026-12-01

### Added

- **`kadr inspect <file>`** shows what a player hides: the size a video is
  stored at and the size it appears on screen, its rotation and mirroring,
  the frame rate it declares and the one measured from every frame's
  timestamp (so a variable frame rate shows), its colour tags and whether it
  is HDR, and each audio track's codec, sample rate and channels. Nothing is
  decoded. `--json` prints the same as JSON, with stable field names, for
  scripts and agents.
- **`kadr thumb <file> --at <time>`** saves the exact frame at a time, upright,
  as PNG, JPEG, HEIC or TIFF, optionally scaled with `--width`.
