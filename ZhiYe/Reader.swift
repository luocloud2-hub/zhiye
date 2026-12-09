import SwiftUI
import PDFKit
import UIKit

struct ReaderJump: Equatable {
    let page: Int
    let id = UUID()
}

struct Reader: View {
    let book: Book
    @State private var text: TextBook?
    @State private var pdf: PDFDocument?
    @State private var page: Int
    @State private var marks: [Int]
    @State private var error: String?
    @State private var contents = false
    @State private var settings = false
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
                PDFCanvas(document: pdf, page: $page, jump: jump)
            } else {
                ProgressView("正在打开…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if total > 0 {
                Divider()
                HStack {
                    Button { go(page - 1) } label: { Label("上一页", systemImage: "chevron.left") }.disabled(page == 0)
                    Spacer()
                    Button("\(page + 1) / \(total)") { contents = true }.monospacedDigit()
                    Spacer()
                    Button { go(page + 1) } label: { Label("下一页", systemImage: "chevron.right") }.disabled(page + 1 >= total)
                }.font(.subheadline).padding(.horizontal, 18).frame(minHeight: 48)
            }
        }
        .preferredColorScheme(night ? .dark : nil)
        .navigationTitle(book.title).navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button { toggleMark() } label: {
                    Label(marks.contains(page) ? "移除当前书签" : "添加书签", systemImage: marks.contains(page) ? "bookmark.fill" : "bookmark")
                }.disabled(total == 0)
                Menu {
                    Button("目录与书签") { contents = true }.disabled(total == 0)
                    if !book.isPDF { Button("调整字号") { settings = true } }
                    Button(night ? "跟随系统外观" : "夜间模式") { night.toggle() }
                } label: { Label("阅读选项", systemImage: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $contents) {
            NavigationStack {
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
                            Button("第 \(number + 1) 页") { go(number); contents = false }
                        }
                    }
                    if let text, !text.chapters.isEmpty {
                        Section("章节") {
                            ForEach(text.chapters.indices, id: \.self) { i in
                                Button(text.chapters[i].title) { go(text.chapters[i].page); contents = false }
                            }
                        }
                    }
                }.navigationTitle("目录与书签")
                .toolbar { Button("完成") { contents = false } }
            }
        }
        .sheet(isPresented: $settings) {
            VStack(alignment: .leading, spacing: 24) {
                Text("正文字号").font(.headline)
                Stepper("\(Int(size)) 磅", value: $size, in: 14...34, step: 1)
                Text("山间明月，案上一卷。").font(.system(size: size, design: .serif))
            }.padding(24).presentationDetents([.height(220)])
        }
        .onChange(of: page) { value in UserDefaults.standard.set(value, forKey: "page." + book.id) }
        .task {
            do {
                if book.isPDF {
                    guard let doc = PDFDocument(url: book.url), doc.pageCount > 0 else { throw ReaderError.pdf }
                    page = min(max(0, page), doc.pageCount - 1); pdf = doc
                } else {
                    let url = book.url
                    let parsed = try await Task.detached(priority: .userInitiated) { try TextBook(url: url) }.value
                    page = min(max(0, page), parsed.pageOffsets.count - 1); text = parsed
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func toggleMark() {
        if marks.contains(page) { marks.removeAll { $0 == page } } else { marks.append(page) }
        UserDefaults.standard.set(marks, forKey: "marks." + book.id)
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

struct PDFCanvas: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int
    let jump: ReaderJump?
    final class Coordinator: NSObject {
        var parent: PDFCanvas
        var lastJump: UUID?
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
        guard let jump, context.coordinator.lastJump != jump.id, let target = document.page(at: jump.page) else { return }
        context.coordinator.lastJump = jump.id
        view.go(to: target)
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
    }
}
