import SwiftUI
import UniformTypeIdentifiers
import D101Core

struct LibraryView: View {
    @EnvironmentObject private var app: AppState
    /// 分类。“随机表”不是 Book，单独存放
    @State private var tab = "module"
    @State private var showImporter = false
    @State private var editing: TableDraft?

    private struct TableDraft: Identifiable {
        let id = UUID()
        let old: RandomTable?
        var title = ""
        var text = ""
    }

    private var role: BookRole { BookRole(rawValue: tab) ?? .module }
    private var onTables: Bool { tab == "tables" }

    private var tables: [RandomTable] {
        _ = app.storeVersion
        return app.store.tables()
    }

    private var books: [Book] {
        _ = app.storeVersion
        return app.store.books().filter { $0.role == role }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("分类", selection: $tab) {
                        Text("模组").tag("module")
                        Text("故事书").tag("story")
                        Text("规则书").tag("rules")
                        Text("随机表").tag("tables")
                    }
                    .pickerStyle(.segmented)
                }

                if onTables {
                    tableSection
                } else if books.isEmpty {
                    Section {
                        Text(role == .rules ? "还没有规则书，可以导入或载入示例《灯火轻规则》。" : "还没有资料，点击右上角导入。")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                } else {
                    Section {
                        ForEach(books) { b in
                            NavigationLink(destination: BookDetailView(book: b)) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(b.title).font(.headline)
                                    let meta = b.kind == .lorebook ? "\(b.entries.count) 条词条" : "\(b.text.count) 字"
                                    Text(meta).font(.caption).foregroundColor(.secondary)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    do {
                                        try app.store.deleteBook(b.id)
                                        app.refresh()
                                    } catch {
                                        app.showError(error)
                                    }
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                if !onTables { Section {
                    if role == .rules {
                        Button {
                            do {
                                _ = try app.store.loadSampleRuleBook()
                                app.refresh()
                                app.toastMessage = "已载入示例规则书《灯火轻规则》"
                            } catch {
                                app.showError(error)
                            }
                        } label: {
                            Label("载入示例规则书", systemImage: "sparkles")
                        }
                    } else {
                        Button {
                            do {
                                try app.store.loadSamples(.coc7)
                                app.refresh()
                                app.toastMessage = "已载入示例模组（含《青潮公馆》）"
                            } catch {
                                app.showError(error)
                            }
                        } label: {
                            Label("载入 COC7 示例模组", systemImage: "sparkles")
                        }
                    }
                } }
            }
            .navigationTitle("资料库")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showImporter = true } label: {
                        Label("导入", systemImage: "plus")
                    }
                }
            }
            .sheet(item: $editing) { d in
                RandomTableView(old: d.old, title: d.title, text: d.text).environmentObject(app)
            }
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.data, .json, .plainText, .pdf, .png]) { result in
                if case .success(let url) = result {
                    let granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        if onTables {
                            if data.count > 2 * 1024 * 1024 { throw CocError("文件太大") }
                            let name = url.deletingPathExtension().lastPathComponent
                            editing = TableDraft(old: nil, title: String(name.prefix(60)), text: Documents.decode(data).trimmingCharacters(in: .whitespacesAndNewlines))
                            return
                        }
                        let b = try app.importer.book(name: url.lastPathComponent, data: data, role: role)
                        try app.store.save(b)
                        app.refresh()
                        app.toastMessage = "已导入：\(b.title)"
                    } catch {
                        app.showError(error)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var tableSection: some View {
        Section {
            if tables.isEmpty {
                Text("还没有随机表。可以新建，或载入示例看看扑克牌和塔罗牌。").font(.subheadline).foregroundColor(.secondary)
            }
            ForEach(tables) { t in
                Button { editing = TableDraft(old: t) } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title).font(.headline).foregroundColor(.primary)
                        Text(t.deck ? "牌堆 · \(t.cards) 张" : "随机表 · \(t.dice) · \(t.rows.count) 条").font(.caption).foregroundColor(.secondary)
                    }
                }
                .swipeActions {
                    Button(role: .destructive) {
                        attempt { try app.store.deleteTable(t.id) }
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                }
            }
        } footer: {
            Text("随机表和牌堆可以放到跑团的“桌面”上，由你或 AI 主持来抽，结果由程序掷出。支持手写和导入 txt、csv。")
        }
        Section {
            Button { editing = TableDraft(old: nil) } label: { Label("新建随机表", systemImage: "square.and.pencil") }
            Button { attempt { try app.store.installTables() } } label: { Label("载入示例", systemImage: "sparkles") }
        }
    }

    private func attempt(_ run: () throws -> Void) {
        do {
            try run()
            app.refresh()
        } catch {
            app.showError(error)
        }
    }
}

struct BookDetailView: View {
    @EnvironmentObject private var app: AppState
    @State var book: Book
    @State private var extracting = false
    @State private var shareFile: ShareFile?

    var body: some View {
        List {
            if book.role == .rules {
                Section("规则要点") {
                    if let s = book.sheet {
                        Text(s.toText()).font(.subheadline)
                    } else {
                        Text("尚未整理要点").font(.subheadline).foregroundColor(.secondary)
                    }
                    Button {
                        extract()
                    } label: {
                        HStack {
                            if extracting { ProgressView().padding(.trailing, 4) }
                            Text(extracting ? "AI 整理中…" : "用 AI 整理要点")
                        }
                    }
                    .disabled(extracting || book.text.isEmpty)
                    Button {
                        do {
                            let content = try RulePack.write(book)
                            let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(book.title).json")
                            try content.write(to: url, atomically: true, encoding: .utf8)
                            shareFile = ShareFile(url: url)
                        } catch {
                            app.showError(error)
                        }
                    } label: {
                        Label("导出规则包 JSON", systemImage: "square.and.arrow.up")
                    }
                }
            }

            if book.kind == .lorebook {
                Section("词条（\(book.entries.count)）") {
                    ForEach(book.entries) { e in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(e.title).font(.headline)
                            if !e.keys.isEmpty {
                                Text("关键词：\(e.keys.joined(separator: "、"))").font(.caption).foregroundColor(.secondary)
                            }
                            Text(e.content).font(.subheadline).lineLimit(6)
                        }
                    }
                }
            } else {
                Section("正文预览") {
                    Text(String(book.text.prefix(12000)))
                        .font(.body)
                }
            }
        }
        .navigationTitle(book.title)
        .sheet(item: $shareFile) { f in ShareSheet(items: [f.url]) }
    }

    private func extract() {
        extracting = true
        Task {
            defer { extracting = false }
            do {
                let profile = try app.services.profileFor(.kp)
                let sheet = try await AiLibrary.extractRuleSheet({ sys, user in
                    let r = try await app.services.llm.chat(profile: profile, request: ChatRequest(system: sys, messages: [.user(user)]))
                    return r.text
                }, book: book, tokens: min(16000, profile.contextTokens / 2))
                var updated = book
                updated.sheet = sheet
                try app.store.save(updated)
                book = updated
                app.refresh()
                app.toastMessage = "要点已整理"
            } catch {
                app.showError(error)
            }
        }
    }
}
