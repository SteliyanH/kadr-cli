// Generated from docs/project-file.md by Tools/embed-docs.sh. Edit the document, then run the script.

enum ProjectFileReference {
    static let markdown = #"""
# The project file

A video described in JSON, for `kadr render`. Write it by hand, generate it
from a script, or have an agent write it. Each key stands for one
[kadr](https://github.com/SteliyanH/kadr) modifier, so you can always tell what
it will do.

```json
{
  "kadr": 1,
  "preset": "reelsAndShorts",
  "clips": [
    { "video": "clips/beach.mov", "trim": [2, 8] },
    { "transition": "dissolve", "duration": 0.5 },
    { "video": "clips/sunset.mov", "speed": 0.5, "filters": ["mono"] },
    { "transition": "fade", "duration": 1 },
    { "image": "photos/us.jpg", "duration": 3 }
  ],
  "overlays": [
    { "text": "Day one", "size": 120, "weight": "bold", "shadow": true,
      "position": [0.5, 0.8], "during": [0, 3], "fadeIn": 0.4 }
  ],
  "audio": [
    { "audio": "music.m4a", "volume": 0.6, "fadeOut": 2, "ducking": 0.25 }
  ]
}
```

```sh
kadr render holiday.kadr.json            # writes holiday.mp4
kadr render holiday.kadr.json --check    # finds the media and any problem, without rendering
```

- **Times** are seconds: `2`, `0.5`.
- **Paths** are relative to the project file. Absolute paths and `~` work too.
- **Reading is strict.** A key `kadr` doesn't know is an error that names its
  place and the nearest known key. A misspelling never silently does nothing:

  ```
  Error: clips[0]: unknown key "trimm". Did you mean "trim"?
  ```

  Wrong types, values out of range and missing files are reported the same
  way: `clips[2].speed: 8 is outside 0.25…4`, `clips[0].video: no file at …`.
- The **name** can be anything. `kadr render` tells a project file by its
  `"kadr"` key, and names the output after the file without `.kadr.json`.

## Top level

| Key | Value | Default |
|---|---|---|
| `kadr` | `1`, the format version. Required. | |
| `preset` | The output's size, frame rate and codec: a name, or an object. See [Presets](#presets). | `"auto"` |
| `quality` | `"automatic"`, `{"bitrate": 8000000}` in bits per second, or `{"fileSize": 8000000}` in bytes | `"automatic"` |
| `clips` | The clips, played in order. Required and not empty. | |
| `overlays` | Text and images over the whole video, in order, the last on top | none |
| `audio` | Music and other sound under the video | none |
| `captions` | Subtitles, as a track players can turn on: `[{"text": "Hi", "start": 0, "end": 2}]` | none |
| `$schema` | Ignored, for editors that validate | |

### Presets

| Name | Size | Frame rate | Codec |
|---|---|---|---|
| `auto` | 1080×1920 | 30 | H.264 |
| `reelsAndShorts` | 1080×1920 | 30 | HEVC |
| `tiktok` | 1080×1920 | 30 | H.264 |
| `square` | 1080×1080 | 30 | H.264 |
| `cinema` | 1920×1080 | 24 | H.264 |

Or an object: `{"width": 1280, "height": 720, "fps": 30, "codec": "hevc"}`. The
width and height must be even. `fps` defaults to 30 and `codec` to `"h264"`.

Every clip is scaled to fill the frame and centred. So when the default
vertical shape gets a landscape clip, the clip's sides are cut off. Choose the
preset for where the video is going.

## Clips

Each clip is one of three things: a video, an image or a transition.

### `{"video": path}`

| Key | Value | kadr |
|---|---|---|
| `trim` | `[start, end]`: the part of the file to play | `.trimmed(to:)` |
| `speed` | `0.25` to `4`: `0.5` is half speed, `2` double | `.speed(.flat(_:))` |
| `reversed` | `true` plays it backwards. Keep reversed clips short. | `.reversed()` |
| `muted` | `true` drops the clip's own sound | `.muted()` |
| `audio` | A file to play instead of the clip's own sound | `.withAudio(_:)` |
| `filters` | A list, applied in order. See [Filters](#filters). | `.filter(_:)` |
| `transform` | Position, scale and rotation. See [Transform](#transform). | `.transform(_:)` |
| `opacity` | `0` to `1` | `.opacity(_:)` |
| `at` | A start time: the clip plays on a layer above the others from then, instead of after the clip before it. Use it for picture-in-picture or green screen. | `.at(time:)` |

### `{"image": path}`

| Key | Value | kadr |
|---|---|---|
| `duration` | Seconds on screen | `ImageClip(_:duration:)`, default `3` |
| `audio`, `transform`, `opacity`, `at` | As for a video | |

### `{"transition": name, "duration": seconds}`

`"dissolve"`, `"fade"` (to black and back), or `"slide"`. A slide also takes
`"direction"`, one of `"fromLeft"` (the default), `"fromRight"`, `"fromTop"` or
`"fromBottom"`.

A transition goes **between** two clips: never first or last, never two in a
row. It must also be shorter than the clips on either side. A dissolve or a
slide overlaps its clips, so it shortens the video by its duration. A fade
doesn't.

### Filters

A name, for the ones that work without a value, or a name and its value:

```json
"filters": ["mono", {"contrast": 1.1}, {"lut": "looks/teal.cube"}]
```

| Filter | Value |
|---|---|
| `brightness` | `-1` to `1`, `0` unchanged |
| `contrast` | `0` to `4`, `1` unchanged |
| `saturation` | `0` (grey) to `4`, `1` unchanged |
| `exposure` | stops, `-10` to `10` |
| `sepia`, `vignette`, `glow` | strength, `0` to `1`. Alone, full strength. |
| `mono` | no value |
| `gaussianBlur` | radius in pixels. Alone, `10`. |
| `sharpen` | `0` to `2`. Alone, `0.4`. |
| `zoomBlur` | pixels. Alone, `20`. |
| `lut` | a `.cube` file |
| `chromaKey` | `{"color": "#00FF00", "threshold": 0.35}`: removes a colour, as a green screen. Put the clip over another with `at`. |

### Transform

```json
"transform": {"center": [0.96, 0.04], "scale": 0.3, "anchor": "topRight", "rotation": 0}
```

| Key | Value | Default |
|---|---|---|
| `center` | Where the anchor point goes: `[x, y]` from the top-left, `0` to `1`, or a name such as `"bottomRight"` | `"center"` |
| `scale` | `1` is the clip filling the frame | `1` |
| `rotation` | Degrees, counter-clockwise | `0` |
| `anchor` | The point of the clip that `center` places: `"topLeft"`, `"top"`, `"topRight"`, `"left"`, `"center"`, `"right"`, `"bottomLeft"`, `"bottom"` or `"bottomRight"` | `"center"` |

## Overlays

### `{"text": "…"}`

| Key | Value | Default |
|---|---|---|
| `size` | Font size in pixels of the output | `64` |
| `weight` | `"regular"`, `"medium"` or `"bold"` | `"regular"` |
| `color` | `"#RRGGBB"`, `[r, g, b]` from 0 to 1, or `white`, `black`, `red`, `green` or `blue` | white |
| `font` | A font name, such as `"Avenir-Heavy"` | the system font |
| `align` | `"leading"`, `"center"` or `"trailing"` | `"center"` |
| `shadow` | `true` for a drop shadow | none |
| `position` | `[x, y]` from the top-left, `0` to `1`, or a name such as `"bottom"` | `"center"` |
| `anchor` | The point of the text that `position` places | `"center"` |
| `opacity` | `0` to `1` | `1` |
| `during` | `[start, end]`: when it's on screen | the whole video |
| `fadeIn` | Seconds to fade in over | none |

### `{"image": path}`

| Key | Value |
|---|---|
| `width` | A share of the frame's width, `0.01` to `1`, keeping the image's shape. Without it, the image's own size. |
| `position`, `anchor`, `opacity`, `during` | As for text |

A logo in the bottom-right corner:

```json
{"image": "logo.png", "width": 0.2, "position": [0.96, 0.96], "anchor": "bottomRight", "opacity": 0.8}
```

## Audio

| Key | Value | kadr |
|---|---|---|
| `audio` | The file. Required. | `AudioTrack(url:)` |
| `volume` | `1` unchanged, `0` silent | `.volume(_:)` |
| `fadeIn`, `fadeOut` | Seconds | `.fadeIn(_:)`, `.fadeOut(_:)` |
| `ducking` | `0` to `1`: the volume while a clip's own sound plays | `.ducking(_:)` |
| `at` | When it starts | `.at(time:)` |
| `duration` | How long it plays | `.duration(_:)` |

Without `at` and `duration`, a track plays from the start for the whole video.

## Beyond this format

The format covers what can be written by hand. A
[kadr-persistence](https://github.com/SteliyanH/kadr-persistence) document,
saved by an app with `KadrCoding`, can hold everything a kadr composition can:
keyframe animation, speed curves, nested tracks, crops and per-clip volume.
`kadr render` renders those too.
"""#
}
