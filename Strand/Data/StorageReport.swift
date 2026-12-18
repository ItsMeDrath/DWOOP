import Foundation

/// Where the app's space goes: the sandbox folders and the biggest files in them. Read-only, so it is safe to
/// run any time; it exists because iOS only shows one "Documents & Data" number.
enum StorageReport {
    struct Result { var folders: [(name: String, bytes: Int)]; var files: [(path: String, bytes: Int)] }

    static func build() -> Result {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: NSHomeDirectory())
        let roots: [(String, URL)] = [
            ("Documents", home.appendingPathComponent("Documents")),
            ("Library/Application Support", home.appendingPathComponent("Library/Application Support")),
            ("Library/Caches", home.appendingPathComponent("Library/Caches")),
            ("tmp", home.appendingPathComponent("tmp")),
        ]
        var files: [(String, Int)] = []
        func walk(_ url: URL) -> Int {
            guard let en = fm.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey],
                                         options: []) else { return 0 }
            var total = 0
            for case let f as URL in en {
                guard let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isRegularFileKey]),
                      v.isRegularFile == true else { continue }
                let n = v.totalFileAllocatedSize ?? 0
                total += n
                files.append((String(f.path.dropFirst(home.path.count + 1)), n))
            }
            return total
        }
        var folders: [(String, Int)] = []
        for (name, url) in roots {
            let n = walk(url); folders.append((name, n))
        }
        let big = files.sorted { $0.1 > $1.1 }.prefix(8).map { (path: $0.0, bytes: $0.1) }
        return Result(folders: folders.map { (name: $0.0, bytes: $0.1) }, files: Array(big))
    }

    static func text(_ r: Result) -> String {
        let mb = { (b: Int) in String(format: "%.0f MB", Double(b) / 1_048_576) }
        var lines = r.folders.map { "\($0.name) \(mb($0.bytes))" }
        lines.append("Biggest files:")
        lines += r.files.map { "\(($0.path as NSString).lastPathComponent) \(mb($0.bytes))" }
        return lines.joined(separator: "\n")
    }
}
