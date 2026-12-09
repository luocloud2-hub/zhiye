import Foundation

@main struct ReaderChecks {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("First.txt")
        let second = directory.appendingPathComponent("Second.txt")
        let third = directory.appendingPathComponent("Third.txt")
        let paragraph = String(repeating: "📖春", count: 1000)
        let chapter = "第二章 海"
        let content = ["第一章 山", paragraph, chapter, "尾段"].joined(separator: "\n")
        try content.write(to: first, atomically: true, encoding: .utf8)
        try "Two".write(to: second, atomically: true, encoding: .utf8)
        try "Three".write(to: third, atomically: true, encoding: .utf8)
        let text = try TextBook(url: first)
        precondition(text.bodyText == ["第一章 山", paragraph, chapter, "尾段"].joined(separator: "\n\n"))
        precondition(text.chapters.count == 2 && text.pageOffsets.count > 3)
        let start = text.pageOffsets[text.chapters[1].page]
        precondition((text.bodyText as NSString).substring(from: start).hasPrefix(chapter))
        precondition(text.pageOffsets == Array(Set(text.pageOffsets)).sorted())

        let selected = try [first, second].map { try Shelf.add($0) }
        let retained = try Shelf.add(third)
        defer { try? Shelf.remove(retained) }
        for book in selected + [retained] {
            UserDefaults.standard.set(17, forKey: "textOffset." + book.id)
            UserDefaults.standard.set([1], forKey: "marks." + book.id)
        }
        for book in selected { try Shelf.remove(book) }
        for book in selected {
            precondition(!FileManager.default.fileExists(atPath: book.url.path))
            precondition(UserDefaults.standard.object(forKey: "textOffset." + book.id) == nil)
            precondition(UserDefaults.standard.object(forKey: "marks." + book.id) == nil)
        }
        precondition(FileManager.default.fileExists(atPath: retained.url.path))
        precondition(UserDefaults.standard.integer(forKey: "textOffset." + retained.id) == 17)
        for file in [first, second, third] { precondition(FileManager.default.fileExists(atPath: file.path)) }
        print("Passed reader continuity, UTF-16 chapter offsets and selective library removal checks.")
    }
}
