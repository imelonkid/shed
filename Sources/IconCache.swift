import AppKit
import ImageIO

@MainActor
final class IconCache {
    private struct Record: Codable {
        let fileName: String
        let width: Double
        let height: Double
        let windowID: CGWindowID
        let ownerPID: pid_t?
        let windowTitle: String
        let sourcePID: pid_t?
        let bundle: String?
        let stableKey: String?
        let updatedAt: TimeInterval
    }

    private struct Entry {
        let image: NSImage
        let record: Record
    }

    private let directory: URL?
    private var byWindow = [CGWindowID: Entry]()
    private var byStableKey = [String: Entry]()
    private static let maxEntries = 120

    init(directory: URL? = nil) {
        self.directory = directory ?? Self.defaultDirectory()
        loadFromDisk()
    }

    nonisolated static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("cn.melonkid.shed", isDirectory: true)
            .appendingPathComponent("icon-cache", isDirectory: true)
    }

    static func stableKey(for item: BarItem, in items: [BarItem]) -> String? {
        guard let bundle = item.source?.bundle, !bundle.isEmpty else { return nil }
        let sameBundle = items.filter { $0.source?.bundle == bundle }
        if sameBundle.count == 1 && bundle != "com.apple.controlcenter" {
            return bundle
        }
        let label = item.window.title.isEmpty ? item.name : item.window.title
        guard !label.isEmpty,
              sameBundle.filter({ ($0.window.title.isEmpty ? $0.name : $0.window.title) == label }).count == 1
        else { return nil }
        return bundle + "/" + label
    }

    func store(_ image: NSImage, for item: BarItem, in items: [BarItem]) {
        storeBatch([(image, item)], in: items)
    }

    func storeBatch(_ updates: [(image: NSImage, item: BarItem)], in items: [BarItem]) {
        guard !updates.isEmpty else { return }
        var writtenEntries = [Entry]()
        let now = Date().timeIntervalSince1970
        for (image, item) in updates {
            let key = Self.stableKey(for: item, in: items)
            let existingFile = byWindow[item.id]?.record.fileName ?? key.flatMap { byStableKey[$0]?.record.fileName }
            let fileName = existingFile ?? "\(UUID().uuidString).png"
            let record = Record(
                fileName: fileName,
                width: Double(image.size.width),
                height: Double(image.size.height),
                windowID: item.id,
                ownerPID: item.window.ownerPID,
                windowTitle: item.window.title,
                sourcePID: item.source?.pid,
                bundle: item.source?.bundle.isEmpty == false ? item.source?.bundle : nil,
                stableKey: key,
                updatedAt: now
            )
            let entry = Entry(image: image, record: record)
            byWindow[item.id] = entry
            if let key { byStableKey[key] = entry }
            writtenEntries.append(entry)
        }
        persistBatch(writtenEntries)
    }

    func image(for item: BarItem, in items: [BarItem]) -> NSImage? {
        if let entry = byWindow[item.id], matchesWindow(entry.record, item: item) {
            return entry.image
        }
        if let key = Self.stableKey(for: item, in: items), let entry = byStableKey[key] {
            return entry.image
        }
        return nil
    }

    private func matchesWindow(_ record: Record, item: BarItem) -> Bool {
        if record.ownerPID != item.window.ownerPID { return false }
        if let cachedPID = record.sourcePID, let currentPID = item.source?.pid, cachedPID != currentPID {
            return false
        }
        let currentBundle = item.source?.bundle.isEmpty == false ? item.source?.bundle : nil
        if let cachedBundle = record.bundle, let currentBundle, cachedBundle != currentBundle {
            return false
        }
        let isControlCenter = record.bundle == "com.apple.controlcenter" || currentBundle == "com.apple.controlcenter"
        if isControlCenter && !record.windowTitle.isEmpty && !item.window.title.isEmpty &&
            record.windowTitle != item.window.title {
            return false
        }
        return true
    }

    private func loadFromDisk() {
        guard let directory else { return }
        let indexURL = directory.appendingPathComponent("index.json")
        guard let data = try? Data(contentsOf: indexURL),
              let records = try? JSONDecoder().decode([Record].self, from: data) else { return }
        for record in records {
            let fileURL = directory.appendingPathComponent(record.fileName)
            guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
                  let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  record.width > 0, record.height > 0 else { continue }
            let image = NSImage(cgImage: cgImage, size: NSSize(width: record.width, height: record.height))
            let entry = Entry(image: image, record: record)
            if let existing = byWindow[record.windowID], existing.record.updatedAt > record.updatedAt {
                // Keep newer window record.
            } else {
                byWindow[record.windowID] = entry
            }
            if let key = record.stableKey {
                if let existing = byStableKey[key], existing.record.updatedAt > record.updatedAt {
                    // Keep newer stable key record.
                } else {
                    byStableKey[key] = entry
                }
            }
        }
    }

    private func persistBatch(_ entries: [Entry]) {
        guard let directory, !entries.isEmpty else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            for entry in entries {
                guard let cgImage = entry.image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                      let png = NSBitmapImageRep(cgImage: cgImage).representation(using: .png, properties: [:]) else { continue }
                let imageURL = directory.appendingPathComponent(entry.record.fileName)
                try png.write(to: imageURL, options: .atomic)
            }
            var uniqueByFile = [String: Record]()
            for item in byWindow.values {
                if let existing = uniqueByFile[item.record.fileName], existing.updatedAt > item.record.updatedAt { continue }
                uniqueByFile[item.record.fileName] = item.record
            }
            for item in byStableKey.values {
                if let existing = uniqueByFile[item.record.fileName], existing.updatedAt > item.record.updatedAt { continue }
                uniqueByFile[item.record.fileName] = item.record
            }
            let sorted = uniqueByFile.values.sorted { $0.updatedAt > $1.updatedAt }
            let kept = Array(sorted.prefix(Self.maxEntries))
            let keptFiles = Set(kept.map(\.fileName))
            let encoded = try JSONEncoder().encode(kept)
            try encoded.write(to: directory.appendingPathComponent("index.json"), options: .atomic)
            if let files = try? FileManager.default.contentsOfDirectory(atPath: directory.path) {
                for name in files where name.hasSuffix(".png") && !keptFiles.contains(name) {
                    try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
                }
            }
        } catch {
            // Disk cache is best-effort; in-memory cache remains active.
        }
    }
}
