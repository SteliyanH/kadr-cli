import Foundation

/// A JSON value and where it sits in the file (`clips[2].trim`), so a mistake
/// is reported at its place rather than as "the data couldn't be read".
///
/// Objects are read strictly: ``Object/finish()`` fails on any key nobody
/// asked for. A misspelt `"trimm"` silently ignored would render the wrong
/// video without a word, which is the worst thing a render file can do,
/// above all when an agent wrote it.
struct JSONNode {
    let value: Any
    let path: String

    init(value: Any, path: String) {
        self.value = value
        self.path = path
    }

    static func parse(_ data: Data, file: String) throws -> JSONNode {
        do {
            return JSONNode(value: try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]), path: "")
        } catch {
            let reason = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? "it isn't valid JSON"
            throw CLIError.invalidProject(file, problem: reason)
        }
    }

    func fail(_ problem: String) -> CLIError {
        .invalidProject(path.isEmpty ? "the file" : path, problem: problem)
    }

    var isNull: Bool { value is NSNull }

    func object() throws -> Object {
        guard let dictionary = value as? [String: Any] else { throw fail("expected an object, {…}") }
        return Object(values: dictionary, path: path)
    }

    func array() throws -> [JSONNode] {
        guard let array = value as? [Any] else { throw fail("expected a list, […]") }
        return array.enumerated().map { JSONNode(value: $1, path: "\(path)[\($0)]") }
    }

    func string() throws -> String {
        guard let string = value as? String else { throw fail("expected a string") }
        return string
    }

    func number() throws -> Double {
        // JSONSerialization reads `true` as an NSNumber too; a Bool is not a number here.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
              number.doubleValue.isFinite else { throw fail("expected a number") }
        return number.doubleValue
    }

    func number(in range: ClosedRange<Double>, _ meaning: String) throws -> Double {
        let value = try number()
        guard range.contains(value) else {
            throw fail("\(Format.plain(value)) is outside \(Format.plain(range.lowerBound))…\(Format.plain(range.upperBound)), \(meaning)")
        }
        return value
    }

    /// Seconds, at or after zero.
    func seconds() throws -> Double {
        let value = try number()
        guard value >= 0 else { throw fail("a time can't be negative") }
        return value
    }

    /// A length of time, above zero.
    func duration() throws -> Double {
        let value = try number()
        guard value > 0 else { throw fail("a duration must be more than 0 seconds") }
        return value
    }

    func bool() throws -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw fail("expected true or false")
        }
        return number.boolValue
    }

    /// `[start, end]` in seconds, start before end.
    func timeRange() throws -> ClosedRange<Double> {
        let parts = try array()
        guard parts.count == 2 else { throw fail("expected [start, end] in seconds") }
        let start = try parts[0].seconds(), end = try parts[1].seconds()
        guard start < end else { throw fail("the start, \(Format.plain(start)), must come before the end, \(Format.plain(end))") }
        return start...end
    }

    /// One of a fixed set of names, with the set in the error.
    func choice<T>(_ options: KeyValuePairs<String, T>) throws -> T {
        let name = try string()
        guard let match = options.first(where: { $0.key == name }) else {
            throw fail("\"\(name)\" isn't one of " + options.map { "\"\($0.key)\"" }.joined(separator: ", "))
        }
        return match.value
    }

    /// The keys of an object, read one at a time, then checked for leftovers.
    struct Object {
        let values: [String: Any]
        let path: String
        private var read: Set<String> = []

        init(values: [String: Any], path: String) {
            self.values = values
            self.path = path
        }

        func has(_ key: String) -> Bool { values[key] != nil }

        mutating func optional(_ key: String) -> JSONNode? {
            read.insert(key)
            guard let value = values[key], !(value is NSNull) else { return nil }
            return JSONNode(value: value, path: path.isEmpty ? key : "\(path).\(key)")
        }

        mutating func required(_ key: String, _ meaning: String) throws -> JSONNode {
            guard let node = optional(key) else {
                throw CLIError.invalidProject(path.isEmpty ? "the file" : path, problem: "\"\(key)\" is missing: \(meaning)")
            }
            return node
        }

        /// Fails on a key that was never read, naming the nearest known one.
        func finish(known extra: Set<String> = []) throws {
            let unknown = Set(values.keys).subtracting(read).subtracting(extra).sorted()
            guard let first = unknown.first else { return }
            let where_ = path.isEmpty ? "the file" : path
            if let guess = read.union(extra).min(by: { distance($0, first) < distance($1, first) }),
               distance(guess, first) <= 2 {
                throw CLIError.invalidProject(where_, problem: "unknown key \"\(first)\". Did you mean \"\(guess)\"?")
            }
            throw CLIError.invalidProject(where_, problem: "unknown key \"\(first)\". Known here: " + read.union(extra).sorted().map { "\"\($0)\"" }.joined(separator: ", "))
        }
    }
}

/// Edit distance, for "did you mean".
private func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a.lowercased()), b = Array(b.lowercased())
    var row = Array(0...b.count)
    for i in 1...max(a.count, 1) where !a.isEmpty {
        var previous = row[0]
        row[0] = i
        for j in 1...max(b.count, 1) where !b.isEmpty {
            let current = row[j]
            row[j] = a[i - 1] == b[j - 1] ? previous : min(previous, row[j], row[j - 1]) + 1
            previous = current
        }
    }
    return a.isEmpty ? b.count : row[b.count]
}
