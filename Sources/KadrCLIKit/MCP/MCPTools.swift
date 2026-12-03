import CoreGraphics
import Foundation

extension MCPServer {

    // MARK: - Definitions

    private static let pathNote = "Absolute, or relative to the folder the server was started in."

    /// What `tools/list` returns. The descriptions are what an agent reads to
    /// decide when to call each tool, so they say what it's for, not only what it does.
    static let tools: [JSON] = [
        [
            "name": "inspect",
            "title": "Inspect a video",
            "description": """
                Read a video or audio file's facts without decoding it: its length, the size \
                it's stored at and the size it shows at, rotation and mirroring, the frame rate \
                it declares and the one measured from every frame (a variable frame rate shows \
                here), HDR and colour tags, and each track's codec. Use it on source clips \
                before editing, and on a render to check its size and length.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": ["type": "string", "description": .string("The video or audio file. \(pathNote)")],
                    "json": ["type": "boolean", "description": "Answer in JSON, with stable field names, instead of a short report."],
                ],
                "required": ["path"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
        [
            "name": "thumb",
            "title": "Look at frames",
            "description": .string("""
                See frames of a video: returns the exact frame at each time as an image, upright \
                as it plays, not the nearest keyframe. Use it to check a render: where a title \
                sits, what a filter did, the middle of a transition. Up to \(maxFrames) times in \
                one call. With `output`, also saves the frame to a file.
                """),
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": ["type": "string", "description": .string("The video file. \(pathNote)")],
                    "at": [
                        "description": "When: seconds (2.5), a time (\"1:02.5\"), or a list of either for several frames. Must be before the end.",
                        "anyOf": [
                            ["type": "number", "minimum": 0],
                            ["type": "string"],
                            ["type": "array", "items": ["anyOf": [["type": "number", "minimum": 0], ["type": "string"]]], "minItems": 1, "maxItems": .integer(maxFrames)],
                        ],
                    ],
                    "width": ["type": "integer", "minimum": 1, "description": .string("Scale each frame to this many pixels wide, keeping its shape. Without it, a frame's longer side is at most \(previewSide) pixels.")],
                    "output": ["type": "string", "description": .string("Also save the frame to this file: .png, .jpg, .heic or .tiff. Only with one time. \(pathNote)")],
                ],
                "required": ["path", "at"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "render",
            "title": "Render a video",
            "description": """
                Export a video described in a JSON file to MP4. The file is a kadr project file \
                (call project_file_format before writing one) or a document an app saved with \
                kadr-persistence. With check: true, reads the file and finds its media without \
                rendering, and says what would be rendered and anything that will make the result \
                differ, with a fix (a 60 fps clip in a 30 fps export, HDR made SDR); any mistake \
                comes back at its place, such as "clips[2].speed: 8 is outside 0.25…4". Check \
                first: a render takes a while. \
                Afterwards, look at the result with thumb.
                """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "path": ["type": "string", "description": .string("The project file or document. \(pathNote)")],
                    "output": ["type": "string", "description": .string("The .mp4 to write, replacing any file there. Defaults to the project's name with .mp4, next to it. \(pathNote)")],
                    "check": ["type": "boolean", "description": "Read and check the file without rendering."],
                    "media": ["type": "array", "items": ["type": "string"], "description": "Folders to look for a document's media in, when it isn't at the paths the document names."],
                    "images": ["type": "string", "description": "The folder a document's images are kept in. Defaults to the document's folder."],
                ],
                "required": ["path"],
                "additionalProperties": false,
            ],
            "annotations": ["readOnlyHint": false, "destructiveHint": true, "idempotentHint": true, "openWorldHint": false],
        ],
        [
            "name": "project_file_format",
            "title": "Project file format",
            "description": "The reference for kadr project files, the JSON that render takes: every key, its values and its default. Read it before writing a project file.",
            "inputSchema": ["type": "object", "properties": [:], "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false],
        ],
    ]

    static var projectFileFormat: String {
        """
        The project file format, for the render tool. `kadr render <file>` below is \
        the render tool with that path, and `--check` is check: true.

        """ + ProjectFileReference.markdown
    }

    static var toolNames: String {
        tools.compactMap { $0["name"]?.string }.joined(separator: ", ")
    }

    static let maxFrames = 16
    /// A frame's longer side when no width is asked for: enough to read a title,
    /// and well inside what a model looks at in full.
    static let previewSide = 1024

    // MARK: - Calls

    /// Runs a tool. A failure is a result with `isError`, carrying the same
    /// sentence the command prints, so the agent can read it and try again.
    func call(_ name: String, arguments: Any, progressToken: JSON?, notify: @escaping Notify) async -> JSON {
        do {
            var args = try JSONNode(value: arguments, path: "arguments").object()
            let content: [JSON]
            switch name {
            case "inspect": content = try await inspect(&args)
            case "thumb": content = try await thumb(&args)
            case "render": content = try await render(&args, progressToken: progressToken, notify: notify)
            default:
                try args.finish()
                content = [Self.text(Self.projectFileFormat)]
            }
            return ["content": .array(content), "isError": false]
        } catch {
            let message = (error as? CLIError)?.description ?? error.localizedDescription
            return ["content": [Self.text(message)], "isError": true]
        }
    }

    static func text(_ text: String) -> JSON {
        ["type": "text", "text": .string(text)]
    }

    func url(_ path: String) -> URL {
        let expanded = (path as NSString).expandingTildeInPath
        // Not URL(fileURLWithPath:relativeTo:), which takes a base without a
        // trailing slash for a file and resolves next to it.
        let url = expanded.hasPrefix("/") ? URL(fileURLWithPath: expanded) : directory.appendingPathComponent(expanded)
        return url.standardizedFileURL
    }

    private func inspect(_ args: inout JSONNode.Object) async throws -> [JSON] {
        let path = try args.required("path", "the file to inspect").string()
        let json = try args.optional("json")?.bool() ?? false
        try args.finish()
        let report = try await Inspector.inspect(url(path), as: path)
        return [Self.text(json ? try report.json() : report.text)]
    }

    private func thumb(_ args: inout JSONNode.Object) async throws -> [JSON] {
        let path = try args.required("path", "the video to take frames from").string()
        let at = try args.required("at", "the time of the frame, in seconds")
        let times = try (at.value is [Any] ? at.array() : [at]).map(Self.time)
        let width = try args.optional("width").map { node in
            let value = try node.number()
            guard value == value.rounded(), value >= 1, value <= 8192 else { throw node.fail("expected a whole number of pixels, 1 to 8192") }
            return Int(value)
        }
        let output = try args.optional("output")?.string()
        try args.finish()

        guard (1...Self.maxFrames).contains(times.count) else {
            throw CLIError.invalidProject("arguments.at", problem: "ask for 1 to \(Self.maxFrames) times")
        }
        if let output {
            guard times.count == 1 else {
                throw CLIError.invalidProject("arguments.output", problem: "a file holds one frame, so ask for one time")
            }
            try await Thumbnailer.writeFrame(of: url(path), at: times[0], width: width, to: url(output))
        }

        let input = url(path)
        var content: [JSON] = []
        for seconds in times {
            var frame = try await Thumbnailer.frame(of: input, at: seconds, as: path)
            let side = max(frame.width, frame.height)
            if let width {
                if width != frame.width { frame = try Thumbnailer.scaled(frame, toWidth: width) }
            } else if side > Self.previewSide {
                frame = try Thumbnailer.scaled(frame, toWidth: max(1, frame.width * Self.previewSide / side))
            }
            let data = try Thumbnailer.jpeg(frame)
            var label = "\(path) at \(Format.duration(seconds))"
            if times.count == 1, let output { label += ", saved to \(output)" }
            content.append(Self.text(label))
            content.append(["type": "image", "data": .string(data.base64EncodedString()), "mimeType": "image/jpeg"])
        }
        return content
    }

    /// Seconds, or a time as `parseTime` reads it.
    private static func time(_ node: JSONNode) throws -> Double {
        if let text = node.value as? String {
            do { return try parseTime(text) } catch { throw node.fail("\"\(text)\" is not a time. Use seconds (12.5) or minutes and seconds (1:02.5).") }
        }
        return try node.seconds()
    }

    private func render(_ args: inout JSONNode.Object, progressToken: JSON?, notify: @escaping Notify) async throws -> [JSON] {
        let path = try args.required("path", "the project file or document to render").string()
        let output = try args.optional("output")?.string()
        let check = try args.optional("check")?.bool() ?? false
        let media = try args.optional("media")?.array().map { try $0.string() } ?? []
        let images = try args.optional("images")?.string()
        try args.finish()

        let input = url(path)
        let loaded = try await RenderSource.load(input, as: path, media: media.map(url), images: images.map(url))
        if check {
            return [Self.text(await Renderer.check(loaded.video, kind: loaded.kind))]
        }
        let warnings = await Renderer.diagnostics(of: loaded.video, includingNotes: false)

        let target = output.map(url) ?? Self.defaultOutput(for: input)
        // Progress goes out in order, and all of it before the result.
        let (fractions, continuation) = AsyncStream.makeStream(of: Double.self, bufferingPolicy: .bufferingNewest(1))
        let reporter = Task {
            var progress = Progress(token: progressToken, notify: notify)
            for await fraction in fractions { await progress.report(fraction) }
        }
        do {
            try await Renderer.render(loaded.video, to: target) { continuation.yield($0) }
            continuation.yield(1)
            continuation.finish()
            await reporter.value
        } catch {
            continuation.finish()
            await reporter.value
            throw error
        }

        let report = try await Inspector.inspect(target, as: output ?? target.path)
        var text = "Rendered \(Renderer.resultLine(report))\n\n\(report.text)"
        if !warnings.isEmpty { text += "\n\nWarnings:\n" + warnings.joined(separator: "\n") }
        return [Self.text(text)]
    }

    /// `holiday.kadr.json` gives `holiday.mp4`, next to it.
    static func defaultOutput(for input: URL) -> URL {
        var name = input.deletingPathExtension()
        if name.pathExtension == "kadr" { name = name.deletingPathExtension() }
        return name.appendingPathExtension("mp4")
    }

    /// Sends `notifications/progress` in whole percents, when the client asked
    /// for progress with a token. Each one is above the last, as the protocol requires.
    struct Progress {
        let token: JSON?
        let notify: Notify
        private var sent = -1

        init(token: JSON?, notify: @escaping Notify) {
            self.token = token
            self.notify = notify
        }

        mutating func report(_ fraction: Double) async {
            guard let token else { return }
            let percent = min(100, max(0, Int(fraction * 100)))
            guard percent > sent else { return }
            sent = percent
            await notify([
                "jsonrpc": "2.0",
                "method": "notifications/progress",
                "params": ["progressToken": token, "progress": .integer(percent), "total": 100, "message": "Rendering"],
            ])
        }
    }
}
