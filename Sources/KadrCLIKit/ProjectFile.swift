import AppKit
import AVFoundation
import CoreMedia
import Foundation
import Kadr

/// A video written by hand, by a script or by an agent, as JSON:
///
/// ```json
/// {
///   "kadr": 1,
///   "preset": "cinema",
///   "clips": [
///     { "video": "clips/a.mov", "trim": [2, 8] },
///     { "transition": "dissolve", "duration": 0.5 },
///     { "image": "title.png", "duration": 3 }
///   ],
///   "overlays": [ { "text": "Day one", "size": 96, "position": "bottom" } ],
///   "audio": [ { "audio": "music.m4a", "volume": 0.6, "fadeOut": 2 } ]
/// }
/// ```
///
/// Times are seconds and paths are relative to the file. Each key maps onto
/// one kadr modifier, so the Swift it stands for is never in doubt; docs/project-file.md
/// lists them. Reading is strict: an unknown key is an error, not a no-op.
enum ProjectFile {
    static let version = 1

    static func video(from root: JSONNode, relativeTo directory: URL) async throws -> Video {
        try await Reader(directory: directory).video(root)
    }
}

private struct Reader {
    let directory: URL

    func video(_ root: JSONNode) async throws -> Video {
        var top = try root.object()
        let version = try top.required("kadr", "the format version, \(ProjectFile.version)").number()
        guard version == Double(ProjectFile.version) else {
            throw CLIError.invalidProject("kadr", problem: "this kadr reads version \(ProjectFile.version) files, not \(Format.plain(version))")
        }
        _ = top.optional("$schema")   // for editors that validate; not read
        let preset = try top.optional("preset").map(preset) ?? .auto
        let quality = try top.optional("quality").map(quality)

        let clipNodes = try top.required("clips", "the list of clips to play, in order").array()
        guard !clipNodes.isEmpty else { throw CLIError.invalidProject("clips", problem: "there are no clips to play") }
        var clips: [any Clip] = []
        for node in clipNodes { clips.append(try await clip(node)) }
        try checkTransitions(clipNodes, clips)

        let overlays = try top.optional("overlays")?.array().map(overlay) ?? []
        let tracks = try top.optional("audio")?.array().map(audioTrack) ?? []
        let captions = try top.optional("captions")?.array().map(caption) ?? []
        try top.finish()

        var video = Video { clips }.preset(preset)
        if let quality { video = video.quality(quality) }
        if !tracks.isEmpty { video = video.audio { for track in tracks { track } } }
        for apply in overlays { video = apply(video) }
        if !captions.isEmpty { video = video.captions(captions) }
        return video
    }

    /// A transition joins two clips, so it can't open, close or follow another.
    func checkTransitions(_ nodes: [JSONNode], _ clips: [any Clip]) throws {
        for (index, clip) in clips.enumerated() where clip is Transition {
            if index == 0 || index == clips.count - 1 {
                throw nodes[index].fail("a transition goes between two clips, so it can't be \(index == 0 ? "first" : "last")")
            }
            if clips[index - 1] is Transition {
                throw nodes[index].fail("two transitions in a row; put a clip between them")
            }
        }
    }

    // MARK: - Output

    func preset(_ node: JSONNode) throws -> Preset {
        if node.value is String {
            return try node.choice([
                "auto": .auto, "reelsAndShorts": .reelsAndShorts, "tiktok": .tiktok,
                "square": .square, "cinema": .cinema,
            ])
        }
        var object = try node.object()
        let width = try pixels(object.required("width", "the width in pixels"))
        let height = try pixels(object.required("height", "the height in pixels"))
        let fps = try object.optional("fps").map { try wholeNumber($0, in: 1...240) } ?? 30
        let codec = try object.optional("codec")?.choice(["h264": Codec.h264, "hevc": .hevc]) ?? .h264
        try object.finish()
        return .custom(width: width, height: height, frameRate: fps, codec: codec)
    }

    func pixels(_ node: JSONNode) throws -> Int {
        let value = try wholeNumber(node, in: 16...8192)
        guard value.isMultiple(of: 2) else { throw node.fail("video encoders need an even number of pixels, not \(value)") }
        return value
    }

    func wholeNumber(_ node: JSONNode, in range: ClosedRange<Int>) throws -> Int {
        let value = try node.number()
        guard value.rounded() == value, range.contains(Int(value)) else {
            throw node.fail("expected a whole number from \(range.lowerBound) to \(range.upperBound)")
        }
        return Int(value)
    }

    func quality(_ node: JSONNode) throws -> ExportQuality {
        if node.value is String { return try node.choice(["automatic": ExportQuality.automatic]) }
        var object = try node.object()
        let quality: ExportQuality
        if let bitrate = object.optional("bitrate") {
            quality = .bitrate(try wholeNumber(bitrate, in: 10_000...500_000_000))
        } else if let size = object.optional("fileSize") {
            quality = .fileSize(bytes: try wholeNumber(size, in: 10_000...Int(Int32.max)))
        } else {
            throw node.fail("expected \"automatic\", {\"bitrate\": bits per second} or {\"fileSize\": bytes}")
        }
        try object.finish()
        return quality
    }

    // MARK: - Clips

    func clip(_ node: JSONNode) async throws -> any Clip {
        var object = try node.object()
        let kinds = ["video", "image", "transition"].filter(object.has)
        guard kinds.count == 1 else {
            throw node.fail("a clip is {\"video\": path}, {\"image\": path} or {\"transition\": name}, " + (kinds.isEmpty ? "and this is none of them" : "not several at once"))
        }
        switch kinds[0] {
        case "video": return try await videoClip(&object)
        case "image": return try imageClip(&object)
        default: return try transition(&object)
        }
    }

    func videoClip(_ object: inout JSONNode.Object) async throws -> any Clip {
        let node = try object.required("video", "the video file")
        let url = try file(node)
        let length = try await self.length(of: url, node)
        var clip = VideoClip(url: url)
        // Always trimmed, to the whole file when no trim is given: an untrimmed
        // VideoClip's length is unknown until export, and kadr needs it to place
        // a transition next to the clip.
        if let trim = object.optional("trim") {
            let range = try trim.timeRange()
            guard range.upperBound <= length + 0.001 else {
                throw trim.fail("ends at \(Format.plain(range.upperBound)) s, but \(url.lastPathComponent) is \(Format.duration(length)) long")
            }
            clip = clip.trimmed(to: range)
        } else {
            clip = clip.trimmed(to: 0...length)
        }
        if let speed = object.optional("speed") {
            clip = clip.speed(.flat(try speed.number(in: 0.25...4, "the speeds kadr can play")))
        }
        if try object.optional("reversed")?.bool() == true { clip = clip.reversed() }
        if try object.optional("muted")?.bool() == true { clip = clip.muted() }
        if let audio = object.optional("audio") { clip = clip.withAudio(try file(audio)) }
        if let filters = object.optional("filters") {
            for filter in try filters.array().map(filter) { clip = clip.filter(filter) }
        }
        if let transform = object.optional("transform") { clip = clip.transform(try self.transform(transform)) }
        if let opacity = object.optional("opacity") { clip = clip.opacity(try opacity.number(in: 0...1, "from transparent to opaque")) }
        if let at = object.optional("at") { clip = clip.at(time: try at.seconds()) }
        try object.finish()
        return clip
    }

    func imageClip(_ object: inout JSONNode.Object) throws -> any Clip {
        let image = try self.image(object.required("image", "the image file"))
        let duration = try object.optional("duration")?.duration() ?? 3
        var clip = ImageClip(image, duration: duration)
        if let audio = object.optional("audio") { clip = clip.withAudio(try file(audio)) }
        if let transform = object.optional("transform") { clip = clip.transform(try self.transform(transform)) }
        if let opacity = object.optional("opacity") { clip = clip.opacity(try opacity.number(in: 0...1, "from transparent to opaque")) }
        if let at = object.optional("at") { clip = clip.at(time: try at.seconds()) }
        try object.finish()
        return clip
    }

    func transition(_ object: inout JSONNode.Object) throws -> any Clip {
        let kind = try object.required("transition", "").choice(["dissolve": 0, "fade": 1, "slide": 2])
        let duration = try object.required("duration", "how long the transition lasts, in seconds").duration()
        let direction = object.optional("direction")
        try object.finish()
        switch kind {
        case 0, 1:
            if let direction { throw direction.fail("only a slide has a direction") }
            return kind == 0 ? Transition.dissolve(duration: duration) : Transition.fade(duration: duration)
        default:
            let side = try direction?.choice([
                "fromLeft": SlideDirection.fromLeft, "fromRight": .fromRight, "fromTop": .fromTop, "fromBottom": .fromBottom,
            ]) ?? .fromLeft
            return Transition.slide(direction: side, duration: duration)
        }
    }

    /// `"mono"`, or one key and its value: `{"saturation": 0}`.
    func filter(_ node: JSONNode) throws -> Filter {
        if node.value is String {
            return try node.choice([
                "mono": Filter.mono, "sepia": .sepia(), "vignette": .vignette(), "gaussianBlur": .gaussianBlur(),
                "sharpen": .sharpen(), "zoomBlur": .zoomBlur(), "glow": .glow(),
            ])
        }
        let object = try node.object()
        guard object.values.count == 1, let key = object.values.keys.first else {
            throw node.fail("a filter is a name, \"mono\", or one name and its value, {\"saturation\": 0}")
        }
        let value = JSONNode(value: object.values[key]!, path: "\(node.path).\(key)")
        switch key {
        case "brightness": return .brightness(try value.number(in: -1...1, "from black to white"))
        case "contrast": return .contrast(try value.number(in: 0...4, "where 1 is unchanged"))
        case "saturation": return .saturation(try value.number(in: 0...4, "where 0 is grey and 1 unchanged"))
        case "exposure": return .exposure(try value.number(in: -10...10, "in stops"))
        case "sepia": return .sepia(intensity: try value.number(in: 0...1, "the strength"))
        case "vignette": return .vignette(intensity: try value.number(in: 0...1, "the strength"))
        case "glow": return .glow(intensity: try value.number(in: 0...1, "the strength"))
        case "gaussianBlur": return .gaussianBlur(radius: try value.number(in: 0...500, "the radius in pixels"))
        case "sharpen": return .sharpen(amount: try value.number(in: 0...2, "the strength"))
        case "zoomBlur": return .zoomBlur(amount: try value.number(in: 0...500, "in pixels"))
        case "lut":
            let url = try file(value)
            do { return .lut(try LUT(url: url)) } catch { throw value.fail("can't read the LUT: \(error.localizedDescription)") }
        case "chromaKey":
            var key = try value.object()
            let color = try self.color(key.required("color", "the colour to remove, such as \"#00FF00\""))
            let threshold = try key.optional("threshold")?.number(in: 0...1, "how far from the colour still counts") ?? 0.35
            try key.finish()
            return .chromaKey(ChromaKey(color: color, threshold: threshold))
        default:
            throw JSONNode(value: key, path: node.path).fail(
                "unknown filter \"\(key)\". Filters: brightness, contrast, saturation, exposure, sepia, mono, vignette, glow, gaussianBlur, sharpen, zoomBlur, lut, chromaKey"
            )
        }
    }

    // MARK: - Layout

    func transform(_ node: JSONNode) throws -> Transform {
        var object = try node.object()
        let center = try object.optional("center").map(position) ?? .center
        // Degrees for people; kadr's Transform takes radians, counter-clockwise.
        let degrees = try object.optional("rotation")?.number() ?? 0
        let scale = try object.optional("scale")?.number(in: 0.01...20, "where 1 is the clip's fitted size") ?? 1
        let anchor = try object.optional("anchor").map(anchor) ?? .center
        try object.finish()
        return Transform(center: center, rotation: degrees * .pi / 180, scale: scale, anchor: anchor)
    }

    /// `[x, y]` from the top-left, 0 to 1, or a name such as `"bottom"`.
    func position(_ node: JSONNode) throws -> Position {
        if node.value is String {
            return try node.choice([
                "topLeft": Position.topLeft, "top": .top, "topRight": .topRight, "left": .left, "center": .center,
                "right": .right, "bottomLeft": .bottomLeft, "bottom": .bottom, "bottomRight": .bottomRight,
            ])
        }
        let parts = try node.array()
        guard parts.count == 2 else { throw node.fail("expected [x, y], each from 0 (left, top) to 1 (right, bottom), or a name such as \"bottom\"") }
        return .normalized(x: try parts[0].number(), y: try parts[1].number())
    }

    func anchor(_ node: JSONNode) throws -> Anchor {
        try node.choice([
            "topLeft": Anchor.topLeft, "top": .top, "topRight": .topRight, "left": .left, "center": .center,
            "right": .right, "bottomLeft": .bottomLeft, "bottom": .bottom, "bottomRight": .bottomRight,
        ])
    }

    /// `"#RRGGBB"`, `[r, g, b]` from 0 to 1, or white, black, red, green or blue.
    func color(_ node: JSONNode) throws -> ColorComponents {
        if let text = node.value as? String {
            let named: [String: ColorComponents] = [
                "white": .init(r: 1, g: 1, b: 1), "black": .init(r: 0, g: 0, b: 0), "red": .init(r: 1, g: 0, b: 0),
                "green": .init(r: 0, g: 1, b: 0), "blue": .init(r: 0, g: 0, b: 1),
            ]
            if let color = named[text] { return color }
            guard text.count == 7, text.hasPrefix("#"), let rgb = UInt32(text.dropFirst(), radix: 16) else {
                throw node.fail("expected \"#RRGGBB\", [r, g, b] from 0 to 1, or white, black, red, green or blue")
            }
            return .init(r: Double(rgb >> 16 & 0xFF) / 255, g: Double(rgb >> 8 & 0xFF) / 255, b: Double(rgb & 0xFF) / 255)
        }
        let parts = try node.array()
        guard parts.count == 3 else { throw node.fail("expected [r, g, b], each from 0 to 1") }
        let values = try parts.map { try $0.number(in: 0...1, "a colour channel") }
        return .init(r: values[0], g: values[1], b: values[2])
    }

    // MARK: - Overlays

    func overlay(_ node: JSONNode) throws -> (Video) -> Video {
        var object = try node.object()
        let kinds = ["text", "image"].filter(object.has)
        guard kinds.count == 1 else {
            throw node.fail("an overlay is {\"text\": \"…\"} or {\"image\": path}")
        }
        if kinds[0] == "text" {
            let overlay = try textOverlay(&object)
            return { $0.overlay(overlay) }
        }
        let overlay = try imageOverlay(&object)
        return { $0.overlay(overlay) }
    }

    func textOverlay(_ object: inout JSONNode.Object) throws -> TextOverlay {
        let text = try object.required("text", "").string()
        var style = TextStyle(fontSize: 64, alignment: .center)
        if let size = object.optional("size") { style.fontSize = try size.number(in: 1...2000, "in pixels of the output") }
        if let weight = object.optional("weight") {
            style.weight = try weight.choice(["regular": TextStyle.Weight.regular, "medium": .medium, "bold": .bold])
        }
        if let color = object.optional("color") {
            let c = try self.color(color)
            style.color = NSColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1)
        }
        if let font = object.optional("font") { style.fontName = try font.string() }
        if let align = object.optional("align") {
            style.alignment = try align.choice(["leading": TextStyle.Alignment.leading, "center": .center, "trailing": .trailing])
        }
        if try object.optional("shadow")?.bool() == true { style.shadow = TextShadow() }

        var overlay = TextOverlay(text, style: style)
        if let position = object.optional("position") { overlay = overlay.position(try self.position(position)) }
        if let anchor = object.optional("anchor") { overlay = overlay.anchor(try self.anchor(anchor)) }
        if let opacity = object.optional("opacity") { overlay = overlay.opacity(try opacity.number(in: 0...1, "from transparent to opaque")) }
        if let during = object.optional("during") { overlay = overlay.visible(during: try during.timeRange()) }
        if let fade = object.optional("fadeIn") { overlay = overlay.animation(.fadeIn(duration: try fade.duration())) }
        try object.finish()
        return overlay
    }

    func imageOverlay(_ object: inout JSONNode.Object) throws -> ImageOverlay {
        let image = try self.image(object.required("image", "the image file"))
        var overlay = ImageOverlay(image)
        if let width = object.optional("width") {
            // A share of the frame's width, keeping the image's shape.
            let share = try width.number(in: 0.01...1, "a share of the frame's width")
            let aspect = image.size.height > 0 ? image.size.width / image.size.height : 1
            overlay = overlay.size(.aspectFit(within: .normalized(width: share, height: 1), sourceAspect: aspect))
        }
        if let position = object.optional("position") { overlay = overlay.position(try self.position(position)) }
        if let anchor = object.optional("anchor") { overlay = overlay.anchor(try self.anchor(anchor)) }
        if let opacity = object.optional("opacity") { overlay = overlay.opacity(try opacity.number(in: 0...1, "from transparent to opaque")) }
        if let during = object.optional("during") { overlay = overlay.visible(during: try during.timeRange()) }
        try object.finish()
        return overlay
    }

    // MARK: - Sound and captions

    func audioTrack(_ node: JSONNode) throws -> AudioTrack {
        var object = try node.object()
        var track = AudioTrack(url: try file(object.required("audio", "the audio file")))
        if let volume = object.optional("volume") { track = track.volume(try volume.number(in: 0...4, "where 1 is unchanged")) }
        if let fade = object.optional("fadeIn") { track = track.fadeIn(try fade.duration()) }
        if let fade = object.optional("fadeOut") { track = track.fadeOut(try fade.duration()) }
        if let ducking = object.optional("ducking") {
            track = track.ducking(try ducking.number(in: 0...1, "the volume while a clip's own sound plays"))
        }
        if let at = object.optional("at") { track = track.at(time: try at.seconds()) }
        if let duration = object.optional("duration") { track = track.duration(try duration.duration()) }
        try object.finish()
        return track
    }

    func caption(_ node: JSONNode) throws -> Caption {
        var object = try node.object()
        let text = try object.required("text", "what the caption says").string()
        let start = try object.required("start", "when it appears, in seconds").seconds()
        let endNode = try object.required("end", "when it goes, in seconds")
        let end = try endNode.seconds()
        guard end > start else { throw endNode.fail("a caption must end after it starts") }
        try object.finish()
        let time = { CMTime(seconds: $0, preferredTimescale: 600) }
        return Caption(text: text, timeRange: CMTimeRange(start: time(start), end: time(end)))
    }

    // MARK: - Files

    /// A path relative to the project file, or absolute, or from `~`.
    func file(_ node: JSONNode) throws -> URL {
        let path = (try node.string() as NSString).expandingTildeInPath
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : directory.appendingPathComponent(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
            throw node.fail("no file at \(url.standardizedFileURL.path)")
        }
        return url.standardizedFileURL
    }

    /// The length of a video file, which also proves it is one.
    func length(of url: URL, _ node: JSONNode) async throws -> Double {
        let asset = AVURLAsset(url: url)
        let tracks = try? await asset.loadTracks(withMediaType: .video)
        guard let tracks, !tracks.isEmpty, let duration = try? await asset.load(.duration),
              duration.isNumeric, duration.seconds > 0 else {
            throw node.fail("\(url.lastPathComponent) isn't a video kadr can read")
        }
        return duration.seconds
    }

    func image(_ node: JSONNode) throws -> NSImage {
        let url = try file(node)
        guard let image = NSImage(contentsOf: url), image.isValid else { throw node.fail("can't read \(url.lastPathComponent) as an image") }
        return image
    }
}
