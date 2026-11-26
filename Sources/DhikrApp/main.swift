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
    app.mainMenu = mainMenu

    app.run()
}
