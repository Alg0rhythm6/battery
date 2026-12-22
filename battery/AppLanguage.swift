import AppKit
import SwiftUI

/// The interface language: the system's, or one chosen for this app alone. Stored where
/// System Settings › Language & Region › Applications keeps it, so the two always agree.
enum AppLanguage: CaseIterable {
    case system, chinese, english

    private static let key = "AppleLanguages"

    /// Read from the app's own defaults only: a plain lookup would also find the system's list.
    static var current: AppLanguage {
        let own = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) }
        guard let first = (own?[key] as? [String])?.first else { return .system }
        return first.hasPrefix("zh") ? .chinese : first.hasPrefix("en") ? .english : .system
    }

    /// Saves the choice, and restarts the app if that changes the language on screen
    /// (it is fixed at launch).
    func apply() {
        switch self {
        case .system: UserDefaults.standard.removeObject(forKey: Self.key)
        case .chinese: UserDefaults.standard.set(["zh-Hans"], forKey: Self.key)
        case .english: UserDefaults.standard.set(["en"], forKey: Self.key)
        }
        let wanted = UserDefaults.standard.stringArray(forKey: Self.key) ?? []
        let next = Bundle.preferredLocalizations(from: Bundle.main.localizations, forPreferences: wanted).first
        if next != Bundle.main.preferredLocalizations.first { Self.restart() }
    }

    /// Quits, then opens the app again once this process is gone: quitting saves what was
    /// learned, and a second copy started earlier would load the files before that.
    private static func restart() {
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = [
            "-c", "n=0; while kill -0 \"$1\" 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done; open \"$2\"",
            "sh", String(ProcessInfo.processInfo.processIdentifier), Bundle.main.bundlePath
        ]
        // Without the helper the app would just quit; the new language then waits for the next launch.
        guard (try? helper.run()) != nil else { return }
        NSApplication.shared.terminate(nil)
    }
}

struct LanguagePicker: View {
    /// Changes on every panel opening, to reread a choice made in System Settings.
    let openings: Int
    @State private var language = AppLanguage.current

    var body: some View {
        HStack {
            Text("语言").foregroundStyle(.secondary)
            SegmentedPicker(selection: $language, options: AppLanguage.allCases, segmentWidth: 64) {
                switch $0 {
                case .system: NSLocalizedString("跟随系统", comment: "")
                case .chinese: "中文"
                case .english: "English"
                }
            }
            .help("切换后 battery 会自动重新打开。")
            Spacer()
        }
        .onChange(of: language) { if language != AppLanguage.current { language.apply() } }
        .onChange(of: openings) { language = AppLanguage.current }
    }
}
