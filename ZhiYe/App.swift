import SwiftUI
import UniformTypeIdentifiers

@main struct ZhiYeApp: App {
    var body: some Scene { WindowGroup { Bookshelf() } }
}

struct Bookshelf: View {
    @State private var path: [Book] = []
    @State private var pending: [(url: URL, openAfterImport: Bool)] = []
    @State private var books: [Book] = []
    @State private var importing = false
    @State private var busy = false
    @State private var message: String?
    @State private var removing: Book?
    @State private var query = ""
    @AppStorage("recent") private var recent = ""
    private let accent = Color(red: 0.19, green: 0.41, blue: 0.34)

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if query.isEmpty, let book = books.first(where: { $0.id == recent }) {
                    Section("继续阅读") {
                        NavigationLink(value: book) {
                            Label(book.title, systemImage: "book.pages").font(.headline).padding(.vertical, 8)
                        }
                    }
                }
                Section("我的藏书 · \(books.count)") {
                    if books.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Image(systemName: "books.vertical").font(.largeTitle).foregroundStyle(accent)
                            Text("导入你的第一本书").font(.title3.bold())
                            Text("从「文件」中选择 TXT 小说或 PDF。").font(.subheadline).foregroundStyle(.secondary)
                            Button("选择文件") { importing = true }.buttonStyle(.borderedProminent)
                        }.padding(.vertical, 14)
                    }
                    let filtered = books.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
                    if !query.isEmpty && filtered.isEmpty { Text("没有找到匹配的书名").foregroundStyle(.secondary) }
                    ForEach(filtered) { book in
                        NavigationLink(value: book) {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 5).fill(book.isPDF ? Color.brown : accent)
                                    Text(book.isPDF ? "PDF" : "TXT").font(.caption.bold()).foregroundStyle(.white)
                                }.frame(width: 42, height: 55)
                                Text(book.title).font(.headline).lineLimit(2)
                            }.padding(.vertical, 3)
                        }.swipeActions { Button("移除", role: .destructive) { removing = book } }
                    }
                }
            }
            .navigationTitle("纸页书架")
            .navigationDestination(for: Book.self) { book in Reader(book: book).id(book.id).onAppear { recent = book.id } }
            .searchable(text: $query, prompt: "搜索书名")
            .toolbar { Button { importing = true } label: { Label("导入图书", systemImage: "plus") } }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .pdf], allowsMultipleSelection: true) { result in
                do {
                    let urls = try result.get()
                    enqueue(urls, openAfterImport: urls.count == 1)
                } catch { if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription } }
            }
            .confirmationDialog("从书架移除这本书？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { book in
                Button("移除《\(book.title)》", role: .destructive) {
                    do {
                        try FileManager.default.removeItem(at: book.url.deletingLastPathComponent())
                        for prefix in ["page.", "marks."] { UserDefaults.standard.removeObject(forKey: prefix + book.id) }
                        reload()
                    } catch { message = error.localizedDescription }
                }
            } message: { _ in Text("将清除本书的阅读进度和书签。「文件」中的原件会保留。") }
            .onAppear { reload() }
        }
        .tint(accent)
        .disabled(busy)
        .overlay { if busy { ProgressView("正在打开文件…").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            importing = false
            removing = nil
            enqueue([url], openAfterImport: true)
        }
        .alert("书架提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("知道了") { message = nil }
            } message: { Text(message ?? "") }
    }
    @MainActor private func enqueue(_ urls: [URL], openAfterImport: Bool) {
        pending.append(contentsOf: urls.map { ($0, openAfterImport) })
        guard !busy, !pending.isEmpty else { return }
        busy = true
        Task {
            var failures: [String] = []
            while !pending.isEmpty {
                let request = pending.removeFirst()
                do {
                    let book = try await Task.detached(priority: .userInitiated) {
                        try Shelf.add(request.url)
                    }.value
                    if request.openAfterImport { path = [book] }
                } catch { failures.append(request.url.lastPathComponent + "：" + error.localizedDescription) }
            }
            reload()
            busy = false
            if !failures.isEmpty { message = failures.joined(separator: "\n") }
        }
    }
    private func reload() {
        do { books = try Shelf.list() } catch { message = error.localizedDescription }
    }
}
