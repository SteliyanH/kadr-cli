import Foundation
import Kadr
import KadrPersistence
import Testing
@testable import KadrCLIKit

/// A folder holding a project file and the media it names.
private struct Project {
    let folder: URL
    let file: URL

    /// Writes `json` as `project.kadr.json`, next to a one-second movie called
    /// `a.mov` and another called `b.mov`.
    static func make(_ json: String) async throws -> Project {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kadr-cli-render-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["a.mov", "b.mov"] {
            let movie = try await Fixtures.movie(times: Fixtures.times(fps: 10, to: 1), duration: 1)
            try FileManager.default.moveItem(at: movie, to: folder.appendingPathComponent(name))
        }
        let file = folder.appendingPathComponent("project.kadr.json")
        try Data(json.utf8).write(to: file)
        return Project(folder: folder, file: file)
    }

    func load() async throws -> RenderSource.Loaded {
        try await RenderSource.load(file, as: "project.kadr.json")
    }

    /// Renders, then reads the result back the way `kadr inspect` does.
    func render() async throws -> MediaReport {
        let output = folder.appendingPathComponent("out.mp4")
        try await Renderer.render(try await load().video, to: output)
        return try await Inspector.inspect(output, as: "out.mp4")
    }
}

/// A small output, so the renders take a moment.
private let small = #""preset": {"width": 320, "height": 240, "fps": 10}"#

struct RenderTests {

    @Test func projectFileRenders() async throws {
        let project = try await Project.make("""
            {
              "kadr": 1, \(small),
              "clips": [
                {"video": "a.mov"},
                {"transition": "dissolve", "duration": 0.25},
                {"video": "b.mov", "filters": ["mono", {"contrast": 1.1}]}
              ],
              "overlays": [{"text": "Title", "size": 24, "position": "bottom", "during": [0, 1]}]
            }
            """)
        let report = try await project.render()
        let video = try #require(report.video.first)
        #expect(video.displaySize == .init(width: 320, height: 240))
        #expect(abs(report.duration - 1.75) < 0.1)       // 1 + 1, less the dissolve
    }

    @Test func trimAndSpeedSetTheLength() async throws {
        let project = try await Project.make("""
            {"kadr": 1, \(small), "clips": [{"video": "a.mov", "trim": [0, 1], "speed": 2}]}
            """)
        #expect(abs(try await project.render().duration - 0.5) < 0.1)
    }

    @Test func checkSummarisesWithoutRendering() async throws {
        let project = try await Project.make("""
            {"kadr": 1, "preset": "cinema", "clips": [{"video": "a.mov"}, {"video": "b.mov"}],
             "audio": [{"audio": "a.mov", "volume": 0.5}]}
            """)
        let loaded = try await project.load()
        #expect(loaded.kind == .projectFile)
        #expect(Renderer.summary(of: loaded.video, kind: loaded.kind)
            == "project file: 2 clips, 1 audio track, 1920×1080 at 24 fps, 0:02.00")
        #expect(!FileManager.default.fileExists(atPath: project.folder.appendingPathComponent("out.mp4").path))
    }

    /// The length `--check` reports is the length the render comes out at,
    /// dissolve and slow motion included (kadr 1.3.1 counts the overlap).
    @Test func checkLengthMatchesTheRender() async throws {
        let project = try await Project.make("""
            {"kadr": 1, \(small), "clips": [
              {"video": "a.mov"}, {"transition": "dissolve", "duration": 0.5}, {"video": "b.mov", "speed": 0.5}
            ]}
            """)
        let loaded = try await project.load()
        #expect(Renderer.summary(of: loaded.video, kind: loaded.kind).hasSuffix("0:02.50"))   // 1 + 2 − 0.5
        #expect(abs(try await project.render().duration - 2.5) < 0.1)
    }

    /// Each mistake is reported at its place, in a sentence.
    @Test(arguments: [
        (#"{"kadr": 1, "clips": [{"video": "a.mov", "trimm": [0, 1]}]}"#,
         #"clips[0]: unknown key "trimm". Did you mean "trim"?"#),
        (#"{"kadr": 1, "clips": [{"video": "a.mov", "trim": "0-1"}]}"#,
         "clips[0].trim: expected a list, […]"),
        (#"{"kadr": 1, "clips": [{"video": "a.mov", "trim": [3, 1]}]}"#,
         "clips[0].trim: the start, 3, must come before the end, 1"),
        (#"{"kadr": 1, "clips": [{"video": "a.mov", "speed": 8}]}"#,
         "clips[0].speed: 8 is outside 0.25…4, the speeds kadr can play"),
        (#"{"kadr": 1, "clips": [{"transition": "dissolve", "duration": 1}, {"video": "a.mov"}]}"#,
         "clips[0]: a transition goes between two clips, so it can't be first"),
        (#"{"kadr": 1, "clips": [{"video": "a.mov", "filters": [{"blur": 3}]}]}"#,
         #"clips[0].filters[0]: unknown filter "blur". Filters: brightness, contrast, saturation, exposure, sepia, mono, vignette, glow, gaussianBlur, sharpen, zoomBlur, lut, chromaKey"#),
        (#"{"kadr": 1, "clips": [{"video": "a.mov"}], "preset": "landscape"}"#,
         #"preset: "landscape" isn't one of "auto", "reelsAndShorts", "tiktok", "square", "cinema""#),
        (#"{"kadr": 1, "clips": [{"video": "a.mov"}], "overlays": [{"text": "Hi", "during": [0, 1], "fadein": 1}]}"#,
         #"overlays[0]: unknown key "fadein". Did you mean "fadeIn"?"#),
        (#"{"kadr": 2, "clips": []}"#,
         "kadr: this kadr reads version 1 files, not 2"),
        (#"{"kadr": 1, "clips": []}"#,
         "clips: there are no clips to play"),
        (#"{"kadr": 1, "clips": [{"video": "a.mov", "trim": [0, 5]}]}"#,
         "clips[0].trim: ends at 5 s, but a.mov is 0:01.00 long"),
        (#"{"kadr": 1, "clips": [{"video": "project.kadr.json"}]}"#,
         "clips[0].video: project.kadr.json isn't a video kadr can read"),
        (#"{"kadr": 1}"#,
         #"the file: "clips" is missing: the list of clips to play, in order"#),
    ])
    func mistakes(json: String, message: String) async throws {
        let project = try await Project.make(json)
        do {
            _ = try await project.load()
            Issue.record("accepted: \(json)")
        } catch {
            #expect(String(describing: error) == message)
        }
    }

    @Test func missingMediaIsNamed() async throws {
        let project = try await Project.make(#"{"kadr": 1, "clips": [{"video": "clips/c.mov"}]}"#)
        do {
            _ = try await project.load()
            Issue.record("a missing clip was accepted")
        } catch let error as CLIError {
            #expect(error.description == "clips[0].video: no file at \(project.folder.standardizedFileURL.path)/clips/c.mov")
        }
    }

    @Test func notAProject() async throws {
        let project = try await Project.make(#"{"name": "holiday"}"#)
        await #expect(throws: CLIError.notAProject("project.kadr.json")) { try await project.load() }
    }

    @Test func outputMustBeMP4() async throws {
        let project = try await Project.make(#"{"kadr": 1, "clips": [{"video": "a.mov"}]}"#)
        await #expect(throws: CLIError.invalidProject("out.mov", problem: "kadr writes MP4 video, so name the output .mp4")) {
            try await Renderer.render(try await project.load().video, to: project.folder.appendingPathComponent("out.mov"))
        }
    }
}

/// Documents saved by an app with kadr-persistence.
struct DocumentRenderTests {

    /// A document saved with its media at one path, then moved: what happens
    /// when a project made on an iPhone is opened on a Mac.
    private func movedDocument(wrapInStudioProject: Bool = false) async throws -> (document: URL, media: URL, original: String) {
        let movie = try await Fixtures.movie(times: Fixtures.times(fps: 10, to: 1), duration: 1)
        let video = Video { VideoClip(url: movie) }.preset(.custom(width: 320, height: 240, frameRate: 10, codec: .h264))
        var data = try KadrCoding.data(for: video)
        if wrapInStudioProject {
            let document = try JSONSerialization.jsonObject(with: data)
            data = try JSONSerialization.data(withJSONObject: ["name": "Holiday", "composition": document])
        }

        let base = FileManager.default.temporaryDirectory.appendingPathComponent("kadr-cli-doc-\(UUID().uuidString)")
        let documents = base.appendingPathComponent("documents"), media = base.appendingPathComponent("media")
        for folder in [documents, media] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try FileManager.default.moveItem(at: movie, to: media.appendingPathComponent(movie.lastPathComponent))
        let document = documents.appendingPathComponent("holiday.json")
        try data.write(to: document)
        return (document, media, movie.path)
    }

    @Test func movedMediaIsFoundInAMediaFolder() async throws {
        let (document, media, _) = try await movedDocument()
        let loaded = try await RenderSource.load(document, as: "holiday.json", media: [media])
        #expect(loaded.kind == .document)

        let output = document.deletingLastPathComponent().appendingPathComponent("holiday.mp4")
        try await Renderer.render(loaded.video, to: output)
        let report = try await Inspector.inspect(output)
        #expect(report.video.first?.displaySize == .init(width: 320, height: 240))
        #expect(abs(report.duration - 1) < 0.1)
    }

    @Test func missingMediaIsListed() async throws {
        let (document, _, original) = try await movedDocument()
        await #expect(throws: CLIError.missingMedia([original])) {
            try await RenderSource.load(document, as: "holiday.json")
        }
    }

    @Test func studioProjectIsUnwrapped() async throws {
        let (document, media, _) = try await movedDocument(wrapInStudioProject: true)
        let loaded = try await RenderSource.load(document, as: "holiday.json", media: [media])
        #expect(loaded.kind == .studioProject)
        // The document's clip is untrimmed, so its length isn't known until export.
        #expect(Renderer.summary(of: loaded.video, kind: loaded.kind) == "Kadr Studio project: 1 clip, 320×240 at 10 fps")
    }
}
