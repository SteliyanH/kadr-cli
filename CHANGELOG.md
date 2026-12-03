# Changelog

All notable changes to kadr-cli are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/), and this project adheres to [Semantic Versioning](https://semver.org/).

## [0.4.0] - 2026-12-03

### Added

- **`kadr render --check` says what will make the render differ** from what
  the file asks for, each with a fix, using kadr 1.4's `Video.diagnose()`.
  Examples are a 60 fps clip in a 30 fps export, an HDR clip made SDR, a clip
  cropped by filling a frame of another shape, and the extra encode clip
  filters cost. With nothing to report it says "No problems found.". A render
  without `--check` prints the warnings to standard error first.
- **The MCP `render` tool** returns the same findings with `check: true`, and
  lists warnings after a render.

### Changed

- Requires kadr 1.4.0.

## [0.3.0] - 2026-12-01

### Added

- **`kadr mcp`** serves the commands to AI agents, as a Model Context
  Protocol server on standard input and output. Add it to Claude Code with
  `claude mcp add kadr -- kadr mcp`. It offers four tools:
  - `inspect`: the report, or its JSON.
  - `thumb`: up to 16 exact frames returned as images, so the agent can see
    what it rendered. It can also save one to a file.
  - `render`: renders a project file or document, with progress
    notifications. `check: true` checks it without rendering.
  - `project_file_format`: the project file reference, built into the
    binary.

  A tool's mistake comes back as the sentence the command prints, at its
  place, so the agent can correct itself. Cancelling a request stops it.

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
