//
// AppearanceSheet.swift
//
// How the page looks: text size and font, background, night mode and
// brightness (see frontend/apps/reader/modules/readernativeappearance.lua).
// The page stays visible above the sheet and changes as the controls move.
//

import CoreText
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Snapshot

struct AppearanceSnapshot: Decodable {
    struct Typeface: Decodable, Identifiable, Hashable {
        let name: String
        var file: String?
        var index: Int?
        var recent: Bool?
        var id: String { name }
    }
    struct Text: Decodable {
        var font: String?
        var size: Double
        var weight: Double
        var line_spacing: Double
        var side_margin: Double
        var top_margin: Double
        var justified: Bool
        var columns: Int
        var automatic_columns: Bool?
        var is_default: Bool?
    }
    /// Colors to read in, for the light around (frontend/ui/pageappearance.lua).
    struct Template: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        let use: String
        let background: String
        let text: String
        var weight: Double?
    }
    /// Missing for PDFs and comics, which bring their own text layout.
    var text: Text?
    /// Only in the first snapshot: the list doesn't change while the sheet is up,
    /// except after adding a font.
    var fonts: [Typeface]?
    var fonts_dir: String?
    var day: String
    var night: String
    var softness: Double
    var templates: [Template]
    /// The one in use now, by day or by night.
    var template: String?
    var is_night: Bool
    /// off, on, system, sun or hours
    var night_mode: String
    var night_from: Int
    var night_to: Int
    /// Minutes after midnight, once a location is known.
    var sunset: Int?
    var sunrise: Int?
    var locating: Bool?
    /// none, curl, slide or fade
    var page_turn: String
    var stay_awake: Bool
}

@MainActor
@Observable
final class AppearanceModel {
    var snapshot: AppearanceSnapshot?
    var fonts: [AppearanceSnapshot.Typeface] = []

    func apply(_ next: AppearanceSnapshot) {
        if let fonts = next.fonts { self.fonts = fonts }
        snapshot = next
    }
}

@MainActor
final class AppearanceScreen: NativeScreen {
    static let shared = AppearanceScreen()
    let name = "appearance"
    let model = AppearanceModel()

    var style: NativeScreenStyle {
        .sheet(detents: [.medium(), .large()], undimmed: true)
    }

    func apply(_ data: Data) throws {
        model.apply(try JSONDecoder().decode(AppearanceSnapshot.self, from: data))
    }

    func makeView() -> AnyView {
        AnyView(AppearanceView(model: model))
    }
}

@MainActor
private func set(_ key: String, _ value: Any) {
    postScreenEvent("appearance", "set", ["key": key, "value": value])
}

@MainActor
private func act(_ event: String, _ values: [String: Any] = [:]) {
    postScreenEvent("appearance", event, values)
}

// MARK: - Backgrounds

struct PageBackground: Identifiable, Hashable {
    let name: String
    let hex: String
    var id: String { hex }

    static let day = [
        PageBackground(name: "White", hex: "FFFFFF"),
        PageBackground(name: "Paper", hex: "F7F5F0"),
        PageBackground(name: "Cream", hex: "FDF6E3"),
        PageBackground(name: "Sepia", hex: "F1E3C6"),
        PageBackground(name: "Gray", hex: "D8D8D8"),
        PageBackground(name: "Green", hex: "CCE8CF"),
    ]
    static let night = [
        PageBackground(name: "Black", hex: "000000"),
        PageBackground(name: "Charcoal", hex: "1C1C1E"),
        PageBackground(name: "Slate", hex: "2C2F33"),
        PageBackground(name: "Brown", hex: "231C16"),
        PageBackground(name: "Navy", hex: "10192B"),
        PageBackground(name: "Forest", hex: "121F18"),
    ]
}

extension Color {
    init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0xFFFFFF
        self.init(
            .sRGB,
            red: Double(value >> 16 & 0xFF) / 255,
            green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    var hex: String {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: nil)
        let byte = { (value: CGFloat) in Int((min(max(value, 0), 1) * 255).rounded()) }
        return String(format: "%02X%02X%02X", byte(red), byte(green), byte(blue))
    }
}

// MARK: - Sheet

private struct AppearanceView: View {
    let model: AppearanceModel

    var body: some View {
        NavigationStack {
            Form {
                if let snapshot = model.snapshot {
                    if let text = snapshot.text {
                        Section { TextSizeRow(size: text.size); FontRow(model: model, text: text) }
                    }
                    Section {
                        TemplateRow(templates: snapshot.templates, selected: snapshot.template)
                    } header: {
                        Text("Reading templates")
                    } footer: {
                        Text("Tap the one in use to turn it off. Your day and night choices are kept separately.")
                    }
                    Section("Background") {
                        BackgroundRow(
                            title: snapshot.is_night ? "Night" : "Day",
                            presets: snapshot.is_night ? PageBackground.night : PageBackground.day,
                            selected: snapshot.is_night ? snapshot.night : snapshot.day,
                            key: snapshot.is_night ? "night" : "day",
                            fromTemplate: snapshot.template != nil,
                            softness: snapshot.softness
                        )
                        BrightnessRow()
                        SettingSlider(
                            title: "Soften text", value: snapshot.softness, range: 0...0.6, step: 0.05,
                            key: "softness", format: { $0.formatted(.percent.precision(.fractionLength(0))) }
                        )
                    }
                    NightModeSection(snapshot: snapshot)
                    if let text = snapshot.text {
                        LayoutSection(text: text)
                    }
                    Section {
                        Picker("Page turn", selection: Binding(get: { snapshot.page_turn }, set: { set("page_turn", $0) })) {
                            Text("Curl").tag("curl")
                            Text("Slide").tag("slide")
                            Text("Fade").tag("fade")
                            Text("None").tag("none")
                        }
                        Toggle("Keep screen on", isOn: Binding(get: { snapshot.stay_awake }, set: { set("stay_awake", $0) }))
                    } footer: {
                        Text("The screen can still turn off after ten minutes on the same page.")
                    }
                    Section {
                        if let text = snapshot.text {
                            Button("Use this text style for all books") { act("make_default") }
                                .disabled(text.is_default == true)
                        }
                        Button("All settings") { act("all_settings") }
                    }
                }
            }
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") {
                        NativeScreens.host("appearance")?.dismissByUser()
                    }
                }
            }
        }
    }
}

private struct TextSizeRow: View {
    let size: Double

    var body: some View {
        HStack {
            sizeButton("Smaller text", font: .body, delta: -1)
            Spacer()
            Text(size, format: .number.precision(.fractionLength(0...1)))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .animation(.snappy, value: size)
                .accessibilityLabel("Text size \(size.formatted())")
            Spacer()
            sizeButton("Larger text", font: .title2, delta: 1)
        }
        .buttonStyle(.borderless)
    }

    private func sizeButton(_ label: String, font: Font, delta: Double) -> some View {
        Button {
            set("size", size + delta)
        } label: {
            Text("A")
                .font(font.weight(.medium))
                .frame(minWidth: 72, minHeight: 44)
                .contentShape(.rect)
        }
        .accessibilityLabel(label)
        .buttonRepeatBehavior(.enabled)
    }
}

private struct FontRow: View {
    let model: AppearanceModel
    let text: AppearanceSnapshot.Text

    var body: some View {
        NavigationLink {
            FontList(model: model)
        } label: {
            LabeledContent("Font") {
                Text(text.font ?? "")
                    .font(TypefaceLoader.shared.font(model.fonts.first { $0.name == text.font }, size: 17))
                    .lineLimit(1)
            }
        }
    }
}

private struct TemplateRow: View {
    let templates: [AppearanceSnapshot.Template]
    let selected: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 10) {
                ForEach(templates) { template in
                    Button {
                        set("template", template.id)
                    } label: {
                        TemplateCard(template: template, isSelected: template.id == selected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(template.name) template")
                    .accessibilityValue(template.use)
                    .accessibilityAddTraits(template.id == selected ? [.isButton, .isSelected] : .isButton)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: selected)
    }
}

private struct TemplateCard: View {
    let template: AppearanceSnapshot.Template
    let isSelected: Bool
    @ScaledMetric(relativeTo: .caption) private var width = 78

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // The page's own colors, not the theme's.
            Text("Aa")
                .font(.title2.weight(template.weight == nil ? .regular : .semibold))
                .fontDesign(.serif)
                .foregroundStyle(Color(hex: template.text))
                .frame(maxWidth: .infinity, minHeight: 56)
                .background(Color(hex: template.background), in: .rect(cornerRadius: 10))
                .overlay {
                    RoundedRectangle(cornerRadius: 10)
                        .strokeBorder(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                      lineWidth: isSelected ? 3 : 1)
                }
                .overlay(alignment: .bottomTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, .tint)
                            .padding(6)
                    }
                }
            Text(template.name)
                .font(.caption.weight(isSelected ? .semibold : .regular))
            Text(template.use)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(width: width)
        .contentShape(.rect)
    }
}

private struct BackgroundRow: View {
    let title: String
    let presets: [PageBackground]
    let selected: String
    let key: String
    /// A template's background isn't one chosen here.
    let fromTemplate: Bool
    let softness: Double

    private var isCustom: Bool { !fromTemplate && !presets.contains { $0.hex == selected } }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 14) {
                ForEach(presets) { preset in
                    let isSelected = !fromTemplate && preset.hex == selected
                    Button {
                        set(key, preset.hex)
                    } label: {
                        swatch(preset.name, hex: preset.hex, selected: isSelected)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(preset.name) background")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
                VStack(spacing: 6) {
                    ColorPicker(
                        "Custom background",
                        selection: Binding(
                            get: { Color(hex: selected) },
                            set: { set(key, $0.hex) }
                        ),
                        supportsOpacity: false
                    )
                    .labelsHidden()
                    .frame(width: 48, height: 48)
                    caption("Custom", selected: isCustom)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.hidden)
        .sensoryFeedback(.selection, trigger: selected)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(title) background")
    }

    private func swatch(_ name: String, hex: String, selected: Bool) -> some View {
        VStack(spacing: 6) {
            Circle()
                .fill(Color(hex: hex))
                .overlay {
                    Text("Aa")
                        .font(.callout.weight(.medium))
                        .fontDesign(.serif)
                        // What the page's text comes out as, not a theme colour.
                        .foregroundStyle(key == "night" ? Color.white.opacity(1 - softness) : Color.black.opacity(1 - softness))
                }
                .overlay {
                    Circle().strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                          lineWidth: selected ? 3 : 1)
                }
                .frame(width: 48, height: 48)
            caption(name, selected: selected)
        }
    }

    private func caption(_ name: String, selected: Bool) -> some View {
        Text(name)
            .font(.caption)
            .fontWeight(selected ? .semibold : .regular)
            .foregroundStyle(selected ? .primary : .secondary)
    }
}

private struct BrightnessRow: View {
    @State private var brightness = 0.5

    private var screen: UIScreen? { ko_ios_main_window()?.windowScene?.screen }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "sun.min").foregroundStyle(.secondary)
            Slider(value: $brightness, in: 0...1)
                .accessibilityLabel("Brightness")
            Image(systemName: "sun.max").foregroundStyle(.secondary)
        }
        .onChange(of: brightness) { _, value in
            if let screen, abs(screen.brightness - value) > 0.005 { screen.brightness = value }
        }
        .onAppear { if let screen { brightness = Double(screen.brightness) } }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            if let screen { brightness = screen.brightness }
        }
    }
}

/// Moves freely, and sends its value when it settles: laying a book out again
/// takes too long to do at every step.
private struct SettingSlider: View {
    let title: String
    let value: Double
    let range: ClosedRange<Double>
    let step: Double
    let key: String
    let format: (Double) -> String
    @State private var dragging: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                Text(format(dragging ?? value)).monospacedDigit()
            }
            Slider(
                value: Binding(get: { dragging ?? min(max(value, range.lowerBound), range.upperBound) },
                               set: { dragging = $0 }),
                in: range, step: step
            ) { editing in
                if !editing, let settled = dragging { set(key, settled) }
            }
            .accessibilityLabel(title)
            .accessibilityValue(format(dragging ?? value))
        }
        .onChange(of: value) { dragging = nil }
    }
}

private struct NightModeSection: View {
    let snapshot: AppearanceSnapshot

    private var isAutomatic: Bool { !["off", "on"].contains(snapshot.night_mode) }

    var body: some View {
        Section {
            Picker("Night mode", selection: Binding(
                get: { isAutomatic ? "auto" : snapshot.night_mode },
                set: { set("night_mode", $0 == "auto" ? "system" : $0) }
            )) {
                Text("Off").tag("off")
                Text("On").tag("on")
                Text("Automatic").tag("auto")
            }
            .pickerStyle(.segmented)
            if isAutomatic {
                Picker("Follow", selection: Binding(
                    get: { snapshot.night_mode },
                    set: { set("night_mode", $0) }
                )) {
                    Text("Device appearance").tag("system")
                    Text("Sunset to sunrise").tag("sun")
                    Text("Set hours").tag("hours")
                }
                if snapshot.night_mode == "hours" {
                    timePicker("From", minutes: snapshot.night_from, key: "night_from")
                    timePicker("Until", minutes: snapshot.night_to, key: "night_to")
                }
                if snapshot.night_mode == "sun" {
                    if let sunset = snapshot.sunset, let sunrise = snapshot.sunrise {
                        LabeledContent("Tonight") {
                            Text("\(date(sunset), style: .time) – \(date(sunrise), style: .time)")
                        }
                    }
                    Button(snapshot.locating == true ? "Finding your location…"
                           : snapshot.sunset == nil ? "Use my location" : "Update my location") {
                        act("locate")
                    }
                    .disabled(snapshot.locating == true)
                }
            }
        } header: {
            Text("Night mode")
        } footer: {
            switch snapshot.night_mode {
            case "system": Text("Night mode turns on when your device goes dark.")
            case "sun" where snapshot.sunset == nil: Text("KOReader needs your location to work out sunset and sunrise.")
            default: EmptyView()
            }
        }
    }

    private func date(_ minutes: Int) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: .now) ?? .now
    }

    private func timePicker(_ title: String, minutes: Int, key: String) -> some View {
        DatePicker(title, selection: Binding(
            get: { date(minutes) },
            set: {
                let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
                set(key, (parts.hour ?? 0) * 60 + (parts.minute ?? 0))
            }
        ), displayedComponents: .hourAndMinute)
    }
}

private struct LayoutSection: View {
    let text: AppearanceSnapshot.Text

    var body: some View {
        Section("Layout") {
            SettingSlider(title: "Line spacing", value: text.line_spacing, range: 70...180, step: 5,
                          key: "line_spacing", format: { "\(Int($0))%" })
            SettingSlider(title: "Side margins", value: text.side_margin, range: 0...100, step: 5,
                          key: "side_margin", format: { "\(Int($0))" })
            SettingSlider(title: "Top and bottom margins", value: text.top_margin, range: 0...100, step: 5,
                          key: "top_margin", format: { "\(Int($0))" })
            SettingSlider(title: "Boldness", value: text.weight, range: -1...3, step: 0.5,
                          key: "weight", format: { $0 == 0 ? "Regular" : $0.formatted(.number.sign(strategy: .always())) })
            Toggle("Justify text", isOn: Binding(get: { text.justified }, set: { set("justified", $0) }))
            if text.automatic_columns != true {
                Toggle("Two columns", isOn: Binding(get: { text.columns == 2 }, set: { set("columns", $0 ? 2 : 1) }))
            }
        }
    }
}

// MARK: - Fonts

/// Makes SwiftUI fonts from the files KOReader found, so each is shown in its
/// own face without registering it with the system.
@MainActor
final class TypefaceLoader {
    static let shared = TypefaceLoader()
    private var cache: [String: Font] = [:]

    func font(_ typeface: AppearanceSnapshot.Typeface?, size: CGFloat) -> Font {
        guard let typeface, let file = typeface.file else { return .system(size: size) }
        let key = "\(typeface.name)|\(size)"
        if let font = cache[key] { return font }
        var result = Font.system(size: size)
        let url = URL(fileURLWithPath: file)
        if let descriptors = CTFontManagerCreateFontDescriptorsFromURL(url as CFURL) as? [CTFontDescriptor],
           !descriptors.isEmpty {
            // KOReader's index counts from 0, and can carry flags above that.
            let index = min(max(typeface.index ?? 0, 0) & 0xFFFF, descriptors.count - 1)
            result = Font(CTFontCreateWithFontDescriptor(descriptors[index], size, nil))
        }
        cache[key] = result
        return result
    }
}

private struct FontList: View {
    let model: AppearanceModel
    @State private var query = ""
    @State private var importing = false
    @State private var importError: String?

    private var current: String? { model.snapshot?.text?.font }

    /// Faces made for long text, out of the hundred or so that iOS and KOReader bring.
    /// Bookerly and Caecilia can't be included, but people add their own copies.
    private static let bookFaces: Set<String> = [
        "Athelas", "Atkinson Hyperlegible", "Avenir Next", "Bookerly", "Charter", "Georgia", "Hoefler Text", "Iowan Old Style",
        "Literata", "New York", "Noto Sans", "Noto Serif", "OpenDyslexic", "Palatino", "Seravek", "Bitter",
    ]

    /// Caecilia's name depends on where the copy came from ("PMN Caecilia", "Caecilia LT Std").
    private static func isBookFace(_ name: String) -> Bool {
        bookFaces.contains(name) || name.contains("Caecilia")
    }

    var body: some View {
        let matches = model.fonts.filter { query.isEmpty || $0.name.localizedStandardContains(query) }
        let recent = query.isEmpty ? matches.filter { $0.recent == true } : []
        List {
            if !recent.isEmpty {
                Section("Recent") { ForEach(recent) { row($0) } }
            }
            if query.isEmpty {
                Section("Good for reading") {
                    ForEach(matches.filter { Self.isBookFace($0.name) && $0.recent != true }) { row($0) }
                }
            }
            Section(query.isEmpty ? "All fonts" : "") { ForEach(matches) { row($0) } }
        }
        .overlay {
            if matches.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search fonts")
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            Button("Add font", systemImage: "plus") { importing = true }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.font], allowsMultipleSelection: true) { result in
            add(result)
        }
        .alert("Couldn’t add the font", isPresented: Binding(
            get: { importError != nil }, set: { if !$0 { importError = nil } }
        )) {} message: { Text(importError ?? "") }
    }

    private func row(_ typeface: AppearanceSnapshot.Typeface) -> some View {
        Button {
            set("font", typeface.name)
        } label: {
            HStack {
                Text(typeface.name)
                    .font(TypefaceLoader.shared.font(typeface, size: 19))
                    .lineLimit(1)
                Spacer()
                if typeface.name == current {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .frame(minHeight: 32)
            .contentShape(.rect)
        }
        .tint(.primary)
        .accessibilityAddTraits(typeface.name == current ? .isSelected : [])
    }

    private func add(_ result: Result<[URL], Error>) {
        do {
            let urls = try result.get()
            guard let directory = model.snapshot?.fonts_dir else { return }
            let folder = URL(fileURLWithPath: directory, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var added: [String] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                let destination = folder.appendingPathComponent(url.lastPathComponent)
                if !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.copyItem(at: url, to: destination)
                }
                added.append(destination.path)
            }
            if !added.isEmpty { act("fonts_added", ["files": added]) }
        } catch {
            importError = error.localizedDescription
        }
    }
}

// MARK: - The device's own appearance

private let systemChannel: UInt32 = 256

@MainActor private var watchingAppearance = false

/// 1 when iOS is in dark mode, 0 when it isn't, -1 before there's a window. The scene's traits, not a view's: the app's
/// own sheets are set light or dark to match the page.
@_cdecl("ko_ios_system_is_dark")
public func ko_ios_system_is_dark() -> Int32 {
    MainActor.assumeIsolated {
        guard let scene = ko_ios_main_window()?.windowScene else { return -1 }
        if !watchingAppearance {
            watchingAppearance = true
            scene.registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (_: UIWindowScene, _) in
                ko_ios_bridge_notify(systemChannel)
            }
        }
        return scene.traitCollection.userInterfaceStyle == .dark ? 1 : 0
    }
}

/// iOS flips an app light and dark in the background to take its app switcher
/// pictures: those changes aren't the user's.
@_cdecl("ko_ios_app_is_active")
public func ko_ios_app_is_active() -> Bool {
    MainActor.assumeIsolated { UIApplication.shared.applicationState != .background }
}
