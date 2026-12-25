import ImagePlayground
import PhotosUI
import SwiftUI

struct StickersView: View {
    /// A picture that isn't in the library yet.
    private struct Draft: Identifiable {
        let id = UUID()
        let image: CGImage
        var name = ""
        /// Photos usually make better stickers without their background. Generated pictures are already composed.
        let cutsOut: Bool
    }

    let library: StickerLibrary
    @Environment(ProStore.self) private var proStore
    @Environment(\.dismiss) private var dismiss
    @State private var stickers = [Sticker]()
    @State private var unreadable = false
    @State private var photo: PhotosPickerItem?
    /// A photo in iCloud can take a while, so whatever is chosen next replaces it.
    @State private var opening: Task<Void, Never>?
    @State private var showPro = false
    @State private var draft: Draft?
    @State private var editing: Sticker?
    @State private var choosingPhoto = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if proStore.checkedAccess && proStore.access == nil {
                        ProNotice(
                            text: "Try stickers free in the practice editor. Pro and Allow Full Access add them to the keyboard in other apps.",
                            screen: "stickers"
                        ) {
                            opening?.cancel()
                            showPro = true
                        }
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 10) { sources }
                            VStack(spacing: 10) { sources }
                        }
                        .disabled(unreadable)
                        Text(footnote)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if unreadable {
                        ContentUnavailableView {
                            Label("Couldn’t open your stickers", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text("MonkeyBoard hasn’t changed or deleted them.")
                        } actions: {
                            Button("Try Again", action: reload)
                                .accessibilityIdentifier("stickers.retry")
                        }
                        .padding(.top, 24)
                    } else if stickers.isEmpty {
                        ContentUnavailableView(
                            "No stickers yet",
                            systemImage: "face.dashed",
                            description: Text("Add one, then tap the smiley on the keyboard and choose Stickers.")
                        )
                        .padding(.top, 24)
                    } else {
                        grid
                    }
                }
                .padding(18)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("Stickers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("stickers.done")
                }
            }
            .photosPicker(isPresented: $choosingPhoto, selection: $photo, matching: .images)
            .onChange(of: photo) { _, item in
                guard let item else { return }
                photo = nil
                opening?.cancel()
                opening = Task { await open(item) }
            }
            .sheet(item: $draft, onDismiss: reload) { draft in
                StickerEditor(image: draft.image, name: draft.name, cutsOut: draft.cutsOut) { image, name in
                    try library.add(image, name: name)
                }
            }
            .sheet(item: $editing, onDismiss: reload) { sticker in
                StickerDetail(sticker: sticker, library: library)
            }
            .sheet(isPresented: $showPro) { ProView() }
            .alert("Couldn’t open that picture", isPresented: .constant(problem != nil), presenting: problem) { _ in
                Button("OK") { problem = nil }
            } message: { Text($0) }
            .onAppear(perform: reload)
        }
    }

    @ViewBuilder private var sources: some View {
        SourceButton(title: "Choose Photo", systemImage: "photo") { choosingPhoto = true }
            .accessibilityIdentifier("stickers.choosePhoto")
        if #available(iOS 18.1, *) {
            ImagePlaygroundButton { opening?.cancel() } onCreate: { data, name in
                do {
                    draft = Draft(image: try StickerLibrary.decode(data), name: name, cutsOut: false)
                } catch {
                    problem = "Try creating it again."
                }
            }
        }
    }

    private var footnote: String {
        let start = "Backgrounds are removed on this device. Stickers stay on it until you paste one."
        guard #available(iOS 18.1, *), ImagePlaygroundViewController.isAvailable else {
            return start + " Creating pictures with Image Playground needs Apple Intelligence."
        }
        guard #available(iOS 27.0, *) else {
            return start + " Image Playground creates pictures with Apple Intelligence."
        }
        return start + " Image Playground sends your description to Apple’s Private Cloud Compute to create a picture."
    }

    private var grid: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 96), spacing: 12)], spacing: 12) {
            ForEach(stickers) { sticker in
                Button {
                    opening?.cancel()
                    editing = sticker
                } label: {
                    VStack(spacing: 6) {
                        Image(uiImage: library.thumbnail(for: sticker) ?? UIImage())
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .frame(height: 84)
                        Text(sticker.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .padding(10)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: .rect(cornerRadius: 14))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sticker.name)
                .accessibilityHint("Rename or delete this sticker")
                .accessibilityIdentifier("stickers.item.\(sticker.name)")
            }
        }
    }

    private func reload() {
        do {
            stickers = try library.stickers()
            unreadable = false
        } catch {
            stickers = []
            unreadable = true
        }
    }

    private func open(_ item: PhotosPickerItem) async {
        do {
            guard let data = try await item.loadTransferable(type: Data.self) else {
                throw StickerLibrary.Failure.unreadableImage
            }
            guard !Task.isCancelled else { return }
            // A subject can be a small part of the photo, so cut it out before shrinking to sticker size.
            draft = Draft(image: try StickerLibrary.decode(data, maxPixels: 2 * StickerLibrary.maxPixels), cutsOut: true)
        } catch {
            guard !Task.isCancelled else { return }
            problem = "Try another photo. If it’s in iCloud, check your connection."
        }
    }
}

private struct SourceButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .lineLimit(1)
                .fixedSize()
                .frame(maxWidth: .infinity, minHeight: 32)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .font(.subheadline.weight(.medium))
    }
}

/// Apple's sheet takes the description, creates the picture and applies its own content rules.
@available(iOS 18.1, *)
private struct ImagePlaygroundButton: View {
    let onOpen: () -> Void
    let onCreate: (Data, String) -> Void
    @Environment(\.supportsImagePlayground) private var supported
    @State private var presented = false

    var body: some View {
        if supported {
            let button = SourceButton(title: "Create Image", systemImage: "apple.image.playground") {
                onOpen()
                presented = true
            }
                .accessibilityIdentifier("stickers.create")
            // Name Apple's own styles. The default list includes ChatGPT as an external provider.
            if #available(iOS 27.0, *) {
                button.imagePlaygroundSheet(isPresented: $presented, onCompletion: open) { glyph in
                    onCreate(glyph.imageContent, glyph.contentDescription)
                }
                .imagePlaygroundGenerationStyle(.any, in: [.any, .animation, .illustration, .sketch, .emoji])
            } else if #available(iOS 18.4, *) {
                button.imagePlaygroundSheet(isPresented: $presented, onCompletion: open)
                    .imagePlaygroundGenerationStyle(.animation, in: [.animation, .illustration, .sketch])
            } else {
                button.imagePlaygroundSheet(isPresented: $presented, onCompletion: open)
            }
        }
    }

    /// The file is temporary, so read it before the sheet goes away.
    private func open(_ url: URL) {
        onCreate((try? Data(contentsOf: url)) ?? Data(), "")
    }
}

/// Names a new sticker and optionally removes its background.
private struct StickerEditor: View {
    let image: CGImage
    let save: (CGImage, String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var cutsOut: Bool
    @State private var cutout: CGImage?
    @State private var noSubject = false
    @State private var saveFailed = false

    init(image: CGImage, name: String, cutsOut: Bool, save: @escaping (CGImage, String) throws -> Void) {
        self.image = image
        self.save = save
        _name = State(initialValue: name)
        _cutsOut = State(initialValue: cutsOut)
    }

    private var working: Bool { cutsOut && cutout == nil && !noSubject }
    private var result: CGImage { cutsOut ? cutout ?? image : image }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StickerPreview(image: UIImage(cgImage: result))
                        .overlay { if working { ProgressView() } }
                }
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("sticker.name")
                    Toggle("Remove background", isOn: $cutsOut)
                        .disabled(noSubject)
                        .accessibilityIdentifier("sticker.cutout")
                } footer: {
                    if noSubject {
                        Text("MonkeyBoard couldn’t find a subject to cut out, so the sticker keeps the whole picture.")
                    } else {
                        Text("VoiceOver reads the name on the keyboard.")
                    }
                }
            }
            .navigationTitle("New Sticker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        do {
                            try save(result, name)
                            dismiss()
                        } catch {
                            saveFailed = true
                        }
                    }
                    .disabled(working)
                    .accessibilityIdentifier("sticker.save")
                }
            }
            .alert("Couldn’t save the sticker", isPresented: $saveFailed) {} message: {
                Text("Check that your device has free space and try again.")
            }
            .task(id: cutsOut) {
                guard working else { return }
                cutout = await SubjectCutout.make(from: image)
                if cutout == nil {
                    noSubject = true
                    cutsOut = false
                }
            }
        }
    }
}

private struct StickerDetail: View {
    let sticker: Sticker
    let library: StickerLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var failed = false

    init(sticker: Sticker, library: StickerLibrary) {
        self.sticker = sticker
        self.library = library
        _name = State(initialValue: sticker.name)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    StickerPreview(image: library.imageData(for: sticker).flatMap(UIImage.init(data:)) ?? UIImage())
                }
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("sticker.name")
                }
                Section {
                    Button("Delete Sticker", role: .destructive) {
                        finish { try library.remove(sticker.id) }
                    }
                    .accessibilityIdentifier("sticker.delete")
                }
            }
            .navigationTitle("Edit Sticker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { finish { try library.rename(sticker.id, to: name) } }
                        .accessibilityIdentifier("sticker.save")
                }
            }
            .alert("Couldn’t change the sticker", isPresented: $failed) {} message: {
                Text("Try again.")
            }
        }
    }

    private func finish(_ change: () throws -> Void) {
        do {
            try change()
            dismiss()
        } catch {
            failed = true
        }
    }
}

private struct StickerPreview: View {
    let image: UIImage

    var body: some View {
        Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .frame(height: 220)
            .accessibilityLabel("Sticker preview")
    }
}
