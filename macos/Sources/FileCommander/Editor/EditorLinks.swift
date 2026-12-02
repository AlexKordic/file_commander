import AppKit
import ExplainerKit
import FreshKit

/// ⌘-click on a link in the editor's composed Markdown. Fresh checks the click against its own parse and follows it: text files open in the editor, at a heading or line. What it hands back is done here: web and mail addresses, folders, and files the editor doesn't show.
enum LinkHandoff: Equatable {
  case none
  case address(URL)
  case folder(String)
  case file(String)
  case notice(String)

  static let schemes: Set<String> = ["http", "https", "mailto"]

  /// Fresh's reply, checked again here: only web and mail addresses leave the app, and only paths on this Mac open.
  init(_ reply: WireComposeLinkReply) {
    switch reply.kind {
    case 0:
      self = .none
    case 1:
      if let url = URL(string: reply.url), let scheme = url.scheme?.lowercased(), Self.schemes.contains(scheme) {
        self = .address(url)
      } else {
        self = .notice("File Commander opens web, mail and file links")
      }
    case 2 where !reply.host.isEmpty:
      self = .notice("\((reply.path as NSString).lastPathComponent) is on \(reply.host); open it from an SSH tab in Files")
    case 2:
      self = .folder(reply.path)
    case 3 where !reply.host.isEmpty:
      self = .notice("Copy files to a local tab to open them in their apps")
    case 3:
      self = .file(reply.path)
    default:
      self = .notice(reply.message.isEmpty ? "The link can't be followed" : reply.message)
    }
  }
}

/// The tooltip's second line: what a ⌘-click does.
enum LinkHint {
  static func text(for target: String?) -> String {
    if let target, let url = URL(string: target), let scheme = url.scheme?.lowercased(), LinkHandoff.schemes.contains(scheme) {
      return "⌘-click opens it in \(appName(for: url) ?? (scheme == "mailto" ? "your mail app" : "your browser"))"
    }
    return "⌘-click opens it"
  }

  static func appName(for url: URL) -> String? {
    NSWorkspace.shared.urlForApplication(toOpen: url).map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") }
  }
}

extension AppController {
  /// What Fresh handed back after a ⌘-click.
  func followLink(_ reply: WireComposeLinkReply) {
    let handoff = LinkHandoff(reply)
    Trace.write("link \(reply.kind) \(handoff)")
    switch handoff {
    case .none:
      break
    case .address(let url):
      let name = LinkHint.appName(for: url) ?? "the default app"
      // Lessons and explainer runs show what would open instead of launching it.
      if recordsOpens {
        flash("Opens \(url.absoluteString) in \(name)")
      } else if !NSWorkspace.shared.open(url) {
        flash("Couldn't open \(url.absoluteString)")
      }
    case .folder(let path):
      editor.showFiles()
      engine.navigate(engine.focusedSide, to: path)
    case .file(let path):
      openInApps([URL(fileURLWithPath: path)], side: engine.focusedSide)
    case .notice(let text):
      flash(text)
    }
  }
}
