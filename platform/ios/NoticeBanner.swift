//
// NoticeBanner.swift
//
// A line of text at the top of the page with one thing to do about it, such as
// "Moved to where you left off on iPad" and Undo. It leaves by itself.
//

import SwiftUI
import UIKit

private struct Notice: Decodable, Equatable {
    var text: String
    var action: String?
    var symbol: String?
    var seconds: Double?
}

@MainActor
@Observable
private final class NoticeModel {
    var notice: Notice?
}

@MainActor
private final class NoticeBanner {
    static let shared = NoticeBanner()
    private let model = NoticeModel()
    private var controller: UIHostingController<NoticeView>?
    private var hide: Task<Void, Never>?

    func show(_ notice: Notice, dark: Bool) {
        guard let root = ko_ios_main_window()?.rootViewController else { return }
        let host = controller ?? UIHostingController(rootView: NoticeView(model: model) { [weak self] acted in
            self?.dismiss()
            if acted { postScreenEvent("notice", "action") }
        })
        if controller == nil {
            controller = host
            host.view.backgroundColor = .clear
            host.sizingOptions = .intrinsicContentSize
            host.view.translatesAutoresizingMaskIntoConstraints = false
            root.addChild(host)
            root.view.addSubview(host.view)
            NSLayoutConstraint.activate([
                host.view.topAnchor.constraint(equalTo: root.view.topAnchor),
                host.view.centerXAnchor.constraint(equalTo: root.view.centerXAnchor),
                host.view.widthAnchor.constraint(lessThanOrEqualTo: root.view.widthAnchor),
            ])
            host.didMove(toParent: root)
        }
        host.overrideUserInterfaceStyle = dark ? .dark : .light
        host.view.superview?.bringSubviewToFront(host.view)
        host.view.isHidden = false
        withAnimation(.snappy) { model.notice = notice }
        UIAccessibility.post(notification: .announcement, argument: notice.text)
        hide?.cancel()
        // Long enough to find the button with VoiceOver.
        let seconds = UIAccessibility.isVoiceOverRunning ? 20 : notice.seconds ?? 7
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.dismiss() }
        }
    }

    func dismiss() {
        hide?.cancel()
        withAnimation(.snappy) { model.notice = nil } completion: {
            if self.model.notice == nil { self.controller?.view.isHidden = true }
        }
    }
}

private struct NoticeView: View {
    let model: NoticeModel
    let done: (Bool) -> Void

    var body: some View {
        ZStack {
            if let notice = model.notice {
                HStack(spacing: 12) {
                    if let symbol = notice.symbol {
                        Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
                    }
                    Text(notice.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                    if let action = notice.action {
                        Button(action) { done(true) }.font(.subheadline.weight(.semibold))
                            .frame(minHeight: 44).contentShape(.rect)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, notice.action == nil ? 12 : 2)
                .modifier(NoticeBackground())
                .frame(maxWidth: 520)
                .padding(.horizontal, 16)
                .gesture(DragGesture(minimumDistance: 8).onEnded { if $0.translation.height < 0 { done(false) } })
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.top, 8)
    }
}

private struct NoticeBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            // Tinted, or the page's words show through the notice's.
            content.glassEffect(.regular.tint(Color(.systemBackground).opacity(0.75)), in: .rect(cornerRadius: 24))
        } else {
            content.background(.regularMaterial, in: .rect(cornerRadius: 24))
                .shadow(color: .black.opacity(0.15), radius: 10, y: 3)
        }
    }
}

@_cdecl("ko_ios_notice_show")
public func ko_ios_notice_show(_ json: UnsafePointer<CChar>, _ dark: Bool) {
    let data = Data(bytes: json, count: strlen(json))
    DispatchQueue.main.async {
        guard let notice = try? JSONDecoder().decode(Notice.self, from: data) else { return }
        NoticeBanner.shared.show(notice, dark: dark)
    }
}

@_cdecl("ko_ios_notice_hide")
public func ko_ios_notice_hide() {
    DispatchQueue.main.async { NoticeBanner.shared.dismiss() }
}
