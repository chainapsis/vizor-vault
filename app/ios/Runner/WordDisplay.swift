import Foundation

/// Correlation only; never a Rust grant, word index or rendering ticket.
struct IOSWordDisplayRequest: Equatable {
  let id: String
  let generation: Int64?
  let revision: Int64?
  var round: Int64? = nil
  var setup: Bool { generation != nil }
  var fields: [String: Any] {
    var value: [String: Any] = ["version": 1, "id": id]
    if let generation, let revision { value["generation"] = generation; value["revision"] = revision }
    if let round { value["round"] = round }
    return value
  }
  static func parseSetupDisplay(_ method: String, fields: [String: IOSCredentialWirePacket.Value],
                               packet: IOSCredentialWirePacket) -> Self? {
    var keys: Set<String> = ["version", "id", "generation", "revision"]
    if fields["round"] != nil { keys.insert("round") }
    if method == "quizDisplay.setup.choose" { keys.insert("slot") }
    guard method == "wordDisplay.setup.advance" || method == "quizDisplay.setup.choose",
          Set(fields.keys) == keys, case .integer(1)? = fields["version"],
          let id = packet.string(fields["id"], maximum: 64), IOSCredentialOperationOwner.validID(id),
          case .integer(let generation)? = fields["generation"], generation > 0,
          case .integer(let revision)? = fields["revision"], revision > 0 else { return nil }
    var request = Self(id: id, generation: generation, revision: revision)
    if fields["round"] != nil {
      guard case .integer(let round)? = fields["round"], (1...24).contains(round) else { return nil }
      request.round = round
    }
    return request
  }
  func failed(_ code: String) -> [String: Any] {
    var value = fields; value["status"] = "failed"; value["code"] = code; return value
  }
  static func parse(_ method: String, fields: [String: IOSCredentialWirePacket.Value],
                    packet: IOSCredentialWirePacket) -> Self? {
    let setup = method == "wordDisplay.setup.awaitTerminal" || method == "wordDisplay.setup.consume"
    guard setup || method == "wordDisplay.phrase.awaitTerminal" || method == "wordDisplay.phrase.consume",
          Set(fields.keys) == (setup ? ["version", "id", "generation", "revision"] : ["version", "id"]),
          case .integer(1)? = fields["version"], let id = packet.string(fields["id"], maximum: 64),
          IOSCredentialOperationOwner.validID(id) else { return nil }
    if !setup { return Self(id: id, generation: nil, revision: nil) }
    guard case .integer(let generation)? = fields["generation"], generation > 0,
          case .integer(let revision)? = fields["revision"], revision > 0 else { return nil }
    return Self(id: id, generation: generation, revision: revision)
  }
}

/// Direct StandardMethodCodec success envelope. Write the ordered words into
/// mutable storage without assembling an ordered list of strings.
final class IOSWordDisplayPacket {
  /// Best-effort observation after the channel has delivered the independent word packet.
  var didPublish: (() -> Void)?
  private let storage = IOSWalletBytes(count: IOSCredentialWirePacket.maximumBytes)
  private(set) var count = 0
  private var closed = false
  #if DEBUG
  var afterErase: ((UnsafeBufferPointer<UInt8>) -> Void)?
  var afterTransportErase: ((UnsafeBufferPointer<UInt8>) -> Void)?
  static var testAfterErase: ((UnsafeBufferPointer<UInt8>) -> Void)?
  #endif

  init(request: IOSWordDisplayRequest, dictionary: [String], triesLeft: Int? = nil,
       index: (Int) throws -> Int?) throws {
    do {
      guard dictionary.count == 2048 else { throw IOSVaultFailure.native }
      let quiz = request.round != nil
      guard !quiz || request.setup && (1...3).contains(triesLeft ?? 0) else { throw IOSVaultFailure.native }
      try byte(0); try byte(13); try byte(quiz ? 9 : request.setup ? 6 : 4)
      try string("version"); try integer(1); try string("id"); try string(request.id)
      if let generation = request.generation, let revision = request.revision {
        try string("generation"); try integer(generation); try string("revision"); try integer(revision)
      }
      if let round = request.round, let triesLeft {
        try string("round"); try integer(round)
        try string("phase"); try string("quizReady")
        try string("triesLeft"); try integer(Int64(triesLeft))
      }
      try string("status"); try string(quiz ? "choices" : "words")
      try string(quiz ? "choices" : "words"); try byte(12); try byte(quiz ? 5 : 24)
      for position in 0..<(quiz ? 5 : 24) {
        guard let word = try index(position), dictionary.indices.contains(word) else { throw IOSVaultFailure.cancelled }
        // Re-read protected indices rather than retaining secret heap scratch.
        if quiz {
          for previous in 0..<position {
            guard let other = try index(previous), other != word else { throw IOSVaultFailure.native }
          }
        }
        let ascii = dictionary[word].utf8
        guard (1...8).contains(ascii.count), ascii.allSatisfy({ (97...122).contains($0) }) else {
          throw IOSVaultFailure.native
        }
        try byte(7); try byte(UInt8(ascii.count))
        for value in ascii { try byte(value) }
      }
    } catch { close(); throw error }
  }
  private func byte(_ value: UInt8) throws {
    guard !closed, count < IOSCredentialWirePacket.maximumBytes else { throw IOSVaultFailure.native }
    storage.pointer[count] = value; count += 1
  }
  private func integer(_ value: Int64) throws {
    try byte(4)
    let bits = UInt64(bitPattern: value)
    for shift in 0..<8 { try byte(UInt8(truncatingIfNeeded: bits >> (8 * shift))) }
  }
  private func string(_ value: String) throws {
    guard value.utf8.count < 254 else { throw IOSVaultFailure.native }
    try byte(7); try byte(UInt8(value.utf8.count))
    for value in value.utf8 { try byte(value) }
  }

  /// Flutter retains the bridged NSData beyond the reply. Keep its bytes
  /// independent of close() and erase them when the last consumer releases them.
  func transportCopy() -> Data? {
    guard !closed else { return nil }
    let transport = IOSWalletBytes(count: count)
    transport.pointer.update(from: storage.pointer, count: count)
    #if DEBUG
    let observeErase = afterTransportErase
    #endif
    return Data(bytesNoCopy: transport.pointer, count: count, deallocator: .custom { _, _ in
      transport.erase()
      #if DEBUG
      if let observeErase { transport.withBytes(observeErase) }
      #endif
    })
  }
  func close() {
    guard !closed else { return }
    closed = true; didPublish = nil; storage.erase()
    #if DEBUG
    afterErase?(UnsafeBufferPointer(start: storage.pointer, count: IOSCredentialWirePacket.maximumBytes))
    Self.testAfterErase?(UnsafeBufferPointer(start: storage.pointer, count: IOSCredentialWirePacket.maximumBytes))
    #endif
  }
  deinit { close() }
}

/// One process-wide W borrow. Parked terminal replies occupy no channel,
/// credential permit or serial worker. Cleanup owns the real native drain.
final class IOSWordDisplayBorrow {
  typealias Reply = (Any?) -> Void
  private static weak var active: IOSWordDisplayBorrow?
  let request: IOSWordDisplayRequest
  private let safe: () -> IOSVaultFailure?
  private let read: (@escaping (Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void) -> Void
  private let cleanup: (String, @escaping (Bool) -> Void) -> Void
  private let settled: (Bool) -> Void
  private let workEffects: IOSPrivateWorkEffects
  private var privateWork: IOSPrivateWorkRegistration?
  private var readPending = false
  private var nativeCleanup: Bool?
  private var observer: Reply?
  private var observed = false
  private(set) var consumed = false
  private(set) var delivered = false
  private(set) var closing = false
  private var terminal: [String: Any]?
  private var reason: String?
  private var cleanupWaiters: [(Bool) -> Void] = []
  private let wakeOwner = "wordDisplay:\(UUID().uuidString)"
  var isOpen: Bool { terminal == nil }
  func currentFailure() -> IOSVaultFailure? { safe() }

  init?(workEffects: IOSPrivateWorkEffects, request: IOSWordDisplayRequest, safe: @escaping () -> IOSVaultFailure?,
        read: @escaping (@escaping (Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void) -> Void,
        cleanup: @escaping (String, @escaping (Bool) -> Void) -> Void,
        settled: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    guard Self.active == nil else { return nil }
    self.request = request; self.safe = safe; self.read = read; self.cleanup = cleanup; self.settled = settled
    self.workEffects = workEffects
    Self.active = self
  }
  func observe(_ reply: @escaping Reply) {
    guard !observed else { reply(request.failed("busy")); return }
    observed = true
    if let terminal { reply(terminal) } else { observer = reply }
  }
  func consume(_ reply: @escaping Reply) {
    guard observed, observer != nil, !consumed, !closing, isOpen else { reply(request.failed("staleRead")); return }
    guard let failure = safe() else {
      guard let work = workEffects.begin(VAULT_WORK_SECRET_REVEAL, retire: { [weak self] cause in
        guard let self else { return }
        self.end(cause == .inactive && self.request.setup ? "suspended" : "interrupted")
      }) else {
        reply(request.failed("busy")); end("unavailable"); return
      }
      privateWork = work
      consumed = true
      readPending = true
      read { [self] outcome in
        precondition(Thread.isMainThread)
        defer { readPending = false; finishWhenDrained() }
        switch outcome {
        case .failure(let failure):
          reply(request.failed(Self.code(failure))); end(Self.reason(failure))
        case .success(let packet):
          guard !closing, isOpen, privateWork?.live == true else {
            packet.close(); reply(request.failed("staleRead")); end("interrupted"); return
          }
          if let failure = safe() {
            packet.close(); reply(request.failed(Self.code(failure))); end(Self.reason(failure)); return
          }
          delivered = true
          IOSIdlePreferenceController.shared.beginSecret(owner: wakeOwner)
          reply(packet)
        }
      }
      return
    }
    reply(request.failed(Self.code(failure))); end(Self.reason(failure))
  }
  func end(_ cause: String, complete: ((Bool) -> Void)? = nil) {
    precondition(Thread.isMainThread)
    guard isOpen else { complete?(terminal?["cleanup"] as? String == "settled"); return }
    if let complete { cleanupWaiters.append(complete) }
    // Never downgrade a known exposure/capture/expiry to generic interruption.
    if reason == nil || Self.rank(cause) > Self.rank(reason!) { reason = cause }
    guard !closing else { return }
    closing = true
    IOSIdlePreferenceController.shared.endSecret(owner: wakeOwner)
    cleanup(reason!) { [self] confirmed in
      guard nativeCleanup == nil else { return }
      nativeCleanup = confirmed
      finishWhenDrained()
    }
  }
  private func finishWhenDrained() {
    guard !readPending, terminal == nil, let nativeCleanup else { return }
    let confirmed = privateWork?.end(confirmed: nativeCleanup) ?? nativeCleanup
    privateWork = nil
    var value = request.fields
    value["status"] = "ended"; value["reason"] = reason!
    value["cleanup"] = confirmed ? "settled" : "uncertain"
    terminal = value
    if confirmed, Self.active === self { Self.active = nil }
    settled(confirmed)
    let reply = observer; observer = nil
    reply?(value)
    let waiters = cleanupWaiters; cleanupWaiters.removeAll()
    waiters.forEach { $0(confirmed) }
  }
  func cancel() { end(delivered ? "closed" : "cancelled") }
  private static func rank(_ reason: String) -> Int {
    switch reason { case "exposure": return 3; case "capture": return 2; case "expired": return 1; default: return 0 }
  }
  static func reason(_ failure: IOSVaultFailure) -> String {
    switch failure {
    case .recoveryScreenshotExposure: return "exposure"
    case .screenCaptureActive: return "capture"
    case .expired: return "expired"
    case .cancelled: return "cancelled"
    default: return "interrupted"
    }
  }
  static func code(_ failure: IOSVaultFailure) -> String {
    switch failure {
    case .invalidInput: return "invalidRequest"
    case .denied: return "denied"
    case .busy: return "busy"
    case .inactive, .phraseInterrupted, .recoveryInterrupted: return "inactive"
    case .screenCaptureActive: return "capture"
    case .recoveryScreenshotExposure: return "exposure"
    case .expired: return "expired"
    case .storage: return "cleanupUncertain"
    case .cancelled: return "staleRead"
    default: return "unavailable"
    }
  }
}

/// Settings' original protected-read owner, without a native word renderer.
final class IOSPhraseDisplayOwner {
  let id: String
  private let coordinator: IOSVaultCoordinator
  private let storageOwner: IOSVaultStorageGate.Owner
  private let published: () -> Void
  private var completion: ((Result<Void, IOSVaultFailure>) -> Void)?
  private var readReply: ((Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void)?
  private var waiters: [(Result<Void, IOSVaultFailure>) -> Void] = []
  private var closing = false
  private var cleanupResult: Result<Void, IOSVaultFailure>?
  private var failure: IOSVaultFailure?
  private var dictionary: [String] = []
  private(set) var readAuthorized = false

  init(id: String, coordinator: IOSVaultCoordinator, storageOwner: IOSVaultStorageGate.Owner,
       published: @escaping () -> Void = {},
       completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    self.id = id; self.coordinator = coordinator; self.storageOwner = storageOwner; self.completion = completion
    self.published = published
  }
  deinit { if completion != nil { storageOwner.abandon() } }
  func prepare(authorized: @escaping () -> Void) {
    do { dictionary = try IOSRecoveryDictionary.load() }
    catch { interrupt(.native); return }
    coordinator.withStorageOwner(storageOwner) {
      coordinator.revealPhrase(id: id, conceal: { [weak self] in self?.interrupt($0) },
        readAuthorized: { [weak self] in
          guard let self, !self.closing, self.storageOwner.isCurrent else { return }
          self.readAuthorized = true
          authorized()
        }) { [weak self] outcome in
          guard let self else { if case .success(let words) = outcome { words.close() }; return }
          let reply = self.readReply; self.readReply = nil
          switch outcome {
          case .failure(let failure): reply?(.failure(failure)); self.interrupt(failure)
          case .success(let words):
            defer { words.close() }
            guard !self.closing, self.storageOwner.isCurrent,
                  self.coordinator.phrasePresentationIsCurrent(id: self.id), let reply else {
              self.interrupt(.cancelled); return
            }
            do {
              let packet = try IOSWordDisplayPacket(request: .init(id: self.id, generation: nil, revision: nil),
                dictionary: self.dictionary, index: { words.wordIndex(at: $0) })
              packet.didPublish = self.published
              reply(.success(packet))
            } catch { reply(.failure((error as? IOSVaultFailure) ?? .native)); self.interrupt(.native) }
          }
        }
    }
  }
  func consume(_ reply: @escaping (Result<IOSWordDisplayPacket, IOSVaultFailure>) -> Void) {
    guard readAuthorized, !closing, readReply == nil, storageOwner.isCurrent else { reply(.failure(.cancelled)); return }
    readReply = reply
    if !coordinator.consumePhrase(id: id) { readReply = nil; reply(.failure(.cancelled)); interrupt(.cancelled) }
  }
  func interrupt(_ cause: IOSVaultFailure = .phraseInterrupted) {
    if failure == nil || cause == .recoveryScreenshotExposure { failure = cause }
    close()
  }
  func close(afterCleanup: ((Result<Void, IOSVaultFailure>) -> Void)? = nil) {
    if let cleanupResult { afterCleanup?(cleanupResult); return }
    if let afterCleanup { waiters.append(afterCleanup) }
    guard !closing else { return }
    closing = true
    coordinator.closePhrase(id: id) { [self] cleanup in
      let confirmed: Result<Void, IOSVaultFailure> = cleanup.map { _ in () }
      cleanupResult = confirmed
      if case .failure = confirmed { storageOwner.block() }
      storageOwner.close()
      let read = readReply; readReply = nil
      read?(.failure(failure ?? .cancelled))
      let callback = completion; completion = nil
      callback?(confirmed.flatMap { failure.map { .failure($0) } ?? .success(()) })
      let callbacks = waiters; waiters.removeAll(); callbacks.forEach { $0(confirmed) }
    }
  }
}
