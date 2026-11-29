import SwiftUI
import UIKit
import WebKit

struct RootView: View {
    @State private var input: String = ""
    @State private var work: Work?
    @State private var selected: Set<UUID> = []
    @State private var busy = false
    @State private var saving = false
    @State private var progress: (Int, Int) = (0, 0)
    @State private var message: String?
    @State private var failed = false
    @State private var loginPlatform: Platform?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ZStack(alignment: .topLeading) {
                        if input.isEmpty {
                            Text("粘贴抖音、快手的分享链接")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                        }
                        TextEditor(text: $input)
                            .frame(minHeight: 88)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Button("从剪贴板粘贴") {
                        if let text = UIPasteboard.general.string { input = text }
                    }
                }

                Section {
                    Button {
                        Task { await run() }
                    } label: {
                        HStack {
                            Text(busy ? "解析中" : "解析")
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(busy || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let message {
                    Section {
                        Label(message, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(failed ? .red : .secondary)
                            .font(.footnote)
                    }
                }

                if let work {
                    Section("作品") {
                        WorkHead(work: work)
                        ForEach(work.stats, id: \.label) { item in
                            HStack {
                                Text(item.label)
                                Spacer()
                                Text(item.value).foregroundStyle(.secondary)
                            }
                        }
                    }

                    if !work.images.isEmpty {
                        Section {
                            ImagePicker(images: work.images, selected: $selected)
                        } header: {
                            HStack {
                                Text("选择要保存的图片")
                                Spacer()
                                Button(allSelected(work) ? "全不选" : "全选") {
                                    if allSelected(work) {
                                        selected.removeAll()
                                    } else {
                                        selected = Set(work.images.map { $0.id })
                                    }
                                }
                                .font(.footnote)
                                .textCase(nil)
                            }
                        } footer: {
                            Text("已选 \(selectedCount(work)) / \(work.images.count) 张")
                        }
                    }

                    Section {
                        Button {
                            Task { await save(work) }
                        } label: {
                            HStack {
                                Text("保存到相册")
                                Spacer()
                                if saving {
                                    Text(progress.0 > 0 ? "\(progress.0)/\(progress.1)" : "准备中")
                                        .foregroundStyle(.secondary)
                                    ProgressView()
                                } else {
                                    Text(saveSummary(work)).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(saving || saveCount(work) == 0)

                        Button("复制作品文案") {
                            UIPasteboard.general.string = work.copyText
                            message = "已复制"
                            failed = false
                        }
                    }
                }

                Section {
                    ForEach(Platform.allCases) { platform in
                        Button("在应用内登录\(platform.rawValue)") {
                            loginPlatform = platform
                        }
                    }
                } footer: {
                    Text("登录一次即可，解析沿用同一份登录状态。")
                }
            }
            .navigationTitle("去水印")
            .sheet(item: $loginPlatform) { platform in
                LoginSheet(platform: platform)
            }
        }
    }

    private func workImages(_ work: Work) -> [MediaItem] { work.items.filter { $0.kind == .image } }

    private func allSelected(_ work: Work) -> Bool {
        let images = workImages(work)
        return !images.isEmpty && images.allSatisfy { selected.contains($0.id) }
    }

    private func selectedCount(_ work: Work) -> Int {
        workImages(work).filter { selected.contains($0.id) }.count
    }

    private func saveCount(_ work: Work) -> Int {
        work.items.filter { $0.kind == .video }.count + selectedCount(work)
    }

    private func saveSummary(_ work: Work) -> String {
        let videos = work.items.filter { $0.kind == .video }.count
        let images = selectedCount(work)
        if videos > 0 && images > 0 { return "视频 \(videos) · 图片 \(images)" }
        if videos > 0 { return "视频 \(videos)" }
        return "图片 \(images)"
    }

    private func run() async {
        busy = true
        failed = false
        message = nil
        work = nil
        selected = []
        do {
            let result = try await Parser.shared.parse(input)
            work = result
            selected = Set(result.items.filter { $0.kind == .image }.map { $0.id })
            busy = false
        } catch {
            failed = true
            message = error.localizedDescription
            busy = false
        }
    }

    private func save(_ work: Work) async {
        let items = work.items.filter { $0.kind == .video || selected.contains($0.id) }
        guard !items.isEmpty else { return }

        saving = true
        progress = (0, items.count)
        DownloadActivity.shared.start(title: work.title, platform: work.platform.rawValue, total: items.count)

        do {
            let count = try await Downloader.shared.save(items) { done, total in
                progress = (done, total)
                DownloadActivity.shared.update(done: done, total: total, current: work.platform.rawValue)
            }
            message = "已保存 \(count) 个到相册"
            failed = false
            saving = false
            DownloadActivity.shared.finish(done: count, total: items.count)
        } catch {
            failed = true
            message = error.localizedDescription
            saving = false
            DownloadActivity.shared.fail("下载失败")
        }
    }
}

extension Platform: Identifiable {
    var id: String { rawValue }
}

extension Work {
    var images: [MediaItem] { items.filter { $0.kind == .image } }
}

private struct WorkHead: View {
    let work: Work

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(work.platform.rawValue)
                    .font(.caption)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                if !work.author.isEmpty {
                    Text(work.author).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(work.summary).font(.caption).foregroundStyle(.secondary)
            }
            Text(work.title.isEmpty ? "无标题" : work.title)
                .font(.subheadline)
        }
        .padding(.vertical, 4)
    }
}

private struct ImagePicker: View {
    let images: [MediaItem]
    @Binding var selected: Set<UUID>

    private let columns = [GridItem(.adaptive(minimum: 76), spacing: 8)]

    var body: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(images) { item in
                let isOn = selected.contains(item.id)
                Button {
                    if isOn { selected.remove(item.id) } else { selected.insert(item.id) }
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        if item.pairedVideo != nil {
                            VStack {
                                HStack {
                                    Text("实况")
                                        .font(.system(size: 10, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2)
                                        .background(.black.opacity(0.45), in: Capsule())
                                        .foregroundStyle(.white)
                                    Spacer()
                                }
                                Spacer()
                            }
                            .padding(5)
                            .zIndex(2)
                        }
                        AsyncImage(url: item.url) { phase in
                            if let image = phase.image {
                                image.resizable().aspectRatio(contentMode: .fill)
                            } else {
                                Color(uiColor: .secondarySystemFill)
                            }
                        }
                        .frame(height: 96)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(isOn ? Color.accentColor : Color.clear, lineWidth: 3)
                        }
                        .opacity(isOn ? 1 : 0.45)

                        Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 20))
                            .foregroundStyle(isOn ? .white : .white.opacity(0.8), .black.opacity(0.35))
                            .padding(5)
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct LoginSheet: View {
    let platform: Platform
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if let url = platform.loginURL {
                    WebView(url: url)
                } else {
                    Text("没有可用地址")
                }
            }
            .navigationTitle(platform.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

private struct WebView: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        let web = Harvester.shared.makeLoginWebView(url: url)
        web.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(web)
        NSLayoutConstraint.activate([
            web.topAnchor.constraint(equalTo: container.topAnchor),
            web.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            web.trailingAnchor.constraint(equalTo: container.trailingAnchor)
        ])
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}
