import Foundation
import Kadr

/// Exports a `Video` to an MP4, reporting progress as it goes.
public enum Renderer {

    /// kadr writes MP4, so the output has to be named for it.
    public static let extensions: Set<String> = ["mp4", "m4v"]

    @discardableResult
    public static func render(
        _ video: Video,
        to output: URL,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async throws -> URL {
        guard extensions.contains(output.pathExtension.lowercased()) else {
            throw CLIError.invalidProject(output.lastPathComponent, problem: "kadr writes MP4 video, so name the output .mp4")
        }
        let folder = output.deletingLastPathComponent()
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CLIError.cannotWrite(output.path)
        }
        do {
            for try await step in video.exporter(to: output).run() {
                progress(step.fractionCompleted)
            }
        } catch let error as KadrError {
            throw CLIError.renderFailed(error.localizedDescription + (error.recoverySuggestion.map { " \($0)" } ?? ""))
        }
        return output
    }

    /// What `render` prints when it's done: `recap.mp4  1080×1920  0:12.48  9.1 MB`,
    /// read back from the file rather than taken from the request.
    public static func resultLine(_ report: MediaReport) -> String {
        let size = report.video.first.map { "  \($0.displaySize)" } ?? ""
        return "\(report.file)\(size)  \(Format.duration(report.duration))  \(Format.bytes(report.bytes))"
    }

    /// What kadr's `Video.diagnose()` finds, one line each: anything that will make
    /// the render differ from what the file asks for, with a fix. `clip [2]` is
    /// `clips[2]` in a project file. Notes (`info`) are left out unless asked for.
    public static func diagnostics(of video: Video, includingNotes: Bool) async -> [String] {
        await video.diagnose()
            .filter { includingNotes || $0.severity >= .warning }
            .map(\.description)
    }

    /// `--check`'s whole answer: the summary, then what `diagnose()` found.
    public static func check(_ video: Video, kind: RenderSource.Kind) async -> String {
        let found = await diagnostics(of: video, includingNotes: true)
        return ([summary(of: video, kind: kind)] + (found.isEmpty ? ["No problems found."] : found))
            .joined(separator: "\n")
    }

    /// What `--check` prints first: what would be rendered, without rendering it.
    public static func summary(of video: Video, kind: RenderSource.Kind) -> String {
        let size = video.preset.resolution
        let clips = video.clips.filter { !($0 is Transition) }.count
        var parts = ["\(kind.rawValue): \(clips) clip\(clips == 1 ? "" : "s")"]
        if !video.overlays.isEmpty { parts.append("\(video.overlays.count) overlay\(video.overlays.count == 1 ? "" : "s")") }
        if !video.audioTracks.isEmpty { parts.append("\(video.audioTracks.count) audio track\(video.audioTracks.count == 1 ? "" : "s")") }
        parts.append("\(Int(size.width))×\(Int(size.height)) at \(video.preset.frameRate) fps")
        // A document's untrimmed video clips have no length until export reads
        // their files, so a total that counts them as zero is left out.
        let lengthKnown = video.clips.allSatisfy { $0 is Transition || $0.duration.seconds > 0 }
        if lengthKnown { parts.append(Format.duration(video.duration.seconds)) }
        return parts.joined(separator: ", ")
    }
}
