import Foundation
import NavidromeClient

extension AppState {
    private static let discordSnoozeKey = "discordSnoozeUntil"

    var discordSnoozeUntil: Date? {
        get {
            access(keyPath: \.discordSnoozeUntil)
            guard let raw = UserDefaults.standard.object(forKey: Self.discordSnoozeKey) as? Date else { return nil }
            if raw != .distantFuture, raw <= Date() {
                UserDefaults.standard.removeObject(forKey: Self.discordSnoozeKey)
                return nil
            }
            return raw
        }
        set {
            withMutation(keyPath: \.discordSnoozeUntil) {
                if let date = newValue {
                    UserDefaults.standard.set(date, forKey: Self.discordSnoozeKey)
                } else {
                    UserDefaults.standard.removeObject(forKey: Self.discordSnoozeKey)
                }
            }
        }
    }

    var isDiscordSnoozed: Bool {
        if let snoozeSongID = discordSnoozeSongID {
            if player.currentSong?.id == snoozeSongID {
                return true
            }
        }
        access(keyPath: \.discordSnoozeUntil)
        guard let until = UserDefaults.standard.object(forKey: Self.discordSnoozeKey) as? Date else { return false }
        if until == .distantFuture { return true }
        if until > Date() { return true }
        UserDefaults.standard.removeObject(forKey: Self.discordSnoozeKey)
        return false
    }

    func snoozeDiscord(for interval: TimeInterval?) {
        discordSnoozeSongID = nil
        if let interval {
            discordSnoozeUntil = Date().addingTimeInterval(interval)
        } else {
            discordSnoozeUntil = .distantFuture
        }
        discordRichPresence.clear()
        discordConnectionStatus = .idle
    }

    func snoozeDiscordForCurrentTrack() {
        guard let songID = player.currentSong?.id else { return }
        discordSnoozeUntil = nil
        discordSnoozeSongID = songID
        discordRichPresence.clear()
        discordConnectionStatus = .idle
    }

    func resumeDiscordSnooze() {
        discordSnoozeUntil = nil
        discordSnoozeSongID = nil
        refreshDiscordRichPresence()
    }

    func refreshDiscordRichPresence() {
        if let snoozeSongID = discordSnoozeSongID, player.currentSong?.id != snoozeSongID {
            discordSnoozeSongID = nil
        }
        if isDiscordSnoozed {
            discordRichPresence.clear()
            discordConnectionStatus = .idle
            return
        }
        let song = player.currentSong
        let albumID = song?.albumId
        let artworkURL = albumID.flatMap { discordAlbumArtworkURLs[$0] }
        discordRichPresence.update(
            DiscordRichPresenceRequest(
                enabled: serverConfig.effectiveDiscordRichPresenceEnabled,
                applicationID: serverConfig.discordApplicationID,
                showPaused: serverConfig.effectiveDiscordShowPaused,
                artworkURL: artworkURL,
                song: song,
                isPlaying: player.isPlaying,
                currentTime: player.currentTime,
                duration: player.trackDuration
            )
        )
        fetchDiscordArtworkIfNeeded(for: song, albumID: albumID)
    }

    private func fetchDiscordArtworkIfNeeded(for song: SubsonicSong?, albumID: String?) {
        guard !isDiscordSnoozed,
              serverConfig.effectiveDiscordRichPresenceEnabled,
              allowsNetworkRequests,
              let client,
              let albumID,
              discordAlbumArtworkURLs[albumID] == nil,
              !discordArtworkUnavailableAlbumIDs.contains(albumID),
              !discordArtworkLoadingAlbumIDs.contains(albumID) else {
            return
        }
        let epoch = activeSessionEpoch
        discordArtworkLoadingAlbumIDs.insert(albumID)
        Task { [weak self] in
            do {
                let info = try await client.getAlbumInfo2(id: albumID)
                guard let self, self.activeSessionEpoch == epoch else { return }
                self.discordArtworkLoadingAlbumIDs.remove(albumID)
                let rawURL = info?.largeImageUrl ?? info?.mediumImageUrl ?? info?.smallImageUrl
                if let artworkURL = DiscordRichPresenceActivity.externalArtworkURL(rawURL) {
                    self.discordAlbumArtworkURLs[albumID] = artworkURL
                } else {
                    self.discordArtworkUnavailableAlbumIDs.insert(albumID)
                }
                guard self.player.currentSong?.id == song?.id else { return }
                self.refreshDiscordRichPresence()
            } catch {
                guard let self, self.activeSessionEpoch == epoch else { return }
                self.discordArtworkLoadingAlbumIDs.remove(albumID)
            }
        }
    }
}
