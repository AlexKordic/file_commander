import AppKit
import ExplainerKit
import FCKit
import SwiftUI

/// The menu bar while Git is shown in the key window (spec 17.3), as Fresh's
/// menus are while the editor is: built from the command catalog (Git and
/// global commands, grouped by their menu), with the keys of the active preset.
/// Items are filled in when a menu opens, so titles and enabled states are current.
@MainActor
final class GitMenus: NSObject, NSMenuDelegate {
  weak var app: AppController?
  private var saved: NSMenu?
  private var installed: NSMenu?
  private var repairPending = false
  private var observers: [NSObjectProtocol] = []

  /// The top-level menus, in order, with the catalog's menu names they show.
  static let layout: [(title: String, menus: [String])] = [
    ("File", ["File"]), ("Edit", ["Edit"]), ("View", ["View"]), ("Repository", ["Repository"]),
    ("Branch", ["Branch"]), ("Commit", ["Commit"]), ("Go", ["Go"]), ("Transfers", ["Transfers"]),
  ]

  init(app: AppController) {
    self.app = app
    super.init()
    for name in [NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] note in
        MainActor.assumeIsolated { self?.barEdited(note.object as? NSMenu) }
      })
    }
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.update() }
      })
    }
  }

  var isInstalled: Bool { saved != nil }

  /// Git's bar is up exactly while Git is shown and the main window is key.
  func update() {
    guard let app else { return }
    let wanted = app.gitShown && app.mainWindow?.isKeyWindow == true
    if wanted && saved == nil {
      app.menusHeld = true
      saved = NSApp.mainMenu
      let bar = build()
      installed = bar
      NSApp.mainMenu = bar
      Trace.write("menus: Git's")
    } else if !wanted, let saved {
      NSApp.mainMenu = saved
      self.saved = nil
      installed = nil
      // The editor may be installing its own bar now; it holds the app's menus itself.
      if !(app.editorShown) { app.menusHeld = false }
      Trace.write("menus: the app's")
    }
  }

  private func barEdited(_ menu: NSMenu?) {
    guard let menu, menu === installed, !repairPending else { return }
    repairPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.repairPending = false
      guard self.saved != nil else { return }
      let bar = self.build()
      self.installed = bar
      NSApp.mainMenu = bar
    }
  }

  private func build() -> NSMenu {
    let bar = NSMenu(title: "Main")
    let appItem = NSMenuItem(title: "File Commander", action: nil, keyEquivalent: "")
    let appMenu = NSMenu(title: "File Commander")
    appMenu.addItem(withTitle: "About File Commander", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(closure("Settings…", key: ",") { [weak self] in self?.app?.openSettings(tab: .git) })
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "Hide File Commander", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    let others = appMenu.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
    others.keyEquivalentModifierMask = [.command, .option]
    appMenu.addItem(withTitle: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    appMenu.addItem(withTitle: "Quit File Commander", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu
    bar.addItem(appItem)
    for (index, entry) in GitMenus.layout.enumerated() {
      let top = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
      let menu = NSMenu(title: entry.title)
      menu.autoenablesItems = false
      menu.delegate = self
      menu.identifier = NSUserInterfaceItemIdentifier("git.\(index)")
      fill(menu, index: index)  // Filled now too, so key equivalents work before a menu is opened.
      top.submenu = menu
      bar.addItem(top)
    }
    let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenu.addItem(withTitle: "Zoom", action: #selector(NSWindow.performZoom(_:)), keyEquivalent: "")
    windowMenu.addItem(.separator())
    for id in ["toggle_job_list", "toggle_errors", "-", "switch_to_file_commander", "show_git", "restart_editor_backend"] {
      if id == "-" { windowMenu.addItem(.separator()); continue }
      if let item = commandItem(id) { windowMenu.addItem(item) }
    }
    windowMenu.addItem(closure("Show Files", key: "") { [weak self] in self?.app?.leaveGit(to: .files) })
    windowMenu.addItem(.separator())
    windowMenu.addItem(withTitle: "Bring All to Front", action: #selector(NSApplication.arrangeInFront(_:)), keyEquivalent: "")
    windowItem.submenu = windowMenu
    bar.addItem(windowItem)
    NSApp.windowsMenu = windowMenu
    let helpItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
    let helpMenu = NSMenu(title: "Help")
    if let item = commandItem("help") { helpMenu.addItem(item) }
    helpMenu.addItem(closure("Explain the Git View…", key: "") { [weak self] in self?.app?.tutorial.start("git_view") })
    helpItem.submenu = helpMenu
    bar.addItem(helpItem)
    return bar
  }

  func menuNeedsUpdate(_ menu: NSMenu) {
    guard let id = menu.identifier?.rawValue, id.hasPrefix("git."), let index = Int(id.dropFirst(4)) else { return }
    fill(menu, index: index)
  }

  private func fill(_ menu: NSMenu, index: Int) {
    guard let app, GitMenus.layout.indices.contains(index) else { return }
    menu.removeAllItems()
    let names = Set(GitMenus.layout[index].menus)
    let scopes = Keymap.scopes(for: .git)
    if GitMenus.layout[index].title == "Edit" {
      // Text fields (the search field, the commit message) get the usual editing commands; elsewhere Undo and
      // Redo work on the repository's undo list (spec 12.6).
      let git = app.git
      let editingText = (NSApp.keyWindow?.firstResponder as? NSTextView)?.isEditable == true
      let undoTitle = editingText ? "Undo" : git.undoTarget.map { "Undo " + $0.name } ?? "Undo"
      let undo = ClosureMenuItem(title: undoTitle) { [weak app] in
        if let view = NSApp.keyWindow?.firstResponder as? NSTextView, view.isEditable {
          NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        } else {
          app?.run("git_undo")
        }
      }
      undo.keyEquivalent = "z"
      undo.keyEquivalentModifierMask = [.command]
      menu.addItem(undo)
      let redoTitle = editingText ? "Redo" : git.redoTarget.map { "Redo " + $0.name } ?? "Redo"
      let redo = ClosureMenuItem(title: redoTitle) { [weak app] in
        if let view = NSApp.keyWindow?.firstResponder as? NSTextView, view.isEditable {
          NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        } else {
          app?.run("git_redo")
        }
      }
      redo.keyEquivalent = "z"
      redo.keyEquivalentModifierMask = [.command, .shift]
      menu.addItem(redo)
      menu.addItem(.separator())
      menu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
      menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
      menu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
      menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
      for item in menu.items { item.isEnabled = true }
    }
    var lastScope = ""
    for command in app.engine.commands where !command.hidden && names.contains(command.menu) && scopes.contains(command.scope) {
      // Global commands that only make sense with the panes stay out.
      if ["switch_panel", "target_left", "target_right", "open_bookmarks", "add_bookmark", "find", "open_in_editor", "connect_ssh",
          "run_script", "names_to_clipboard", "paths_to_clipboard", "toggle_single_panel_mode", "edit_theme_colors",
          "git_undo", "git_redo"].contains(command.id) { continue }
      if app.git.workflowHidden(command.id) { continue }
      if !lastScope.isEmpty && lastScope != command.scope { menu.addItem(.separator()) }
      lastScope = command.scope
      if let item = commandItem(command.id) { menu.addItem(item) }
    }
    if GitMenus.layout[index].title == "Repository" {
      // The user's own commands (spec 17.6).
      let custom = app.git.customMenuItems("palette", app.git.selectionContext)
      if !custom.isEmpty {
        menu.addItem(.separator())
        let item = NSMenuItem(title: "Custom", action: nil, keyEquivalent: "")
        let sub = NSMenu(title: "Custom")
        for c in custom { sub.addItem(c) }
        item.submenu = sub
        menu.addItem(item)
      }
    }
  }

  private func commandItem(_ id: String) -> NSMenuItem? {
    guard let app, let command = app.engine.command(id) else { return nil }
    let item = ClosureMenuItem(title: app.git.menuTitle(for: command)) { [weak app] in app?.run(id) }
    if let chord = app.keymap.chord(for: id), MenuShortcuts.allowed(chord), let shortcut = chord.shortcut {
      item.keyEquivalent = String(shortcut.key.character)
      item.keyEquivalentModifierMask = NSEvent.ModifierFlags(shortcut.modifiers)
    } else if let chord = app.keymap.chord(for: id) {
      item.toolTip = chord.symbols
    }
    item.isEnabled = app.engine.isStarted && app.git.canRun(id)
    if let reason = app.git.blockedReason(id) { item.toolTip = reason }
    return item
  }

  private func closure(_ title: String, key: String, _ handler: @escaping () -> Void) -> NSMenuItem {
    let item = ClosureMenuItem(title: title, handler: handler)
    item.keyEquivalent = key
    item.isEnabled = true
    return item
  }
}

extension NSEvent.ModifierFlags {
  /// The AppKit flags of a SwiftUI shortcut's modifiers.
  init(_ modifiers: EventModifiers) {
    var flags: NSEvent.ModifierFlags = []
    if modifiers.contains(.command) { flags.insert(.command) }
    if modifiers.contains(.option) { flags.insert(.option) }
    if modifiers.contains(.control) { flags.insert(.control) }
    if modifiers.contains(.shift) { flags.insert(.shift) }
    self = flags
  }
}
