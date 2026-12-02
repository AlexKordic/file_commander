import AppKit
import SwiftUI

/// Keeps an HSplitView's divider positions across launches (spec 3.2: widths are remembered per layout). HSplitView is an NSSplitView underneath: placed in its first column, this finds it, puts the saved widths back once, and reports the widths of every column but the last after a divider is dragged.
struct SplitWidthsKeeper: NSViewRepresentable {
  /// Widths of the columns before the last, in points; the last takes the rest.
  let widths: [Double]
  let save: ([Double]) -> Void

  func makeNSView(context: Context) -> Probe { Probe() }

  func updateNSView(_ probe: Probe, context: Context) {
    probe.saved = widths
    probe.save = save
    probe.attach()
  }

  final class Probe: NSView {
    var saved: [Double] = []
    var save: (([Double]) -> Void)?
    private(set) weak var split: NSSplitView?
    private var restored = false
    private var pending: DispatchWorkItem?

    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      attach()
    }

    func attach() {
      guard window != nil else { return }
      if split == nil {
        var view = superview
        while let current = view, !(current is NSSplitView) { view = current.superview }
        guard let found = view as? NSSplitView else { return }
        split = found
        NotificationCenter.default.addObserver(self, selector: #selector(resized(_:)), name: NSSplitView.didResizeSubviewsNotification, object: found)
      }
      restore()
    }

    /// Once, when the split view has its width: a narrower window gets what fits, as the columns' minimum widths allow.
    private func restore() {
      guard !restored, let split, split.bounds.width > 0 else { return }
      restored = true
      var position: CGFloat = 0
      for (index, width) in saved.prefix(max(0, split.arrangedSubviews.count - 1)).enumerated() where width > 0 {
        position += CGFloat(width)
        split.setPosition(position, ofDividerAt: index)
        position = split.arrangedSubviews[index].frame.maxX + split.dividerThickness
      }
    }

    /// The event the split view is handling; tests hand in their own.
    var currentEvent: () -> NSEvent? = { NSApp.currentEvent }

    /// A divider dragged with the mouse is a choice to keep. A window growing or shrinking isn't, and SwiftUI moves the dividers itself then, so the notification's divider index can't tell them apart.
    private func dragged(_ split: NSSplitView) -> Bool {
      guard let window = split.window, !window.inLiveResize, let event = currentEvent(), event.window === window,
            [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type) else { return false }
      return split.bounds.contains(split.convert(event.locationInWindow, from: nil))
    }

    @objc private func resized(_ note: Notification) {
      if !restored { restore(); return }
      guard let split, dragged(split) else { return }
      let widths = split.arrangedSubviews.dropLast().map { Double($0.frame.width.rounded()) }
      pending?.cancel()
      let work = DispatchWorkItem { [weak self] in self?.save?(widths) }
      pending = work
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
  }
}
