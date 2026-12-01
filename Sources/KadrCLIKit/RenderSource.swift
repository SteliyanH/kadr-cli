import Foundation
import Kadr
import KadrPersistence

/// Turns a file into the `Video` it describes. `kadr render` takes three kinds,
/// told apart by what's inside rather than by the extension:
///
/// - a **project file**, written by hand, by a script or by an agent
///   (`"kadr": 1`; see ``ProjectFile``);
/// - a **kadr-persistence document** (`"schema"` and `"video"`), as an app saves
///   with `KadrCoding`, read exactly as the app would read it;
/// - a **Kadr Studio project**, which keeps such a document under `"composition"`.
public enum RenderSource {

    public enum Kind: String, Sendable {
        case projectFile = "project file"
        case document = "kadr-persistence document"
        case studioProject = "Kadr Studio project"
    }

    public struct Loaded {
        public let video: Video
        public let kind: Kind
    }

    /// - Parameters:
    ///   - media: folders to look in for a document's media when it isn't at the
    ///     path the document names, as when a project saved on an iPhone, whose
    ///     paths are inside the app, is opened on a Mac. The document's own
    ///     folder is always searched first.
    ///   - images: the folder a document's image tokens are resolved in. Defaults
    ///     to the document's folder.
    public static func load(_ url: URL, as path: String, media: [URL] = [], images: URL? = nil) async throws -> Loaded {
        guard FileManager.default.fileExists(atPath: url.path) else { throw CLIError.fileNotFound(path) }
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw CLIError.unreadable(path, reason: error.localizedDescription) }
        let root = try JSONNode.parse(data, file: path)
        let directory = url.deletingLastPathComponent()

        guard let object = root.value as? [String: Any] else { throw CLIError.notAProject(path) }
        if object["kadr"] != nil {
            return Loaded(video: try await ProjectFile.video(from: root, relativeTo: directory), kind: .projectFile)
        }
        let (document, kind): ([String: Any], Kind)
        if object["schema"] != nil, object["video"] != nil {
            (document, kind) = (object, .document)
        } else if let composition = object["composition"] as? [String: Any], composition["schema"] != nil {
            (document, kind) = (composition, .studioProject)
        } else {
            throw CLIError.notAProject(path)
        }

        let relinked = try relink(document, searching: [directory] + media)
        let store = try imageStore(images ?? directory)
        do {
            let json = try JSONSerialization.data(withJSONObject: relinked)
            return Loaded(video: try KadrCoding.video(from: json, images: store), kind: kind)
        } catch let error as CLIError {
            throw error
        } catch {
            throw CLIError.unreadable(path, reason: error.localizedDescription)
        }
    }

    /// A store over an existing folder. `FileImageStore` creates its folder, and
    /// rendering shouldn't leave one behind.
    static func imageStore(_ folder: URL) throws -> (any ImageStore)? {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return try FileImageStore(directory: folder)
    }

    // MARK: - Relinking

    /// The keys under which kadr-persistence writes a media file's URL.
    static let mediaKeys: Set<String> = ["url", "replacementAudioURL", "audioURL"]

    /// Points each media URL whose file is missing at a file of the same name in
    /// one of `folders`, and fails naming every file found nowhere, so one run
    /// says everything that has to be copied over.
    static func relink(_ document: [String: Any], searching folders: [URL]) throws -> [String: Any] {
        var missing: [String] = []
        func walk(_ value: Any, key: String?) -> Any {
            if let object = value as? [String: Any] {
                return object.reduce(into: [String: Any]()) { $0[$1.key] = walk($1.value, key: $1.key) }
            }
            if let array = value as? [Any] {
                return array.map { walk($0, key: nil) }
            }
            guard let key, mediaKeys.contains(key), let text = value as? String,
                  let url = URL(string: text), url.isFileURL,
                  !FileManager.default.fileExists(atPath: url.path) else { return value }
            let name = url.lastPathComponent
            if let found = folders.map({ $0.appendingPathComponent(name) })
                .first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                return found.absoluteString
            }
            missing.append(url.path)
            return value
        }
        let result = walk(document, key: nil) as! [String: Any]
        if !missing.isEmpty { throw CLIError.missingMedia(Array(Set(missing)).sorted()) }
        return result
    }
}
