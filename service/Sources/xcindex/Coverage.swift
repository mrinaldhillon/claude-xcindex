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

    /// The files among `files` that contain `name` as a whole word (bytes, so
    /// an identifier inside a longer one does not count).
    static func files(_ files: [String], mentioning name: String) -> [String] {
        let needle = Array(name.utf8)
        guard !needle.isEmpty else { return [] }
        return files.filter { path in
            guard let data = FileManager.default.contents(atPath: path) else { return false }
            return !data.withUnsafeBytes { words(needle, in: $0, limit: 1) }.isEmpty
        }
    }

    static func isWordByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte >= 0x80
    }

    /// Offsets of `needle` as a whole word in `text`, the first `limit` of them.
    static func words(_ needle: [UInt8], in text: UnsafeRawBufferPointer, limit: Int = .max) -> [Int] {
        guard let start = text.baseAddress, !needle.isEmpty else { return [] }
        var found: [Int] = []
        var from = 0
        while found.count < limit, from + needle.count <= text.count,
              let match = memmem(start + from, text.count - from, needle, needle.count) {
            let offset = UnsafeRawPointer(match) - start
            let end = offset + needle.count
            if offset == 0 || !isWordByte(text[offset - 1]), end == text.count || !isWordByte(text[end]) {
                found.append(offset)
            }
            from = offset + 1
        }
        return found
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
        guard let data = FileManager.default.contents(atPath: path) else { return [] }
        return Set(SwiftText(Array(data)).conditionNames.compactMap { name in
            switch name {
            case "os", "canImport": .system
            case "targetEnvironment": .environment
            case "arch": .architecture
            default: nil
            }
        })
    }

    /// Folders under `.build` that hold no store of the package's own:
    /// dependencies' sources, artifacts, and what a build makes. They are most
    /// of the tree, and it is searched at each request. `Products` is not one:
    /// `swift build` keeps its store in `out/Products/Debug/index/store`.
    private static let withoutStore: Set<String> = ["checkouts", "repositories", "artifacts", "registry", "plugins", "PCH"]
    private static let withoutStoreSuffixes = [".build", ".noindex", ".product", ".bundle", ".swiftmodule", ".dSYM", ".framework", ".app"]

    /// The index stores local `packages` keep of their own: sourcekit-lsp's
    /// background index (`.build/index-build/...`) and `swift build`'s. A local
    /// package's test targets are indexed there and not in Xcode's store. Each
    /// store once, by real path, sorted.
    static func packageStores(of packages: [String]) -> [String] {
        var stores: [String: String] = [:]
        for package in packages {
            var pending = [(package + "/.build", 0)]
            while let (folder, depth) = pending.popLast() {
                if access(folder + "/v5/units", F_OK) == 0 {
                    stores[IndexQuerier.canonical(folder)] = folder
                    continue
                }
                guard depth < 6 else { continue }
                for name in subfolders(of: folder) where !name.hasPrefix(".") && !withoutStore.contains(name)
                    && !withoutStoreSuffixes.contains(where: name.hasSuffix) {
                    pending.append((folder + "/" + name, depth + 1))
                }
            }
        }
        return stores.values.sorted()
    }

    /// The names of the folders in `folder`, links apart: `.build/debug` is one
    /// to a folder found by its own name.
    private static func subfolders(of folder: String) -> [String] {
        guard let stream = opendir(folder) else { return [] }
        defer { closedir(stream) }
        var names: [String] = []
        while let entry = readdir(stream) {
            guard entry.pointee.d_type == DT_DIR else { continue }
            if let name = withUnsafeBytes(of: entry.pointee.d_name, { String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8) }) { names.append(name) }
        }
        return names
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

    /// The top-level directory of the git checkout (clone, worktree or
    /// submodule) that holds `directory`, canonical: the nearest with a `.git`.
    /// Nil outside git.
    static func checkoutRoot(of directory: String) -> String? {
        var folder = IndexQuerier.canonical(directory)
        while folder != "/", !folder.isEmpty {
            if access(folder + "/.git", F_OK) == 0 { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }
}
