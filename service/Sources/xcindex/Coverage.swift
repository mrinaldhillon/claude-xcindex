import Foundation

/// What the index does not cover. A Swift file outside every target that was
/// indexed, or one not indexed yet, has no unit, so no answer can include a use
/// there. `Coverage` finds those files
/// and the ones among them that mention a name.
enum Coverage {
    /// The project's root directory: from `projectPath` (the directory of an
    /// `.xcodeproj`/`.xcworkspace`, or the directory itself), else from the
    /// DerivedData container's `info.plist` `WorkspacePath`; nil when neither
    /// says.
    static func projectRoot(projectPath: String?, storePath: String) -> String? {
        if let projectPath, !projectPath.isEmpty {
            let url = URL(fileURLWithPath: projectPath)
            if ["xcodeproj", "xcworkspace"].contains(url.pathExtension) {
                return url.deletingLastPathComponent().path
            }
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: projectPath, isDirectory: &isDirectory) {
                return isDirectory.boolValue ? url.path : url.deletingLastPathComponent().path
            }
        }
        // <container>/Index.noindex/DataStore → <container>/info.plist
        let container = URL(fileURLWithPath: storePath).deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: container.appendingPathComponent("info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              var workspace = plist["WorkspacePath"] as? String
        else { return nil }
        if workspace.hasSuffix("/project.xcworkspace") {
            workspace = String(workspace.dropLast("/project.xcworkspace".count))
        }
        return URL(fileURLWithPath: workspace).deletingLastPathComponent().path
    }

    /// Directory names never searched: vendored or generated trees.
    static let pruned: Set<String> = [".git", ".build", "Pods", "node_modules", "DerivedData", "Carthage"]

    /// The Swift sources under `root`: the git checkout's tracked and
    /// unignored files, else a walk that skips hidden and vendored trees.
    /// Package manifests are left out; they are never part of a target.
    static func swiftSources(under root: String) -> [String] {
        let listed = gitSwiftFiles(under: root) ?? walkSwiftFiles(under: root)
        return listed.filter { ($0 as NSString).lastPathComponent != "Package.swift" }.sorted()
    }

    private static func gitSwiftFiles(under root: String) -> [String]? {
        guard runCommand("/usr/bin/git", args: ["-C", root, "rev-parse", "--is-inside-work-tree"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true",
            let found = gitFiles(under: root, matching: ["*.swift"])
        else { return nil }
        return found
    }

    /// The tracked files, those of submodules included, and the unignored new
    /// ones that match `patterns`; git lists the two in separate calls. Another
    /// clone or worktree nested under `root` is not the project's.
    private static func gitFiles(under root: String, matching patterns: [String]) -> [String]? {
        let list = ["-C", root, "ls-files", "-z"]
        guard let tracked = runCommand("/usr/bin/git", args: list + ["--cached", "--recurse-submodules", "--"] + patterns),
              let new = runCommand("/usr/bin/git", args: list + ["--others", "--exclude-standard", "--"] + patterns)
        else { return nil }
        return Set((tracked + new).split(separator: "\0")).map { (root as NSString).appendingPathComponent(String($0)) }
    }

    private static func walkSwiftFiles(under root: String) -> [String] {
        var found: [String] = []
        var pending = [root]
        let fm = FileManager.default
        while let directory = pending.popLast() {
            guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { continue }
            for entry in entries where !entry.hasPrefix(".") && !pruned.contains(entry) {
                let path = (directory as NSString).appendingPathComponent(entry)
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    pending.append(path)
                } else if entry.hasSuffix(".swift") {
                    found.append(path)
                }
            }
        }
        return found
    }

    /// The files among `files` that contain `name` as a whole word (bytes, so
    /// an identifier inside a longer one does not count).
    static func files(_ files: [String], mentioning name: String) -> [String] {
        let needle = Array(name.utf8)
        guard !needle.isEmpty else { return [] }
        return files.filter { path in
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return false }
            return containsWord(Array(data), needle)
        }
    }

    private static func isWordByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte >= 0x80
    }

    private static func containsWord(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
        guard haystack.count >= needle.count else { return false }
        var index = 0
        while index + needle.count <= haystack.count {
            if haystack[index] == needle[0], haystack[index ..< index + needle.count].elementsEqual(needle) {
                let before = index == 0 || !isWordByte(haystack[index - 1])
                let afterIndex = index + needle.count
                let after = afterIndex == haystack.count || !isWordByte(haystack[afterIndex])
                if before, after {
                    return true
                }
            }
            index += 1
        }
        return false
    }

    /// `files` grouped by their directory relative to `root`, with counts,
    /// largest first.
    static func byDirectory(_ files: [String], under root: String) -> [(directory: String, count: Int)] {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        let counts = Dictionary(grouping: files) { path -> String in
            let relative = path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
            let directory = (relative as NSString).deletingLastPathComponent
            return directory.isEmpty ? "." : directory
        }.mapValues(\.count)
        return counts.map { (directory: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.directory < $1.directory }
    }

    /// `path` relative to `root` when under it.
    static func relative(_ path: String, to root: String) -> String {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path
    }

    // MARK: - Local packages' own stores

    /// What the platform conditions in the Swift file at `path` test: the
    /// `#if` and `#elseif` lines on `os(…)` or `canImport(…)` (the system),
    /// `targetEnvironment(…)`, and `arch(…)`. Code under them differs between
    /// the platforms the file is built for.
    static func platformConditions(_ path: String) -> Set<PlatformCondition> {
        guard let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .utf8) else { return [] }
        var found = Set<PlatformCondition>()
        for line in text.split(whereSeparator: \.isNewline) {
            let code = line.drop { $0 == " " || $0 == "\t" }
            guard code.hasPrefix("#if") || code.hasPrefix("#elseif") else { continue }
            if code.contains("os(") || code.contains("canImport(") { found.insert(.system) }
            if code.contains("targetEnvironment(") { found.insert(.environment) }
            if code.contains("arch(") { found.insert(.architecture) }
        }
        return found
    }

    /// Folders under `.build` never searched for a store: dependency sources
    /// and build artifacts, which hold no store of the package's own.
    static let storeSearchPruned: Set<String> = ["checkouts", "repositories", "artifacts", "registry", "plugins"]

    /// The index stores local packages under `root` keep of their own:
    /// sourcekit-lsp's background index (`.build/index-build/...`) and
    /// `swift build`'s. A local package's test targets are indexed there and
    /// not in Xcode's store. Each store once, by real path, sorted.
    static func packageStores(under root: String) -> [String] {
        let fm = FileManager.default
        var stores: [String: String] = [:]
        for package in packageDirectories(under: root) {
            var pending = [((package as NSString).appendingPathComponent(".build"), 0)]
            while let (directory, depth) = pending.popLast() {
                if fm.fileExists(atPath: (directory as NSString).appendingPathComponent("v5/units")) {
                    stores[IndexQuerier.canonical(directory)] = directory
                    continue
                }
                guard depth < 6, let entries = try? fm.contentsOfDirectory(atPath: directory) else { continue }
                for entry in entries where !entry.hasPrefix(".") && !storeSearchPruned.contains(entry) {
                    let path = (directory as NSString).appendingPathComponent(entry)
                    var isDirectory: ObjCBool = false
                    if fm.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                        pending.append((path, depth + 1))
                    }
                }
            }
        }
        return stores.values.sorted()
    }

    /// Folders under `root` holding a `Package.swift`: from git when `root`
    /// is in a checkout, else a pruned walk.
    static func packageDirectories(under root: String) -> [String] {
        let manifests: [String] = if runCommand("/usr/bin/git", args: ["-C", root, "rev-parse", "--is-inside-work-tree"])?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "true",
            let found = gitFiles(under: root, matching: ["Package.swift", "**/Package.swift"]) {
            found
        } else {
            walkFiles(named: "Package.swift", under: root)
        }
        return Set(manifests.map { ($0 as NSString).deletingLastPathComponent }).sorted()
    }

    private static func walkFiles(named name: String, under root: String) -> [String] {
        var found: [String] = []
        var pending = [root]
        let fm = FileManager.default
        while let directory = pending.popLast() {
            guard let entries = try? fm.contentsOfDirectory(atPath: directory) else { continue }
            for entry in entries where !entry.hasPrefix(".") && !pruned.contains(entry) {
                let path = (directory as NSString).appendingPathComponent(entry)
                var isDirectory: ObjCBool = false
                guard fm.fileExists(atPath: path, isDirectory: &isDirectory) else { continue }
                if isDirectory.boolValue {
                    pending.append(path)
                } else if entry == name {
                    found.append(path)
                }
            }
        }
        return found
    }

    // MARK: - Which checkout a file is in

    /// When `path` is not in the project at `root` (another clone, or a git
    /// worktree, nested under `root` or not), the checkout or folder it is in;
    /// nil when it is in the project. Compared by git top-level directory when
    /// both are in git, else by path.
    static func elsewhere(_ path: String, root: String) -> String? {
        let file = IndexQuerier.canonical(path)
        let project = IndexQuerier.canonical(root)
        if let fileTop = checkoutRoot(of: (file as NSString).deletingLastPathComponent),
           let projectTop = checkoutRoot(of: project) {
            return fileTop == projectTop ? nil : fileTop
        }
        let prefix = project.hasSuffix("/") ? project : project + "/"
        return file.hasPrefix(prefix) ? nil : (file as NSString).deletingLastPathComponent
    }

    /// The top-level directory of the git checkout (clone or worktree) that
    /// holds `directory`, canonical; nil outside git.
    static func checkoutRoot(of directory: String) -> String? {
        guard let out = runCommand("/usr/bin/git", args: ["-C", directory, "rev-parse", "--show-toplevel"]),
              case let top = out.trimmingCharacters(in: .whitespacesAndNewlines), !top.isEmpty
        else { return nil }
        return IndexQuerier.canonical(top)
    }
}
