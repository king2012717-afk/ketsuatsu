import SwiftUI

/// 「使い方・よくある質問」（仕様書 2-25）。シートで開く。
///
/// 中身は「言葉で探す」「目次」「お問い合わせ」。Apple Intelligence が使える端末では「AI に質問」も出す。
/// バナー広告は出さない（仕様書 1-7）。
struct ManualView: View {
    static let title = "使い方・よくある質問"

    /// 困った場面から開いたときに、最初に見せる節の id
    var initialSectionID: String?

    @ObservedObject private var library = ManualLibrary.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var path: [String] = []
    @State private var didOpenInitialSection = false
    @FocusState private var isSearchFocused: Bool
    @StateObject private var assistant = ManualAssistant(answerer: ManualAI.answer)
    @State private var isAIAvailable = ManualAI.isAvailable
    @Environment(\.scenePhase) private var scenePhase

    private var sections: [ManualFeed.Section] { library.feed?.sections ?? [] }
    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section("言葉で探す") {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        TextField("例：写真から読み取りたい", text: $query)
                            .submitLabel(.search)
                            .autocorrectionDisabled()
                            .focused($isSearchFocused)
                            .accessibilityIdentifier("manualSearchField")
                        if !query.isEmpty {
                            Button {
                                query = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("入力を消す")
                        }
                    }
                    if isSearching { searchResults }
                }

                if isAIAvailable { assistantSection }

                Section("目次") {
                    ForEach(sections) { section in
                        NavigationLink(section.title, value: section.id)
                    }
                    if sections.isEmpty {
                        Text("使い方を読み込めませんでした。下の「お問い合わせ」からサポートのページをご覧ください。")
                            .foregroundStyle(.secondary)
                    }
                }

                Section {
                    contactLink
                } footer: {
                    Text("お問い合わせは公式サイトのサポートのページで受け付けています。入れた言葉は、端末の外に送りません。")
                }
            }
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("閉じる") { dismiss() }
                }
            }
            .navigationDestination(for: String.self) { id in
                if let section = library.feed?.section(id: id) {
                    ManualSectionView(section: section)
                } else {
                    // 開いている間に、読み直した内容から節が無くなったとき
                    Text("この説明は見つかりませんでした。目次からお探しください。")
                        .foregroundStyle(.secondary)
                        .padding(20)
                }
            }
        }
        .tint(Theme.brand)
        // 前の質問の答えを、別の言葉や新しい内容の下に残さない
        .onChange(of: query) { assistant.reset() }
        .onChange(of: sections) { assistant.reset() }
        .onChange(of: scenePhase) { _, phase in
            // 設定で Apple Intelligence を切り替えて戻ってきたとき
            guard phase == .active else { return }
            isAIAvailable = ManualAI.isAvailable
            if !isAIAvailable { assistant.reset() }
        }
        .onChange(of: assistant.phase) { _, phase in announce(phase) }
        .onDisappear {
            assistant.reset()
            AppNavigation.shared.manualDidClose()
        }
        .onAppear {
            AppNavigation.shared.manualDidOpen()
            guard !didOpenInitialSection else { return }
            didOpenInitialSection = true
            if let initialSectionID, library.feed?.section(id: initialSectionID) != nil {
                path = [initialSectionID]
            }
        }
    }

    @ViewBuilder
    private var searchResults: some View {
        let results = ManualSearch.search(query, in: sections)
        if results.isEmpty {
            Text("見つかりませんでした")
                .foregroundStyle(.secondary)
            contactLink
        } else {
            ForEach(results) { section in
                NavigationLink(value: section.id) {
                    Label(section.title, systemImage: "text.book.closed")
                }
                .accessibilityIdentifier("manualResult-\(section.id)")
            }
        }
    }

    /// 端末内の Apple Intelligence への質問（仕様書 2-25）。使える端末でだけ出す
    private var assistantSection: some View {
        Section {
            switch assistant.phase {
            case .idle, .working:
                AIActionButton(title: "この言葉で AI に質問する", isWorking: assistant.phase == .working) {
                    // キーボードで答えが隠れないようにする
                    isSearchFocused = false
                    assistant.ask(query, sections: sections)
                }
                .disabled(ManualAnswerPolicy.question(from: query) == nil)
                .opacity(ManualAnswerPolicy.question(from: query) == nil ? 0.4 : 1)
                .accessibilityIdentifier("manualAskAI")
            case .answered(let answer):
                VStack(alignment: .leading, spacing: 8) {
                    AIBadge(text: "AI が選んだ説明")
                        .accessibilityIdentifier("manualAIBadge")
                    Text(answer.section.title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("manualAIAnswer")
                    ManualBodyRows(text: answer.section.body)
                        .textSelection(.enabled)
                    Text("使い方の説明をそのまま出しています。合わないときは、ほかの説明や目次も見てください。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(answer.others) { section in
                    NavigationLink(value: section.id) {
                        Label("ほかの説明：\(section.title)", systemImage: "text.book.closed")
                    }
                    .accessibilityIdentifier("manualAISource-\(section.id)")
                }
            case .nearby(let sections):
                Text("ぴったりの説明を選べませんでした。近い説明はこちらです。")
                    .foregroundStyle(.secondary)
                ForEach(sections) { section in
                    NavigationLink(value: section.id) {
                        Label(section.title, systemImage: "text.book.closed")
                    }
                    .accessibilityIdentifier("manualAINearby-\(section.id)")
                }
                contactLink
            case .notFound:
                Text("見つかりませんでした")
                    .foregroundStyle(.secondary)
                contactLink
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle.fill")
                AIActionButton(title: "もう一度質問する") { assistant.ask(query, sections: sections) }
                contactLink
            }
        } header: {
            Text("AI に質問")
        } footer: {
            Text("上の欄に「写真を読み取れないときはどうすればいい？」のように文でも書けます。Apple Intelligence が端末の中で、使い方の説明から合うものを選んで出します。")
        }
    }

    private func announce(_ phase: ManualAssistant.Phase) {
        switch phase {
        case .idle, .working: break
        case .answered(let answer): AccessibilityNotification.Announcement("AI が選んだ説明。\(answer.section.title)").post()
        case .nearby: AccessibilityNotification.Announcement("ぴったりの説明を選べませんでした。近い説明があります").post()
        case .notFound: AccessibilityNotification.Announcement("見つかりませんでした").post()
        case .failed(let message): AccessibilityNotification.Announcement(message).post()
        }
    }

    private var contactLink: some View { ManualContactLink() }
}

/// 「お問い合わせ」。サポートのページを開くのはこのボタンだけ
private struct ManualContactLink: View {
    var body: some View {
        Link(destination: YutarouAppsConfig.supportURL) {
            Label("お問い合わせ", systemImage: "envelope")
        }
    }
}

/// マニュアルの1つの節
private struct ManualSectionView: View {
    let section: ManualFeed.Section

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ManualBodyRows(text: section.body)
                // 本文の「この画面の『お問い合わせ』から」に合わせる
                if section.id == "contact" {
                    ManualContactLink()
                        .padding(.top, 8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .background(Theme.pageBackground)
        .navigationTitle(section.title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// マニュアルの本文。1つの節の画面と、AI が選んだ説明の両方で使う
private struct ManualBodyRows: View {
    let text: String

    var body: some View {
        ForEach(Array(ManualBlock.blocks(from: text).enumerated()), id: \.offset) { _, block in
            row(for: block)
        }
    }

    @ViewBuilder
    private func row(for block: ManualBlock) -> some View {
        switch block {
        case .heading(let text):
            Text(Self.styled(text))
                .font(.headline)
                .padding(.top, 8)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let text):
            Text(Self.styled(text))
        case .bullet(let text):
            marked("・", text)
        case .numbered(let number, let text):
            marked(number, text)
        }
    }

    private func marked(_ mark: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(mark).monospacedDigit()
            Text(Self.styled(text))
        }
    }

    /// 太字・リンクなど、文の中の書き方だけを反映する
    private static func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        var styled = (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
        // 開けないリンクは、押せない普通の文にする
        for (link, range) in styled.runs[\.link] {
            if let link, !ManualStore.canOpenFromBody(link) { styled[range].link = nil }
        }
        return styled
    }
}

/// `sheet(item:)` で「使い方・よくある質問」を開くときに渡す。節を決めずに開くなら nil。
struct HelpRequest: Identifiable {
    let id = UUID()
    var sectionID: String?
}
