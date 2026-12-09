import Foundation
import SwiftUI
import CoreFoundation
import PDFKit

struct Book: Identifiable, Hashable {
    let url: URL
    var id: String { url.deletingLastPathComponent().lastPathComponent }
    var title: String { url.deletingPathExtension().lastPathComponent }
    var isPDF: Bool { url.pathExtension.lowercased() == "pdf" }
}

enum ReaderError: LocalizedError {
    case format, text, pdf, locked
    var errorDescription: String? {
        switch self {
        case .format: return "请选择 TXT 或 PDF 文件。"
        case .text: return "文件为空或编码无法识别，请以 UTF-8 格式另存后重新导入。"
        case .pdf: return "无法读取此 PDF，请检查原文件能否正常打开。"
        case .locked: return "这份 PDF 受密码保护，请导入已解锁的副本。"
        }
    }
}

enum Shelf {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Books", isDirectory: true)
    }
    static func list() throws -> [Book] {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .compactMap { folder -> Book? in
                let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                return files.first(where: { ["txt","pdf"].contains($0.pathExtension.lowercased()) }).map(Book.init(url:))
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }
    static func remove(_ book: Book) throws {
        let folder = book.url.deletingLastPathComponent()
        guard folder.deletingLastPathComponent().standardizedFileURL.path == root.standardizedFileURL.path else {
            throw CocoaError(.fileWriteNoPermission)
        }
        try FileManager.default.removeItem(at: folder)
        let defaults = UserDefaults.standard
        for prefix in ["page.", "marks.", "textOffset."] { defaults.removeObject(forKey: prefix + book.id) }
        if defaults.string(forKey: "recent") == book.id { defaults.removeObject(forKey: "recent") }
    }
    static func add(_ source: URL) throws -> Book {
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Book, Error>?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { local in
            result = Result { try store(local, name: source.lastPathComponent) }
        }
        if let error = coordinationError { throw error }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
    private static func store(_ source: URL, name: String) throws -> Book {
        let fm = FileManager.default
        let uuid = UUID().uuidString
        let temp = root.appendingPathComponent("." + uuid, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let dest = temp.appendingPathComponent(name)
        switch dest.pathExtension.lowercased() {
        case "txt":
            let data = try Data(contentsOf: source, options: .mappedIfSafe)
            let gb = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
            let encoding: String.Encoding = data.starts(with: [0xff,0xfe]) || data.starts(with: [0xfe,0xff]) ? .utf16 : .utf8
            guard let text = String(data: data, encoding: encoding) ?? String(data: data, encoding: .init(rawValue: gb)),
                  !text.contains("\0"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ReaderError.text }
            try text.write(to: dest, atomically: true, encoding: .utf8)
        case "pdf":
            try fm.copyItem(at: source, to: dest)
            guard let pdf = PDFDocument(url: dest) else { throw ReaderError.pdf }
            guard !pdf.isLocked else { throw ReaderError.locked }
            guard pdf.pageCount > 0 else { throw ReaderError.pdf }
        default: throw ReaderError.format
        }
        if let existing = try list().first(where: {
            $0.url.lastPathComponent == name && fm.contentsEqual(atPath: dest.path, andPath: $0.url.path)
        }) { return existing }
        let folder = root.appendingPathComponent(uuid, isDirectory: true)
        try fm.moveItem(at: temp, to: folder)
        return Book(url: folder.appendingPathComponent(name))
    }
}

struct TextBook {
    var bodyText = ""
    var pageOffsets: [Int] = []
    var chapters: [(title: String, page: Int)] = []
    init(url: URL) throws {
        var buffer = ""
        var length = 0
        var utf16Length = 0
        var separator = ""
        let pattern = try NSRegularExpression(pattern: #"^(第[〇零一二三四五六七八九十百千万两0-9０-９]+[章节卷回部篇]|序章|序言|楔子|尾声|后记|chapter\s+\d+)"#, options: .caseInsensitive)
        func flush() {
            guard !buffer.isEmpty else { return }
            bodyText += separator
            utf16Length += separator.utf16.count
            pageOffsets.append(utf16Length)
            bodyText += buffer
            utf16Length += buffer.utf16.count
            buffer = ""
            length = 0
            separator = "\n\n"
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{feff}")))
            guard !line.isEmpty else { continue }
            if line.utf16.count <= 90, pattern.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil {
                flush()
                chapters.append((line, pageOffsets.count))
            }
            if length > 0 {
                if length + line.utf16.count > 850 { flush() }
                else { buffer += "\n\n"; length += 2 }
            }
            for char in line {
                if length >= 850 { flush(); separator = "" }
                buffer.append(char)
                length += 1
            }
        }
        flush()
        if pageOffsets.isEmpty { throw ReaderError.text }
    }
}
