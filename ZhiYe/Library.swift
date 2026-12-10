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
        for prefix in ["page.", "marks.", "textOffset.", "search."] { defaults.removeObject(forKey: prefix + book.id) }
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

struct ReaderSection: Identifiable {
    let id: Int
    let title: String
    let page: Int
    var point: CGPoint? = nil

    // Catalogs are ordered by page and, for PDF outlines, from top to bottom.
    static func current(in sections: [Self], page: Int, y: CGFloat? = nil) -> Self? {
        var low = 0
        var high = sections.count
        while low < high {
            let mid = (low + high) / 2
            let entry = sections[mid]
            let reached: Bool
            if entry.page != page {
                reached = entry.page < page
            } else if let y, let point = entry.point {
                reached = point.y + 1 >= y
            } else {
                reached = true
            }
            if reached { low = mid + 1 } else { high = mid }
        }
        return sections.isEmpty ? nil : sections[max(0, low - 1)]
    }

    static func catalog(for text: TextBook) -> [Self] {
        if text.chapters.isEmpty {
            return pages(text.pageOffsets.count)
        }
        var headings = text.chapters
        if headings[0].page > 0 { headings.insert(("开篇", 0), at: 0) }
        return headings.enumerated().map { Self(id: $0.offset, title: $0.element.title, page: $0.element.page) }
    }

    private static func pages(_ count: Int) -> [Self] {
        (0..<count).map { Self(id: $0, title: "第 \($0 + 1) 页", page: $0) }
    }

    static func catalog(for pdf: PDFDocument) -> [Self] {
        var entries: [Self] = []
        func visit(_ parent: PDFOutline) {
            for i in 0..<parent.numberOfChildren {
                guard let node = parent.child(at: i) else { continue }
                let destination = node.destination ?? (node.action as? PDFActionGoTo)?.destination
                if let destination, let page = destination.page,
                   let title = node.label?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                    let index = pdf.index(for: page)
                    if index < pdf.pageCount {
                        entries.append(Self(id: entries.count, title: title, page: index, point: destination.point))
                    }
                }
                visit(node)
            }
        }
        if let root = pdf.outlineRoot { visit(root) }
        if entries.isEmpty { return pages(pdf.pageCount) }
        entries.sort { lhs, rhs in
            if lhs.page != rhs.page { return lhs.page < rhs.page }
            if lhs.point?.y != rhs.point?.y { return (lhs.point?.y ?? 0) > (rhs.point?.y ?? 0) }
            return lhs.id < rhs.id
        }
        if entries[0].page > 0 { entries.insert(Self(id: -1, title: "开篇", page: 0), at: 0) }
        return entries
    }
}

struct SavedReaderSearch: Codable {
    var query = ""
    var completedTerm: String?
    var sectionIDs: [Int] = []
    var hasText = false
    var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func load(bookID: String) -> Self {
        guard let data = UserDefaults.standard.data(forKey: "search." + bookID),
              let saved = try? JSONDecoder().decode(Self.self, from: data) else { return Self() }
        return saved
    }

    func save(bookID: String) {
        let key = "search." + bookID
        if query.isEmpty {
            UserDefaults.standard.removeObject(forKey: key)
        } else if let data = try? JSONEncoder().encode(self) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    mutating func edit(_ newQuery: String) {
        query = newQuery
        if completedTerm != term {
            completedTerm = nil
            sectionIDs = []
            hasText = false
        }
    }

    mutating func finish(_ result: ReaderSearchResult, for keyword: String) {
        guard !keyword.isEmpty, keyword == term else { return }
        completedTerm = keyword
        sectionIDs = result.sections.map(\.id)
        hasText = result.hasText
    }

    func matches(in sections: [ReaderSection]) -> [ReaderSection] {
        let ids = Set(sectionIDs)
        return sections.filter { ids.contains($0.id) }
    }
}

struct ReaderSearchResult {
    var sections: [ReaderSection] = []
    var hasText = false

    static func search(_ keyword: String, text: TextBook?, pdfURL: URL, sections: [ReaderSection]) async throws -> Self {
        let term = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty, !sections.isEmpty else { return Self() }
        if let text {
            return try searchText(term, text: text, sections: sections)
        }
        // PDFKit objects used by the visible reader stay on the main thread.
        guard let document = PDFDocument(url: pdfURL) else { throw ReaderError.pdf }
        return try searchPDF(term, document: document, sections: sections)
    }

    static func searchText(_ term: String, text: TextBook, sections: [ReaderSection]) throws -> Self {
        let body = text.bodyText as NSString
        var result = Self(hasText: true)
        for i in sections.indices {
            try Task.checkCancellation()
            let section = sections[i]
            let start = text.pageOffsets[section.page]
            let end = i + 1 < sections.count ? text.pageOffsets[sections[i + 1].page] : body.length
            // A logical page can divide a word in an unchaptered TXT.
            let overlap = text.chapters.isEmpty ? term.utf16.count - 1 : 0
            let range = NSRange(location: start, length: min(body.length, end + max(0, overlap)) - start)
            if body.range(of: term, options: .caseInsensitive, range: range).location < end {
                result.sections.append(section)
            }
        }
        return result
    }

    static func searchPDF(_ term: String, document: PDFDocument, sections: [ReaderSection]) throws -> Self {
        var found = Set<Int>()
        var hasText = false
        var next = 0
        var active = 0
        for pageIndex in 0..<document.pageCount {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let page = document.page(at: pageIndex) else { return }
                let body = (page.string ?? "") as NSString
                if body.length > 0 { hasText = true }
                var start = 0
                func match(upTo end: Int) {
                    if end > start, !found.contains(active),
                       body.range(of: term, options: .caseInsensitive, range: NSRange(location: start, length: end - start)).location != NSNotFound {
                        found.insert(active)
                    }
                    start = end
                }
                while next < sections.count && sections[next].page == pageIndex {
                    let section = sections[next]
                    var boundary = start
                    if let point = section.point {
                        // Outline destinations are frequently in the margin above a heading.
                        // Compare glyph geometry in PDF page coordinates, never UTF-8 indices.
                        let count = min(body.length, page.numberOfCharacters)
                        while boundary < count {
                            if boundary % 512 == 0 { try Task.checkCancellation() }
                            let box = page.characterBounds(at: boundary)
                            if !box.isEmpty && box.midY <= point.y + 1 { break }
                            boundary += 1
                        }
                    }
                    match(upTo: boundary)
                    active = next
                    if section.title.range(of: term, options: .caseInsensitive) != nil, section.point != nil { found.insert(active) }
                    next += 1
                }
                match(upTo: body.length)
            }
        }
        return Self(sections: sections.indices.filter(found.contains).map { sections[$0] }, hasText: hasText)
    }
}
