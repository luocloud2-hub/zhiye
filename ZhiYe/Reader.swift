import SwiftUI
import PDFKit
import UIKit

struct ReaderJump: Equatable {
    let page: Int
    var point: CGPoint? = nil
    let id = UUID()
}

private enum ReaderPanel: Int, Identifiable {
    case contents, size, search
    var id: Int { rawValue }
}

struct Reader: View {
    let book: Book
    @State private var text: TextBook?
    @State private var pdf: PDFDocument?
    @State private var page: Int
    @State private var marks: [Int]
    @State private var error: String?
    @State private var panel: ReaderPanel?
    @State private var sections: [ReaderSection] = []
    @State private var savedSearch = SavedReaderSearch()
    @State private var contentsSectionID: Int?
    @State private var pdfViewport = PDFViewport()
    @State private var pdfZoom: Double = 1
    @State private var jump: ReaderJump?
    @AppStorage("pointSize") private var size: Double = 20
    @AppStorage("night") private var night = false
    @Environment(\.colorScheme) private var scheme

    init(book: Book) {
        self.book = book
        _page = State(initialValue: UserDefaults.standard.integer(forKey: "page." + book.id))
        _marks = State(initialValue: UserDefaults.standard.array(forKey: "marks." + book.id) as? [Int] ?? [])
    }
    private var total: Int { pdf?.pageCount ?? text?.pageOffsets.count ?? 0 }
    private func go(_ target: Int) {
        guard (0..<total).contains(target) else { return }
        page = target
        if panel == .contents {
            contentsSectionID = ReaderSection.current(in: sections, page: target, y: .infinity)?.id
        }
        jump = ReaderJump(page: target)
    }
    private var paper: Color {
        (night || scheme == .dark) ? Color(white: 0.10) : Color(red: 0.98, green: 0.96, blue: 0.90)
    }
    var body: some View {
        VStack(spacing: 0) {
            if let error {
                Text(error).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let text {
                ContinuousText(text: text, size: size, key: "textOffset." + book.id,
                               page: $page, jump: jump).background(paper)
            } else if let pdf {
                PDFCanvas(document: pdf, page: $page, jump: jump, zoom: pdfZoom, viewport: pdfViewport)
            } else {
                ProgressView("正在打开…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if total > 0 {
                Divider()
                HStack(spacing: 0) {
                    footerButton("目录", "list.bullet", action: openContents)
                    footerButton(book.isPDF ? "缩放" : "字号", "textformat.size") { panel = .size }
                    footerButton("模式", night ? "moon.fill" : "circle.lefthalf.filled") { night.toggle() }
                        .accessibilityValue(night ? "夜间" : "跟随系统")
                    footerButton("搜索", "magnifyingglass") { panel = .search }
                }
            }
        }
        .preferredColorScheme(night ? .dark : nil)
        .navigationTitle(book.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { toggleMark() } label: {
                    Label(marks.contains(page) ? "移除当前书签" : "添加书签", systemImage: marks.contains(page) ? "bookmark.fill" : "bookmark")
                }.disabled(total == 0)
            }
        }
        .sheet(item: $panel) { selected in
            switch selected {
            case .contents:
                contentsPanel
            case .size:
                VStack(alignment: .leading, spacing: 24) {
                    if book.isPDF {
                        Text("PDF 页面缩放").font(.headline)
                        Stepper("\(Int((pdfZoom * 100).rounded()))%", value: $pdfZoom, in: 1...3, step: 0.25)
                    } else {
                        Text("正文字号").font(.headline)
                        Stepper("\(Int(size)) 磅", value: $size, in: 14...34, step: 1)
                        Text("山间明月，案上一卷。").font(.system(size: size, design: .serif))
                    }
                }.padding(24).presentationDetents([.height(220)])
            case .search:
                ChapterSearch(text: text, book: book, sections: sections, saved: $savedSearch, onSelect: open)
            }
        }
        .onChange(of: page) { value in UserDefaults.standard.set(value, forKey: "page." + book.id) }
        .task {
            savedSearch = SavedReaderSearch.load(bookID: book.id)
            do {
                if book.isPDF {
                    guard let doc = PDFDocument(url: book.url), doc.pageCount > 0 else { throw ReaderError.pdf }
                    sections = ReaderSection.catalog(for: doc)
                    page = min(max(0, page), doc.pageCount - 1); pdf = doc
                } else {
                    let url = book.url
                    let parsed = try await Task.detached(priority: .userInitiated) { try TextBook(url: url) }.value
                    sections = ReaderSection.catalog(for: parsed)
                    page = min(max(0, page), parsed.pageOffsets.count - 1); text = parsed
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private var contentsPanel: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    if total > 1 {
                        Section("跳转页码") {
                            Stepper("第 \(page + 1) 页", value: Binding(get: { page }, set: go), in: 0...(total - 1))
                            Slider(value: Binding(get: { Double(page) }, set: { go(Int($0.rounded())) }), in: 0...Double(total - 1), step: 1)
                        }
                    }
                    Section("书签") {
                        if marks.isEmpty { Text("阅读时轻点书签图标，即可保存当前页。").foregroundStyle(.secondary) }
                        ForEach(marks.sorted(), id: \.self) { number in
                            Button("第 \(number + 1) 页") { go(number); panel = nil }
                        }
                    }
                    Section("章节") {
                        ForEach(sections) { section in
                            Button { open(section) } label: {
                                HStack {
                                    Text(section.title)
                                    Spacer()
                                    if section.id == contentsSectionID {
                                        Image(systemName: "checkmark").foregroundStyle(Color.accentColor)
                                    }
                                }.contentShape(Rectangle())
                            }
                            .accessibilityAddTraits(section.id == contentsSectionID ? .isSelected : [])
                            .id("chapter-\(section.id)")
                        }
                    }
                }
                .onAppear {
                    guard let id = contentsSectionID else { return }
                    DispatchQueue.main.async { proxy.scrollTo("chapter-\(id)", anchor: .center) }
                }
            }
            .navigationTitle("目录与书签")
            .toolbar { Button("完成") { panel = nil } }
        }
    }
    private func openContents() {
        let position = pdfViewport.position
        contentsSectionID = ReaderSection.current(in: sections, page: position?.page ?? page, y: position?.y)?.id
        panel = .contents
    }
    private func open(_ section: ReaderSection) {
        page = section.page
        jump = ReaderJump(page: section.page, point: section.point)
        panel = nil
    }
    private func footerButton(_ title: String, _ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: icon).font(.body)
                Text(title).font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func toggleMark() {
        if marks.contains(page) { marks.removeAll { $0 == page } } else { marks.append(page) }
        UserDefaults.standard.set(marks, forKey: "marks." + book.id)
    }
}

private struct ChapterSearch: View {
    let text: TextBook?
    let book: Book
    let sections: [ReaderSection]
    @Binding var saved: SavedReaderSearch
    let onSelect: (ReaderSection) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var failure: String?
    private var term: String { saved.term }

    private func edit(_ query: String) {
        saved.edit(query)
        saved.save(bookID: book.id)
        failure = nil
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("输入全文关键词", text: Binding(get: { saved.query }, set: edit))
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.search)
                    if !saved.query.isEmpty {
                        Button { edit("") } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("清空搜索")
                    }
                }.padding(12).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 10)).padding()
                if term.isEmpty {
                    Spacer()
                } else if let failure {
                    Text(failure).foregroundStyle(.secondary)
                    Spacer()
                } else if saved.completedTerm != term {
                    ProgressView("正在搜索…")
                    Spacer()
                } else if saved.sectionIDs.isEmpty {
                    Text(saved.hasText ? "没有找到包含该关键词的目录项" : "这份 PDF 没有可搜索的文本")
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    List(saved.matches(in: sections)) { section in
                        Button { onSelect(section) } label: {
                            HStack {
                                Text(section.title)
                                Spacer()
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }.listStyle(.plain)
                }
            }
            .navigationTitle("全文搜索").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .task(id: term) {
                let keyword = term
                failure = nil
                guard !keyword.isEmpty, saved.completedTerm != keyword else { return }
                do {
                    try await Task.sleep(nanoseconds: 250_000_000)
                    let matches = try await ReaderSearchResult.search(keyword, text: text, pdfURL: book.url, sections: sections)
                    try Task.checkCancellation()
                    guard keyword == saved.term else { return }
                    saved.finish(matches, for: keyword)
                    saved.save(bookID: book.id)
                } catch is CancellationError { return }
                catch {
                    guard !Task.isCancelled, keyword == saved.term else { return }
                    failure = error.localizedDescription
                }
            }
        }
    }
}

final class ReadingTextView: UITextView {
    var pendingOffset: Int?
    override func layoutSubviews() {
        super.layoutSubviews()
        guard let offset = pendingOffset, bounds.width > 0, bounds.height > 0,
              textStorage.length > 0 else { return }
        pendingOffset = nil
        let target = NSRange(location: min(max(0, offset), textStorage.length - 1), length: 1)
        layoutManager.ensureLayout(forCharacterRange: target)
        let glyphs = layoutManager.glyphRange(forCharacterRange: target, actualCharacterRange: nil)
        let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
        let limit = max(0, contentSize.height - bounds.height)
        setContentOffset(CGPoint(x: 0, y: min(limit, max(0, rect.minY))), animated: false)
    }
    var firstCharacter: Int {
        let point = CGPoint(x: textContainer.lineFragmentPadding + 1, y: max(0, contentOffset.y) + 1)
        return layoutManager.characterIndex(for: point, in: textContainer, fractionOfDistanceBetweenInsertionPoints: nil)
    }
}

struct ContinuousText: UIViewRepresentable {
    let text: TextBook
    let size: CGFloat
    let key: String
    @Binding var page: Int
    let jump: ReaderJump?

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: ContinuousText
        var appliedSize: CGFloat = 0
        var lastJump: UUID?
        weak var view: ReadingTextView?
        init(_ parent: ContinuousText) { self.parent = parent }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            guard (scrollView.isDragging || scrollView.isDecelerating || scrollView.isTracking),
                  let view, view.pendingOffset == nil else { return }
            let offset = view.firstCharacter
            let starts = parent.text.pageOffsets
            var lower = 0, upper = starts.count
            while lower < upper {
                let middle = (lower + upper) / 2
                if starts[middle] <= offset { lower = middle + 1 } else { upper = middle }
            }
            let current = max(0, lower - 1)
            if parent.page != current { parent.page = current }
        }
        @objc func savePosition() {
            guard let view, view.bounds.height > 0 else { return }
            UserDefaults.standard.set(view.pendingOffset ?? view.firstCharacter, forKey: parent.key)
        }
        func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate: Bool) {
            if !willDecelerate { savePosition() }
        }
        func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) { savePosition() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> ReadingTextView {
        let view = ReadingTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.textContainerInset = UIEdgeInsets(top: 18, left: 22, bottom: 22, right: 22)
        view.contentInsetAdjustmentBehavior = .never
        view.textContainer.lineFragmentPadding = 0
        view.layoutManager.allowsNonContiguousLayout = true
        view.text = text.bodyText
        let fallback = text.pageOffsets[page]
        view.pendingOffset = (UserDefaults.standard.object(forKey: key) as? Int) ?? fallback
        view.delegate = context.coordinator
        context.coordinator.view = view
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.savePosition),
            name: UIApplication.willResignActiveNotification, object: nil)
        return view
    }
    func updateUIView(_ view: ReadingTextView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if size != coordinator.appliedSize {
            if view.pendingOffset == nil { view.pendingOffset = view.firstCharacter }
            coordinator.appliedSize = size
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = size * 0.48
            let descriptor = UIFont.systemFont(ofSize: size).fontDescriptor
            let font = UIFont(descriptor: descriptor.withDesign(.serif) ?? descriptor, size: size)
            view.textStorage.addAttributes([.font: font, .foregroundColor: UIColor.label, .paragraphStyle: paragraph],
                range: NSRange(location: 0, length: view.textStorage.length))
            view.setNeedsLayout()
        }
        if let jump, jump.id != coordinator.lastJump {
            coordinator.lastJump = jump.id
            view.pendingOffset = text.pageOffsets[jump.page]
            view.setNeedsLayout()
        }
    }
    static func dismantleUIView(_ view: ReadingTextView, coordinator: Coordinator) {
        coordinator.savePosition()
        NotificationCenter.default.removeObserver(coordinator)
        view.delegate = nil
    }
}

private final class PDFViewport {
    weak var view: PDFView?

    var position: (page: Int, y: CGFloat)? {
        guard let view, let document = view.document, !view.bounds.isEmpty else { return nil }
        let top = CGPoint(x: view.bounds.midX, y: view.bounds.minY + 1)
        guard let page = view.page(for: top, nearest: true) else { return nil }
        return (document.index(for: page), view.convert(top, to: page).y)
    }
}

private struct PDFCanvas: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int
    let jump: ReaderJump?
    let zoom: Double
    let viewport: PDFViewport
    final class Coordinator: NSObject {
        var parent: PDFCanvas
        var lastJump: UUID?
        var appliedZoom: Double = 1
        init(_ parent: PDFCanvas) { self.parent = parent }
        @objc func changed(_ notification: Notification) {
            guard let view = notification.object as? PDFView else { return }
            DispatchQueue.main.async { [weak self, weak view] in
                guard let self, let view, let current = view.currentPage else { return }
                let index = self.parent.document.index(for: current)
                if index < self.parent.document.pageCount, self.parent.page != index { self.parent.page = index }
            }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        viewport.view = view
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.document = document
        view.autoScales = true
        if let target = document.page(at: page) { view.go(to: target) }
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed(_:)),
            name: .PDFViewPageChanged, object: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.parent = self
        if context.coordinator.appliedZoom != zoom, view.scaleFactorForSizeToFit > 0 {
            context.coordinator.appliedZoom = zoom
            view.autoScales = zoom == 1
            if zoom != 1 { view.scaleFactor = view.scaleFactorForSizeToFit * CGFloat(zoom) }
        }
        guard let jump, context.coordinator.lastJump != jump.id, let target = document.page(at: jump.page) else { return }
        context.coordinator.lastJump = jump.id
        if let point = jump.point { view.go(to: PDFDestination(page: target, at: point)) }
        else { view.go(to: target) }
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }
}
