import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)

    // Accessory apps show no menu bar, but a main menu still exists and its key
    // equivalents fire while the app is active — this is how cmd-comma reaches
    // Settings in a menu-bar app.
    let mainMenu = NSMenu()
    let appMenuItem = NSMenuItem()
    mainMenu.addItem(appMenuItem)
    let appMenu = NSMenu()
    let settingsItem = NSMenuItem(title: "Settings…", action: #selector(AppDelegate.showSettings), keyEquivalent: ",")
    appMenu.addItem(settingsItem)
    appMenu.addItem(NSMenuItem.separator())
    appMenu.addItem(NSMenuItem(title: "Quit Dhikr", action: #selector(AppDelegate.quitGracefully), keyEquivalent: "q"))
    appMenuItem.submenu = appMenu

    // Edit menu: key equivalents for copy/paste/cut/select-all are dispatched
    // through the menu system on macOS — without these items, cmd-V does nothing
    // in ANY text field in the app (invisible menu or not). Target nil → the
    // action climbs the responder chain to the focused field.
    let editMenuItem = NSMenuItem()
    mainMenu.addItem(editMenuItem)
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
    editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
    editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
    editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
    editMenuItem.submenu = editMenu

    app.mainMenu = mainMenu

    app.run()
}
