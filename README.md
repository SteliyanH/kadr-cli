# kadr-cli

Command-line tools for video, built on [kadr](https://github.com/SteliyanH/kadr).

```console
$ kadr inspect IMG_0412.MOV
IMG_0412.MOV  48.2 MB  0:12.48

Video     HEVC, 1080×1920 on screen, stored 1920×1080 and rotated 90°
          30 fps declared, 24–30 fps measured: variable (341 frames)
          HDR (HLG), BT.2020 primaries, BT.2020 matrix
          29.9 Mbit/s
Audio     AAC, 44.1 kHz, stereo, 173 kbit/s
```

A player shows a portrait clip upright, plays a variable frame rate smoothly and
tone-maps HDR, so none of that is visible by watching. All of it changes what an
edit exports, and all of it is in the file. `kadr inspect` reads it from the
container without decoding a frame, so a long file takes a moment.

## Install

With [Homebrew](https://brew.sh):

```sh
brew tap steliyanh/kadr
brew trust --tap steliyanh/kadr     # Homebrew asks you to trust a tap that isn't its own
brew install kadr
```

Homebrew builds it from source, so it needs macOS 14 and Xcode 26 (Swift 6.2),
as building it yourself does:

```sh
git clone https://github.com/SteliyanH/kadr-cli.git
cd kadr-cli
swift build -c release
cp .build/release/kadr /usr/local/bin/   # or anywhere on your PATH
```

Or run it in place with `swift run kadr inspect clip.mov`.

## `kadr inspect <file>`

For each video track:

- **Size**: as stored, and as shown once the rotation is applied, which is the
  size kadr fits into the frame. Phones store portrait video as landscape pixels
  and a rotation.
- **Rotation and mirroring**: the clockwise turn a player applies, and whether
  the picture is flipped, as a front camera can store it.
- **Frame rate**: the rate the file declares, and the rate measured from every
  frame's timestamp. In low light an iPhone drops to 24 fps or below while still
  declaring 30. A rate is reported as variable when its fastest frames run more
  than 10% faster than its slowest; the rounding in a 29.97 fps file stays
  under that.
- **Colour**: primaries, transfer function and matrix, and whether it is HDR
  (HLG or PQ).
- **Codec and bit rate**.

For each audio track: codec, sample rate, channels and bit rate.

### `--json`

The same report as JSON, for scripts and agents:

```sh
kadr inspect clip.mov --json | jq '.video[0].frameTiming.isVariable'
```

Field names are stable: new fields are added, existing ones are not renamed or
removed. A field the file doesn't record (a colour tag, the bits per component)
is left out rather than guessed. The fields are documented on
[`MediaReport`](Sources/KadrCLIKit/MediaReport.swift).

## `kadr render <file>`

Exports a video described in a file:

```console
$ cat recap.kadr.json
{
  "kadr": 1,
  "preset": "reelsAndShorts",
  "clips": [
    {"video": "clips/beach.mov", "trim": [2, 8]},
    {"transition": "dissolve", "duration": 0.5},
    {"video": "clips/sunset.mov", "speed": 0.5, "filters": ["mono"]}
  ],
  "overlays": [{"text": "Day one", "size": 120, "weight": "bold", "position": [0.5, 0.8], "during": [0, 3]}],
  "audio": [{"audio": "music.m4a", "volume": 0.6, "fadeOut": 2}]
}
$ kadr render recap.kadr.json
recap.mp4  1080×1920  0:13.50  9.4 MB
```

It takes two kinds of file:

- **A project file** (`"kadr": 1`), written by hand, by a script or by an
  agent. Times are seconds and paths are relative to the file. Each key maps
  onto one kadr modifier. A key kadr doesn't know is an error at its place
  (`clips[0]: unknown key "trimm". Did you mean "trim"?`), never silently
  ignored. Every key is listed in [docs/project-file.md](docs/project-file.md).
- **A document an app saved with
  [kadr-persistence](https://github.com/SteliyanH/kadr-persistence)**, including
  a Kadr Studio project. It renders exactly as the app would, keyframes and
  all. A document made on an iPhone names media paths inside the app, so a file
  that isn't at its path is looked for by name next to the document and in each
  `--media` folder. Anything still missing is listed in one error.

Options:

- `-o, --output`: the MP4 to write. Defaults to `<name>.mp4` in the current
  directory.
- `--check`: read the file and find its media, then say what would be
  rendered and anything that will make the result differ from what the file
  asks for, each with a fix. It's quick, so a script or an agent can run it
  after every edit:

  ```console
  $ kadr render recap.kadr.json --check
  project file: 2 clips, 1 overlay, 1 audio track, 1080×1920 at 30 fps, 0:13.50
  warning [frameRateDowngrade] clip [0]: beach.mov is 59.94 fps and the export is 30 fps, so frames are dropped and motion is less smooth. Fix: …
  info [filterPreRender] clip [2]: This clip's filters are rendered in a pass of their own before the export, which costs one extra encode.
  ```

  The checks are kadr's
  [`Video.diagnose()`](https://steliyanh.github.io/kadr/articles/Diagnostics.md).
  `clip [2]` is `clips[2]` in a project file, and a fix is written as the kadr
  Swift modifier, which names the project file key to use. Without `--check`,
  warnings are printed to standard error before rendering.
- `--media <folder>`: where to look for a document's media. Repeatable.
- `--images <folder>`: where a document's images are kept. Defaults to the
  document's folder.

The line printed at the end is read back from the written file, not taken from
the request.

## `kadr thumb <file> --at <time>`

```console
$ kadr thumb IMG_0412.MOV --at 0:04.5 --width 540
IMG_0412-4.5s.png  540×960
```

Saves the frame at a time: the exact frame, not the nearest keyframe (which can
be seconds away), and upright, so a portrait clip gives a portrait image.

- `-a, --at`: seconds (`12.5`) or minutes and seconds (`1:02.5`). Defaults to
  the first frame.
- `-o, --output`: the file to write. The extension picks the format: `.png`,
  `.jpg`, `.heic` or `.tiff`. Defaults to `<name>-<time>s.png` in the current
  directory.
- `-w, --width`: scale to this many pixels wide, keeping the shape.

## `kadr mcp`: the tools for AI agents

`kadr mcp` serves these commands to an agent such as Claude Code, Codex or
Cursor, as a [Model Context Protocol](https://modelcontextprotocol.io) server.
The agent can then make a video and check it by looking at it: it writes a
project file, checks it, renders it, then looks at frames of the result.

Add it once. For Claude Code:

```sh
claude mcp add kadr -- kadr mcp
```

Other clients take the command `kadr` with the argument `mcp`. An app that
doesn't search your PATH, such as a desktop app, needs the full path, which
`which kadr` prints: `/opt/homebrew/bin/kadr` for a Homebrew install on Apple
silicon.

| Tool | What it does |
|---|---|
| `inspect` | The `kadr inspect` report, or its JSON |
| `thumb` | Returns up to 16 frames as images, so the agent can see them. It can also save one to a file. |
| `render` | Renders a project file or document, sending progress as it goes. `check: true` checks it without rendering. |
| `project_file_format` | The [project file reference](docs/project-file.md), which the agent reads before writing a project file |

Paths are absolute, or relative to the folder the agent starts the server in,
usually the project it's working on. A tool's mistake comes back as the
sentence the command would print, such as `arguments.at: "soon" is not a time`,
so the agent can correct itself.

Asked for "the first 2 seconds of `clips/bars.mp4`, a dissolve, then seconds 2
to 3.5 in black and white, with the title Hello near the top", Claude Code
called `project_file_format`, `inspect` on the clip, wrote this file, called
`render` with `check: true`, then rendered:

```json
{
  "kadr": 1,
  "preset": "tiktok",
  "clips": [
    { "video": "clips/bars.mp4", "trim": [0, 2] },
    { "transition": "dissolve", "duration": 0.5 },
    { "video": "clips/bars.mp4", "trim": [2, 3.5], "filters": ["mono"] }
  ],
  "overlays": [
    { "text": "Hello", "size": 140, "weight": "bold", "shadow": true,
      "position": [0.5, 0.12], "during": [0, 2] }
  ]
}
```

It then called `thumb` at 0.5, 1.75 and 2.5 seconds and read the frames back.
At 1.75 s, colour and grey were blended and the title was still on screen,
because the dissolve ends at 2 s. At 2.5 s the frame was fully black and white,
with no title.

## Contributing

Issues and pull requests are welcome. Contributions are accepted under kadr's
[Contributor License Agreement](https://github.com/SteliyanH/kadr/blob/main/CLA.md),
which you sign once, on your first pull request, for every kadr repository.

## License

Apache 2.0. See [LICENSE](LICENSE).
