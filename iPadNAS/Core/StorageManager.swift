import Foundation

struct FileItemDTO: Codable {
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: String
    let mimeType: String
    let category: String
}

struct TrashItemDTO: Codable {
    let id: String
    let name: String
    let originalPath: String
    let isDirectory: Bool
    let size: Int64
    let deletedAt: String
}

struct StorageStatsDTO: Codable {
    let totalBytes: Int64
    let availableBytes: Int64
    let usedByDeviceBytes: Int64
    let usedByNASBytes: Int64
    let usedByTrashBytes: Int64
}

enum StorageError: LocalizedError {
    case invalidPath
    case notFound
    case alreadyExists
    case operationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidPath: return "잘못된 경로입니다."
        case .notFound: return "파일 또는 폴더를 찾을 수 없습니다."
        case .alreadyExists: return "같은 이름의 항목이 이미 존재합니다."
        case .operationFailed(let message): return message
        }
    }
}

final class StorageManager {
    let rootURL: URL
    let trashURL: URL
    private let trashIndexURL: URL
    private let fm = FileManager.default
    private let lock = NSLock()
    private let isoFormatter: ISO8601DateFormatter

    private var trashIndex: [String: TrashItemDTO] = [:]

    init() {
        let documents = fm.urls(for: .documentDirectory, in: .userDomainMask).first!
        self.rootURL = documents.appendingPathComponent("NASRoot", isDirectory: true)
        self.trashURL = documents.appendingPathComponent(".NASTrash", isDirectory: true)
        self.trashIndexURL = trashURL.appendingPathComponent("index.json", isDirectory: false)

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFormatter = formatter

        ensureDirectories()
        loadTrashIndex()
    }

    private func ensureDirectories() {
        try? fm.createDirectory(at: rootURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: trashURL, withIntermediateDirectories: true)
    }

    // MARK: - Path Safety

    func normalizeRelativePath(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.replacingOccurrences(of: "\\", with: "/")
        while cleaned.hasPrefix("/") {
            cleaned.removeFirst()
        }
        let components = cleaned.split(separator: "/").map(String.init)
        var safe: [String] = []
        for component in components {
            if component == "." || component.isEmpty { continue }
            if component == ".." {
                if !safe.isEmpty { safe.removeLast() }
                continue
            }
            safe.append(component)
        }
        return safe.joined(separator: "/")
    }

    func resolveURL(for relativePath: String) throws -> URL {
        let normalized = normalizeRelativePath(relativePath)
        let candidate = normalized.isEmpty ? rootURL : rootURL.appendingPathComponent(normalized)
        let stdRoot = rootURL.standardizedFileURL.path
        let stdCandidate = candidate.standardizedFileURL.path
        guard stdCandidate == stdRoot || stdCandidate.hasPrefix(stdRoot + "/") else {
            throw StorageError.invalidPath
        }
        return candidate
    }

    private func relativePath(for url: URL) -> String {
        let stdRoot = rootURL.standardizedFileURL.path
        let stdPath = url.standardizedFileURL.path
        if stdPath == stdRoot { return "" }
        if stdPath.hasPrefix(stdRoot + "/") {
            return String(stdPath.dropFirst(stdRoot.count + 1))
        }
        return ""
    }

    // MARK: - Directory Listing & Search

    func listDirectory(at rawPath: String) throws -> [FileItemDTO] {
        let dirURL = try resolveURL(for: rawPath)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: dirURL.path, isDirectory: &isDir), isDir.boolValue else {
            throw StorageError.notFound
        }

        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .nameKey]
        let contents = try fm.contentsOfDirectory(
            at: dirURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )

        let items = contents.compactMap { makeFileItem(from: $0) }
        return items.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    func search(query: String, limit: Int = 200) -> [FileItemDTO] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return [] }

        var results: [FileItemDTO] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey, .nameKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        for case let fileURL as URL in enumerator {
            if fileURL.lastPathComponent.lowercased().contains(trimmed) {
                if let item = makeFileItem(from: fileURL) {
                    results.append(item)
                    if results.count >= limit { break }
                }
            }
        }
        return results
    }

    private func makeFileItem(from url: URL) -> FileItemDTO? {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .contentModificationDateKey])
        let isDir = values?.isDirectory ?? false
        let size = Int64(values?.fileSize ?? 0)
        let modDate = values?.contentModificationDate ?? Date()
        let ext = url.pathExtension
        return FileItemDTO(
            name: url.lastPathComponent,
            path: relativePath(for: url),
            isDirectory: isDir,
            size: isDir ? 0 : size,
            modifiedAt: isoFormatter.string(from: modDate),
            mimeType: isDir ? "inode/directory" : MimeTypes.forExtension(ext),
            category: isDir ? "folder" : MimeTypes.category(forExtension: ext)
        )
    }

    // MARK: - Folder & File Operations

    func createFolder(at parentPath: String, name: String) throws -> FileItemDTO {
        let safeName = sanitizeName(name)
        guard !safeName.isEmpty else { throw StorageError.invalidPath }
        let parentURL = try resolveURL(for: parentPath)
        let targetURL = parentURL.appendingPathComponent(safeName, isDirectory: true)
        guard !fm.fileExists(atPath: targetURL.path) else {
            throw StorageError.alreadyExists
        }
        try fm.createDirectory(at: targetURL, withIntermediateDirectories: true)
        guard let item = makeFileItem(from: targetURL) else {
            throw StorageError.operationFailed("폴더 정보를 읽을 수 없습니다.")
        }
        return item
    }

    func saveUploadedFile(directoryPath: String, fileName: String, data: Data) throws -> FileItemDTO {
        let safeName = sanitizeName(fileName)
        guard !safeName.isEmpty else { throw StorageError.invalidPath }
        let dirURL = try resolveURL(for: directoryPath)
        try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)

        let targetURL = uniqueDestinationURL(in: dirURL, preferredName: safeName)
        try data.write(to: targetURL, options: [.atomic])
        guard let item = makeFileItem(from: targetURL) else {
            throw StorageError.operationFailed("업로드한 파일 정보를 읽을 수 없습니다.")
        }
        return item
    }

    func rename(path: String, newName: String) throws -> FileItemDTO {
        let safeName = sanitizeName(newName)
        guard !safeName.isEmpty else { throw StorageError.invalidPath }
        let sourceURL = try resolveURL(for: path)
        guard fm.fileExists(atPath: sourceURL.path) else { throw StorageError.notFound }
        let destinationURL = sourceURL.deletingLastPathComponent().appendingPathComponent(safeName)
        guard !fm.fileExists(atPath: destinationURL.path) else {
            throw StorageError.alreadyExists
        }
        try fm.moveItem(at: sourceURL, to: destinationURL)
        guard let item = makeFileItem(from: destinationURL) else {
            throw StorageError.operationFailed("이름 변경 후 정보를 읽을 수 없습니다.")
        }
        return item
    }

    func move(from sourcePath: String, to destinationDirectory: String) throws -> FileItemDTO {
        let sourceURL = try resolveURL(for: sourcePath)
        let destDirURL = try resolveURL(for: destinationDirectory)
        guard fm.fileExists(atPath: sourceURL.path) else { throw StorageError.notFound }
        guard fm.fileExists(atPath: destDirURL.path) else { throw StorageError.notFound }

        let targetURL = uniqueDestinationURL(in: destDirURL, preferredName: sourceURL.lastPathComponent)
        if targetURL.standardizedFileURL.path.hasPrefix(sourceURL.standardizedFileURL.path + "/") {
            throw StorageError.invalidPath
        }
        try fm.moveItem(at: sourceURL, to: targetURL)
        guard let item = makeFileItem(from: targetURL) else {
            throw StorageError.operationFailed("이동 후 정보를 읽을 수 없습니다.")
        }
        return item
    }

    // MARK: - Trash (Soft Delete & Restore)

    func moveToTrash(path: String) throws -> TrashItemDTO {
        let sourceURL = try resolveURL(for: path)
        guard sourceURL.standardizedFileURL.path != rootURL.standardizedFileURL.path else {
            throw StorageError.invalidPath
        }
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw StorageError.notFound
        }

        ensureDirectories()
        let id = UUID().uuidString
        let size = computeSize(at: sourceURL)
        let trashItemURL = trashURL.appendingPathComponent(id)
        try fm.moveItem(at: sourceURL, to: trashItemURL)

        let entry = TrashItemDTO(
            id: id,
            name: sourceURL.lastPathComponent,
            originalPath: relativePath(for: sourceURL),
            isDirectory: isDir.boolValue,
            size: size,
            deletedAt: isoFormatter.string(from: Date())
        )

        lock.lock()
        trashIndex[id] = entry
        persistTrashIndexLocked()
        lock.unlock()
        return entry
    }

    func listTrash() -> [TrashItemDTO] {
        lock.lock()
        defer { lock.unlock() }
        return trashIndex.values.sorted { $0.deletedAt > $1.deletedAt }
    }

    func restoreFromTrash(id: String) throws -> FileItemDTO {
        lock.lock()
        guard let entry = trashIndex[id] else {
            lock.unlock()
            throw StorageError.notFound
        }
        lock.unlock()

        let trashedURL = trashURL.appendingPathComponent(id)
        guard fm.fileExists(atPath: trashedURL.path) else {
            lock.lock()
            trashIndex.removeValue(forKey: id)
            persistTrashIndexLocked()
            lock.unlock()
            throw StorageError.notFound
        }

        let originalURL = try resolveURL(for: entry.originalPath)
        let parentDir = originalURL.deletingLastPathComponent()
        try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
        let restoreURL = uniqueDestinationURL(in: parentDir, preferredName: entry.name)
        try fm.moveItem(at: trashedURL, to: restoreURL)

        lock.lock()
        trashIndex.removeValue(forKey: id)
        persistTrashIndexLocked()
        lock.unlock()

        guard let item = makeFileItem(from: restoreURL) else {
            throw StorageError.operationFailed("복원 후 파일 정보를 읽을 수 없습니다.")
        }
        return item
    }

    func deleteTrashItem(id: String) throws {
        let trashedURL = trashURL.appendingPathComponent(id)
        if fm.fileExists(atPath: trashedURL.path) {
            try fm.removeItem(at: trashedURL)
        }
        lock.lock()
        trashIndex.removeValue(forKey: id)
        persistTrashIndexLocked()
        lock.unlock()
    }

    func emptyTrash() throws {
        lock.lock()
        let ids = Array(trashIndex.keys)
        trashIndex.removeAll()
        persistTrashIndexLocked()
        lock.unlock()

        for id in ids {
            let url = trashURL.appendingPathComponent(id)
            try? fm.removeItem(at: url)
        }
    }

    // MARK: - Storage Stats

    func storageStats() -> StorageStatsDTO {
        let values = try? rootURL.resourceValues(forKeys: [
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey
        ])
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let available = values?.volumeAvailableCapacityForImportantUsage ?? Int64(values?.volumeAvailableCapacity ?? 0)
        let usedDevice = max(0, total - available)
        let usedNAS = computeSize(at: rootURL)
        let usedTrash = computeSize(at: trashURL)
        return StorageStatsDTO(
            totalBytes: total,
            availableBytes: available,
            usedByDeviceBytes: usedDevice,
            usedByNASBytes: usedNAS,
            usedByTrashBytes: usedTrash
        )
    }

    private func computeSize(at url: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }
        if !isDir.boolValue {
            let attrs = try? fm.attributesOfItem(atPath: url.path)
            return (attrs?[.size] as? Int64) ?? 0
        }
        var total: Int64 = 0
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) {
            for case let fileURL as URL in enumerator {
                if let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                   vals.isRegularFile == true {
                    total += Int64(vals.fileSize ?? 0)
                }
            }
        }
        return total
    }

    private func sanitizeName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let forbidden = CharacterSet(charactersIn: "/\\:*?\"<>|")
        let cleaned = trimmed.unicodeScalars.filter { !forbidden.contains($0) }
        let result = String(String.UnicodeScalarView(cleaned))
        if result == "." || result == ".." { return "" }
        return result
    }

    private func uniqueDestinationURL(in dirURL: URL, preferredName: String) -> URL {
        let candidate = dirURL.appendingPathComponent(preferredName)
        if !fm.fileExists(atPath: candidate.path) { return candidate }

        let nsName = preferredName as NSString
        let ext = nsName.pathExtension
        let base = ext.isEmpty ? preferredName : nsName.deletingPathExtension

        var index = 1
        while true {
            let numbered = ext.isEmpty ? "\(base) (\(index))" : "\(base) (\(index)).\(ext)"
            let nextURL = dirURL.appendingPathComponent(numbered)
            if !fm.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            index += 1
        }
    }

    private func loadTrashIndex() {
        guard let data = try? Data(contentsOf: trashIndexURL),
              let decoded = try? JSONDecoder().decode([String: TrashItemDTO].self, from: data) else {
            return
        }
        lock.lock()
        trashIndex = decoded
        lock.unlock()
    }

    private func persistTrashIndexLocked() {
        if let data = try? JSONEncoder().encode(trashIndex) {
            try? data.write(to: trashIndexURL, options: [.atomic])
        }
    }
}
