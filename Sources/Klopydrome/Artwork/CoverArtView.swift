import SwiftUI
import AppKit
import NavidromeClient

struct CoverArtView: View {
    let coverArt: String?
    let size: CGFloat
    var cornerRadius: CGFloat?
    var shadow = false
    var placeholderBackground: Color?

    private var radius: CGFloat {
        if let cornerRadius { return cornerRadius }
        if size < 64 { return 4 }
        if size < 180 { return 6 }
        return 8
    }
    private var shadowRadius: CGFloat { shadow ? max(8, size * 0.08) : 0 }
    private var shadowY: CGFloat { shadow ? max(4, size * 0.03) : 0 }

    @State private var image: NSImage?
    @State private var previousImage: NSImage?
    @State private var renderedCoverArt: String?
    @State private var renderedBucketSize: Int = 0
    @State private var previousCoverArt: String?
    @State private var loadFailed = false
    @State private var retryNonce = 0

    init(coverArt: String?, size: CGFloat, cornerRadius: CGFloat? = nil, shadow: Bool = false,
         placeholderBackground: Color? = nil) {
        self.coverArt = coverArt
        self.size = size
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.placeholderBackground = placeholderBackground
        if placeholderBackground == .clear {
            _image = State(initialValue: nil)
            _renderedCoverArt = State(initialValue: nil)
        } else {
            let cached = CoverArtStore.shared.cachedImage(coverArt: coverArt, size: Int(size * 2))
            _image = State(initialValue: cached)
            _renderedCoverArt = State(initialValue: cached != nil ? coverArt : nil)
        }
    }

    var body: some View {
        let needsRefreshToken = (coverArt?.isEmpty == false) && (image == nil || renderedCoverArt != coverArt || loadFailed)
        let skipScrollAnim = size <= 48 && ScrollGate.shared.isScrolling
        ZStack {
            if let previousImage, previousCoverArt != renderedCoverArt {
                Image(nsImage: previousImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
                    .allowsHitTesting(false)
            }

            if let image {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(width: size, height: size)
                    .clipped()
                    .id(renderedCoverArt)
                    .transition(.opacity)
            } else if placeholderBackground != .clear {
                ZStack {
                    Rectangle().fill(placeholderBackground ?? Color.primary.opacity(0.08))
                        .shimmering(coverArt?.isEmpty == false && !loadFailed && size >= 60)
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.28))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .transition(.opacity)
            } else {
                Color.clear
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            if placeholderBackground != .clear || image != nil {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.10), lineWidth: 1)
            }
        }
        .background {
            if shadow && image != nil {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .inset(by: 0.75)
                    .fill(AMColor.background)
                    .shadow(color: .black.opacity(0.30), radius: shadowRadius, y: shadowY)
                    .transition(.opacity)
            }
            if needsRefreshToken {
                CoverRefreshObserver {
                    loadFailed = false
                    retryNonce &+= 1
                }
            }
        }
        .accessibilityLabel("Cover".localized)
        .accessibilityAddTraits(.isImage)
        .animation(skipScrollAnim ? nil : .easeInOut(duration: 0.28), value: renderedCoverArt)
        .task(id: CoverArtRequest(
            art: coverArt,
            bucket: CoverResolution.high.requestedSize(forDisplayPixels: Int(size * 2)) ?? Int(size * 2),
            nonce: retryNonce
        )) {
            let targetBucket = CoverResolution.high.requestedSize(forDisplayPixels: Int(size * 2)) ?? Int(size * 2)
            loadFailed = false
            guard let art = coverArt, !art.isEmpty else {
                withAnimation(.easeInOut(duration: 0.16)) {
                    previousImage = nil
                    previousCoverArt = nil
                    image = nil
                    renderedCoverArt = nil
                    renderedBucketSize = 0
                }
                loadFailed = false
                return
            }
            if image != nil, renderedCoverArt == art, renderedBucketSize >= targetBucket {
                return
            }
            if let cached = CoverArtStore.shared.cachedImage(coverArt: art, size: Int(size * 2)) {
                if image != nil, renderedCoverArt != art {
                    previousImage = image
                    previousCoverArt = renderedCoverArt
                }
                if size <= 48 && ScrollGate.shared.isScrolling {
                    image = cached
                    renderedCoverArt = art
                    renderedBucketSize = targetBucket
                } else {
                    withAnimation(.easeInOut(duration: 0.28)) {
                        image = cached
                        renderedCoverArt = art
                        renderedBucketSize = targetBucket
                    }
                }
                loadFailed = false
                await clearPreviousImageAfterTransition(for: art)
                return
            }

            loadFailed = false

            let hadPreviousImage = (image != nil)

            enum LoadingResult: Sendable {
                case image(CoverArtStore.ImageBox)
                case graceExpired
            }

            await withTaskGroup(of: LoadingResult.self) { group in
                group.addTask {
                    let outcome = await CoverArtStore.shared.image(coverArt: art, size: Int(size * 2))
                    return .image(CoverArtStore.ImageBox(image: outcome.image))
                }

                if hadPreviousImage {
                    group.addTask {
                        try? await Task.sleep(for: .milliseconds(350))
                        return .graceExpired
                    }
                }

                for await result in group {
                    guard !Task.isCancelled else { break }
                    switch result {
                    case .graceExpired:
                        await MainActor.run {
                            guard !Task.isCancelled, coverArt == art else { return }
                            withAnimation(.easeInOut(duration: 0.20)) {
                                previousImage = nil
                                previousCoverArt = nil
                                image = nil
                                renderedCoverArt = nil
                            }
                        }
                    case .image(let box):
                        group.cancelAll()
                        await MainActor.run {
                            guard !Task.isCancelled, coverArt == art else { return }
                            if let newImage = box.image {
                                if image != nil, renderedCoverArt != art {
                                    previousImage = image
                                    previousCoverArt = renderedCoverArt
                                }
                                if size <= 48 && ScrollGate.shared.isScrolling {
                                    image = newImage
                                    renderedCoverArt = art
                                    renderedBucketSize = targetBucket
                                } else {
                                    withAnimation(.easeInOut(duration: 0.28)) {
                                        image = newImage
                                        renderedCoverArt = art
                                        renderedBucketSize = targetBucket
                                    }
                                }
                                loadFailed = false
                            } else {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    previousImage = nil
                                    previousCoverArt = nil
                                    image = nil
                                    renderedCoverArt = nil
                                    renderedBucketSize = 0
                                }
                                loadFailed = true
                            }
                        }
                        if box.image != nil {
                            await clearPreviousImageAfterTransition(for: art)
                        }
                        return
                    }
                }
            }
        }
    }

    private func clearPreviousImageAfterTransition(for art: String) async {
        guard previousImage != nil else { return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled, renderedCoverArt == art else { return }
        previousImage = nil
        previousCoverArt = nil
    }
}

struct CoverArtRequest: Equatable {
    var art: String?
    var bucket: Int = 0
    var nonce: Int
}

struct CoverRefreshObserver: View {
    let onRefresh: () -> Void

    var body: some View {
        Color.clear
            .allowsHitTesting(false)
            .onChange(of: CoverArtStore.shared.refreshSignal.token) { _, _ in
                onRefresh()
            }
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .sidebar
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow
    var state: NSVisualEffectView.State = .followsWindowActiveState

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = state
    }
}
