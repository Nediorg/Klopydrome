import AppKit
import Foundation
import NavidromeClient
import UniformTypeIdentifiers
import UserNotifications

@MainActor
final class TrackNotificationCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = TrackNotificationCenter()
    private static let notificationIdentifier = "klopydrome.nowPlaying"

    private var activeTask: Task<Void, Never>?
    private var lastNotifiedSongID: String?
    private var lastNotifiedAt: Date = .distantPast

    static var isSupportedEnvironment: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && Bundle.main.bundleIdentifier != nil
            && NSClassFromString("XCTestCase") == nil
    }

    func installDelegateIfNeeded() {
        guard Self.isSupportedEnvironment else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() async -> Bool {
        guard Self.isSupportedEnvironment else { return false }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert])) ?? false
        default:
            return false
        }
    }

    func notifyTrackChange(
        song: SubsonicSong,
        coverDataProvider: @escaping @Sendable () async -> Data?
    ) {
        guard Self.isSupportedEnvironment else { return }
        if NSApp.isActive {
            activeTask?.cancel()
            activeTask = nil
            lastNotifiedSongID = nil
            return
        }
        let now = Date()
        if lastNotifiedSongID == song.id, now.timeIntervalSince(lastNotifiedAt) < 2 {
            return
        }
        lastNotifiedSongID = song.id
        lastNotifiedAt = now

        activeTask?.cancel()
        activeTask = Task {
            let center = UNUserNotificationCenter.current()
            let settings = await center.notificationSettings()
            guard !Task.isCancelled,
                  settings.authorizationStatus == .authorized
                    || settings.authorizationStatus == .provisional else {
                return
            }
            let coverData = await coverDataProvider()
            guard !Task.isCancelled, !NSApp.isActive else { return }

            let content = UNMutableNotificationContent()
            content.title = song.displayTitle
            content.subtitle = Self.subtitle(for: song)
            if let coverData, let attachment = Self.makeAttachment(from: coverData) {
                content.attachments = [attachment]
            }

            center.removeDeliveredNotifications(withIdentifiers: [Self.notificationIdentifier])
            let request = UNNotificationRequest(
                identifier: Self.notificationIdentifier,
                content: content,
                trigger: nil
            )
            try? await center.add(request)
        }
    }

    static func subtitle(for song: SubsonicSong) -> String {
        let parts = [song.artist, song.album]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.joined(separator: " — ")
    }

    private static func makeAttachment(from data: Data) -> UNNotificationAttachment? {
        guard let normalized = normalizedImagePayload(from: data) else { return nil }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("klopydrome-notif-\(UUID().uuidString).\(normalized.ext)")
        do {
            try normalized.data.write(to: tempURL, options: .atomic)
            let options: [AnyHashable: Any] = [
                UNNotificationAttachmentOptionsTypeHintKey: normalized.typeIdentifier
            ]
            return try UNNotificationAttachment(identifier: "cover", url: tempURL, options: options)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
    }

    private static func normalizedImagePayload(
        from data: Data
    ) -> (data: Data, ext: String, typeIdentifier: String)? {
        guard !data.isEmpty else { return nil }
        if data.starts(with: [0x89, 0x50, 0x4E, 0x47]) {
            return (data, "png", UTType.png.identifier)
        }
        if data.starts(with: [0xFF, 0xD8, 0xFF]) {
            return (data, "jpg", UTType.jpeg.identifier)
        }
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff),
              let jpeg = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) else {
            return nil
        }
        return (jpeg, "jpg", UTType.jpeg.identifier)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
        }
        completionHandler()
    }
}
