import SwiftUI
import UIKit

struct RootView: View {
    @State private var input: String = ""
    @State private var work: Work?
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
                            Text("粘贴抖音、快手、小红书的分享链接")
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
                            .foregroundStyle(failed ? Color.red : Color.secondary)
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
                                    Text(work.summary).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .disabled(saving)

                        Button("复制作品文案") {
                            UIPasteboard.general.string = work.copyText
                            show("已复制", failed: false)
                        }
                    }
                }

                Section {
                    ForEach(Platform.allCases, id: \.self) { platform in
                        Button("在应用内登录\(platform.rawValue)") {
                            loginPlatform = platform
                        }
                    }
                } footer: {
                    Text("先登录一次，之后解析时用同一份登录状态。")
                }
            }
            .navigationTitle("去水印")
            .sheet(item: $loginPlatform) { platform in
                LoginSheet(platform: platform)
            }
        }
    }

    private func run() async {
        busy = true
        failed = false
        message = nil
        work = nil
        do {
            let result = try await Parser.shared.parse(input)
            work = result
            busy = false
        } catch {
            failed = true
            message = error.localizedDescription
            busy = false
        }
    }

    private func save(_ work: Work) async {
        saving = true
        progress = (0, work.items.count)
        do {
            let count = try await Downloader.shared.save(work) { done, total in
                progress = (done, total)
            }
            show("已保存 \(count) 个文件到相册", failed: false)
            saving = false
        } catch {
            failed = true
            message = error.localizedDescription
            saving = false
        }
    }

    private func show(_ text: String, failed: Bool) {
        self.failed = failed
        message = text
        let stamp = text
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if message == stamp { message = nil }
        }
    }
}

extension Platform: Identifiable {
    var id: String { rawValue }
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

    func makeUIView(context: Context) -> WKWebViewShim {
        WKWebViewShim(webView: Harvester.shared.makeLoginWebView(url: url))
    }

    func updateUIView(_ uiView: WKWebViewShim, context: Context) {}
}

final class WKWebViewShim: UIView {
    init(webView: UIView) {
        super.init(frame: .zero)
        webView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(webView)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: topAnchor),
            webView.bottomAnchor.constraint(equalTo: bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: trailingAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}
