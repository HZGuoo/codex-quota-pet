import SwiftUI
#if QUOTA_PACKAGED
import Sparkle
#endif

@MainActor
final class AppUpdates: ObservableObject {
    static let shared = AppUpdates()
    @Published private(set) var automatic = false
    #if QUOTA_PACKAGED
    private var controller: SPUStandardUpdaterController?
    #endif

    var available: Bool {
        #if QUOTA_PACKAGED
        controller != nil
        #else
        false
        #endif
    }

    func start() {
        #if QUOTA_PACKAGED
        guard Bundle.main.bundleURL.pathExtension == "app",
              Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { return }
        let service = SPUStandardUpdaterController(startingUpdater: true,
            updaterDelegate: nil, userDriverDelegate: nil)
        controller = service
        automatic = service.updater.automaticallyChecksForUpdates
        #endif
    }

    func setAutomatic(_ value: Bool) {
        #if QUOTA_PACKAGED
        controller?.updater.automaticallyChecksForUpdates = value
        automatic = controller?.updater.automaticallyChecksForUpdates ?? false
        #endif
    }

    func check() {
        #if QUOTA_PACKAGED
        controller?.checkForUpdates(nil)
        #endif
    }
}

struct AutomaticUpdateSettings: View {
    @ObservedObject private var updates = AppUpdates.shared

    var body: some View {
        if updates.available {
            Toggle("每天自动检查更新", isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) }))
                .help("通过系统网络设置访问 GitHub，不使用 Codex 代理。安装前会请求确认。")
        }
    }
}
