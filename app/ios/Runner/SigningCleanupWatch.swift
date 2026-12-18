import Foundation

/// Bounds how long one signing-round cleanup can stay silent.
///
/// The watch never completes, shortens or fails the cleanup it observes. Native
/// work that is still draining may hold references, so the owner stays installed
/// and keeps refusing new requests. At the deadline the watch reports once that
/// cleanup is overdue; the real settlement remains the only result. Main thread
/// only, so a native call that never returns cannot hold the notice back.
final class IOSSigningCleanupWatch {
  /// Schedules main-thread work and returns its cancellation.
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void

  private let schedule: Schedule
  private var cancelTimer: (() -> Void)?
  private var episode: UInt64 = 0
  /// True after the deadline passed with this cleanup still outstanding.
  private(set) var overdue = false

  init(schedule: @escaping Schedule) { self.schedule = schedule }

  /// Captures the deadline once per cleanup; later stages and callers keep it.
  func arm(_ report: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard cancelTimer == nil, !overdue else { return }
    episode &+= 1
    let armed = episode
    cancelTimer = schedule(IOSProtectedAction.seconds) { [weak self] in
      guard let self, self.episode == armed, self.cancelTimer != nil else { return }
      self.cancelTimer = nil
      self.overdue = true
      report()
    }
  }

  func settle() {
    precondition(Thread.isMainThread)
    episode &+= 1
    cancelTimer?(); cancelTimer = nil
    overdue = false
  }

  static func mainQueue(_ delay: TimeInterval, _ work: @escaping () -> Void) -> () -> Void {
    let item = DispatchWorkItem(block: work)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    return { item.cancel() }
  }
}

/// Repeats one native cleanup step until Rust reports a settled result.
///
/// Each pending step leaves the serial worker, so work such as Lock can run
/// between steps. There is no expiry: a pending cleanup is not a failed one.
enum IOSNativeSettlement {
  static func wait<Value>(
    on worker: DispatchQueue, interval: TimeInterval = 0.01,
    step: @escaping () -> Value?, completion: @escaping (Value) -> Void
  ) {
    worker.async { advance(on: worker, interval: interval, step: step, completion: completion) }
  }

  private static func advance<Value>(
    on worker: DispatchQueue, interval: TimeInterval,
    step: @escaping () -> Value?, completion: @escaping (Value) -> Void
  ) {
    if let settled = step() {
      DispatchQueue.main.async { completion(settled) }
      return
    }
    worker.asyncAfter(deadline: .now() + interval) {
      advance(on: worker, interval: interval, step: step, completion: completion)
    }
  }
}
