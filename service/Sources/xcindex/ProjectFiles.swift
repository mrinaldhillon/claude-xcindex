import Foundation

/// A project's Swift files, listed once per request: git takes some 10 ms a
/// time, and an answer asks for the files in several places.
struct ProjectFiles {
    let root: String
    /// The Swift sources: the git checkout's tracked and unignored files, else
    /// a walk that skips hidden and vendored trees. Package manifests are left
    /// out; they are never part of a target.
    let sources: [String]
    /// The folders that hold a `Package.swift`.
    let packages: [String]

    init(under root: String) {
        let manifest = "Package.swift"
        let listed = Self.gitFiles(under: root) ?? Self.walk(root)
        let manifests = listed.filter { ($0 as NSString).lastPathComponent == manifest }
        self.root = root
        sources = listed.filter { ($0 as NSString).lastPathComponent != manifest }.sorted()
        packages = Set(manifests.map { ($0 as NSString).deletingLastPathComponent }).sorted()
    }

    /// The tracked files, those of submodules included, and the unignored new
    /// ones; git lists the two in separate calls, run side by side. Another
    /// clone or worktree nested under `root` is not the project's. Nil outside
    /// a checkout.
    private static func gitFiles(under root: String) -> [String]? {
        let list = ["-C", root, "ls-files", "-z"]
        guard let tracked = RunningCommand(git, args: list + ["--cached", "--recurse-submodules", "--", "*.swift"]),
              let new = RunningCommand(git, args: list + ["--others", "--exclude-standard", "--", "*.swift"])
        else { return nil }
        let (trackedFiles, newFiles) = (tracked.output(), new.output())
        guard let trackedFiles, let newFiles else { return nil }
        return Set((trackedFiles + newFiles).split(separator: "\0")).map { root + "/" + $0 }
    }

    /// git itself: `/usr/bin/git` is a launcher that finds it anew each time,
    /// at the cost of the listing over again.
    private static let git: String = {
        let found = runCommand("/usr/bin/xcrun", args: ["-f", "git"])?.trimmingCharacters(in: .whitespacesAndNewlines)
        return found.flatMap { FileManager.default.isExecutableFile(atPath: $0) ? $0 : nil } ?? "/usr/bin/git"
    }()

    /// Folder names never searched: vendored or generated trees.
    private static let pruned: Set<String> = [".git", ".build", "Pods", "node_modules", "DerivedData", "Carthage"]

    private static func walk(_ root: String) -> [String] {
        var found: [String] = []
        var pending = [root]
        while let folder = pending.popLast() {
            guard let entries = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for entry in entries where !entry.hasPrefix(".") && !pruned.contains(entry) {
                let path = (folder as NSString).appendingPathComponent(entry)
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    pending.append(path)
                } else if entry.hasSuffix(".swift") {
                    found.append(path)
                }
            }
        }
        return found
    }
}
