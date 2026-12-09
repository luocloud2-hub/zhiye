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
    @State private var selecting = false
    @State private var selection = Set<String>()
    @State private var removal: [Book] = []
    @State private var confirmingRemoval = false
    @State private var query = ""
    @AppStorage("recent") private var recent = ""
    private let accent = Color(red: 0.19, green: 0.41, blue: 0.34)
    private var filtered: [Book] {
        books.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if !selecting, query.isEmpty, let book = books.first(where: { $0.id == recent }) {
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
                    if !query.isEmpty && filtered.isEmpty { Text("没有找到匹配的书名").foregroundStyle(.secondary) }
                    ForEach(filtered) { book in
                        if selecting {
                            Button {
                                if !selection.insert(book.id).inserted { selection.remove(book.id) }
                            } label: {
                                HStack {
                                    Image(systemName: selection.contains(book.id) ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(accent)
                                    bookLabel(book)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityValue(selection.contains(book.id) ? "已选中" : "未选中")
                        } else {
                            NavigationLink(value: book) { bookLabel(book) }
                                .swipeActions { Button("删除", role: .destructive) { confirm([book]) } }
                        }
                    }
                }
            }
            .navigationTitle("纸页书架")
            .navigationDestination(for: Book.self) { book in Reader(book: book).id(book.id).onAppear { recent = book.id } }
            .searchable(text: $query, prompt: "搜索书名")
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    if !books.isEmpty {
                        Button(selecting ? "取消" : "选择") {
                            selection.removeAll()
                            selecting.toggle()
                        }
                    }
                    if !selecting {
                        Button { importing = true } label: { Label("导入图书", systemImage: "plus") }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if selecting {
                    let visible = Set(filtered.map(\.id))
                    let all = !visible.isEmpty && visible.isSubset(of: selection)
                    HStack {
                        Button(all ? "取消全选" : (query.isEmpty ? "全选" : "全选结果")) {
                            if all { selection.subtract(visible) } else { selection.formUnion(visible) }
                        }.disabled(visible.isEmpty)
                        Spacer()
                        Button("删除（\(selection.count)）", role: .destructive) {
                            confirm(books.filter { selection.contains($0.id) })
                        }.disabled(selection.isEmpty)
                    }.padding(.horizontal).frame(minHeight: 48).background(.bar)
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.plainText, .pdf], allowsMultipleSelection: true) { result in
                do {
                    let urls = try result.get()
                    enqueue(urls, openAfterImport: urls.count == 1)
                } catch { if (error as NSError).code != NSUserCancelledError { message = error.localizedDescription } }
            }
            .confirmationDialog("从书架删除所选图书？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("确认删除 \(removal.count) 本", role: .destructive) { deleteBooks(removal) }
                Button("取消", role: .cancel) {}
            } message: { Text("同时清除所选图书的阅读进度和书签。「文件」中的原件会保留。") }
            .onAppear { reload() }
        }
        .tint(accent)
        .disabled(busy)
        .overlay { if busy { ProgressView("正在打开文件…").padding(20).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14)) } }
        .onOpenURL { url in
            guard url.isFileURL else { return }
            importing = false
            confirmingRemoval = false
            selecting = false
            selection.removeAll()
            enqueue([url], openAfterImport: true)
        }
        .alert("书架提示", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("知道了") { message = nil }
            } message: { Text(message ?? "") }
    }
    private func bookLabel(_ book: Book) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 5).fill(book.isPDF ? Color.brown : accent)
                Text(book.isPDF ? "PDF" : "TXT").font(.caption.bold()).foregroundStyle(.white)
            }.frame(width: 42, height: 55)
            Text(book.title).font(.headline).lineLimit(2)
            Spacer(minLength: 0)
        }.padding(.vertical, 3)
    }
    private func confirm(_ books: [Book]) {
        removal = books
        confirmingRemoval = !books.isEmpty
    }
    private func deleteBooks(_ targets: [Book]) {
        var failures: [String] = []
        for book in targets {
            do {
                try Shelf.remove(book)
                selection.remove(book.id)
            } catch { failures.append(book.title + "：" + error.localizedDescription) }
        }
        reload()
        selecting = selecting && !selection.isEmpty
        if !failures.isEmpty { message = failures.joined(separator: "\n") }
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
