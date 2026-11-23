import FCKit
import Foundation
import Observation

/// Creates once, then opens that exact path; dismissing the sheet invalidates pending completions.
@MainActor @Observable
final class NewFileWorkflow {
  struct Submission {
    var error: String?
    var job: UInt64 = 0
    var path = ""
  }
  enum Progress {
    case running, completed, cancelled
    case failed(String)
  }
  struct Services {
    var submit: (String, String) -> Submission
    var progress: (UInt64) -> Progress
    var cancel: (UInt64) -> Void
    var open: (String) -> String?
  }

  var name = "" {
    didSet { if createdPath == nil && !isWorking { error = "" } }
  }
  private(set) var error = ""
  private(set) var isWorking = false
  private(set) var createdPath: String?
  private let directory: String
  private let services: Services
  private let finished: () -> Void
  private var task: Task<Void, Never>?
  private var pendingJob: UInt64?
  private var generation = 0

  init(directory: String, services: Services, finished: @escaping () -> Void) {
    self.directory = directory
    self.services = services
    self.finished = finished
  }

  convenience init(directory: String, side: Int, engine: Engine, finished: @escaping () -> Void) {
    self.init(directory: directory, services: Services(submit: { folder, name in
      let result = engine.submitNewFile(in: folder, name: name)
      return Submission(error: result.error, job: result.job, path: result.path)
    }, progress: { id in
      let detail = engine.jobDetail(id)
      switch detail.info.state {
      case "completed": return .completed
      case "cancelled": return .cancelled
      case "completed_with_errors": return .failed(detail.errors.first ?? "Could not create file")
      default:
        if detail.expired || detail.info.stopped { return .failed("The creation result is unavailable; check the folder before retrying") }
        return .running
      }
    }, cancel: { engine.cancelJob($0) }, open: { engine.openFileInEditor($0, side: side) }), finished: finished)
  }

  func submit() {
    guard !isWorking else { return }
    error = ""
    if createdPath != nil { openEditor(); return }
    isWorking = true
    let result = services.submit(directory, name)
    guard result.error == nil, result.job != 0, !result.path.isEmpty else {
      error = result.error ?? "Could not start file creation"
      isWorking = false
      return
    }
    generation += 1
    let token = generation
    pendingJob = result.job
    task = Task { [weak self] in
      while let self, !Task.isCancelled, self.generation == token {
        switch self.services.progress(result.job) {
        case .running:
          do { try await Task.sleep(for: .milliseconds(50)) }
          catch { return }
          continue
        case .completed:
          self.createdPath = result.path
          self.pendingJob = nil
          self.task = nil
          self.openEditor()
        case .failed(let problem):
          self.error = problem
          self.isWorking = false
          self.pendingJob = nil
          self.task = nil
        case .cancelled:
          self.error = "File creation was cancelled"
          self.isWorking = false
          self.pendingJob = nil
          self.task = nil
        }
        return
      }
    }
  }

  private func openEditor() {
    guard let path = createdPath else { return }
    isWorking = true
    if let problem = services.open(path) {
      error = "File created, but could not open editor: \(problem)"
      isWorking = false
    } else {
      isWorking = false
      finished()
    }
  }

  func cancel() {
    generation += 1
    task?.cancel()
    task = nil
    if let job = pendingJob { services.cancel(job) }
    pendingJob = nil
    isWorking = false
  }
}
