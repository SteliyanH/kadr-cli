import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import KadrCLIKit

/// What a client would see: requests in, replies and notifications out.
private actor Sent {
    var messages: [JSON] = []
    func add(_ message: JSON) { messages.append(message) }
}

private func request(_ id: Int, _ method: String, _ params: JSON = [:]) -> String {
    JSON.object(["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params]).line
}

/// A folder with a one-second movie, `a.mov`, served from that folder.
private struct Workspace {
    let folder: URL
    let server: MCPServer

    static func make() async throws -> Workspace {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kadr-cli-mcp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let movie = try await Fixtures.movie(times: Fixtures.times(fps: 10, to: 1), duration: 1)
        try FileManager.default.moveItem(at: movie, to: folder.appendingPathComponent("a.mov"))
        return Workspace(folder: folder, server: MCPServer(directory: folder))
    }

    /// Calls a tool and returns its result.
    func call(_ name: String, _ arguments: JSON, progress: JSON? = nil, sent: Sent? = nil) async throws -> JSON {
        var params: JSON = ["name": .string(name), "arguments": arguments]
        if let progress, case .object(var object) = params {
            object["_meta"] = ["progressToken": progress]
            params = .object(object)
        }
        let reply = await server.reply(to: request(1, "tools/call", params)) { await sent?.add($0) }
        return try #require(reply?["result"])
    }

    func write(_ name: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(name))
    }
}

private func texts(_ result: JSON) -> [String] {
    (result["content"]?.array ?? []).compactMap { $0["text"]?.string }
}

private func images(_ result: JSON) throws -> [CGImage] {
    try (result["content"]?.array ?? []).filter { $0["type"] == "image" }.map { content in
        #expect(content["mimeType"] == "image/jpeg")
        let base64 = try #require(content["data"]?.string)
        let data = try #require(Data(base64Encoded: base64))
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        return try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }
}

struct MCPProtocolTests {

    let server = MCPServer(directory: FileManager.default.temporaryDirectory)

    @Test func initializeAgreesOnAVersion() async throws {
        let asked = await server.reply(to: request(1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:]]))
        #expect(asked?["result"]?["protocolVersion"] == "2025-06-18")
        #expect(asked?["result"]?["serverInfo"]?["version"] == .string(kadrCLIVersion))
        #expect(asked?["result"]?["capabilities"]?["tools"] != nil)

        let unknown = await server.reply(to: request(2, "initialize", ["protocolVersion": "1999-01-01"]))
        #expect(unknown?["result"]?["protocolVersion"] == .string(MCPServer.protocolVersions[0]))
    }

    @Test func listsTheTools() async throws {
        let reply = await server.reply(to: request(1, "tools/list"))
        let tools = try #require(reply?["result"]?["tools"]?.array)
        #expect(tools.compactMap { $0["name"]?.string } == ["inspect", "thumb", "render", "project_file_format"])
        for tool in tools {
            #expect(tool["inputSchema"]?["type"] == "object")
            #expect(tool["description"]?.string?.isEmpty == false)
        }
    }

    @Test func answersPing() async {
        let reply = await server.reply(to: request(7, "ping"))
        #expect(reply == ["jsonrpc": "2.0", "id": 7, "result": [:]])
    }

    @Test func notificationsAndResponsesGetNoReply() async {
        #expect(await server.reply(to: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) == nil)
        #expect(await server.reply(to: #"{"jsonrpc":"2.0","id":3,"result":{}}"#) == nil)
    }

    @Test(arguments: [
        ("not json", -32700),
        ("[1, 2]", -32600),
        (#"{"jsonrpc":"2.0","id":1}"#, -32600),
        (#"{"jsonrpc":"2.0","id":1,"method":"resources/list"}"#, -32601),
        (#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"export"}}"#, -32602),
    ])
    func protocolErrors(line: String, code: Int) async {
        #expect(await server.reply(to: line)?["error"]?["code"] == .integer(code))
    }

    @Test func idsComeBackAsSent() async {
        let reply = await server.reply(to: #"{"jsonrpc":"2.0","id":"abc","method":"ping"}"#)
        #expect(reply?["id"] == "abc")
    }

    @Test func formatIsTheDocument() async throws {
        let docs = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/project-file.md")
        let document = try String(contentsOf: docs, encoding: .utf8)
        // The binary carries its own copy; Tools/embed-docs.sh makes it.
        #expect(ProjectFileReference.markdown + "\n" == document, "Run sh Tools/embed-docs.sh")

        let result = try await Workspace.make().call("project_file_format", [:])
        #expect(texts(result).first?.hasSuffix(document.trimmingCharacters(in: .newlines)) == true)
    }
}

struct MCPToolTests {

    @Test func inspectReportsTheFile() async throws {
        let workspace = try await Workspace.make()
        let report = try await workspace.call("inspect", ["path": "a.mov"])
        #expect(report["isError"] == false)
        #expect(texts(report).first?.contains("320×96") == true)

        let json = try await workspace.call("inspect", ["path": "a.mov", "json": true])
        let data = Data(try #require(texts(json).first).utf8)
        let decoded = try JSONDecoder().decode(MediaReport.self, from: data)
        #expect(decoded.video.first?.displaySize == .init(width: 320, height: 96))
    }

    @Test func thumbReturnsEachFrame() async throws {
        let workspace = try await Workspace.make()
        let result = try await workspace.call("thumb", ["path": "a.mov", "at": [0, "0:00.5"]])
        #expect(result["isError"] == false)
        #expect(texts(result) == ["a.mov at 0:00.00", "a.mov at 0:00.50"])
        let frames = try images(result)
        #expect(frames.map(\.width) == [320, 320])
        #expect(frames.map(\.height) == [96, 96])
    }

    @Test func thumbScalesAndSaves() async throws {
        let workspace = try await Workspace.make()
        let result = try await workspace.call("thumb", ["path": "a.mov", "at": 0.5, "width": 160, "output": "frame.png"])
        #expect(texts(result) == ["a.mov at 0:00.50, saved to frame.png"])
        #expect(try images(result).first?.width == 160)
        let saved = workspace.folder.appendingPathComponent("frame.png")
        let source = try #require(CGImageSourceCreateWithURL(saved as CFURL, nil))
        #expect(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width == 160)
    }

    @Test(arguments: [
        (#"{"path": "a.mov", "at": 5}"#, "0:05.00 is past the end of the video, which is 0:01.00 long."),
        (#"{"path": "a.mov", "at": "soon"}"#, #"arguments.at: "soon" is not a time. Use seconds (12.5) or minutes and seconds (1:02.5)."#),
        (#"{"path": "a.mov", "at": [0, 0.5], "output": "f.png"}"#, "arguments.output: a file holds one frame, so ask for one time"),
        (#"{"path": "a.mov", "at": []}"#, "arguments.at: ask for 1 to 16 times"),
        (#"{"path": "a.mov", "at": 0, "width": 0}"#, "arguments.width: expected a whole number of pixels, 1 to 8192"),
        (#"{"path": "a.mov"}"#, #"arguments: "at" is missing: the time of the frame, in seconds"#),
        (#"{"path": "a.mov", "at": 0, "size": 9}"#, #"arguments: unknown key "size". Known here: "at", "output", "path", "width""#),
        (#"{"path": "b.mov", "at": 0}"#, "No file at b.mov."),
    ])
    func thumbMistakes(arguments: String, message: String) async throws {
        let workspace = try await Workspace.make()
        let result = try await workspace.call("thumb", JSON(any: try JSONSerialization.jsonObject(with: Data(arguments.utf8))))
        #expect(result["isError"] == true)
        #expect(texts(result) == [message])
    }

    @Test func renderChecksThenRenders() async throws {
        let workspace = try await Workspace.make()
        try workspace.write("clip.kadr.json", """
            {"kadr": 1, "preset": {"width": 320, "height": 240, "fps": 10},
             "clips": [{"video": "a.mov"}, {"transition": "fade", "duration": 0.25}, {"video": "a.mov", "filters": ["mono"]}]}
            """)

        let check = try await workspace.call("render", ["path": "clip.kadr.json", "check": true])
        // The summary, then what diagnose() found: the 320×96 clips are cropped to
        // fill 320×240, and the filtered one costs an extra encode.
        let lines = try #require(texts(check).first).components(separatedBy: "\n")
        #expect(lines.first == "project file: 2 clips, 320×240 at 10 fps, 0:02.00")
        #expect(lines.dropFirst().map { $0.components(separatedBy: " clip ").first } == ["info [aspectFillCrop]", "info [filterPreRender]"])
        #expect(!FileManager.default.fileExists(atPath: workspace.folder.appendingPathComponent("clip.mp4").path))

        let sent = Sent()
        let result = try await workspace.call("render", ["path": "clip.kadr.json"], progress: "job", sent: sent)
        #expect(result["isError"] == false)
        let text = try #require(texts(result).first)
        #expect(text.hasPrefix("Rendered "))
        #expect(text.contains("320×240"))
        // Next to the project file, named after it.
        #expect(FileManager.default.fileExists(atPath: workspace.folder.appendingPathComponent("clip.mp4").path))

        // Progress in rising whole percents, ending at 100, all sent before the result.
        let progress = await sent.messages.compactMap { message -> Int? in
            guard message["method"] == "notifications/progress", message["params"]?["progressToken"] == "job",
                  case .integer(let percent)? = message["params"]?["progress"] else { return nil }
            return percent
        }
        #expect(progress.last == 100)
        #expect(progress == progress.sorted() && Set(progress).count == progress.count)
    }

    @Test func checkSaysWhenThereIsNothingToReport() async throws {
        let workspace = try await Workspace.make()
        try workspace.write("p.kadr.json", #"{"kadr": 1, "preset": {"width": 320, "height": 96, "fps": 10}, "clips": [{"video": "a.mov"}]}"#)
        let check = try await workspace.call("render", ["path": "p.kadr.json", "check": true])
        #expect(texts(check) == ["project file: 1 clip, 320×96 at 10 fps, 0:01.00\nNo problems found."])
    }

    @Test func renderListsWarnings() async throws {
        let workspace = try await Workspace.make()
        let sixty = try await Fixtures.movie(times: Fixtures.times(fps: 60, to: 1), duration: 1)
        try FileManager.default.moveItem(at: sixty, to: workspace.folder.appendingPathComponent("sixty.mov"))
        try workspace.write("p.kadr.json", #"{"kadr": 1, "preset": {"width": 320, "height": 96, "fps": 30}, "clips": [{"video": "sixty.mov"}]}"#)

        let check = try #require(texts(try await workspace.call("render", ["path": "p.kadr.json", "check": true])).first)
        #expect(check.contains("warning [frameRateDowngrade] clip [0]: sixty.mov is 60 fps and the export is 30 fps"))

        let render = try #require(texts(try await workspace.call("render", ["path": "p.kadr.json"])).first)
        #expect(render.hasPrefix("Rendered "))
        #expect(render.contains("Warnings:\nwarning [frameRateDowngrade]"))
    }

    @Test func renderWithoutATokenSendsNoProgress() async throws {
        let workspace = try await Workspace.make()
        try workspace.write("p.kadr.json", #"{"kadr": 1, "preset": {"width": 320, "height": 240, "fps": 10}, "clips": [{"video": "a.mov"}]}"#)
        let sent = Sent()
        let result = try await workspace.call("render", ["path": "p.kadr.json", "output": "out/x.mp4"], sent: sent)
        // The folder doesn't exist: the same error the command gives.
        #expect(texts(result) == ["Could not write \(workspace.folder.appendingPathComponent("out/x.mp4").path)."])
        #expect(await sent.messages.isEmpty)
    }

    @Test func renderReportsProjectMistakesAtTheirPlace() async throws {
        let workspace = try await Workspace.make()
        try workspace.write("p.kadr.json", #"{"kadr": 1, "clips": [{"video": "a.mov", "speed": 8}]}"#)
        let result = try await workspace.call("render", ["path": "p.kadr.json", "check": true])
        #expect(result["isError"] == true)
        #expect(texts(result).first?.hasPrefix("clips[0].speed: 8 is outside 0.25…4") == true)
    }
}

struct MCPServeTests {

    /// Lines as standard input would give them, ending when the client closes it.
    private func serve(_ server: MCPServer, _ lines: [String]) async -> [JSON] {
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        for line in lines { continuation.yield(line) }
        continuation.finish()
        let sent = Sent()
        await server.serve(lines: stream) { line in
            let object = try? JSONSerialization.jsonObject(with: Data(line.utf8))
            await sent.add(object.map(JSON.init(any:)) ?? .null)
        }
        return await sent.messages
    }

    @Test func answersEveryRequestBeforeStopping() async {
        let server = MCPServer(directory: FileManager.default.temporaryDirectory)
        let replies = await serve(server, [
            request(1, "initialize", ["protocolVersion": "2025-11-25"]),
            #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
            "",
            request(2, "tools/list"),
            request(3, "ping"),
        ])
        #expect(Set(replies.compactMap { $0["id"] }) == [1, 2, 3])
        #expect(replies.allSatisfy { $0["jsonrpc"] == "2.0" })
    }

    @Test func aCancelledRequestGetsNoReply() async throws {
        let workspace = try await Workspace.make()
        try workspace.write("p.kadr.json", #"{"kadr": 1, "preset": {"width": 320, "height": 240, "fps": 10}, "clips": [{"video": "a.mov"}]}"#)
        let replies = await serve(workspace.server, [
            request(1, "tools/call", ["name": "render", "arguments": ["path": "p.kadr.json"]]),
            #"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#,
            request(2, "ping"),
        ])
        #expect(replies.compactMap { $0["id"] } == [2])
    }
}
