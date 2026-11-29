import SwiftUI
import UIKit

struct ContentView: View {
    @State private var input = ""
    @State private var loading = false
    @State private var result: ParseResult?
    @State private var errorText: String?
    @State private var toast: String?
    @State private var saving = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    EditorRow(input: $input, focused: $focused, onSubmit: start)
                } header: {
                    Text("链接")
                } footer: {
                    Text("粘贴抖音、快手、小红书的分享链接，整段分享文字也可以。")
                }

                Section {
                    Button(action: pasteFromClipboard) {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                    Button(action: start) {
                        HStack {
                            Label("解析", systemImage: "wand.and.stars")
                            Spacer()
                            if loading { ProgressView() }
                        }
                    }
                    .disabled(loading || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let errorText {
                    Section {
                        Label(errorText, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.secondary)
                            .font(.footnote)
                    }
                }

                if let result {
                    Section("结果") {
                        ResultCard(result: result)
                    }

                    Section {
                        Button {
                            Task { await save(result) }
                        } label: {
                            HStack {
                                Label(result.hasVideo ? "保存视频到相册" : "保存图片到相册", systemImage: "square.and.arrow.down")
                                Spacer()
                                if saving { ProgressView() }
                            }
                        }
                        .disabled(saving)
                    } footer: {
                        Text(result.hasVideo ? "视频不带平台水印，保存后直接进相册。" : "共 \(result.assets.count) 张原图，逐张保存。")
                    }
                }

                Section {
                    ForEach(Platform.allCases, id: \.self) { platform in
                        Label {
                            Text(platform.rawValue)
                        } icon: {
                            Image(systemName: platform.symbol)
                        }
                        .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("支持")
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("去水印")
            .scrollDismissesKeyboard(.interactively)
            .overlay(alignment: .bottom) {
                if let toast {
                    Text(toast)
                        .font(.footnote)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 24)
                        .transition(.opacity)
                }
            }
        }
    }

    private func pasteFromClipboard() {
        if let text = UIPasteboard.general.string, !text.isEmpty {
            input = text
        } else {
            show("剪贴板里没有文字")
        }
    }

    private func start() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        focused = false
        loading = true
        errorText = nil
        result = nil
        Task {
            do {
                let parsed = try await Parser.shared.parse(text)
                await MainActor.run {
                    result = parsed
                    loading = false
                }
            } catch {
                await MainActor.run {
                    errorText = error.localizedDescription
                    loading = false
                }
            }
        }
    }

    private func save(_ parsed: ParseResult) async {
        saving = true
        do {
            let count = try await Saver.save(parsed.assets, platform: parsed.platform)
            await MainActor.run {
                saving = false
                show(parsed.hasVideo ? "已保存到相册" : "已保存 \(count) 张图片")
            }
        } catch {
            await MainActor.run {
                saving = false
                errorText = error.localizedDescription
            }
        }
    }

    private func show(_ text: String) {
        withAnimation { toast = text }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            withAnimation { toast = nil }
        }
    }
}

extension Platform: CaseIterable {
    static var allCases: [Platform] { [.douyin, .kuaishou, .xhs] }
}

private struct EditorRow: View {
    @Binding var input: String
    var focused: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            TextField("粘贴链接", text: $input, axis: .vertical)
                .lineLimit(2...5)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
                .focused(focused)
                .submitLabel(.search)
                .onSubmit(onSubmit)

            if !input.isEmpty {
                Button {
                    input = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除")
            }
        }
    }
}

private struct ResultCard: View {
    let result: ParseResult

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Cover(url: result.cover, isVideo: result.hasVideo)

            VStack(alignment: .leading, spacing: 6) {
                Text(result.title.isEmpty ? "无标题" : result.title)
                    .font(.subheadline)
                    .lineLimit(3)

                if !result.author.isEmpty {
                    Text(result.author)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 6) {
                    Image(systemName: result.platform.symbol)
                    Text(result.platform.rawValue)
                    Text("·")
                    Text(result.hasVideo ? "视频" : "\(result.assets.count) 张图")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct Cover: View {
    let url: URL?
    let isVideo: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color(uiColor: .secondarySystemFill))

            if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                    } else {
                        placeholder
                    }
                }
            } else {
                placeholder
            }

            if isVideo {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.white.opacity(0.9))
                    .shadow(radius: 2)
            }
        }
        .frame(width: 68, height: 92)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private var placeholder: some View {
        Image(systemName: "photo")
            .foregroundStyle(.tertiary)
    }
}
