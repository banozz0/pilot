import Foundation
import PilotCore

extension SettingsSchema {
    /// DMG auto install in Extras (spec dmg-install): its switch, off until turned on (ADR 0020), and when it acts.
    func registerDMGInstall(_ dmg: DMGInstallSwitch) {
        register([
            .bool(DMGInstallSwitch.onKey, "DMG auto install", note: "When a downloaded disk image holds one signed app, Pilot puts the app in Applications and the image in the Bin. It asks first for anything else. It's off until you turn it on.",
                  page: "dmgInstall", standard: false, read: { dmg.isOn }, write: { dmg.isOn = $0 }),
            .choice(DMGInstallSwitch.whenKey, "When DMG install acts", note: "With download, when a download finishes in Downloads. With open, when you open the DMG.",
                    page: "dmgInstall", DMGInstallSwitch.When.allCases, standard: .download, read: { dmg.when }, write: { dmg.when = $0 }),
        ])
    }
}
