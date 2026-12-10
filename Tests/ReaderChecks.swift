import Foundation
import PDFKit
import CoreText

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

        let catalog = ReaderSection.catalog(for: text)
        let repeated = try ReaderSearchResult.searchText("春", text: text, sections: catalog)
        let bodyMatch = try ReaderSearchResult.searchText("尾段", text: text, sections: catalog)
        precondition(repeated.sections.map(\.title) == ["第一章 山"])
        precondition(bodyMatch.sections.map(\.page) == [text.chapters[1].page])
        let plainURL = directory.appendingPathComponent("plain.txt")
        try (String(repeating: "x", count: 849) + "Needle").write(to: plainURL, atomically: true, encoding: .utf8)
        let plain = try TextBook(url: plainURL)
        let crossPage = try ReaderSearchResult.searchText("needle", text: plain, sections: ReaderSection.catalog(for: plain))
        precondition(crossPage.sections.map(\.page) == [0])
        try checkPDF(directory)
        let searchBookID = UUID().uuidString
        var saved = SavedReaderSearch()
        saved.edit(" 尾段 ")
        saved.finish(bodyMatch, for: "尾段")
        saved.save(bookID: searchBookID)
        saved = SavedReaderSearch.load(bookID: searchBookID)
        precondition(saved.query == " 尾段 " && saved.completedTerm == "尾段")
        precondition(saved.matches(in: catalog).map(\.id) == bodyMatch.sections.map(\.id))
        precondition(SavedReaderSearch.load(bookID: UUID().uuidString).query.isEmpty)
        saved.edit("不存在")
        saved.finish(bodyMatch, for: "尾段")
        precondition(saved.completedTerm == nil && saved.sectionIDs.isEmpty)
        saved.finish(ReaderSearchResult(hasText: true), for: "不存在")
        saved.save(bookID: searchBookID)
        let emptyHit = SavedReaderSearch.load(bookID: searchBookID)
        precondition(emptyHit.completedTerm == "不存在" && emptyHit.sectionIDs.isEmpty && emptyHit.hasText)
        saved.edit("")
        saved.save(bookID: searchBookID)
        precondition(SavedReaderSearch.load(bookID: searchBookID).query.isEmpty)
        precondition(ReaderSection.current(in: catalog, page: text.chapters[1].page - 1)?.title == "第一章 山")
        precondition(ReaderSection.current(in: catalog, page: text.chapters[1].page)?.title == chapter)
        precondition(ReaderSection.current(in: ReaderSection.catalog(for: plain), page: 1)?.page == 1)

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

    static func checkPDF(_ directory: URL) throws {
        let url = directory.appendingPathComponent("sample.pdf")
        var bounds = CGRect(x: 0, y: 0, width: 400, height: 600)
        let context = CGContext(url as CFURL, mediaBox: &bounds, nil)!
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for lines in [["Opening", "Secret keyword"], ["Another keyword", "Ending"]] {
            context.beginPDFPage(nil)
            for (index, string) in lines.enumerated() {
                context.textPosition = CGPoint(x: 20, y: 500 - index * 200)
                let line = NSAttributedString(string: string, attributes: [.init(kCTFontAttributeName as String): font])
                CTLineDraw(CTLineCreateWithAttributedString(line), context)
            }
            context.endPDFPage()
        }
        context.closePDF()
        let pdf = PDFDocument(url: url)!
        let fallback = ReaderSection.catalog(for: pdf)
        let pageHits = try ReaderSearchResult.searchPDF("keyword", document: pdf, sections: fallback)
        precondition(pageHits.sections.map(\.page) == [0, 1])
        let root = PDFOutline()
        for (index, y) in [550, 350].enumerated() {
            let outline = PDFOutline()
            outline.label = "Part \(index + 1)"
            outline.destination = PDFDestination(page: pdf.page(at: 0)!, at: CGPoint(x: 0, y: y))
            root.insertChild(outline, at: index)
        }
        pdf.outlineRoot = root
        let catalog = ReaderSection.catalog(for: pdf)
        precondition(ReaderSection.current(in: catalog, page: 0, y: 460)?.title == "Part 1")
        precondition(ReaderSection.current(in: catalog, page: 0, y: 340)?.title == "Part 2")
        precondition(ReaderSection.current(in: catalog, page: 1, y: 500)?.title == "Part 2")
        let chapters = try ReaderSearchResult.searchPDF("KEYWORD", document: pdf, sections: catalog)
        precondition(chapters.sections.map(\.title) == ["Part 2"])
        precondition(chapters.sections[0].point?.y == 350)
        let missing = try ReaderSearchResult.searchPDF("absent", document: pdf, sections: catalog)
        precondition(missing.hasText && missing.sections.isEmpty)
    }
}
