import AppKit
import CoreImage
import CryptoKit
import FCKit
import SwiftUI
import UniformTypeIdentifiers

/// Images and other binary files in a diff (spec 8.5): pictures compared side by side, by swiping, blending or by
/// their difference; anything else as a card per side with Open With.
struct GitBinaryDiff: View {
  let query: GitDiffQuery
  let path: String
  let oldPath: String
  @Environment(AppController.self) private var app

  enum Side { case old, new }

  /// Where each side comes from: a blob ("rev:path", ":path"), the working tree, or nothing.
  enum Source: Equatable { case blob(String), file(String), none }

  var sources: (old: Source, new: Source) {
    let before = oldPath.isEmpty ? path : oldPath
    switch query.kind {
    case .commit, .compare:
      let old: Source = query.base.isEmpty || query.base == "-" ? .none : .blob(query.base + ":" + before)
      let new: Source = query.commit.isEmpty ? .file(path) : .blob(query.commit + ":" + path)
      return (old, new)
    case .unstaged: return (.blob(":" + path), .file(path))
    case .staged: return (.blob("HEAD:" + before), .blob(":" + path))
    case .untracked: return (.none, .file(path))
    }
  }

  func data(_ source: Source) -> Data?? {
    let git = app.git
    _ = git.tick
    switch source {
    case .none: return .some(nil)
    case .file(let p): return git.workingFile(p)
    case .blob(let object):
      let blob = app.engine.gitBlob(git.activeTab, key: app.engine.gitRequestBlob(git.activeTab, object: object))
      guard blob.loaded else { return nil }
      return .some(blob.ok ? blob.data : nil)
    }
  }

  var body: some View {
    let s = sources
    if let old = data(s.old), let new = data(s.new) {
      let oldImage = old.flatMap(NSImage.init(data:))
      let newImage = new.flatMap(NSImage.init(data:))
      if (oldImage != nil || old == nil) && (newImage != nil || new == nil) && (oldImage != nil || newImage != nil) {
        GitImageCompare(old: oldImage, new: newImage, oldData: old, newData: new)
      } else {
        HStack(alignment: .top, spacing: 12) {
          GitBinaryCard(title: "Before", data: old, name: ((oldPath.isEmpty ? path : oldPath) as NSString).lastPathComponent)
          GitBinaryCard(title: "After", data: new, name: (path as NSString).lastPathComponent)
        }
        .padding(.horizontal, 44).padding(.vertical, 8)
      }
    } else {
      HStack(spacing: 6) {
        ProgressView().controlSize(.small)
        Text("Reading both versions…").foregroundStyle(.secondary)
      }
      .padding(.horizontal, 44).padding(.vertical, 8)
    }
  }
}

/// A binary file's side: size, kind, the object's hash, and Open With.
struct GitBinaryCard: View {
  let title: String
  let data: Data?
  let name: String

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if let data {
        Text(ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file))
        Text(UTType(filenameExtension: (name as NSString).pathExtension)?.localizedDescription ?? "Binary file").foregroundStyle(.secondary)
        Text(GitBinaryCard.objectHash(data).prefix(12)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
        HStack {
          Button("Open") { open(data, choose: false) }
          Button("Open With…") { open(data, choose: true) }
        }
        .controlSize(.small)
      } else {
        Text("No file").foregroundStyle(.secondary)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
  }

  /// Git's object hash of the contents (SHA-1 of "blob <size>\0" and the bytes).
  static func objectHash(_ data: Data) -> String {
    var hasher = Insecure.SHA1()
    hasher.update(data: Data("blob \(data.count)\0".utf8))
    hasher.update(data: data)
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  /// Writes the version to a temporary file and hands it to the default app, or to one chosen.
  private func open(_ data: Data, choose: Bool) {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("File Commander versions/\(title.lowercased())-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appendingPathComponent(name)
    guard (try? data.write(to: file)) != nil else { return }
    if choose {
      let panel = NSOpenPanel()
      panel.directoryURL = URL(fileURLWithPath: "/Applications")
      panel.allowedContentTypes = [.application]
      panel.message = "Open \(name) with"
      guard panel.runModal() == .OK, let appURL = panel.url else { return }
      NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    } else {
      NSWorkspace.shared.open(file)
    }
  }
}

/// Two pictures: side by side, a swipe, a blend, or their difference; dimensions and sizes below.
struct GitImageCompare: View {
  let old: NSImage?
  let new: NSImage?
  let oldData: Data?
  let newData: Data?
  @State private var mode = 0  // side by side, swipe, blend, difference
  @State private var amount = 0.5
  @State private var actualSize = false

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Picker("", selection: $mode) {
          Text("Side by Side").tag(0)
          Text("Swipe").tag(1)
          Text("Blend").tag(2)
          Text("Difference").tag(3)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .disabled(old == nil || new == nil)
        if mode == 1 || mode == 2 { Slider(value: $amount, in: 0...1).frame(width: 160) }
        Spacer()
        Toggle("100 %", isOn: $actualSize).toggleStyle(.checkbox)
      }
      .controlSize(.small)
      let height: CGFloat = actualSize ? max(old?.size.height ?? 0, new?.size.height ?? 0) : 260
      Group {
        if mode == 0 || old == nil || new == nil {
          HStack(alignment: .top, spacing: 10) {
            picture(old, label: "Before")
            picture(new, label: "After")
          }
        } else if mode == 1 {
          ZStack(alignment: .leading) {
            fitted(old!)
            fitted(new!).mask(alignment: .leading) {
              GeometryReader { g in Rectangle().frame(width: g.size.width * amount) }
            }
          }
        } else if mode == 2 {
          ZStack { fitted(old!); fitted(new!).opacity(amount) }
        } else {
          fitted(GitImageCompare.difference(old!, new!) ?? new!)
        }
      }
      .frame(height: height)
      .frame(maxWidth: .infinity, alignment: .leading)
      HStack(spacing: 24) {
        facts("Before", old, oldData, other: new)
        facts("After", new, newData, other: old)
      }
      .font(.caption)
    }
    .padding(.horizontal, 44).padding(.vertical, 8)
  }

  @ViewBuilder private func picture(_ image: NSImage?, label: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      if let image { fitted(image) } else { Text("No picture").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
  }

  private func fitted(_ image: NSImage) -> some View {
    Image(nsImage: image).resizable().interpolation(actualSize ? .none : .medium).aspectRatio(contentMode: .fit)
      .background(Color.secondary.opacity(0.08))
  }

  private func facts(_ title: String, _ image: NSImage?, _ data: Data?, other: NSImage?) -> some View {
    let pixels = image.flatMap { $0.representations.first }.map { "\($0.pixelsWide) × \($0.pixelsHigh)" } ?? "—"
    let otherPixels = other.flatMap { $0.representations.first }.map { "\($0.pixelsWide) × \($0.pixelsHigh)" }
    let space = (image?.representations.first as? NSBitmapImageRep)?.colorSpace.localizedName ?? ""
    return VStack(alignment: .leading, spacing: 1) {
      Text(title).fontWeight(.semibold)
      Text(pixels).fontWeight(otherPixels != nil && otherPixels != pixels ? .bold : .regular)
      Text(data.map { ByteCountFormatter.string(fromByteCount: Int64($0.count), countStyle: .file) } ?? "—")
      if !space.isEmpty { Text(space).foregroundStyle(.secondary) }
    }
  }

  /// Changed pixels lit: the difference of the two, brightened.
  static func difference(_ a: NSImage, _ b: NSImage) -> NSImage? {
    guard let ca = a.cgImage(forProposedRect: nil, context: nil, hints: nil), let cb = b.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
    let filter = CIFilter(name: "CIDifferenceBlendMode")
    filter?.setValue(CIImage(cgImage: cb), forKey: kCIInputImageKey)
    filter?.setValue(CIImage(cgImage: ca), forKey: kCIInputBackgroundImageKey)
    guard var output = filter?.outputImage else { return nil }
    if let boost = CIFilter(name: "CIColorControls") {
      boost.setValue(output, forKey: kCIInputImageKey)
      boost.setValue(4.0, forKey: kCIInputContrastKey)
      boost.setValue(0.3, forKey: kCIInputBrightnessKey)
      if let o = boost.outputImage { output = o }
    }
    let rep = NSCIImageRep(ciImage: output)
    let image = NSImage(size: rep.size)
    image.addRepresentation(rep)
    return image
  }
}
