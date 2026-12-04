import SwiftUI
import PDFKit

struct Reader: View {
    let book: Book
    @State private var text: TextBook?
    @State private var pdf: PDFDocument?
    @State private var page: Int
    @State private var marks: [Int]
    @State private var error: String?
    @State private var contents = false
    @State private var settings = false
    @AppStorage("pointSize") private var size: Double = 20
    @AppStorage("night") private var night = false
    @Environment(\.colorScheme) private var scheme

    init(book: Book) {
        self.book = book
        _page = State(initialValue: UserDefaults.standard.integer(forKey: "page." + book.id))
        _marks = State(initialValue: UserDefaults.standard.array(forKey: "marks." + book.id) as? [Int] ?? [])
    }
    private var total: Int { pdf?.pageCount ?? text?.pages.count ?? 0 }
    private var chapter: String? { text?.chapters.last(where: { $0.page <= page })?.title }
    private var paper: Color {
        (night || scheme == .dark) ? Color(white: 0.10) : Color(red: 0.98, green: 0.96, blue: 0.90)
    }
    var body: some View {
        VStack(spacing: 0) {
            if let error {
                Text(error).padding().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let text, text.pages.indices.contains(page) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if let chapter { Text(chapter).font(.caption).foregroundStyle(.secondary) }
                        Text(text.pages[page]).font(.system(size: size, design: .serif))
                            .lineSpacing(size * 0.48).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 22).padding(.vertical, 20)
                }.id(page).background(paper)
            } else if let pdf {
                PDFCanvas(document: pdf, page: $page)
            } else {
                ProgressView("正在打开…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if total > 0 {
                Divider()
                HStack {
                    Button { page -= 1 } label: { Label("上一页", systemImage: "chevron.left") }.disabled(page == 0)
                    Spacer()
                    Button("\(page + 1) / \(total)") { contents = true }.monospacedDigit()
                    Spacer()
                    Button { page += 1 } label: { Label("下一页", systemImage: "chevron.right") }.disabled(page + 1 >= total)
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
                            Stepper("第 \(page + 1) 页", value: $page, in: 0...(total - 1))
                            Slider(value: Binding(get: { Double(page) }, set: { page = Int($0.rounded()) }), in: 0...Double(total - 1), step: 1)
                        }
                    }
                    Section("书签") {
                        if marks.isEmpty { Text("阅读时轻点书签图标，即可保存当前页。").foregroundStyle(.secondary) }
                        ForEach(marks.sorted(), id: \.self) { number in
                            Button("第 \(number + 1) 页") { page = number; contents = false }
                        }
                    }
                    if let text, !text.chapters.isEmpty {
                        Section("章节") {
                            ForEach(text.chapters.indices, id: \.self) { i in
                                Button(text.chapters[i].title) { page = text.chapters[i].page; contents = false }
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
                    page = min(max(0, page), parsed.pages.count - 1); text = parsed
                }
            } catch { self.error = error.localizedDescription }
        }
    }
    private func toggleMark() {
        if marks.contains(page) { marks.removeAll { $0 == page } } else { marks.append(page) }
        UserDefaults.standard.set(marks, forKey: "marks." + book.id)
    }
}

struct PDFCanvas: UIViewRepresentable {
    let document: PDFDocument
    @Binding var page: Int
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePage
        view.document = document
        view.autoScales = true
        if let target = document.page(at: page) { view.go(to: target) }
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        guard let target = document.page(at: page), view.currentPage !== target else { return }
        view.go(to: target)
    }
}
