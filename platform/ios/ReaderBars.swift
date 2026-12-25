// The reader's top and bottom bars, over the page.
//
// frontend/apps/reader/modules/readernativebars.lua sends a snapshot of the
// open book (ko_ios_bars_update) and shows or hides the bars
// (ko_ios_bars_set_visible). What the user does is queued and read back with
// ko_ios_bars_poll, after ko_ios_bridge_notify wakes Lua (see NativeBridge.swift).
//
// The bars live in a SwiftUI layer added over SDL's view: the native host over
// the page. It is hidden whenever the bars are, so taps and swipes reach the
// page; while the bars show, a tap on the page hides them, as in Books.

import SwiftUI
import UIKit
import os

/// What the user did. Matches the actions in readernativebars.lua.
private enum BarAction: Int32 {
    case library = 1
    case contents = 2
    case search = 3
    case bookmark = 4
    case typography = 5
    case menu = 6
    case gotoProgress = 7
    case dismissed = 8
    case gotoPage = 9
    case readAloud = 10
}

/// nativebridge.lua's channel for the bars.
private let barsChannel: UInt32 = 4

private let actions = OSAllocatedUnfairLock(initialState: [(BarAction, Double)]())

private func post(_ action: BarAction, _ value: Double = 0) {
    actions.withLock { $0.append((action, value)) }
    ko_ios_bridge_notify(barsChannel)
}

private struct Snapshot: Decodable {
    var title: String?
    var chapter: String?
    var page: String?
    var progress: Double?
    var time_left: String?
    var bookmarked: Bool?
    var night: Bool?
    var read_aloud: ReadAloudAction?
}

/// What the read aloud button does next.
private enum ReadAloudAction: String, Decodable {
    case start, pause, resume

    var title: LocalizedStringKey {
        switch self {
        case .start: "Read Aloud"
        case .pause: "Pause Reading Aloud"
        case .resume: "Resume Reading Aloud"
        }
    }

    var symbol: String {
        switch self {
        case .start: "headphones"
        case .pause: "pause.fill"
        case .resume: "play.fill"
        }
    }
}

@MainActor @Observable
final class ReaderBarsModel {
    var visible = false
    var title = ""
    var chapter = ""
    var page = ""
    var progress = 0.0
    var timeLeft = ""
    var bookmarked = false
    var night = false
    /// Nil when the book can't be read aloud.
    fileprivate var readAloud: ReadAloudAction?

    fileprivate func apply(_ snapshot: Snapshot) {
        title = snapshot.title ?? ""
        chapter = snapshot.chapter ?? ""
        page = snapshot.page ?? ""
        progress = min(max(snapshot.progress ?? 0, 0), 1)
        timeLeft = snapshot.time_left ?? ""
        bookmarked = snapshot.bookmarked ?? false
        night = snapshot.night ?? false
        readAloud = snapshot.read_aloud
        matchWindow(toNight: night)
    }
}

/// The SwiftUI layer over SDL's view.
@MainActor
private final class ReaderBarsHost {
    static let shared = ReaderBarsHost()

    let model = ReaderBarsModel()
    private var controller: UIHostingController<ReaderBarsView>?
    private var container: TouchSinkView?
    private var hideGeneration = 0

    private func install() -> UIView? {
        if let container, container.superview != nil {
            return container
        }
        guard let root = ko_ios_main_window()?.rootViewController else { return nil }
        let sink = TouchSinkView(frame: root.view.bounds)
        sink.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        sink.isHidden = true
        let host = UIHostingController(rootView: ReaderBarsView(model: model))
        host.view.backgroundColor = .clear
        host.view.frame = sink.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.addChild(host)
        sink.addSubview(host.view)
        root.view.addSubview(sink)
        host.didMove(toParent: root)
        controller = host
        container = sink
        return sink
    }

    func setVisible(_ visible: Bool) {
        guard visible != model.visible else { return }
        hideGeneration += 1
        ko_tts_set_bar_covered(visible)
        if visible {
            guard let view = install() else { return }
            view.superview?.bringSubviewToFront(view)
            view.isHidden = false
            withAnimation(.snappy(duration: 0.25)) { model.visible = true }
        } else {
            withAnimation(.snappy(duration: 0.2)) { model.visible = false }
            // Hide the layer once the bars are gone, so touches reach the page.
            let generation = hideGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, generation == self.hideGeneration else { return }
                self.container?.isHidden = true
            }
        }
    }

    /// The user hid the bars from the native side.
    func dismiss(then action: BarAction? = nil) {
        setVisible(false)
        post(action ?? .dismissed)
    }
}

private struct ReaderBarsView: View {
    let model: ReaderBarsModel

    var body: some View {
        NavigationStack {
            Color.clear
                .contentShape(.rect)
                .onTapGesture { ReaderBarsHost.shared.dismiss() }
                .accessibilityHidden(true)
                .safeAreaInset(edge: .bottom) {
                    if model.visible {
                        ProgressPanel(model: model)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .navigationTitle(model.title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(model.visible ? .visible : .hidden, for: .navigationBar)
                // The page has no top margin in landscape: keep the title off the text.
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarBackground(.bar, for: .navigationBar)
                .toolbar { toolbarContent }
                .containerBackground(.clear, for: .navigation)
        }
        .preferredColorScheme(model.night ? .dark : nil)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Library", systemImage: "chevron.backward") {
                ReaderBarsHost.shared.dismiss(then: .library)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Contents", systemImage: "list.bullet") {
                ReaderBarsHost.shared.dismiss(then: .contents)
            }
            Button("Search", systemImage: "magnifyingglass") {
                ReaderBarsHost.shared.dismiss(then: .search)
            }
            Button(
                model.bookmarked ? "Remove Bookmark" : "Bookmark",
                systemImage: model.bookmarked ? "bookmark.fill" : "bookmark"
            ) {
                post(.bookmark)
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button("Text and Layout", systemImage: "textformat.size") {
                ReaderBarsHost.shared.dismiss(then: .typography)
            }
            Button("More", systemImage: "ellipsis") {
                ReaderBarsHost.shared.dismiss(then: .menu)
            }
        }
    }
}

/// Chapter, position slider, page and time left, at the bottom.
private struct ProgressPanel: View {
    let model: ReaderBarsModel
    @State private var dragging: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(model.chapter)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 12)
                if let readAloud = model.readAloud {
                    Button {
                        ReaderBarsHost.shared.dismiss(then: .readAloud)
                    } label: {
                        Label(readAloud.title, systemImage: readAloud.symbol)
                            .labelStyle(.iconOnly)
                            .font(.title3)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            Slider(
                value: Binding(
                    get: { dragging ?? model.progress },
                    set: { dragging = $0 }
                ),
                in: 0...1
            ) { editing in
                if !editing, let value = dragging {
                    post(.gotoProgress, value)
                    model.progress = value
                    dragging = nil
                }
            }
            .accessibilityLabel("Position in book")
            HStack {
                if let dragging {
                    Text(dragging, format: .percent.precision(.fractionLength(0)))
                } else {
                    // Opens the go-to sheet: a page number, or skimming.
                    Button {
                        ReaderBarsHost.shared.dismiss(then: .gotoPage)
                    } label: {
                        HStack(spacing: 4) {
                            Text(model.page)
                            Image(systemName: "chevron.up.chevron.down")
                                .imageScale(.small)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Go to a page")
                }
                Spacer(minLength: 12)
                Text(model.timeLeft)
            }
            .font(.footnote)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .panelBackground()
        .frame(maxWidth: 640)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }
}

private extension View {
    @ViewBuilder
    func panelBackground() -> some View {
        if #available(iOS 26, *) {
            glassEffect(.regular, in: .rect(cornerRadius: 26))
        } else {
            background(.regularMaterial, in: .rect(cornerRadius: 26))
        }
    }
}

// MARK: - C entry points for Lua

@_cdecl("ko_ios_bars_update")
public func ko_ios_bars_update(_ json: UnsafePointer<CChar>) {
    let data = Data(String(cString: json).utf8)
    guard let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else {
        NSLog("ko_ios_bars_update: bad snapshot")
        return
    }
    DispatchQueue.main.async {
        ReaderBarsHost.shared.model.apply(snapshot)
    }
}

@_cdecl("ko_ios_bars_set_visible")
public func ko_ios_bars_set_visible(_ visible: Bool) {
    DispatchQueue.main.async {
        ReaderBarsHost.shared.setVisible(visible)
    }
}

/// Returns the next action (0 when there's none), with its value in `value`.
@_cdecl("ko_ios_bars_poll")
public func ko_ios_bars_poll(_ value: UnsafeMutablePointer<Double>) -> Int32 {
    let next = actions.withLock { queue in
        queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let (action, actionValue) = next else { return 0 }
    value.pointee = actionValue
    return action.rawValue
}
