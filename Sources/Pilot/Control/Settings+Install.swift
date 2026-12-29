import Foundation
import PilotCore

extension SettingsSchema {
    /// DMG auto install in Extras (spec dmg-install): its switch, off until turned on (ADR 0020), and when it acts.
    func registerDMGInstall(_ dmg: DMGInstallSwitch) {
        register([
            .bool(DMGInstallSwitch.onKey, "DMG auto install: a downloaded disk image's one signed app goes into Applications, the image to the Trash; anything else asks first (off until turned on, in Extras or here)",
                  page: "dmgInstall", standard: false, read: { dmg.isOn }, write: { dmg.isOn = $0 }),
            .choice(DMGInstallSwitch.whenKey, "When DMG install acts: download (when a download finishes in Downloads) or open (when I open the DMG)",
                    page: "dmgInstall", DMGInstallSwitch.When.allCases, standard: .download, read: { dmg.when }, write: { dmg.when = $0 }),
        ])
    }
}
