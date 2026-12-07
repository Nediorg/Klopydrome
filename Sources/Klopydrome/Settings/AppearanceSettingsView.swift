import SwiftUI
import NavidromeClient

struct AppearanceSettingsView: View {
    @Environment(AppState.self) private var app

    var body: some View {
        Form {
            appearanceSection
            playlistsSection
            lyricsSection
        }
        .formStyle(.grouped)
        .padding()
        .onChange(of: app.serverConfig) { _, _ in
            app.persist()
            app.configureCoverArt(client: app.client, cache: app.cache)
        }
    }

    private var appearanceSection: some View {
        Section {
            Picker("Theme".localized, selection: Bindable(app).serverConfig.theme.default(.system)) {
                ForEach(AppTheme.allCases) { theme in
                    Text(theme.label.localized).tag(theme)
                }
            }

            Picker("Cover resolution".localized, selection: Bindable(app).serverConfig.coverResolution.default(.high)) {
                ForEach(CoverResolution.allCases) { resolution in
                    Text(resolution.label).tag(resolution)
                }
            }

            Toggle(
                "Conserve data on mobile networks".localized,
                isOn: Bindable(app).serverConfig.adaptiveCellularDataEnabled.orTrue
            )
        } header: {
            Text("Appearance".localized)
        }
    }

    private var playlistsSection: some View {
        Section {
            Picker("Duplicates in Playlists".localized, selection: Bindable(app).duplicatePlaylistAction) {
                ForEach(DuplicatePlaylistAction.allCases) { action in
                    Text(action.title).tag(action)
                }
            }
        } header: {
            Text("Playlists".localized)
        }
    }

    private var lyricsSection: some View {
        Section {
            Picker("Font Size".localized, selection: Bindable(app).serverConfig.lyricsFontSize.default(.standard)) {
                ForEach(LyricsFontSize.allCases) { size in
                    Text(size.label.localized).tag(size)
                }
            }

            Picker("Animation Style".localized, selection: Bindable(app).serverConfig.lyricsAnimationMotion.default(.smooth)) {
                ForEach(LyricsAnimationMotion.allCases) { motion in
                    Text(motion.label.localized).tag(motion)
                }
            }

            Toggle(
                "Blur Inactive Lines".localized,
                isOn: Bindable(app).serverConfig.lyricsBlurEnabled.orTrue
            )
        } header: {
            Text("Lyrics".localized)
        }
    }
}
