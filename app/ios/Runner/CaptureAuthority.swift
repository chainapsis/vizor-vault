import Foundation

/// Stable physical identity. Consumer handles/epochs change without replacing
/// the concrete session/preview or completing the capture registry slot.
struct IOSStableCaptureIdentity: Equatable {
  let root: ObjectIdentifier
  let session: ObjectIdentifier
  let preview: ObjectIdentifier
  let token: UInt64
  let viewId: Int64
  let generation: UInt64
}

struct IOSCaptureConsumer: Equatable {
  enum Purpose: Equatable { case unifiedRequestCandidate, unifiedAddress, requestReview, receiveAddress }
  let id: String
  let handle: String
  let purpose: Purpose
  let epoch: UInt64
}

/// One native-only capability, not a physical CLOSED or hidden receipt.
final class IOSUnifiedCaptureTransfer {
  fileprivate let capture: IOSStableCaptureIdentity
  fileprivate let source: IOSCaptureConsumer
  fileprivate let selected: IOSCaptureConsumer
  fileprivate init(capture: IOSStableCaptureIdentity, source: IOSCaptureConsumer, selected: IOSCaptureConsumer) {
    self.capture = capture; self.source = source; self.selected = selected
  }
}

/// Exact source cancellation either joins the still-retained record or replays
/// its bounded identity-only completion tombstone. Neither case grants selected
/// input or logical custody authority.
enum IOSCaptureCleanupResolution {
  case record(IOSCaptureCleanupRecord)
  case completed(Result<Void, IOSVaultFailure>)
}

/// Stage-independent app-owned cleanup authority. Nothing here closes a logical
/// storage owner or claims erasure/drain of OS-private display/GPU buffers.
final class IOSCaptureCleanupRecord {
  enum Work: CaseIterable, Hashable { case metadataCallback, nativeWork, mainDelivery }
  enum Fact: CaseIterable, Hashable {
    case mainConcealed, configurationSealed, sessionStopped, metadataSentinel
    case previewDetachedOnMain, channelRetired, captureUseClosed
  }
  final class Ticket {
    fileprivate let capture: IOSStableCaptureIdentity
    fileprivate let consumer: IOSCaptureConsumer
    fileprivate let kind: Work
    fileprivate init(_ capture: IOSStableCaptureIdentity, _ consumer: IOSCaptureConsumer, _ kind: Work) {
      self.capture = capture; self.consumer = consumer; self.kind = kind
    }
  }
  let identity: IOSStableCaptureIdentity
  let source: IOSCaptureConsumer
  private let lock = NSLock()
  private let stop: (IOSCaptureCleanupRecord) -> Void
  private var consumer: IOSCaptureConsumer
  private var sourceFenced = false
  private var sourceSentinel = false
  private var firstFragmentConsumed = false
  private var transfer: IOSUnifiedCaptureTransfer?
  private var terminalSourceBinding: IOSCaptureConsumer?
  private var terminalSelectionBinding: IOSCaptureConsumer?
  private var hiddenOwner: IOSCaptureConsumer?
  private var activated = false
  private var closing = false
  private var closed = false
  private var hiddenAcknowledged = false
  private var rootReleased = false
  private var facts: Set<Fact> = []
  private var tickets: [ObjectIdentifier: Ticket] = [:]
  private var waiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var fault = false
  private var primaryCode: String?

  init(identity: IOSStableCaptureIdentity, source: IOSCaptureConsumer,
       stop: @escaping (IOSCaptureCleanupRecord) -> Void) {
    self.identity = identity; self.source = source; self.consumer = source
    self.stop = stop
  }

  var currentConsumer: IOSCaptureConsumer { synchronized { consumer } }
  var terminalSource: IOSCaptureConsumer? { synchronized { terminalSourceBinding } }
  var captureClosedAppDrained: Bool { synchronized { closed && !fault } }
  var renderedHiddenAcknowledged: Bool { synchronized { hiddenAcknowledged && closed && !fault } }
  var hiddenAndRootReleased: Bool {
    synchronized { hiddenAcknowledged && rootReleased && closed && !fault }
  }
  var hasFault: Bool { synchronized { fault } }
  var firstFailure: String? { synchronized { primaryCode } }
  var isClosing: Bool { synchronized { closing } }
  var cleanupResult: Result<Void, IOSVaultFailure>? {
    synchronized {
      if fault { return .failure(.storage) }
      return closed ? .success(()) : nil
    }
  }

  func admit(_ kind: Work, consumer expected: IOSCaptureConsumer) -> Ticket? {
    synchronized {
      guard !closing, !fault, consumer == expected,
            (expected == source ? !sourceFenced : (kind != .metadataCallback || activated)) else { return nil }
      let value = Ticket(identity, expected, kind); tickets[ObjectIdentifier(value)] = value
      return value
    }
  }

  func release(_ ticket: Ticket) {
    lock.lock()
    guard ticket.capture == identity, tickets.removeValue(forKey: ObjectIdentifier(ticket)) === ticket else { lock.unlock(); return }
    let callbacks = finishLocked(); lock.unlock(); deliver(callbacks)
  }

  /// Called before joining the metadata queue; never waits for its own callback.
  @discardableResult
  func fenceSource(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard consumer == source, expected == source, !closing, !fault, !sourceFenced else { return false }
      sourceFenced = true; return true
    }
  }

  func sourceQueueDrained(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard expected == source, sourceFenced, !fault,
            !hiddenAcknowledged, !rootReleased else { return false }
      sourceSentinel = true; return true
    }
  }

  var sourceQuiescent: Bool { synchronized { sourceFenced && sourceSentinel && tickets.isEmpty && !closing && !fault } }

  /// Separate from receipt installation: Rust/decoder consumes the retained
  /// fragment once, while this bit prevents replay of the native handoff.
  func consumedFirstFragment(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard expected == source, sourceFenced, sourceSentinel, tickets.isEmpty,
            !fault, !hiddenAcknowledged, !rootReleased,
            !firstFragmentConsumed else { return false }
      firstFragmentConsumed = true; return true
    }
  }

  func select(_ selected: IOSCaptureConsumer) -> IOSUnifiedCaptureTransfer? {
    synchronized {
      guard !closing, !fault, transfer == nil, terminalSelectionBinding == nil,
            firstFragmentConsumed,
            sourceFenced, sourceSentinel, tickets.isEmpty,
            source.purpose == .unifiedRequestCandidate,
            selected.id == source.id, selected.handle != source.handle,
            IOSUnifiedScanCommand.identity(selected.handle) != nil,
            selected.purpose == .requestReview,
            source.epoch < UInt64.max,
            selected.epoch == source.epoch + 1 else { return nil }
      let value = IOSUnifiedCaptureTransfer(capture: identity, source: source, selected: selected)
      transfer = value; consumer = selected; return value
    }
  }

  /// Promotes a classified address while preserving the original request-
  /// candidate identity as the exact lost-reply cancellation alias.
  func promoteTerminalSource(_ terminalSource: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard !closing, !fault, transfer == nil, terminalSourceBinding == nil,
            terminalSelectionBinding == nil,
            source.purpose == .unifiedRequestCandidate,
            terminalSource.id == source.id,
            terminalSource.handle == source.handle,
            terminalSource.epoch == source.epoch,
            terminalSource.purpose == .unifiedAddress else { return false }
      terminalSourceBinding = terminalSource
      return true
    }
  }

  /// Binds an already-terminal ready request or address selection to this
  /// record. The original source remains immutable as the lost-reply alias.
  /// This creates no live transfer and can never activate metadata ingress.
  func bindTerminalSelection(
    source terminalSource: IOSCaptureConsumer,
    selected: IOSCaptureConsumer
  ) -> Bool {
    synchronized {
      guard !fault, !hiddenAcknowledged, transfer == nil, !activated,
            terminalSelectionBinding == nil, firstFragmentConsumed,
            terminalSource.id == source.id,
            terminalSource.handle == source.handle,
            terminalSource.epoch == source.epoch,
            selected.id == source.id, selected.handle != source.handle,
            IOSUnifiedScanCommand.identity(selected.handle) != nil,
            source.epoch < UInt64.max, selected.epoch == source.epoch + 1 else { return false }
      let readyRequest = terminalSource == source &&
        source.purpose == .unifiedRequestCandidate && selected.purpose == .requestReview &&
        terminalSourceBinding == nil && !closing
      let address = source.purpose == .unifiedRequestCandidate &&
        terminalSource.purpose == .unifiedAddress && selected.purpose == .receiveAddress &&
        terminalSourceBinding == terminalSource && closed
      guard readyRequest || address else { return false }
      if readyRequest { terminalSourceBinding = terminalSource }
      terminalSelectionBinding = selected
      return true
    }
  }

  func activate(_ value: IOSUnifiedCaptureTransfer, selected expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard !closing, !fault, !activated, transfer === value,
            value.capture == identity, value.source == source,
            value.selected == expected, consumer == expected else { return false }
      activated = true; return true
    }
  }

  func latchRequestFailure(_ code: String) { synchronized { if primaryCode == nil { primaryCode = code } } }

  /// The selected stage may already be gone. Every joiner retains this exact
  /// record; duplicate close starts no second stop or source lookup.
  func closeAndJoin(consumer expected: IOSCaptureConsumer,
                    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    lock.lock()
    guard acceptsOwnerLocked(expected) else {
      lock.unlock(); completion(.failure(.cancelled)); return
    }
    if fault { lock.unlock(); completion(.failure(.storage)); return }
    if closed { lock.unlock(); completion(.success(())); return }
    waiters.append(completion)
    let begin = !closing; closing = true; sourceFenced = true
    lock.unlock()
    if begin { stop(self) }
  }

  func mark(_ fact: Fact, capture expected: IOSStableCaptureIdentity) -> Bool {
    lock.lock()
    guard expected == identity, closing, !fault, !hiddenAcknowledged else { lock.unlock(); return false }
    switch fact {
    case .mainConcealed: break
    case .configurationSealed: guard facts.contains(.mainConcealed) else { lock.unlock(); return false }
    case .sessionStopped: guard facts.contains(.configurationSealed) else { lock.unlock(); return false }
    case .metadataSentinel: guard facts.contains(.sessionStopped) else { lock.unlock(); return false }
    case .previewDetachedOnMain: guard facts.contains(.sessionStopped), facts.contains(.mainConcealed) else { lock.unlock(); return false }
    case .channelRetired: guard facts.contains(.previewDetachedOnMain) else { lock.unlock(); return false }
    case .captureUseClosed:
      guard tickets.isEmpty, Set(Fact.allCases).subtracting([.captureUseClosed]).isSubset(of: facts) else { lock.unlock(); return false }
    }
    facts.insert(fact)
    let callbacks = finishLocked(); lock.unlock(); deliver(callbacks); return true
  }

  var canCloseCaptureUse: Bool {
    synchronized { closing && !fault && tickets.isEmpty && Set(Fact.allCases).subtracting([.captureUseClosed]).isSubset(of: facts) }
  }

  func failCleanup() {
    lock.lock(); fault = true; closing = true; sourceFenced = true
    if primaryCode == nil { primaryCode = "capture_cleanup" }
    let callbacks = finishLocked(); lock.unlock(); deliver(callbacks)
  }

  /// This is an app rendered-hidden receipt, not camera closure or custody close.
  func acknowledgeHidden(consumer expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      let unselectedSource = transfer == nil && terminalSelectionBinding == nil && expected == source
      guard (hiddenOwner == expected || (hiddenOwner == nil && unselectedSource)),
            closed, !fault else { return false }
      if hiddenOwner == nil { hiddenOwner = expected }
      hiddenAcknowledged = true; return true
    }
  }

  /// Called only after the endpoint has actually released the exact opaque host
  /// and capture root. The Flutter hidden receipt alone cannot set this fact.
  func markRootReleased(capture expected: IOSStableCaptureIdentity) -> Bool {
    synchronized {
      guard expected == identity, hiddenAcknowledged, closed, !fault else { return false }
      rootReleased = true
      return true
    }
  }

  private func acceptsOwnerLocked(_ expected: IOSCaptureConsumer) -> Bool {
    expected == consumer || expected == source || expected == terminalSourceBinding ||
      expected == terminalSelectionBinding
  }

  fileprivate func claimHiddenOwner(_ expected: IOSCaptureConsumer) -> Bool {
    synchronized {
      guard acceptsOwnerLocked(expected), hiddenOwner == nil || hiddenOwner == expected else { return false }
      hiddenOwner = expected
      return true
    }
  }

  private func finishLocked() -> [(Result<Void, IOSVaultFailure>) -> Void] {
    if fault { let values = waiters; waiters.removeAll(); return values }
    guard closing, !closed, tickets.isEmpty, facts == Set(Fact.allCases) else { return [] }
    closed = true; let values = waiters; waiters.removeAll(); return values
  }
  private func deliver(_ callbacks: [(Result<Void, IOSVaultFailure>) -> Void]) {
    let outcome: Result<Void, IOSVaultFailure> = hasFault ? .failure(.storage) : .success(())
    callbacks.forEach { $0(outcome) }
  }
  private func synchronized<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
}

/// Source alias and selected lookup converge on ONE retained record. CAS is
/// serialized here; native ACK reconciles identity only, never Dart commit.
final class IOSCaptureCleanupRegistry {
  private final class ActivationToken {}
  private enum Alias {
    case active
    case activating(ActivationToken)
    case cancelConsumed
    case reconciled
  }
  private struct SourceTombstone {
    let capture: IOSStableCaptureIdentity
    let source: IOSCaptureConsumer
    let result: Result<Void, IOSVaultFailure>
  }
  private let lock = NSLock()
  private var record: IOSCaptureCleanupRecord?
  private var alias: Alias = .active
  private var selected: IOSCaptureConsumer?
  private var transfer: IOSUnifiedCaptureTransfer?
  private var sourceTombstone: SourceTombstone?

  func install(_ value: IOSCaptureCleanupRecord) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard record == nil else { return false }
    record = value; alias = .active; selected = nil; transfer = nil; return true
  }
  func bindSelected(_ consumer: IOSCaptureConsumer, transfer value: IOSUnifiedCaptureTransfer) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let record, selected == nil, isActiveLocked(),
          value.capture == record.identity, value.source == record.source,
          value.selected == consumer else { return false }
    selected = consumer; transfer = value; return true
  }

  func promoteTerminalSource(
    _ terminalSource: IOSCaptureConsumer,
    capture expectedCapture: IOSStableCaptureIdentity
  ) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let record, record.identity == expectedCapture,
          selected == nil, isActiveLocked() else { return false }
    return record.promoteTerminalSource(terminalSource)
  }

  func bindTerminalSelection(
    source terminalSource: IOSCaptureConsumer,
    selected consumer: IOSCaptureConsumer,
    capture expectedCapture: IOSStableCaptureIdentity
  ) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let record, record.identity == expectedCapture,
          selected == nil, isActiveLocked(),
          record.bindTerminalSelection(source: terminalSource, selected: consumer) else { return false }
    selected = consumer
    transfer = nil
    return true
  }

  /// Reserves the source-vs-selection CAS before calling the fallible endpoint.
  /// The callback intentionally runs without the registry lock. A concurrent
  /// source cancellation consumes the same record and makes final ACK fail.
  func acknowledgeSelection(
    _ expected: IOSCaptureConsumer,
    capture expectedCapture: IOSStableCaptureIdentity,
    activate: (IOSUnifiedCaptureTransfer) -> Bool
  ) -> Bool {
    lock.lock()
    guard let record, record.identity == expectedCapture,
          selected == expected, isActiveLocked(), !record.isClosing,
          let transfer else { lock.unlock(); return false }
    let token = ActivationToken()
    alias = .activating(token)
    lock.unlock()

    let endpointActivated = activate(transfer)
    if !endpointActivated { record.latchRequestFailure("capture_activation") }

    lock.lock(); defer { lock.unlock() }
    guard self.record === record, selected == expected,
          case .activating(let current) = alias, current === token else { return false }
    guard endpointActivated, record.activate(transfer, selected: expected) else {
      record.latchRequestFailure("capture_activation")
      alias = .cancelConsumed
      return false
    }
    guard record.claimHiddenOwner(expected) else {
      alias = .cancelConsumed
      record.latchRequestFailure("capture_activation")
      return false
    }
    alias = .reconciled
    return true
  }

  /// Terminal ready/address selection has no activation callback or ingress.
  func acknowledgeSelection(
    _ expected: IOSCaptureConsumer,
    capture expectedCapture: IOSStableCaptureIdentity
  ) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard let record, record.identity == expectedCapture,
          selected == expected, transfer == nil, isActiveLocked(),
          record.captureClosedAppDrained, record.claimHiddenOwner(expected) else { return false }
    alias = .reconciled
    return true
  }

  func sourceCancellation(
    _ expected: IOSCaptureConsumer,
    capture expectedCapture: IOSStableCaptureIdentity,
    failure: String? = nil
  ) -> IOSCaptureCleanupResolution? {
    lock.lock()
    guard let record, record.identity == expectedCapture, record.source == expected else {
      let completed = sourceTombstone.flatMap {
        $0.capture == expectedCapture && $0.source == expected ? $0.result : nil
      }
      lock.unlock()
      return completed.map(IOSCaptureCleanupResolution.completed)
    }
    let resolution: IOSCaptureCleanupResolution?
    let wonCancellation: Bool
    switch alias {
    case .active:
      alias = .cancelConsumed
      resolution = .record(record)
      wonCancellation = true
    case .activating:
      alias = .cancelConsumed
      resolution = .record(record)
      wonCancellation = true
    case .cancelConsumed:
      resolution = .record(record)
      wonCancellation = false
    case .reconciled:
      resolution = nil
      wonCancellation = false
    }
    lock.unlock()
    if case .record = resolution {
      _ = record.claimHiddenOwner(expected)
      if wonCancellation, let failure { record.latchRequestFailure(failure) }
    }
    return resolution
  }
  func selectedRecord(
    _ expected: IOSCaptureConsumer,
    capture expectedCapture: IOSStableCaptureIdentity
  ) -> IOSCaptureCleanupRecord? {
    lock.lock(); defer { lock.unlock() }
    guard let record, record.identity == expectedCapture,
          selected == expected else { return nil }
    return record
  }
  func retire(_ expected: IOSCaptureCleanupRecord) -> Bool {
    lock.lock(); defer { lock.unlock() }
    guard record === expected, expected.hiddenAndRootReleased,
          let result = expected.cleanupResult else { return false }
    switch alias {
    case .active, .cancelConsumed:
      sourceTombstone = SourceTombstone(
        capture: expected.identity, source: expected.source, result: result)
    case .activating:
      return false
    case .reconciled:
      break
    }
    record = nil; selected = nil; transfer = nil; alias = .reconciled; return true
  }
  var hasOwner: Bool { lock.lock(); defer { lock.unlock() }; return record != nil }

  private func isActiveLocked() -> Bool {
    if case .active = alias { return true }
    return false
  }
}
