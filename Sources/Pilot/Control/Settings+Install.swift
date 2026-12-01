import Foundation
import PilotCore

extension SettingsSchema {
    /// Install's DMG install (spec dmg-install): its switch, off until turned on (ADR 0020), and when it acts.
    func registerDMGInstall(_ dmg: DMGInstallSwitch) {
        register([
            .bool(DMGInstallSwitch.onKey, "Install DMGs: a downloaded disk image's one signed app goes into Applications, the image to the Trash; anything else asks first (off until turned on, in Set up's Tools or here)",
                  page: "install", standard: false, read: { dmg.isOn }, write: { dmg.isOn = $0 }),
            .choice(DMGInstallSwitch.whenKey, "When DMG install acts: download (when a download finishes in Downloads) or open (when I open the DMG)",
                    page: "install", DMGInstallSwitch.When.allCases, standard: .download, read: { dmg.when }, write: { dmg.when = $0 }),
        ])
    }
}
