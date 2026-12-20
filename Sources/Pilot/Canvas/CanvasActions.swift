import AppKit
import PilotCore
import UniformTypeIdentifiers

/// The canvas window's actions (spec canvas T7, as SuperCmd's ⌘K list, ideas only): one list, shown at ⌘K over the footer
/// and in the menu bar's Canvas menu, where their keys work: Copy as image ⇧⌘C, Export image… ⇧⌘E, New canvas ⌘N,
/// Canvases ⌘B, Rename ⌘R, Style, Show in Finder, Move to Trash.
@MainActor
enum CanvasActions {
    /// Kept while a menu is up: an item's target is weak.
    private static let target = Target()

    /// ⌘K: the actions over the footer, at the bottom right.
    static func show(for controller: CanvasWindowController) {
        guard let content = controller.window.contentView else { return }
        let menu = NSMenu(title: "Actions")
        for item in items(for: controller) { menu.addItem(item) }
        menu.popUp(positioning: nil, at: CGPoint(x: content.bounds.maxX - 200, y: 60), in: content)
    }

    /// The menu bar's Canvas menu.
    static func menu(for controller: CanvasWindowController) -> NSMenu {
        let menu = NSMenu(title: "Canvas")
        for item in items(for: controller) { menu.addItem(item) }
        menu.addItem(action("Actions…", "k", [.command], .actions))
        menu.addItem(.separator())
        menu.addItem(item("Close Canvas", "w", [.command], #selector(NSWindow.performClose(_:)), nil))
        return menu
    }

    static func items(for controller: CanvasWindowController) -> [NSMenuItem] {
        target.controller = controller
        return [
            action("Copy as image", "c", [.command, .shift], .copyImage),
            action("Export image…", "e", [.command, .shift], .exportImage),
            .separator(),
            action("New canvas", "n", [.command], .newCanvas),
            action("Canvases", "b", [.command], .canvases),
            item("Rename", "r", [.command], #selector(Target.rename), target),
            styleItem(controller),
            .separator(),
            action("Show in Finder", "", [], .showInFinder),
            // No key: ⌘⌫ in the title's field deletes the line, never the canvas.
            action("Move to Trash", "", [], .trash),
        ]
    }

    private static func item(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags, _ selector: Selector, _ target: AnyObject?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = target
        return item
    }

    private static func action(_ title: String, _ key: String, _ mods: NSEvent.ModifierFlags, _ action: CanvasWindowController.Action) -> NSMenuItem {
        let item = item(title, key, mods, #selector(Target.run(_:)), target)
        item.representedObject = Box(action)
        return item
    }

    /// Style: the three looks, Custom's page colour, pattern and picture, hand-drawn lines, and Use for new canvases.
    private static func styleItem(_ controller: CanvasWindowController) -> NSMenuItem {
        let style = controller.canvas.style
        let menu = NSMenu(title: "Style")
        for look in CanvasStyle.Look.allCases {
            let item = action(look.name, "", [], .style(.preset(look)))
            item.state = style.look == look ? .on : .off
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let colours = NSMenu(title: "Page colour")
        for (name, rgb) in pageColours {
            var custom = style
            custom.look = .custom
            custom.ground = rgb
            custom.picture = nil
            let item = action(name, "", [], .style(custom))
            item.state = style.look == .custom && style.picture == nil && style.ground == rgb ? .on : .off
            colours.addItem(item)
        }
        menu.addItem(withTitle: "Page colour", action: nil, keyEquivalent: "").submenu = colours
        let patterns = NSMenu(title: "Pattern")
        for pattern in CanvasStyle.Pattern.allCases {
            var patterned = style
            patterned.pattern = pattern
            let item = action(pattern.name, "", [], .style(patterned))
            item.state = style.pattern == pattern ? .on : .off
            patterns.addItem(item)
        }
        menu.addItem(withTitle: "Pattern", action: nil, keyEquivalent: "").submenu = patterns
        let picture = item("Picture…", "", [], #selector(Target.picture), target)
        picture.state = style.picture == nil ? .off : .on
        menu.addItem(picture)
        var hand = style
        hand.sketchy.toggle()
        let sketchy = action("Hand-drawn lines", "", [], .style(hand))
        sketchy.state = style.sketchy ? .on : .off
        menu.addItem(sketchy)
        menu.addItem(.separator())
        menu.addItem(action("Use for new canvases", "", [], .keepStyle))
        let top = NSMenuItem(title: "Style", action: nil, keyEquivalent: "")
        top.submenu = menu
        return top
    }

    /// Custom's page colours: Pilot's own darks and lights, never another app's palette.
    static let pageColours: [(String, UInt32)] = [
        ("Ink", 0x121318), ("Midnight", 0x1D2A44), ("Forest", 0x1E3328), ("Paper", 0xFAF7F0), ("Mist", 0xE9EEF3), ("Sand", 0xF2E6CF),
    ]

    private final class Box: NSObject {
        let action: CanvasWindowController.Action
        init(_ action: CanvasWindowController.Action) { self.action = action }
    }

    @MainActor
    private final class Target: NSObject {
        weak var controller: CanvasWindowController?

        @objc func run(_ item: NSMenuItem) {
            guard let box = item.representedObject as? Box else { return }
            controller?.act(box.action)
        }

        /// Rename: the title bar's name, picked to type over.
        @objc func rename() { controller?.chrome.renaming = true }

        /// A picture as the page: copied into the canvases' pictures/, so the canvas keeps it whatever happens to the
        /// original.
        @objc func picture() {
            guard let controller else { return }
            let panel = NSOpenPanel()
            panel.allowedContentTypes = [.image]
            panel.allowsMultipleSelection = false
            panel.beginSheetModal(for: controller.window) { answer in
                guard answer == .OK, let from = panel.url else { return }
                MainActor.assumeIsolated { controller.usePicture(from) }
            }
        }
    }
}
