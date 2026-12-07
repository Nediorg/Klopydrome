import SwiftUI

struct AppSettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General".localized, systemImage: "gearshape") }
            AppearanceSettingsView()
                .tabItem { Label("Look and Feel".localized, systemImage: "paintpalette") }
            PlaybackSettingsView()
                .tabItem { Label("Playback".localized, systemImage: "play.circle") }
            CacheSettingsView()
                .tabItem { Label("Cache".localized, systemImage: "internaldrive") }
            AdvancedSettingsView()
                .tabItem { Label("Advanced".localized, systemImage: "slider.horizontal.3") }
            SharesManagerView()
                .tabItem { Label("Links".localized, systemImage: "link") }
        }
        .frame(width: 640, height: 540)
    }
}
