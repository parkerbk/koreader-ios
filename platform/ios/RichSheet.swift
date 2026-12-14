//
// RichSheet.swift
//
// A sheet of formatted text: footnotes, and Wikipedia results (see
// frontend/ui/widget/nativerichsheet.lua). Lua sends a title, the text as HTML
// or plain text, and its actions; what the user does comes back through the
// bridge on channel 64. Like the list sheet, there is one, and it steps aside
// while one of KOReader's own widgets is over it.
//

import SwiftUI
import UIKit
import os

private let richChannel: UInt32 = 64

private enum RichEvent: Int32 {
    case action = 1     // number: the action's id
    case previous = 2
    case next = 3
    case dismissed = 4
}

private struct QueuedRichEvent: Sendable {
    let event: RichEvent
    let number: Int32
}

private let richQueue = OSAllocatedUnfairLock(initialState: [QueuedRichEvent]())

private func post(_ event: RichEvent, number: Int = 0) {
    richQueue.withLock { $0.append(QueuedRichEvent(event: event, number: Int32(number))) }
    ko_ios_bridge_notify(richChannel)
}

struct RichAction: Decodable, Equatable, Identifiable {
    let id: Int
    let title: String
    var symbol: String?
    var enabled: Bool?
    /// Shown as its own button rather than in the More menu.
    var primary: Bool?
}

struct RichSnapshot: Decodable, Equatable {
    var key: String?
    var title: String?
    var subtitle: String?
    var html: String?
    var text: String?
    var actions: [RichAction]?
    var has_previous: Bool?
    var has_next: Bool?
    /// Start at the large detent (long text) rather than the medium one.
    var large: Bool?
    /// Start at a short detent (a footnote).
    var compact: Bool?
    var dark: Bool?
}

/// The text's HTML comes from the book (or Wikipedia), and UIKit's HTML import
/// runs through WebKit, which would fetch images, style sheets and CSS url()s.
/// Keep only formatting tags, with no attributes at all, so nothing in it can
/// name a resource.
private let allowedTags: Set<String> = [
    "p", "br", "div", "span", "i", "em", "b", "strong", "u", "s", "sup", "sub",
    "small", "big", "blockquote", "q", "cite", "code", "pre", "ul", "ol", "li",
    "dl", "dt", "dd", "h1", "h2", "h3", "h4", "h5", "h6", "hr", "a", "section",
    "aside", "article", "table", "tr", "td", "th", "tbody", "thead",
]

// swiftlint:disable force_try
private let droppedElements = try! NSRegularExpression(
    pattern: "<(script|style|head|title|svg|math|object|iframe|video|audio|template)\\b[^>]*>.*?</\\1\\s*>",
    options: [.caseInsensitive, .dotMatchesLineSeparators]
)
private let markupNoise = try! NSRegularExpression(
    pattern: "<!--.*?-->|<![^>]*>|<\\?[^>]*>",
    options: [.dotMatchesLineSeparators]
)
private let anyTag = try! NSRegularExpression(pattern: "<\\s*(/?)\\s*([A-Za-z][A-Za-z0-9]*)[^>]*>")
// swiftlint:enable force_try

func sanitizedHTML(_ html: String) -> String {
    var text = html as NSString
    for regex in [droppedElements, markupNoise] {
        text = regex.stringByReplacingMatches(
            in: text as String, range: NSRange(location: 0, length: text.length), withTemplate: ""
        ) as NSString
    }
    // Text between tags goes out with its angle brackets escaped: a "<" left by
    // a dropped tag must not join the text after it into a new tag.
    func escaped(_ segment: String) -> String {
        segment.replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }
    let output = NSMutableString()
    var last = 0
    for match in anyTag.matches(in: text as String, range: NSRange(location: 0, length: text.length)) {
        output.append(escaped(text.substring(with: NSRange(location: last, length: match.range.location - last))))
        let name = text.substring(with: match.range(at: 2)).lowercased()
        if allowedTags.contains(name) {
            output.append("<\(text.substring(with: match.range(at: 1)))\(name)>")
        }
        last = match.range.location + match.range.length
    }
    output.append(escaped(text.substring(from: last)))
    return output as String
}

@MainActor
@Observable
final class RichModel {
    var snapshot = RichSnapshot()
    var content = NSAttributedString()
    /// Bumped when the text changes, so the view scrolls back to the top.
    var generation = 0

    func apply(_ next: RichSnapshot) {
        let textChanged = next.html != snapshot.html || next.text != snapshot.text
            || next.dark != snapshot.dark || next.key != snapshot.key
        snapshot = next
        if textChanged {
            content = Self.render(next)
            generation += 1
        }
    }

    private static func render(_ snapshot: RichSnapshot) -> NSAttributedString {
        let font = UIFont.preferredFont(forTextStyle: .body)
        let serif = font.fontDescriptor.withDesign(.serif).map { UIFont(descriptor: $0, size: 0) } ?? font
        if let raw = snapshot.html, !raw.isEmpty {
            let html = sanitizedHTML(raw)
            let color = snapshot.dark == true ? "#ebebf0" : "#1c1c1e"
            let styled = """
            <style>
            body { font-family: -apple-system-ui-serif, Georgia, serif; font-size: \(Int(serif.pointSize))px; color: \(color); }
            a { color: inherit; text-decoration: none; }
            </style>
            \(html)
            """
            if let data = styled.data(using: .utf8),
               let parsed = try? NSMutableAttributedString(
                   data: data,
                   options: [.documentType: NSAttributedString.DocumentType.html,
                             .characterEncoding: String.Encoding.utf8.rawValue],
                   documentAttributes: nil
               ) {
                // Links point inside the book: following one isn't the sheet's job.
                parsed.removeAttribute(.link, range: NSRange(location: 0, length: parsed.length))
                // Trailing newlines from block elements leave a gap at the end.
                while parsed.string.hasSuffix("\n") {
                    parsed.deleteCharacters(in: NSRange(location: parsed.length - 1, length: 1))
                }
                return parsed
            }
        }
        return NSAttributedString(string: snapshot.text ?? "", attributes: [
            .font: serif,
            .foregroundColor: UIColor.label,
        ])
    }
}

/// Selectable, scrolling text: copy and look-up work as anywhere else.
private struct RichTextView: UIViewRepresentable {
    let content: NSAttributedString
    let generation: Int

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isSelectable = true
        view.backgroundColor = .clear
        view.adjustsFontForContentSizeCategory = true
        view.textContainerInset = UIEdgeInsets(top: 8, left: 16, bottom: 24, right: 16)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        if context.coordinator.generation != generation {
            context.coordinator.generation = generation
            view.attributedText = content
            view.setContentOffset(.zero, animated: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var generation = -1
    }
}

struct RichSheetView: View {
    @Bindable var model: RichModel

    private var snapshot: RichSnapshot { model.snapshot }
    private var actions: [RichAction] { snapshot.actions ?? [] }

    var body: some View {
        NavigationStack {
            RichTextView(content: model.content, generation: model.generation)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle(snapshot.title ?? "")
                .navigationBarTitleDisplayMode(.inline)
                .richSubtitle(snapshot.subtitle)
                .toolbar { toolbarContent }
        }
        .preferredColorScheme(snapshot.dark == true ? .dark : nil)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Close", systemImage: "xmark") {
                RichSheetHost.shared.dismissByUser()
            }
        }
        if snapshot.has_previous != nil || snapshot.has_next != nil {
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Previous", systemImage: "chevron.up") { post(.previous) }
                    .disabled(snapshot.has_previous != true)
                Button("Next", systemImage: "chevron.down") { post(.next) }
                    .disabled(snapshot.has_next != true)
            }
        }
        ForEach(actions.filter { $0.primary == true }) { action in
            ToolbarItem(placement: .primaryAction) {
                actionButton(action)
            }
        }
        let others = actions.filter { $0.primary != true }
        if !others.isEmpty {
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") {
                    ForEach(others) { action in
                        actionButton(action)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func actionButton(_ action: RichAction) -> some View {
        Group {
            if let symbol = action.symbol {
                Button(action.title, systemImage: symbol) {
                    post(.action, number: action.id)
                }
            } else {
                Button(action.title) {
                    post(.action, number: action.id)
                }
            }
        }
        .disabled(action.enabled == false)
    }
}

private extension View {
    @ViewBuilder
    func richSubtitle(_ subtitle: String?) -> some View {
        if #available(iOS 26.0, *), let subtitle, !subtitle.isEmpty {
            self.navigationSubtitle(subtitle)
        } else {
            self
        }
    }
}

private extension UISheetPresentationController.Detent.Identifier {
    static let compact = Self("ko.rich.compact")
}

private func startDetent(_ snapshot: RichSnapshot) -> UISheetPresentationController.Detent.Identifier {
    if snapshot.large == true { return .large }
    if snapshot.compact == true { return .compact }
    return .medium
}

@MainActor
final class RichSheetHost: NSObject, UIAdaptivePresentationControllerDelegate {
    static let shared = RichSheetHost()

    let model = RichModel()
    private var controller: UIHostingController<RichSheetView>?
    private var wantVisible = false
    private var transitioning = false

    func apply(_ snapshot: RichSnapshot) {
        let newKey = snapshot.key != model.snapshot.key
        model.apply(snapshot)
        controller?.overrideUserInterfaceStyle = snapshot.dark == true ? .dark : .unspecified
        if newKey, let sheet = controller?.sheetPresentationController, controller?.presentingViewController != nil {
            sheet.animateChanges {
                sheet.selectedDetentIdentifier = startDetent(snapshot)
            }
        }
    }

    func setVisible(_ visible: Bool) {
        wantVisible = visible
        reconcile()
    }

    func dismissByUser() {
        setVisible(false)
        post(.dismissed)
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        wantVisible = false
        post(.dismissed)
    }

    private func reconcile() {
        guard !transitioning else { return }
        let presented = controller?.presentingViewController != nil
        guard wantVisible != presented else { return }
        let done = { [weak self] in
            guard let self else { return }
            self.transitioning = false
            self.reconcile()
        }
        if presented, let controller {
            transitioning = true
            controller.dismiss(animated: true, completion: done)
            return
        }
        guard let presenter = ko_ios_top_view_controller() else { return }
        if presenter.isBeingPresented || presenter.isBeingDismissed || ko_ios_menu_transitioning() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.reconcile()
            }
            return
        }
        let host = controller ?? UIHostingController(rootView: RichSheetView(model: model))
        controller = host
        host.overrideUserInterfaceStyle = model.snapshot.dark == true ? .dark : .unspecified
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.custom(identifier: .compact) { _ in 240 }, .medium(), .large()]
            sheet.selectedDetentIdentifier = startDetent(model.snapshot)
            sheet.prefersGrabberVisible = true
        }
        host.presentationController?.delegate = self
        transitioning = true
        presenter.present(host, animated: true, completion: done)
    }
}

// MARK: - C entry points

/// Updates the sheet's content (it shows once made visible).
@_cdecl("ko_ios_rich_show")
public func ko_ios_rich_show(_ json: UnsafePointer<CChar>) {
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        do {
            let snapshot = try JSONDecoder().decode(RichSnapshot.self, from: data)
            RichSheetHost.shared.apply(snapshot)
        } catch {
            NSLog("ko_ios_rich_show: bad snapshot: %@", String(describing: error))
        }
    }
}

@_cdecl("ko_ios_rich_set_visible")
public func ko_ios_rich_set_visible(_ visible: Bool) {
    DispatchQueue.main.async {
        RichSheetHost.shared.setVisible(visible)
    }
}

@_cdecl("ko_ios_rich_close")
public func ko_ios_rich_close() {
    richQueue.withLock { $0.removeAll() }
    DispatchQueue.main.async {
        RichSheetHost.shared.setVisible(false)
    }
}

/// Returns the next event (0 when there's none) and fills in its number.
@_cdecl("ko_ios_rich_poll")
public func ko_ios_rich_poll(_ number: UnsafeMutablePointer<Int32>) -> Int32 {
    let next = richQueue.withLock { queue -> QueuedRichEvent? in
        queue.isEmpty ? nil : queue.removeFirst()
    }
    guard let next else { return 0 }
    number.pointee = next.number
    return next.event.rawValue
}
