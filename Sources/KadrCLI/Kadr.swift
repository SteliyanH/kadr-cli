import ArgumentParser
import Foundation
import KadrCLIKit

@main
struct KadrCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "kadr",
        abstract: "Inspect, render and take frames from video, with kadr.",
        version: kadrCLIVersion,
        subcommands: [Inspect.self, Render.self, Thumb.self, MCP.self]
    )
}

struct Inspect: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show what a player hides: rotation, frame timing, HDR and the tracks.",
        discussion: """
            A player shows a portrait clip upright, plays a variable frame rate smoothly \
            and tone-maps HDR, so none of it is visible by watching. All of it changes what \
            an edit exports. Nothing is decoded, so a long file takes a moment, not a minute.
            """
    )

    @Argument(help: "The video or audio file.", completion: .file())
    var file: String

    @Flag(help: "Print JSON, for scripts and agents. Field names are stable.")
    var json = false

    func run() async throws {
        let report = try await Inspector.inspect(URL(fileURLWithPath: file), as: file)
        print(json ? try report.json() : report.text)
    }
}

struct Thumb: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Save the frame at a time as an image.",
        discussion: """
            The frame is exact, not the nearest keyframe, and upright: a portrait clip \
            gives a portrait image. The format follows the output's extension: \
            .png, .jpg, .heic or .tiff.
            """
    )

    @Argument(help: "The video file.", completion: .file())
    var file: String

    @Option(name: .shortAndLong, help: "Seconds (12.5) or minutes and seconds (1:02.5).")
    var at: String = "0"

    @Option(name: .shortAndLong, help: "Where to write it. Defaults to <name>-<time>.png here.", completion: .file())
    var output: String?

    @Option(name: .shortAndLong, help: "Scale to this many pixels wide, keeping the shape.")
    var width: Int?

    func run() async throws {
        let seconds = try parseTime(at)
        let input = URL(fileURLWithPath: file)
        let path = output ?? defaultName(for: input, at: seconds)
        let size = try await Thumbnailer.writeFrame(of: input, at: seconds, width: width, to: URL(fileURLWithPath: path))
        print("\(path)  \(size)")
    }

    /// `clip-12.5s.png`, in the current directory.
    func defaultName(for input: URL, at seconds: Double) -> String {
        var time = String(format: "%.3f", seconds)
        while time.hasSuffix("0") { time.removeLast() }
        if time.hasSuffix(".") { time.removeLast() }
        return "\(input.deletingPathExtension().lastPathComponent)-\(time)s.png"
    }
}

struct Render: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Export a video described in a file.",
        discussion: """
            Takes a project file written by hand or by a script ("kadr": 1, documented \
            in docs/project-file.md), or a document an app saved with kadr-persistence, \
            including a Kadr Studio project. A document's media is looked for at the \
            paths it names, then by file name next to the document and in each --media \
            folder, so a project made on an iPhone renders on a Mac.
            """
    )

    @Argument(help: "The project file or document.", completion: .file())
    var file: String

    @Option(name: .shortAndLong, help: "The MP4 to write. Defaults to <name>.mp4 here.", completion: .file())
    var output: String?

    @Option(name: .customLong("media"), help: "A folder to find a document's media in. Repeatable.", completion: .directory)
    var mediaFolders: [String] = []

    @Option(help: "The folder a document's images are kept in. Defaults to the document's folder.", completion: .directory)
    var images: String?

    @Flag(help: "Read the file and find its media, then say what would be rendered and anything that will make it differ, without rendering.")
    var check = false

    func run() async throws {
        let input = URL(fileURLWithPath: file)
        let loaded = try await RenderSource.load(
            input, as: file,
            media: mediaFolders.map { URL(fileURLWithPath: $0) },
            images: images.map { URL(fileURLWithPath: $0) }
        )
        if check {
            print(await Renderer.check(loaded.video, kind: loaded.kind))
            return
        }

        // Warnings go to standard error, so the result line stays the only output.
        for line in await Renderer.diagnostics(of: loaded.video, includingNotes: false) {
            FileHandle.standardError.write(Data((line + "\n").utf8))
        }

        let path = output ?? defaultName(for: input)
        let showProgress = isatty(fileno(stderr)) != 0
        let url = try await Renderer.render(loaded.video, to: URL(fileURLWithPath: path)) { fraction in
            guard showProgress else { return }
            FileHandle.standardError.write(Data(String(format: "\rRendering %3.0f%%", fraction * 100).utf8))
        }
        if showProgress { FileHandle.standardError.write(Data("\r\u{1B}[K".utf8)) }

        // The file as written, the same way `kadr inspect` reads it.
        print(Renderer.resultLine(try await Inspector.inspect(url, as: path)))
    }

    /// `project.kadr.json` gives `project.mp4`, in the current directory.
    func defaultName(for input: URL) -> String {
        var name = input.deletingPathExtension()
        if name.pathExtension == "kadr" { name = name.deletingPathExtension() }
        return name.lastPathComponent + ".mp4"
    }
}

struct MCP: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp",
        abstract: "Serve these commands to an AI agent, as an MCP server on standard input and output.",
        discussion: """
            Agents start it themselves; add it once. For Claude Code: \
            claude mcp add kadr -- kadr mcp. The tools are inspect, thumb (which returns \
            the frames as images, so the agent can see them), render and \
            project_file_format. Paths that aren't absolute are relative to the folder \
            the agent starts the server in.
            """
    )

    func run() async throws {
        let server = MCPServer()
        await server.serve(lines: FileHandle.standardInput.bytes.lines) { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    }
}
