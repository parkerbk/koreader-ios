//
// EditDetails.swift
//
// Changes to a book's title, authors, series, genres, description and cover.
// KOReader keeps them next to the book; the book's file isn't touched.
//

import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct EditDetailsView: View {
    let book: LibraryBook
    @Environment(LibraryModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String]?
    @State private var cover = CoverChange.none
    @State private var photo: PhotosPickerItem?
    @State private var isChoosingPhoto = false
    @State private var isChoosingFile = false
    @State private var failed = false

    private enum CoverChange {
        case none, original
        case new(UIImage, Data)
    }

    private var detail: LibraryDetail? { model.detail?.path == book.path ? model.detail : nil }

    private var hasChanges: Bool {
        if case .none = cover { return values != nil && values != detail?.edit }
        return true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { coverRow }
                Section("Title") { field("title", "Title") }
                Section {
                    field("authors", "Authors", lines: 1...6)
                } header: {
                    Text("Authors")
                } footer: {
                    Text("One on each line.")
                }
                Section("Series") {
                    field("series", "Series")
                    field("series_index", "Number").keyboardType(.decimalPad)
                }
                Section {
                    field("keywords", "Genres", lines: 1...8)
                } header: {
                    Text("Genres")
                } footer: {
                    Text("One on each line.")
                }
                Section {
                    field("description", "Description", lines: 3...12)
                } header: {
                    Text("Description")
                } footer: {
                    Text("Clear a field to go back to what the book says. The book’s file isn’t changed.")
                }
            }
            .disabled(values == nil)
            .navigationTitle("Edit Details")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", systemImage: "checkmark", action: save).disabled(!hasChanges)
                }
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .onAppear {
            values = detail?.edit
            if values == nil { model.send("describe", ["path": book.path]) }
        }
        // Only the first time: what's been typed since stays.
        .onChange(of: detail?.edit) { _, edit in if values == nil { values = edit } }
        .photosPicker(isPresented: $isChoosingPhoto, selection: $photo, matching: .images)
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            use(try? Data(contentsOf: url))
        }
        .task(id: photo) {
            guard let photo else { return }
            let data = try? await photo.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            use(data)
            self.photo = nil
        }
        .alert("That Picture Can’t Be Used", isPresented: $failed) { Button("OK") {} }
    }

    private var coverRow: some View {
        HStack(spacing: 20) {
            switch cover {
            case .new(let image, _):
                Image(uiImage: image).resizable().scaledToFit().frame(width: 80, height: 120)
                    .clipShape(.rect(cornerRadius: 4)).accessibilityLabel("New cover")
            case .original:
                CoverImage(path: nil, title: book.title, author: book.author, width: 80)
            case .none:
                CoverView(book: book, width: 80)
            }
            Menu("Change Cover") {
                Button("Choose Photo…", systemImage: "photo") { isChoosingPhoto = true }
                Button("Choose File…", systemImage: "folder") { isChoosingFile = true }
                if case .new = cover {
                    Button("Undo", systemImage: "arrow.uturn.backward") { cover = .none }
                } else if detail?.custom_cover == true {
                    Button("Use the Book’s Own", systemImage: "book.closed") { cover = .original }
                }
            }
        }
    }

    private func field(_ key: String, _ name: String, lines: ClosedRange<Int>? = nil) -> some View {
        TextField(name, text: .init(get: { values?[key] ?? "" }, set: { values?[key] = $0 }), axis: lines == nil ? .horizontal : .vertical)
            .lineLimit(lines ?? 1...1)
            .accessibilityLabel(name)
    }

    /// As a JPEG no larger than a cover is ever shown. A picture wider than
    /// it's tall is cut to its middle, in the shape of a book.
    private func use(_ data: Data?) {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              var image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600,
              ] as CFDictionary) else {
            failed = true
            return
        }
        if image.width > image.height {
            let width = image.height * 2 / 3
            let middle = CGRect(x: (image.width - width) / 2, y: 0, width: width, height: image.height)
            image = image.cropping(to: middle) ?? image
        }
        guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else {
            failed = true
            return
        }
        cover = .new(UIImage(cgImage: image), jpeg)
    }

    private func save() {
        var event: [String: Any] = ["path": book.path]
        if let values, values != detail?.edit { event["edit"] = values }
        switch cover {
        case .none: break
        case .original: event["cover"] = ""
        case .new(_, let jpeg):
            let file = URL.temporaryDirectory.appending(path: "cover-\(UUID().uuidString).jpg")
            guard (try? jpeg.write(to: file)) != nil else {
                failed = true
                return
            }
            event["cover"] = file.path
        }
        model.send("set_details", event)
        dismiss()
    }
}
