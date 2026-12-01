import Foundation
import PilotCore

extension SettingsSchema {
    /// Install's DMG install (spec dmg-install): its switch, off until turned on (ADR 0020), and when it acts.
    func registerDMGInstall(_ auto: DMGAutoInstall) {
        register([
            .bool(DMGAutoInstall.onKey, "Install DMGs: a downloaded disk image's one signed app goes into Applications, the image to the Trash; anything else asks first (off until turned on, in Set up's Tools or here)",
                  page: "install", standard: false, read: { auto.isOn }, write: { auto.isOn = $0 }),
            .choice(DMGAutoInstall.whenKey, "When DMG install acts: download (when a download finishes in Downloads) or open (when I open the DMG)",
                    page: "install", DMGAutoInstall.When.allCases, standard: .download, read: { auto.when }, write: { auto.when = $0 }),
        ])
    }
}
