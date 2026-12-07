import SwiftUI
import PhotosUI
import NavidromeClient

struct CreatePlaylistModal: View {
    @Environment(AppState.self) var app
    @Environment(\.dismiss) var dismiss

    let songs: [SubsonicSong]
    var existing: PlaylistSummary? = nil
    var onSaved: (() -> Void)?
    var onDismiss: (() -> Void)?

    @State var name = ""
    @State var description = ""
    @State var isPublic = false
    @State var selectedCover = 1
    @State var visibleIndex: Int? = 1
    @State var userSelectedCover = false
    var activeVisibleIndex: Int { visibleIndex ?? selectedIndex }
    @State var creating = false
    @State var customImage: NSImage?
    @State var showFilePicker = false
    @State var showPhotosPicker = false
    @State var selectedPhotoItem: PhotosPickerItem?
    @State var isCarouselHovered = false
    @State var hoveredCoverIndex: Int?
    @State var errorMessage: String?
    @FocusState var nameFocused: Bool
    @FocusState var descriptionFocused: Bool

    init(
        songs: [SubsonicSong],
        existing: PlaylistSummary? = nil,
        onSaved: (() -> Void)? = nil,
        onDismiss: (() -> Void)? = nil
    ) {
        self.songs = songs
        self.existing = existing
        self.onSaved = onSaved
        self.onDismiss = onDismiss
        _name = State(initialValue: existing?.displayName ?? "")
        _description = State(initialValue: existing?.comment ?? "")
        _isPublic = State(initialValue: existing?.isPublic ?? false)
        let initialCover = (existing?.coverArt != nil) ? 0 : 1
        _selectedCover = State(initialValue: initialCover)
        _visibleIndex = State(initialValue: initialCover)
    }

    enum Swatch: Identifiable {
        case photo(String?)
        case preset(PlaylistCoverPreset)

        var id: String {
            switch self {
            case .photo(let art): return art ?? "custom_photo_slot"
            case .preset(let preset): return preset.id
            }
        }
    }

    var swatches: [Swatch] {
        let photoSlot: Swatch = .photo(isEditing ? existing?.coverArt : nil)
        return [photoSlot] + PlaylistCoverPreset.all.map { .preset($0) }
    }

    let coverSize: CGFloat = 160
    let modalWidth: CGFloat = 370

    var pageCount: Int { swatches.count }
    var selectedIndex: Int { max(0, min(selectedCover, pageCount - 1)) }
    var isEditing: Bool { existing != nil }
    var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    var selectedPreset: PlaylistCoverPreset? {
        if selectedIndex > 0, case .preset(let preset) = swatches[selectedIndex] {
            return preset
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 16) {
                Text(isEditing ? "Edit Playlist".localized : "New Playlist".localized)
                    .font(.headline.weight(.semibold))
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.horizontal, 20)

                coverCarousel

                VStack(spacing: 10) {
                    titleField
                    descriptionField
                    publicToggle
                }
                .padding(.horizontal, 20)

                if let errorMessage {
                    Text(errorMessage)
                        .font(.callout)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 16)

            Divider()

            HStack(spacing: 10) {
                if creating {
                    ProgressView()
                        .controlSize(.small)
                }

                Button("Cancel".localized, role: .cancel) { dismissSelf() }
                    .keyboardShortcut(.cancelAction)

                Spacer()

                Button(isEditing ? "Save".localized : "Create".localized) {
                    create()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(width: modalWidth)
        .onAppear {
            nameFocused = !isEditing
        }
        .fileImporter(isPresented: $showFilePicker, allowedContentTypes: [.png, .jpeg, .image]) { result in
            handlePickedFile(result)
        }
        .photosPicker(isPresented: $showPhotosPicker, selection: $selectedPhotoItem, matching: .images)
        .onChange(of: selectedPhotoItem) { _, newItem in
            handlePickedPhoto(newItem)
        }
    }

    var canCreate: Bool { !trimmedName.isEmpty }
    var canSave: Bool { canCreate && !creating && (!isEditing || app.allowsNetworkRequests) }

    private var titleField: some View {
        TextField("Playlist Name".localized, text: $name)
            .textFieldStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(fieldBackground)
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(nameFocused ? AMColor.accent : Color.clear, lineWidth: 2)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .focused($nameFocused)
            .onSubmit { create() }
    }

    private var descriptionField: some View {
        ZStack(alignment: .topLeading) {
            if description.isEmpty {
                Text("Description (optional)".localized)
                    .font(.body)
                    .kerning(-0.5)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .allowsHitTesting(false)
            }

            TextEditor(text: $description)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 9)
                .padding(.top, 12)
                .padding(.bottom, 8)
                .focused($descriptionFocused)
        }
        .frame(height: 72)
        .background(fieldBackground)
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(descriptionFocused ? AMColor.accent : Color.clear, lineWidth: 2)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            descriptionFocused = true
        }
    }

    private var publicToggle: some View {
        Toggle("Public Playlist".localized, isOn: $isPublic)
            .toggleStyle(.switch)
            .padding(.horizontal, 2)
            .padding(.top, 2)
    }

    private func handlePickedFile(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        Task {
            let cropped = await Task.detached(priority: .userInitiated) {
                guard let data = try? Data(contentsOf: url),
                      let img = NSImage(data: data) else { return nil as NSImage? }
                return img.squareCropped()
            }.value
            guard let cropped else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                customImage = cropped
                userSelectedCover = true
                selectedCover = 0
                visibleIndex = 0
            }
        }
    }

    private func handlePickedPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else { return }
            let cropped = await Task.detached(priority: .userInitiated) {
                NSImage(data: data)?.squareCropped()
            }.value
            guard let cropped else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                customImage = cropped
                userSelectedCover = true
                selectedCover = 0
                visibleIndex = 0
            }
            selectedPhotoItem = nil
        }
    }

    private var fieldBackground: some View {
        RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(Color.primary.opacity(0.06))
    }
}

private extension CreatePlaylistModal {
    func create() {
        guard canSave else { return }
        errorMessage = nil
        creating = true
        Task {
            defer { creating = false }
            do {
                guard let playlistId = try await savePlaylistMetadata() else { return }
                let uploadedCover = await uploadCoverIfNeeded(for: playlistId)
                await finishPlaylistSave(existing: existing, uploadedCover: uploadedCover)
                onSaved?()
                dismissSelf()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func savePlaylistMetadata() async throws -> String? {
        if let existing {
            guard let client = app.client, app.allowsNetworkRequests else {
                throw SubsonicError.offline
            }
            try await client.updatePlaylist(
                id: existing.id,
                name: trimmedName,
                comment: description,
                isPublic: isPublic
            )
            return existing.id
        }
        let created = try await app.createPlaylist(
            name: trimmedName,
            songs: songs,
            comment: description,
            isPublic: isPublic
        )
        return created?.id
    }

    func uploadCoverIfNeeded(for playlistId: String) async -> Bool {
        let shouldUploadCover = !isEditing || userSelectedCover
        guard shouldUploadCover, app.allowsNetworkRequests,
              let coverData = await selectedCoverPNG(),
              let navidrome = app.navidrome,
              (try? await navidrome.uploadPlaylistCover(playlistId: playlistId, imageData: coverData)) != nil else {
            return false
        }
        CoverArtStore.shared.clearMemoryCache()
        await clearCachedPlaylistCovers(playlistId: playlistId, existingCoverArt: existing?.coverArt)
        return true
    }

    func finishPlaylistSave(existing: PlaylistSummary?, uploadedCover: Bool) async {
        if let existing {
            app.invalidatePlaylistDetail(for: existing.id)
            await app.refreshPlaylists()
            let target = app.library.playlists.first(where: { $0.id == existing.id })
                ?? PlaylistSummary(id: existing.id, name: trimmedName, comment: description, isPublic: isPublic)
            await app.reloadPlaylist(target)
        } else if uploadedCover {
            await app.refreshPlaylists()
        }
    }

    func dismissSelf() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    func selectedCoverPNG() async -> Data? {
        if selectedIndex == 0 {
            guard let customImage else { return nil }
            return await Task.detached(priority: .userInitiated) {
                customImage.pngData()
            }.value
        }
        if let preset = selectedPreset {
            return await preset.pngData(title: name)
        }
        return nil
    }

    func clearCachedPlaylistCovers(playlistId: String, existingCoverArt: String?) async {
        guard let cache = app.cache else { return }
        var ids = Set([playlistId, "pl-\(playlistId)"])
        if let existingCoverArt, !existingCoverArt.isEmpty {
            ids.insert(existingCoverArt)
        }
        for coverID in ids {
            await cache.removeFile(for: .covers, key: coverID)
            for size in CoverResolution.diskFallbackSizes {
                await cache.removeFile(for: .covers, key: CacheManager.coverKey(coverArt: coverID, size: size))
            }
        }
    }
}