import Foundation
import Observation

/// Recursive file search rooted at a directory. Two modes:
///
/// - **Name** — walks the tree with a `FileManager` enumerator and keeps
///   entries whose file name contains the query (case-insensitive). Works
///   on any folder without depending on Spotlight indexing.
/// - **Contents** — shells out to Spotlight's `mdfind` scoped to the root,
///   matching the query against indexed text content. Fast on indexed
///   volumes; returns nothing on folders Spotlight doesn't index.
@MainActor @Observable
final class FileSearcher {
    enum Mode: String, CaseIterable, Identifiable {
        case name
        case contents
        var id: String { rawValue }
        var title: String {
            switch self {
            case .name: return localized("Name")
            case .contents: return localized("Contents")
            }
        }
    }

    enum Status: Equatable {
        case idle
        case searching
        case done(count: Int)
        case failed(String)
    }

    struct Result: Identifiable, Hashable {
        let id: URL
        let url: URL
        let name: String
        let isDirectory: Bool
        let fileSize: Int64
        /// Path relative to the search root, for display.
        let relativePath: String

        var formattedSize: String {
            isDirectory ? "" : ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
        }
    }

    let root: URL
    var query = ""
    var mode: Mode = .name
    var includeSubdirectories = true
    var includeHidden = false

    var status: Status = .idle
    var results: [Result] = []

    /// Cap on results to keep the UI responsive on huge trees.
    private let resultLimit = 5000
    private var currentTask: Task<Void, Never>?

    init(root: URL) {
        self.root = root
    }

    func cancel() {
        currentTask?.cancel()
        currentTask = nil
    }

    func search() {
        currentTask?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            results = []
            status = .idle
            return
        }
        status = .searching
        results = []

        let root = self.root
        let mode = self.mode
        let includeSubdirectories = self.includeSubdirectories
        let includeHidden = self.includeHidden
        let limit = self.resultLimit
        let task = Task { [weak self] in
            do {
                let found: [Result]
                switch mode {
                case .name:
                    found = try await BackgroundWork.run {
                        Self.searchByName(
                            root: root,
                            query: trimmed,
                            includeSubdirectories: includeSubdirectories,
                            includeHidden: includeHidden,
                            limit: limit
                        )
                    }
                case .contents:
                    let worker = Task.detached(priority: .userInitiated) {
                        try await Self.searchByContents(
                            root: root,
                            query: trimmed,
                            includeSubdirectories: includeSubdirectories,
                            limit: limit
                        )
                    }
                    found = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                }
                guard let self, !Task.isCancelled else { return }
                self.results = found
                self.status = .done(count: found.count)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.status = .failed(error.localizedDescription)
            }
        }
        currentTask = task
    }

    // MARK: - Name search

    private nonisolated static func searchByName(
        root: URL,
        query: String,
        includeSubdirectories: Bool,
        includeHidden: Bool,
        limit: Int
    ) -> [Result] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .isRegularFileKey]
        var opts: FileManager.DirectoryEnumerationOptions = []
        if !includeHidden { opts.insert(.skipsHiddenFiles) }
        if !includeSubdirectories { opts.insert(.skipsSubdirectoryDescendants) }
        guard let enumerator = fm.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: opts,
            errorHandler: { _, _ in true }
        ) else { return [] }

        let rootPath = root.standardizedFileURL.path
        var out: [Result] = []
        while let url = enumerator.nextObject() as? URL {
            if Task.isCancelled { return [] }
            let name = url.lastPathComponent
            guard FileNameMatcher.matches(name, query: query) else { continue }
            let rv = try? url.resourceValues(forKeys: Set(keys))
            let isDir = rv?.isDirectory ?? false
            out.append(Result(
                id: url,
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDir,
                fileSize: Int64(rv?.fileSize ?? 0),
                relativePath: Self.relativePath(of: url, rootPath: rootPath)
            ))
            if out.count >= limit { break }
        }
        guard !Task.isCancelled else { return [] }
        return out.sorted { $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending }
    }

    // MARK: - Contents search (Spotlight)

    private nonisolated static func searchByContents(
        root: URL,
        query: String,
        includeSubdirectories: Bool,
        limit: Int
    ) async throws -> [Result] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        // Match indexed text content, scoped to the root. Backslashes must be
        // escaped before quotes, otherwise a query ending in one escapes the
        // closing quote and the predicate is rejected.
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        process.arguments = ["-onlyin", root.path, "kMDItemTextContent == \"*\(escaped)*\"cd"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try process.run()
            // Cancellation can race process startup.
            if Task.isCancelled, process.isRunning { process.terminate() }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            try Task.checkCancellation()
            guard process.terminationStatus == 0 else {
                throw NSError(
                    domain: "Seeker.FileSearcher", code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: localized("Spotlight search failed (exit %@).", process.terminationStatus)]
                )
            }
            return data
        } onCancel: {
            if process.isRunning { process.terminate() }
        }

        let rootPath = root.standardizedFileURL.path
        let standardizedRoot = root.standardizedFileURL
        let fm = FileManager.default
        let lines = (String(data: data, encoding: .utf8) ?? "")
            .split(separator: "\n")
        var out: [Result] = []
        for line in lines {
            try Task.checkCancellation()
            let path = String(line)
            guard !path.isEmpty else { continue }
            let url = URL(fileURLWithPath: path).standardizedFileURL
            if !includeSubdirectories,
               url.deletingLastPathComponent() != standardizedRoot {
                continue
            }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            out.append(Result(
                id: url,
                url: url,
                name: url.lastPathComponent,
                isDirectory: isDir.boolValue,
                fileSize: Int64(size),
                relativePath: Self.relativePath(of: url, rootPath: rootPath)
            ))
            if out.count >= limit { break }
        }
        return out.sorted { $0.relativePath.localizedCaseInsensitiveCompare($1.relativePath) == .orderedAscending }
    }

    private nonisolated static func relativePath(of url: URL, rootPath: String) -> String {
        let p = url.standardizedFileURL.path
        if p.hasPrefix(rootPath) {
            let rel = String(p.dropFirst(rootPath.count))
            return rel.hasPrefix("/") ? String(rel.dropFirst()) : rel
        }
        return url.lastPathComponent
    }
}
