import Darwin
import CryptoKit
import Flutter
import Foundation
import LocalAuthentication
import Security
import XCTest
import UIKit
@testable import Runner

// This test-only Keychain implements no OS authentication guarantee. Its only
// secret is the checked-in public synthetic BIP39 account, never a user vault.
private final class SyntheticVaultKeychain: IOSVaultKeychain {
  private let lock = NSLock()
  private var record: Data?
  private var recordIdentity: String?
  private(set) var additionMetadata: [[String: Any]] = []
  private(set) var metadataPolicies: [(context: LAContext, noninteractive: Bool, reuse: TimeInterval)] = []
  private(set) var contexts: [LAContext] = []
  private(set) var creationPolicies: [(noninteractive: Bool, reuse: TimeInterval)] = []
  private(set) var readPolicies: [(context: ObjectIdentifier, noninteractive: Bool, reuse: TimeInterval, reason: String)] = []
  var copyFailure: OSStatus?
  var onCopy: (() -> Void)?

  private func identity(_ values: [String: Any]) -> String {
    "\(values[kSecAttrService as String] as! String)|\(values[kSecAttrAccount as String] as! String)"
  }

  func add(_ query: CFDictionary) -> OSStatus {
    lock.lock()
    defer { lock.unlock() }
    var metadata = query as! [String: Any]
    guard let value = metadata.removeValue(forKey: kSecValueData as String) else {
      return errSecParam
    }
    additionMetadata.append(metadata)
    let context = metadata[kSecUseAuthenticationContext as String] as! LAContext
    creationPolicies.append((context.interactionNotAllowed,
                             context.touchIDAuthenticationAllowableReuseDuration))
    guard record == nil else { return errSecDuplicateItem }
    let data = value as! CFData
    record = Data(bytes: CFDataGetBytePtr(data)!, count: CFDataGetLength(data))
    recordIdentity = identity(metadata)
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    lock.lock()
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    let snapshot = record
    let matches = recordIdentity == identity(values)
    if values[kSecReturnAttributes as String] as? Bool == true {
      let policy = (context, context.interactionNotAllowed,
                    context.touchIDAuthenticationAllowableReuseDuration)
      metadataPolicies.append(policy)
      var attributes = additionMetadata.last
      attributes?.removeValue(forKey: kSecUseAuthenticationContext as String)
      attributes?[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
      lock.unlock()
      XCTAssertTrue(policy.1)
      XCTAssertEqual(policy.2, 0)
      XCTAssertNil(values[kSecReturnData as String])
      guard matches, let attributes else { return (errSecItemNotFound, nil) }
      return (errSecSuccess, attributes as CFDictionary)
    }
    contexts.append(context)
    readPolicies.append((ObjectIdentifier(context), context.interactionNotAllowed,
                         context.touchIDAuthenticationAllowableReuseDuration,
                         context.localizedReason))
    let failure = copyFailure
    let hook = onCopy
    lock.unlock()
    XCTAssertEqual(values[kSecReturnData as String] as? Bool, true)
    hook?()
    if !matches { return (errSecItemNotFound, nil) }
    if let failure { return (failure, nil) }
    return snapshot.map { (errSecSuccess, $0 as CFData) } ?? (errSecItemNotFound, nil)
  }

  func replaceSyntheticRecord(_ record: Data?) {
    lock.lock()
    self.record = record
    lock.unlock()
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    let values = query as! [String: Any]
    guard record != nil, recordIdentity == identity(values) else { return errSecItemNotFound }
    record = nil
    recordIdentity = nil
    return errSecSuccess
  }
}

private final class SyntheticVaultExpectations: IOSVaultExpectations {
  var present: Bool
  var readFailure: IOSVaultFailure?
  var commitFailure = false
  var failAfterWrite = false
  var removalFailure = false
  var failAfterRemoval = false
  var onRemoval: (() -> Void)?
  var onRead: (() -> Void)?
  var pending: IOSVaultPendingCreation?
  var pendingFailure: IOSVaultFailure?
  var explicitForm: IOSVaultExpectationForm?
  private var nextTransaction: UInt8 = 1
  init(present: Bool = false) { self.present = present }
  func read() throws -> Bool {
    onRead?()
    if let readFailure { throw readFailure }
    return present
  }
  func readForm() throws -> IOSVaultExpectationForm? {
    if let explicitForm { return explicitForm }
    return try read() ? .bound(.selected, adopted: false) : nil
  }
  func commitNew() throws {
    guard !present, !commitFailure else { throw IOSVaultFailure.storage }
    present = true
    if failAfterWrite { throw IOSVaultFailure.storage }
  }
  func readPendingCreation() throws -> IOSVaultPendingCreation? {
    if let pendingFailure { throw pendingFailure }
    return pending
  }
  func prepareCreation(_ network: IOSVaultNetwork) throws -> IOSVaultPendingCreation {
    guard pending == nil else { throw IOSVaultFailure.storage }
    var id = Data(repeating: 0, count: IOSVaultPendingCreation.transactionBytes)
    id[id.startIndex] = nextTransaction
    nextTransaction &+= 1
    let value = try IOSVaultPendingCreation(state: .prepared, network: network, transactionId: id)
    pending = value
    return value
  }
  func authorizeCreation(_ prepared: IOSVaultPendingCreation) throws -> IOSVaultPendingCreation {
    guard pending == prepared, prepared.state == .prepared else { throw IOSVaultFailure.storage }
    let value = try IOSVaultPendingCreation(state: .authorized, network: prepared.network,
      transactionId: prepared.transactionId)
    pending = value
    return value
  }
  func deleteCreation(_ value: IOSVaultPendingCreation) throws {
    guard pending == value else { throw IOSVaultFailure.storage }
    pending = nil
  }
  func removeVerified() throws {
    onRemoval?()
    guard present, !removalFailure else { throw IOSVaultFailure.storage }
    present = false
    if failAfterRemoval { throw IOSVaultFailure.storage }
  }
  func prepareRemoval() throws -> IOSPreparedVaultExpectationRemoval {
    guard try read() else { throw IOSVaultFailure.missing }
    return Prepared(self)
  }
  private final class Prepared: IOSPreparedVaultExpectationRemoval {
    private let owner: SyntheticVaultExpectations
    private var closed = false
    init(_ owner: SyntheticVaultExpectations) { self.owner = owner }
    func requireCurrent() throws {
      guard !closed, try owner.read() else { throw IOSVaultFailure.storage }
    }
    func removeVerified() throws { try requireCurrent(); try owner.removeVerified() }
    func requireAbsent() throws {
      guard !closed, try !owner.read() else { throw IOSVaultFailure.storage }
    }
    func close() throws { closed = true }
  }
}

// Simulator file protection observations are synthetic; syscalls, backup
// exclusion and the system protection setter still execute on actual files.
private final class SyntheticVaultFileProtection: IOSVaultExpectationTestProtection {
  private struct Identity: Hashable { let device: Int32; let inode: UInt64 }
  private var protected: Set<Identity> = []
  var onVerify: ((URL) throws -> Void)?
  private func identity(_ url: URL) throws -> Identity {
    var info = stat()
    guard lstat(url.path, &info) == 0 else { throw IOSVaultFailure.unavailable }
    return Identity(device: info.st_dev, inode: info.st_ino)
  }
  func apply(_ url: URL) throws {
    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    protected.insert(try identity(url))
  }
  func verify(_ url: URL) throws {
    guard protected.contains(try identity(url)) else { throw IOSVaultFailure.corrupt }
    try onVerify?(url)
  }
  func remove(_ url: URL) throws { protected.remove(try identity(url)) }
}

private final class InventoryKeychain: IOSVaultKeychain {
  struct CopyTrace: Equatable {
    let identity: IOSVaultIdentity
    let status: OSStatus
    let returnsAttributes: Bool
    let hasReturnData: Bool
    let hasReturnReference: Bool
    let hasReturnPersistentReference: Bool
    let hasAuthenticationUI: Bool
    let interactionNotAllowed: Bool
    let context: ObjectIdentifier
  }
  var status: OSStatus = errSecSuccess
  var result: CFTypeRef?
  var copies = 0
  var contexts: [LAContext] = []
  private(set) var copyTrace: [CopyTrace] = []
  var permitsAuthentication = false
  var onCopy: (() -> Void)?
  func add(_ query: CFDictionary) -> OSStatus { XCTFail("Inventory cannot mutate Keychain"); return errSecParam }
  func delete(_ query: CFDictionary) -> OSStatus { XCTFail("Inventory cannot remove custody"); return errSecParam }
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    copies += 1
    let query = query as! [String: Any]
    XCTAssertEqual(query[kSecReturnAttributes as String] as? Bool, true)
    for key in [kSecReturnData, kSecReturnRef, kSecReturnPersistentRef, kSecUseAuthenticationUI] {
      XCTAssertNil(query[key as String])
    }
    XCTAssertEqual(query[kSecMatchLimit as String] as? String, kSecMatchLimitOne as String)
    XCTAssertEqual(query[kSecAttrSynchronizable as String] as? Bool, false)
    let context = query[kSecUseAuthenticationContext as String] as! LAContext
    XCTAssertEqual(context.interactionNotAllowed, !permitsAuthentication)
    let invalidatedAuthentication = permitsAuthentication && context.localizedReason.isEmpty
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    contexts.append(context)
    let selected = NetworkVaultKeychain.key(.bound(.selected))
    let requested = "\(query[kSecAttrService as String] as! String)|\(query[kSecAttrAccount as String] as! String)"
    let represented: String? = (result as? [String: Any]).flatMap {
      guard let service = $0[kSecAttrService as String] as? String,
            let account = $0[kSecAttrAccount as String] as? String else { return nil }
      return "\(service)|\(account)"
    }
    let known = Set(IOSVaultIdentity.known.map(NetworkVaultKeychain.key))
    let item = represented.flatMap { known.contains($0) ? $0 : nil } ?? selected
    guard let identity = IOSVaultIdentity.known.first(where: { NetworkVaultKeychain.key($0) == requested }) else {
      XCTFail("Inventory requested an unknown identity")
      return (errSecParam, nil)
    }
    let returnedStatus: OSStatus = requested != item
      ? errSecItemNotFound
      : (invalidatedAuthentication ? errSecUserCanceled : status)
    copyTrace.append(CopyTrace(
      identity: identity,
      status: returnedStatus,
      returnsAttributes: query[kSecReturnAttributes as String] as? Bool == true,
      hasReturnData: query[kSecReturnData as String] != nil,
      hasReturnReference: query[kSecReturnRef as String] != nil,
      hasReturnPersistentReference: query[kSecReturnPersistentRef as String] != nil,
      hasAuthenticationUI: query[kSecUseAuthenticationUI as String] != nil,
      interactionNotAllowed: context.interactionNotAllowed,
      context: ObjectIdentifier(context)))
    guard requested == item else { return (returnedStatus, nil) }
    if invalidatedAuthentication { return (returnedStatus, nil) }
    if permitsAuthentication { XCTAssertFalse(context.localizedReason.isEmpty) }
    let hook = onCopy
    onCopy = nil
    hook?()
    guard status == errSecSuccess else { return (status, nil) }
    return (status, result)
  }
}

private func protectedInventoryAttributes() -> CFDictionary {
  let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)!
  return [
    kSecAttrService as String: IOSVaultIdentity.bound(.selected).service,
    kSecAttrAccount as String: IOSVaultIdentity.bound(.selected).account,
    kSecAttrSynchronizable as String: false,
    kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
    kSecAttrAccessControl as String: access,
    kSecAttrGeneric as String: IOSVaultQueries.policyMarker,
  ] as CFDictionary
}

private final class RemovalKeychain: IOSVaultKeychain {
  var present = true
  var deleteStatus: OSStatus = errSecSuccess
  var deleteNoop = false
  var observationStatuses: [OSStatus] = []
  var observationResult: CFTypeRef?
  var events: [String] = []
  private(set) var metadataQueries: [IOSVaultIdentity] = []
  var contexts: [LAContext] = []
  var onDelete: (() throws -> Void)?
  let neighbor = Data("public-neighbor-fixture".utf8)
  private let presentIdentity = IOSVaultIdentity.bound(.selected)
  private var deletionAttempted = false

  func add(_ query: CFDictionary) -> OSStatus { XCTFail("Removal cannot create custody"); return errSecParam }
  private func check(_ query: CFDictionary, observing: Bool) -> IOSVaultIdentity {
    let values = query as! [String: Any]
    let identity = IOSVaultIdentity.known.first {
      values[kSecAttrService as String] as? String == $0.service &&
        values[kSecAttrAccount as String] as? String == $0.account
    }!
    var keys = Set(IOSVaultQueries.identity(identity).keys).union([kSecUseAuthenticationContext as String])
    if observing { keys.formUnion([kSecMatchLimit as String, kSecReturnAttributes as String]) }
    XCTAssertEqual(Set(values.keys), keys)
    for (key, value) in IOSVaultQueries.identity(identity) { XCTAssertEqual(values[key] as? NSObject, value as? NSObject) }
    for key in [kSecReturnData, kSecReturnRef, kSecReturnPersistentRef, kSecValueData, kSecUseAuthenticationUI] {
      XCTAssertNil(values[key as String])
    }
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    XCTAssertTrue(context.interactionNotAllowed)
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    XCTAssertFalse(contexts.contains { $0 === context })
    contexts.append(context)
    return identity
  }
  func delete(_ query: CFDictionary) -> OSStatus {
    let identity = check(query, observing: false)
    guard identity == presentIdentity, present else { return errSecItemNotFound }
    deletionAttempted = true
    events.append("key-delete")
    if deleteStatus == errSecSuccess && !deleteNoop { present = false }
    do { try onDelete?() } catch { XCTFail("Removal fixture failed: \(error)") }
    return deleteStatus
  }
  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let identity = check(query, observing: true)
    metadataQueries.append(identity)
    guard identity == presentIdentity else { return (errSecItemNotFound, nil) }
    guard deletionAttempted else {
      return present ? (errSecSuccess, [:] as CFDictionary) : (errSecItemNotFound, nil)
    }
    events.append("key-absence")
    if !observationStatuses.isEmpty { return (observationStatuses.removeFirst(), observationResult) }
    return present ? (errSecSuccess, [:] as CFDictionary) : (errSecItemNotFound, nil)
  }
}

private final class FaultVaultSessions: IOSVaultNativeSessions {
  var abortStatus: UInt32?
  var resetSucceeds = true
  var resets = 0
  var cancelStatus: UInt32?
  var cancellations = 0
  var beginStatus: UInt32?
  var beginHasToken = false
  var begins = 0
  var phraseBeginOverride: (() -> SealPhraseBeginResult)?
  var phraseWriteOverride: ((UnsafeMutableBufferPointer<UInt8>) -> UInt32)?
  var beforePhraseWrite: (() -> Void)?
  var afterPhraseWrite: (() -> Void)?
  var onCancel: (() -> Void)?
  var phraseBegins = 0
  var phraseWrites = 0
  var reviewProfiles: [IOSVaultReviewProfile] = []
  var reviewScanOverride: ((IOSVaultReviewProfile) -> SealVaultScanResult)?
  var renderedResponses: [Data] = []
  var renderedLeases: [Data] = []
  var beforeRender: (() -> Void)?
  var afterRender: (() -> Void)?
  var renderFailure: UInt32?
  var abortAfterRender = false
  var finishOverride: (() -> SealNativeFinishResult)?
  var renderOverride: (() -> SealNativeDisplayResult)?
  var pairingExports = 0
  var pairingRenders = 0
  var exportedProtectedRecords: [Data] = []
  var renderedPairings: [Data] = []
  var beforePairingRender: (() -> Void)?
  var afterPairingRender: (() -> Void)?
  var pairingExportOverride: (() -> SealNativeFinishResult)?
  var pairingRenderOverride: (() -> SealNativeDisplayResult)?
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    finishOverride?() ?? seal_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    renderedResponses.append(Data(buffer: response))
    renderedLeases.append(withUnsafeBytes(of: lease.bytes) { Data($0) })
    beforeRender?()
    if let renderOverride { return renderOverride() }
    let result = seal_native_render_response(lease, response.baseAddress, response.count)
    if abortAfterRender { _ = seal_native_abort(lease, 1) }
    afterRender?()
    if let renderFailure {
      seal_mobile_free(result.display)
      return SealNativeDisplayResult(status: renderFailure, display: SealMobileBuffer(data: nil, len: 0))
    }
    return result
  }
  func exportPairingContext(_ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    pairingExports += 1
    exportedProtectedRecords.append(Data(buffer: protected))
    return pairingExportOverride?()
      ?? seal_vault_export_pairing_context(protected.baseAddress, protected.count)
  }
  func renderPairingContext(_ pairing: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    pairingRenders += 1
    renderedPairings.append(Data(buffer: pairing))
    beforePairingRender?()
    let result = pairingRenderOverride?()
      ?? seal_vault_render_pairing_context(pairing.baseAddress, pairing.count)
    afterPairingRender?()
    return result
  }
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult {
    begins += 1
    if let beginStatus {
      var token = SealNativeToken()
      if beginHasToken { withUnsafeMutableBytes(of: &token.bytes) { $0[0] = 1 } }
      return SealNativeLeaseResult(status: beginStatus, lease: token)
    }
    return seal_native_begin(binding)
  }
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult {
    begins += 1
    return seal_native_begin_independent_batch(binding)
  }
  func beginPhrase() -> SealPhraseBeginResult { phraseBegins += 1; return phraseBeginOverride?() ?? seal_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile, _ protected: UnsafeBufferPointer<UInt8>) -> SealVaultScanResult {
    reviewProfiles.append(profile)
    if let reviewScanOverride { return reviewScanOverride(profile) }
    switch profile {
    case .ordinary: return seal_vault_begin_review_scan(protected.baseAddress, protected.count)
    case .multipleRecipientV1:
      return seal_vault_begin_multiple_recipient_review_scan(protected.baseAddress, protected.count)
    case .independentTransactionBatchV1:
      return seal_vault_begin_independent_batch_review_scan(protected.baseAddress, protected.count)
    }
  }
  func revealPhrase(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    phraseWrites += 1
    beforePhraseWrite?()
    let status = phraseWriteOverride?(output) ?? seal_vault_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
    afterPhraseWrite?()
    return status
  }
  func abortDraft(_ token: SealNativeToken) -> UInt32 { abortStatus ?? seal_vault_abort(token) }
  func abortSigning(_ lease: SealNativeToken) -> UInt32 { abortStatus ?? seal_native_abort(lease, 1) }
  func cancelHandle(_ handle: SealNativeToken) -> UInt32 {
    cancellations += 1
    onCancel?()
    return cancelStatus ?? seal_native_cancel_handle(handle)
  }
  func reset() -> Bool { resets += 1; return resetSucceeds && IOSNativeOwner.reset() }
}

private final class VaultTestClock {
  private let lock = NSLock()
  private var value: TimeInterval = 100
  func now() -> TimeInterval { lock.lock(); defer { lock.unlock() }; return value }
  func set(_ value: TimeInterval) { lock.lock(); self.value = value; lock.unlock() }
}

/// Exercises the real native MethodChannel codec and handler without an engine,
/// an AV camera, an OS authentication prompt or user wallet data.
private final class NativeBridgeTestMessenger: NSObject, FlutterBinaryMessenger {
  private var handlers: [String: FlutterBinaryMessageHandler] = [:]
  private var connections: [Int64: String] = [:]
  private var nextConnection: Int64 = 1
  var outbound: ((FlutterMethodCall) -> Void)?
  func send(onChannel channel: String, message: Data?) { send(onChannel: channel, message: message, binaryReply: nil) }
  func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
    if let message { outbound?(FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(message)) }
    callback?(FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(nil))
  }
  func setMessageHandlerOnChannel(_ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    handlers[channel] = handler
    let connection = nextConnection
    nextConnection += 1
    connections[connection] = channel
    return connection
  }
  func cleanUpConnection(_ connection: Int64) {
    if let channel = connections.removeValue(forKey: connection) { handlers[channel] = nil }
  }
  func call(_ method: String, arguments: Any?, completion: @escaping (Any?) -> Void) {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    let payload = codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))
    guard let handler = handlers[NativeBridge.channelName] else { XCTFail("Native channel was not configured"); return }
    handler(payload) { reply in
      if let reply { completion(codec.decodeEnvelope(reply)) } else { completion(nil) }
    }
  }
}

private final class RetirementTestPresenter: UIViewController {
  var appeared: (() -> Void)?
  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    let callback = appeared; appeared = nil; callback?()
  }
}

final class VaultTests: XCTestCase {
  func testNativeRetirementPresentationDoesNotCancelDuringInitialAttachment() {
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!, controller: IOSRetirementViewController!
    var cancelled = false
    let presenterReady = expectation(description: "native presenter attached before modal")
    let appeared = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
      var current = false
      self.onMain { current = controller?.presentationIsCurrent == true }
      return current
    }, object: nil)
    let dismissed = expectation(description: "native public intent actually dismissed")
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      let source = RetirementTestPresenter(); source.appeared = { presenterReady.fulfill() }; presenter = source
      window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
    }
    wait(for: [presenterReady], timeout: 8)
    onMain {
      controller = IOSRetirementViewController()
      do { try controller.present(from: presenter, confirm: { XCTFail("Unconfirmed intent") }, cancel: { cancelled = true }) }
      catch { XCTFail("Native presentation failed: \(error)") }
    }
    wait(for: [appeared], timeout: 8)
    onMain {
      XCTAssertFalse(cancelled, "Initial attachment cancelled despite current=\(controller.presentationIsCurrent), window=\(controller.view.window != nil), active=\(UIApplication.shared.applicationState == .active)")
      XCTAssertTrue(controller.presentationIsCurrent)
      controller.dismissVerified { result in XCTAssertNil(result.failure); XCTAssertNil(presenter.presentedViewController); dismissed.fulfill() }
    }
    wait(for: [dismissed], timeout: 8)
    onMain { window.isHidden = true; window.rootViewController = nil; previous?.makeKey() }
  }

  func testRetirementChannelRejectsExpandedIntentAndReplaysExactTerminalAcrossBridges() {
    let registry = IOSVaultRetirementRegistry(), gate = IOSVaultStorageGate()
    let expected = SyntheticVaultExpectations(present: true), id = String(repeating: "a", count: 64)
    let closed = expectation(description: "native cancelled receipt cached")
    onMain {
      registry.launch(id: id, create: {
        IOSVaultRetirementFlow(id: id, gate: gate, foreground: { true }, presentationCurrent: { true },
          prepare: { _ in try expected.prepareRemoval() }, perform: { _, _ in XCTFail("Cancellation cannot delete") },
          present: { _, cancel in cancel() }, disable: {}, dismiss: { $0(.success(())) })
      }) { result in XCTAssertEqual(try? result.get(), .cancelled); closed.fulfill() }
    }
    wait(for: [closed], timeout: 8)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: expected)
    let bridge = NativeBridge(testVault: coordinator, admission: IOSRustAdmission(), testRetirements: registry)
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }) }
    for method in ["launchVaultRetirement", "cancelVaultRetirement"] {
      let reply = bridgeCall(messenger, method, ["version": 1, "id": id]) as? [String: Any]
      XCTAssertEqual(Set(reply?.keys.map { $0 } ?? []), ["version", "id", "status"])
      XCTAssertEqual(reply?["id"] as? String, id); XCTAssertEqual(reply?["status"] as? String, "cancelled")
      for invalid in [["version": true, "id": id], ["version": 1.0, "id": id],
                      ["version": 1, "id": id, "approved": true], ["version": 1, "id": "bad"]] as [[String: Any]] {
        XCTAssertEqual((bridgeCall(messenger, method, invalid) as? FlutterError)?.code, "invalid_argument")
      }
    }
    let stale = bridgeCall(messenger, "cancelVaultRetirement", ["version": 1, "id": String(repeating: "b", count: 64)]) as? [String: Any]
    XCTAssertEqual(stale?["status"] as? String, "absent")
    XCTAssertTrue(expected.present); XCTAssertFalse(gate.hasCleanupFault)
  }

  func testRetirementChannelRefusesLiveGenericRootWithoutClearingIt() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    let opened = genericValue(genericCall(messenger, ["op": "open", "account": fixture("account-export", "cbor").hex,
      "request": fixture("request", "cbor").hex]))
    let handle = try XCTUnwrap(opened?["handle"] as? String)
    XCTAssertEqual((bridgeCall(messenger, "launchVaultRetirement", ["version": 1, "id": String(repeating: "c", count: 64)]) as? FlutterError)?.code, "vault_busy")
    XCTAssertEqual(genericValue(genericCall(messenger, ["op": "review", "handle": handle]))?["ok"] as? Bool, true)
    _ = genericCall(messenger, ["op": "cancel", "handle": handle])
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testRetirementFlowUsesOriginalPreparedIdentityBeforeKeychainMutation() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: SyntheticVaultFileProtection())
    try marker.commitNew()
    let keychain = RemovalKeychain(), gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker, storageGate: gate, sessions: sessions)
    let finished = expectation(description: "replacement refused before Keychain")
    var flow: IOSVaultRetirementFlow!
    onMain {
      flow = IOSVaultRetirementFlow(id: "replacement", gate: gate, foreground: { true }, presentationCurrent: { true },
        prepare: coordinator.prepareRetirement, perform: coordinator.performRetirement,
        present: { confirm, _ in
          try FileManager.default.moveItem(at: marker.directory.appendingPathComponent("vault.expected"), to: root.appendingPathComponent("retained"))
          try marker.commitNew(); confirm()
        }, disable: {}, dismiss: { $0(.success(())) })
      flow.start { XCTAssertEqual($0.failure, .storage); finished.fulfill() }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertTrue(keychain.events.isEmpty); XCTAssertTrue(try marker.read()); XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 1)
  }

  func testRetirementFlowRetainsRealPreparedAfterFirstCloseFailure() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: SyntheticVaultFileProtection())
    try marker.commitNew()
    var closes = 0
    marker.testBeforeRemoval = { step in if step == "close" { closes += 1; throw IOSVaultFailure.storage } }
    let gate = IOSVaultStorageGate(), registry = IOSVaultRetirementRegistry(), keychain = RemovalKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker, storageGate: gate)
    weak var held: IOSPreparedVaultExpectationRemoval?
    let finished = expectation(description: "first close uncertainty preserved")
    onMain {
      registry.launch(id: "uncertain", create: {
        IOSVaultRetirementFlow(id: "uncertain", gate: gate, foreground: { true }, presentationCurrent: { true },
          prepare: { removal in let prepared = try coordinator.prepareRetirement(removal); held = prepared; return prepared },
          perform: coordinator.performRetirement, present: { confirm, _ in confirm() }, disable: {}, dismiss: { $0(.success(())) })
      }) { XCTAssertEqual($0.failure, .storage); XCTAssertNotNil(held); finished.fulfill() }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(closes, 1); XCTAssertNotNil(held); XCTAssertTrue(gate.hasCleanupFault)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
    XCTAssertFalse(try marker.read())
    onMain { registry.cancel(id: "uncertain") { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(closes, 1); XCTAssertNotNil(held)
  }

  func testCommittedRetirementRealWorkerDrainsAcrossBackgroundBeforeDismissalAndReply() {
    let keychain = RemovalKeychain(), expected = SyntheticVaultExpectations(present: true), sessions = FaultVaultSessions()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: expected, storageGate: gate, sessions: sessions)
    let entered = expectation(description: "actual irreversible worker entered"), ready = expectation(description: "worker drained before dismissal")
    let finished = expectation(description: "original launch replied"), joined = expectation(description: "exact cancel joined commit")
    let release = DispatchSemaphore(value: 0)
    keychain.onDelete = { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) }
    var active = true, flow: IOSVaultRetirementFlow!
    var dismiss: ((Result<Void, IOSVaultFailure>) -> Void)?
    onMain {
      coordinator.didBecomeActive()
      flow = IOSVaultRetirementFlow(id: "committed", gate: gate, foreground: { active }, presentationCurrent: { true },
        prepare: coordinator.prepareRetirement, perform: coordinator.performRetirement,
        present: { confirm, _ in confirm() }, disable: {}, dismiss: { dismiss = $0; ready.fulfill() })
      flow.start { result in
        XCTAssertEqual(try? result.get(), .removed); self.expectRemovalBlocked(gate, by: .busy); finished.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    onMain {
      active = false; coordinator.didEnterBackground()
      flow.cancel { result in XCTAssertEqual(try? result.get(), .removed); self.expectRemovalBlocked(gate, by: .busy); joined.fulfill() }
      self.expectRemovalBlocked(gate, by: .busy); XCTAssertNil(dismiss)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertEqual(sessions.resets, 1)
    }
    release.signal(); wait(for: [ready], timeout: 8)
    onMain {
      self.expectRemovalBlocked(gate, by: .busy); XCTAssertFalse(expected.present)
      let completion = dismiss; dismiss = nil; completion?(.success(()))
    }
    wait(for: [finished, joined], timeout: 8)
    XCTAssertFalse(gate.hasCleanupFault); XCTAssertEqual(sessions.resets, 1)
    let replacement = try! gate.reserveOwner(); replacement.close()
  }

  private func genericCall(_ messenger: NativeBridgeTestMessenger, _ command: [String: Any]) -> Any? {
    bridgeCall(messenger, "nativeCall", FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: command)))
  }
  private func genericValue(_ reply: Any?) -> [String: Any]? {
    guard let typed = reply as? FlutterStandardTypedData else { return nil }
    return try? JSONSerialization.jsonObject(with: typed.data) as? [String: Any]
  }

  func testGenericBridgeKeepsOpenRootThroughWrongHandleUntilExactCancel() throws {
    let admission = IOSRustAdmission(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, sessions: sessions)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    let opened = genericValue(genericCall(messenger, ["op": "open", "account": fixture("account-export", "cbor").hex,
      "request": fixture("request", "cbor").hex]))
    let handle = try XCTUnwrap(opened?["handle"] as? String)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    onMain { coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) } }
    let rejected = genericValue(genericCall(messenger, ["op": "cancel", "handle": String(repeating: "0", count: 64)]))
    XCTAssertEqual(rejected?["ok"] as? Bool, false)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    XCTAssertEqual(genericValue(genericCall(messenger, ["op": "review", "handle": handle]))?["handle"] as? String, handle)
    XCTAssertEqual(genericValue(genericCall(messenger, ["op": "cancel", "handle": handle]))?["ok"] as? Bool, true)
    XCTAssertEqual(sessions.resets, 0)
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  func testGenericScanFrameErrorVerifiesResetAndDropsConsumedSession() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    let started = genericValue(genericCall(messenger, ["op": "scanbegin", "account": fixture("account-export", "cbor").hex]))
    let handle = try XCTUnwrap(started?["handle"] as? String)
    expectRemovalBlocked(gate, by: .busy)
    let invalid = genericValue(genericCall(messenger, ["op": "scanframe", "handle": handle, "fragment": "invalid-fragment"]))
    XCTAssertEqual(invalid?["ok"] as? Bool, false)
    onMain { XCTAssertNil(bridge.reserveCamera(viewId: 32, handle: handle)) }
    let removal = try gate.reserveRemoval(); removal.close()
    XCTAssertEqual(seal_vault_create().status, 0)
    _ = nativeJSON(["op": "reset"])
  }

  func testGenericExpiredReviewAndCancelReplyRequireVerifiedResetBeforeRelease() throws {
    for operation in ["review", "cancel"] {
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate)
      var calls = 0, resets = 0
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testGenericResult: { actual in
          calls += 1
          if calls == 2 { return Data(#"{"ok":false,"error":"session_expired"}"#.utf8) }
          return actual
        }, testGenericReset: { resets += 1; return IOSNativeOwner.reset() })
      let messenger = NativeBridgeTestMessenger()
      onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
      let opened = genericValue(genericCall(messenger, ["op": "open", "account": fixture("account-export", "cbor").hex,
        "request": fixture("request", "cbor").hex]))
      let handle = try XCTUnwrap(opened?["handle"] as? String)
      let expired = genericValue(genericCall(messenger, ["op": operation, "handle": handle]))
      XCTAssertEqual(expired?["error"] as? String, "session_expired")
      XCTAssertEqual(resets, 1)
      let removal = try gate.reserveRemoval(); removal.close()
      XCTAssertEqual(seal_vault_create().status, 0)
      _ = nativeJSON(["op": "reset"])
    }
  }

  func testPrivateHiddenAckWaitersRetainExclusionUntilReplyReturns() throws {
    for purpose in ["Review", "Address"] {
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate)
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testPresentationSafe: { true }, testCameraAuthorized: { true })
      let messenger = NativeBridgeTestMessenger()
      onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
      create(coordinator)
      let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
      XCTAssertNotNil((bridgeCall(messenger, "startVault\(purpose)Scan", arguments) as? [String: Any])?["handle"])
      _ = bridgeCall(messenger, "cancelVault\(purpose)Scan", arguments)
      let replied = expectation(description: "\(purpose) hidden ACK reply")
      onMain { messenger.call("acknowledgeVault\(purpose)ScanHidden", arguments: arguments) { reply in
        XCTAssertEqual((reply as? [String: Any])?["status"] as? String, "closed")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      } }
      wait(for: [replied], timeout: 8)
      let removal = try gate.reserveRemoval(); removal.close()
    }
  }

  func testGenericBridgeRejectsQueuedResetUntilOpenReplyFinalizes() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "queued open admitted"), replied = expectation(description: "open finalized")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) })
    let messenger = NativeBridgeTestMessenger()
    var handle: String?
    let input = FlutterStandardTypedData(bytes: try JSONSerialization.data(withJSONObject: ["op": "open",
      "account": fixture("account-export", "cbor").hex, "request": fixture("request", "cbor").hex]))
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("nativeCall", arguments: input) { reply in
        handle = self.genericValue(reply)?["handle"] as? String
        self.expectRemovalBlocked(gate, by: .busy)
        replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    XCTAssertEqual((genericCall(messenger, ["op": "reset"]) as? FlutterError)?.code, "session_pending")
    expectRemovalBlocked(gate, by: .busy)
    release.signal()
    wait(for: [replied], timeout: 8)
    XCTAssertNotNil(handle)
    // The barrier belongs only to this first call. Lifecycle reset does not
    // dispatch another test-hooked generic call.
    onMain { bridge.resetSensitiveState() }
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testGenericBridgeInterruptedQueuedWorkCannotReopenBeforeDrain() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "queued native work"), replied = expectation(description: "stale work drained")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testBeforeGenericDispatch: { entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success) })
    let messenger = NativeBridgeTestMessenger()
    let input = FlutterStandardTypedData(bytes: try JSONSerialization.data(withJSONObject: ["op": "open",
      "account": fixture("account-export", "cbor").hex, "request": fixture("request", "cbor").hex]))
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("nativeCall", arguments: input) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "app_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    onMain { bridge.resetSensitiveState(); bridge.didBecomeActive() }
    expectRemovalBlocked(gate, by: .busy)
    release.signal(); wait(for: [replied], timeout: 8)
    let removal = try gate.reserveRemoval(); removal.close()
    XCTAssertEqual(seal_vault_create().status, 0)
    _ = nativeJSON(["op": "reset"])
  }

  func testGenericBridgeMalformedMutatingReplyResetsOrPoisonsSharedGate() throws {
    for verified in [false, true] {
      let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
        admission: admission, storageGate: gate)
      let bridge = NativeBridge(testVault: coordinator, admission: admission,
        testGenericResult: { _ in nil }, testGenericReset: { verified && IOSNativeOwner.reset() })
      let messenger = NativeBridgeTestMessenger()
      onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
      let reply = genericCall(messenger, ["op": "open", "account": fixture("account-export", "cbor").hex,
        "request": fixture("request", "cbor").hex])
      XCTAssertEqual((reply as? FlutterError)?.code, "native_failure")
      XCTAssertEqual(gate.hasCleanupFault, !verified)
      if verified { let removal = try gate.reserveRemoval(); removal.close() }
      else {
        onMain { coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) } }
        expectRemovalBlocked(gate, by: .storage)
      }
      XCTAssertTrue(keychain.contexts.isEmpty)
      _ = nativeJSON(["op": "reset"])
    }
  }

  func testMetadataObservationHoldsExclusionThroughReplyAndDropsStaleResult() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate, sessions: sessions)
    let entered = expectation(description: "metadata inspection admitted"), replied = expectation(description: "metadata stale reply")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("vaultInventory", arguments: nil) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "vault_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    onMain { bridge.resetSensitiveState(); bridge.didBecomeActive() }
    XCTAssertEqual(sessions.resets, 0)
    release.signal(); wait(for: [replied], timeout: 8)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testRecoveryPreflightRetainsRootThroughRefusedPresentationReply() throws {
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      admission: admission, storageGate: gate)
    let entered = expectation(description: "recovery preflight admitted"), replied = expectation(description: "no presenter reply")
    let release = DispatchSemaphore(value: 0)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testInventory: {
      entered.fulfill(); XCTAssertEqual(release.wait(timeout: .now() + 8), .success); return .empty
    })
    let messenger = NativeBridgeTestMessenger()
    onMain {
      bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive()
      messenger.call("launchRecovery", arguments: ["version": 1, "mode": "restore", "profile": "ios-keychain-user-presence"]) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "vault_inactive")
        self.expectRemovalBlocked(gate, by: .busy); replied.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    onMain { coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) } }
    release.signal(); wait(for: [replied], timeout: 8)
    XCTAssertTrue(keychain.contexts.isEmpty)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testPrivateReviewAndDetachedCameraUseOutliveHiddenAcknowledgement() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
    let opened = bridgeCall(messenger, "startVaultReviewScan", arguments) as? [String: Any]
    let handle = try XCTUnwrap(opened?["handle"] as? String)
    var use: IOSVaultStorageGate.Use?
    onMain {
      let camera = bridge.reserveCamera(viewId: 14, handle: handle)!
      use = bridge.acquireCameraUse(camera)
    }
    XCTAssertNotNil(use)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "cancelVaultReviewScan", arguments)
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    use?.close()
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  func testPrivateAddressRootExcludesRemovalBeforeReadAndUntilHiddenAck() throws {
    let admission = IOSRustAdmission(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "b", count: 64)]
    XCTAssertNotNil((bridgeCall(messenger, "startVaultAddressScan", arguments) as? [String: Any])?["handle"])
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "cancelVaultAddressScan", arguments)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments)
    XCTAssertTrue(keychain.contexts.isEmpty)
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  func testPrivateAccountRootOutlivesProtectedReadUntilExactHiddenClosure() throws {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let arguments: [String: Any] = ["version": 1, "id": String(repeating: "a", count: 64)]
    XCTAssertNotNil((bridgeCall(messenger, "revealAccount", arguments) as? [String: Any])?["display"])
    XCTAssertFalse(coordinator.isBusy)
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    let stale: [String: Any] = ["version": 1, "id": String(repeating: "b", count: 64)]
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", stale) as? [String: Any])?["status"] as? String, "absent")
    expectRemovalBlocked(coordinator.storageGate, by: .busy)
    _ = bridgeCall(messenger, "cancelAccountReveal", arguments)
    let removal = try coordinator.storageGate.reserveRemoval(); removal.close()
  }

  private func expectRemovalBlocked(_ gate: IOSVaultStorageGate, by expected: IOSVaultFailure,
                                    file: StaticString = #filePath, line: UInt = #line) {
    do {
      let removal = try gate.reserveRemoval()
      removal.close()
      XCTFail("Unexpected removal admission", file: file, line: line)
    } catch { XCTAssertEqual(error as? IOSVaultFailure, expected, file: file, line: line) }
  }

  func testCoordinatorRejectsForeignAndClosedRootsBeforeNativeBegin() throws {
    let gate = IOSVaultStorageGate(), other = IOSVaultStorageGate()
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    sessions.beginStatus = 4
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let foreign = try other.reserveOwner(), stale = try gate.reserveOwner()
    stale.close()
    let current = try gate.reserveOwner()
    onMain {
      coordinator.didBecomeActive()
      for owner in [foreign, stale] {
        coordinator.withStorageOwner(owner) {
          coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
            XCTAssertEqual($0.failure, .cancelled)
          }
        }
      }
      XCTAssertEqual(sessions.begins, 0)
      coordinator.withStorageOwner(current) {
        coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .busy)
        }
      }
      coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .busy)
      }
    }
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertTrue(current.isCurrent)
    XCTAssertFalse(gate.hasCleanupFault)
    foreign.close(); current.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorExclusiveAdmissionPrecedesEveryNativeBeginAndIdleReset() throws {
    for kind in ["root", "observation", "removal"] {
      let gate = IOSVaultStorageGate(), keychain = RemovalKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(present: true),
        storageGate: gate, sessions: sessions)
      let root = kind == "root" ? try gate.reserveOwner() : nil
      let observation = kind == "observation" ? try gate.acquireObservation() : nil
      let removal = kind == "removal" ? try gate.reserveRemoval() : nil
      onMain {
        coordinator.didBecomeActive()
        coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) }
        coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .busy)
        }
        coordinator.revealPhrase(id: String(repeating: "a", count: 64), deadline: IOSMonotonicClock.now() + 120,
          conceal: { _ in XCTFail("Rejected custody cannot conceal another owner") }) { XCTAssertEqual($0.failure, .busy) }
        coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .busy) }
        let accepted = Data(repeating: 0, count: 6).withUnsafeBytes {
          coordinator.createConfirmedDraft(token: SealNativeToken(), answers: $0, deadline: IOSMonotonicClock.now() + 300) {
            XCTAssertEqual($0.failure, .busy)
          }
        }
        XCTAssertFalse(accepted)
        coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) }
        coordinator.didEnterBackground()
      }
      XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.phraseBegins, 0)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertFalse(gate.hasCleanupFault)
      root?.close(); observation?.close(); removal?.close()
      let next = try gate.reserveRemoval(); next.close()
    }
  }

  func testCoordinatorBorrowedRootCancellationWaitsForActualProtectedWorkerDrain() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let root = try gate.reserveOwner()
    let entered = expectation(description: "protected read entered with exact root")
    let terminal = expectation(description: "cancelled protected result")
    let drained = expectation(description: "actual worker drain")
    let release = DispatchSemaphore(value: 0)
    keychain.onCopy = {
      XCTAssertTrue(root.isCurrent)
      XCTAssertTrue(gate.hasForeignOwner(nil))
      entered.fulfill()
      XCTAssertEqual(release.wait(timeout: .now() + 8), .success)
    }
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.exportAccount { result in
          XCTAssertEqual(result.failure, .cancelled); terminal.fulfill()
        }
      }
    }
    wait(for: [entered], timeout: 8)
    onMain {
      coordinator.cancel { result in XCTAssertNil(result.failure); drained.fulfill() }
      root.close()
      XCTAssertTrue(coordinator.isBusy)
      expectRemovalBlocked(gate, by: .busy)
    }
    release.signal()
    wait(for: [terminal, drained], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(gate.hasCleanupFault)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorBorrowedRootOutlivesResponseCleanupAndCannotBeJoinedImplicitly() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let root = try gate.reserveOwner()
    let delivered = expectation(description: "borrowed account display delivered")
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.exportAccount { result in
          XCTAssertNil(result.failure)
          XCTAssertNotNil(try? result.get())
          delivered.fulfill()
        }
      }
    }
    wait(for: [delivered], timeout: 8)
    expectRemovalBlocked(gate, by: .busy)
    awaitCleanup(coordinator)
    XCTAssertTrue(root.isCurrent)
    expectRemovalBlocked(gate, by: .busy)
    onMain { coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) } }
    root.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorUnknownBeginPoisonsSharedGateBeforeAnyOtherCustody() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    sessions.beginStatus = 99
    let first = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
      storageGate: gate, sessions: sessions)
    let second = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain {
      first.didBecomeActive(); second.didBecomeActive()
      first.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .storage)
      }
      second.exportAccount { XCTAssertEqual($0.failure, .storage) }
    }
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertTrue(first.hasCleanupFault); XCTAssertTrue(second.hasCleanupFault)
    expectRemovalBlocked(gate, by: .storage)
  }

  func testCoordinatorAmbiguousBeginBlocksExactRootReentryBeforeFailureCallback() throws {
    for purpose in ["sign", "phrase"] {
      let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
      let firstSessions = FaultVaultSessions(), secondSessions = FaultVaultSessions()
      firstSessions.beginStatus = 99
      firstSessions.phraseBeginOverride = { SealPhraseBeginResult(status: 99, handle: SealNativeToken()) }
      secondSessions.beginStatus = 4
      let first = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
        storageGate: gate, sessions: firstSessions)
      let second = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
        storageGate: gate, sessions: secondSessions)
      let root = try gate.reserveOwner()
      onMain {
        first.didBecomeActive(); second.didBecomeActive()
        func rejected(_ failure: IOSVaultFailure?) {
          XCTAssertEqual(failure, .storage)
          XCTAssertTrue(gate.hasCleanupFault)
          second.withStorageOwner(root) {
            second.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
              XCTAssertEqual($0.failure, .storage)
            }
          }
        }
        first.withStorageOwner(root) {
          if purpose == "sign" {
            first.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) { rejected($0.failure) }
          } else {
            first.revealPhrase(id: String(repeating: "a", count: 64), deadline: IOSMonotonicClock.now() + 120,
              conceal: { _ in XCTFail("Ambiguous begin cannot present words") }) { rejected($0.failure) }
          }
        }
      }
      XCTAssertEqual(secondSessions.begins, 0)
      XCTAssertTrue(keychain.contexts.isEmpty)
      root.close()
    }
  }

  func testCoordinatorClosedRootCannotBeginAuthenticationAfterMarkerInspection() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let marker = SyntheticVaultExpectations()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker, storageGate: gate)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let root = try gate.reserveOwner()
    let finished = expectation(description: "closed root refused authentication")
    marker.onRead = { root.close() }
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.exportAccount { result in
          XCTAssertEqual(result.failure, .cancelled); finished.fulfill()
        }
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertFalse(gate.hasCleanupFault)
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorRemovalRetainsExclusionThroughTerminalReply() throws {
    let gate = IOSVaultStorageGate(), keychain = RemovalKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(present: true), storageGate: gate)
    let finished = expectation(description: "removal terminal reply")
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertNil(result.failure)
        XCTAssertTrue(gate.removalPending)
        coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) }
        coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) }
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    onMain { XCTAssertFalse(gate.removalPending) }
    let root = try gate.reserveOwner(); root.close()
  }

  func testCoordinatorBorrowedRootTransfersScanWithoutAStorageAdmissionGap() throws {
    let gate = IOSVaultStorageGate(), keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let root = try gate.reserveOwner()
    let prepared = expectation(description: "borrowed scan prepared")
    let transferred = expectation(description: "borrowed scan transfer drained")
    var handle: SealNativeToken?
    onMain {
      coordinator.withStorageOwner(root) {
        coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
          XCTAssertNil(result.failure)
          handle = (try? result.get())?.copyHandle()
          prepared.fulfill()
        }
      }
    }
    wait(for: [prepared], timeout: 8)
    let exact = try XCTUnwrap(handle)
    onMain {
      coordinator.transferReviewScan(handle: exact) { result in
        XCTAssertNil(result.failure)
        XCTAssertTrue(root.isCurrent)
        self.expectRemovalBlocked(gate, by: .busy)
        transferred.fulfill()
      }
    }
    wait(for: [transferred], timeout: 8)
    XCTAssertEqual(seal_native_status(exact), 6)
    XCTAssertEqual(seal_native_cancel_handle(exact), 0)
    root.close()
    let removal = try gate.reserveRemoval(); removal.close()
  }

  func testCoordinatorSelectsOnlyTheExplicitMultipleRecipientNativeProfile() {
    let sessions = FaultVaultSessions()
    sessions.cancelStatus = 0
    sessions.reviewScanOverride = { _ in
      var result = SealVaultScanResult(); result.status = 0
      withUnsafeMutableBytes(of: &result.handle.bytes) { $0[0] = 1 }
      return result
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let finished = expectation(description: "multiple recipient scan prepared")
    var scanOwner: IOSVaultScanHandleOwner?
    onMain {
      coordinator.beginMultipleRecipientReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
        XCTAssertNil(result.failure)
        scanOwner = try? result.get()
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(sessions.reviewProfiles.count, 1)
    guard case .multipleRecipientV1? = sessions.reviewProfiles.last else {
      return XCTFail("wrong native review profile")
    }
    XCTAssertNotNil(scanOwner?.copyHandle())
    onMain { coordinator.didEnterBackground() }
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.cancellations, 1)
  }

  func testCoordinatorSelectsOnlyTheExplicitIndependentBatchNativeProfile() {
    let sessions = FaultVaultSessions()
    sessions.cancelStatus = 0
    sessions.reviewScanOverride = { _ in
      var result = SealVaultScanResult(); result.status = 0
      withUnsafeMutableBytes(of: &result.handle.bytes) { $0[0] = 2 }
      return result
    }
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(),
      sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let finished = expectation(description: "independent batch scan prepared")
    var scanOwner: IOSVaultScanHandleOwner?
    onMain {
      coordinator.beginIndependentBatchReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
        XCTAssertNil(result.failure)
        scanOwner = try? result.get()
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(sessions.reviewProfiles.count, 1)
    guard case .independentTransactionBatchV1? = sessions.reviewProfiles.last else {
      return XCTFail("wrong native review profile")
    }
    XCTAssertNotNil(scanOwner?.copyHandle())
    onMain { coordinator.didEnterBackground() }
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.cancellations, 1)
  }

  func testSelectedNetworkEnforcesTheRealExpandedReviewProfilePolicy() {
    let record = IOSVaultNetwork.selected == .mainnet
      ? NetworkAdoptionFixture.adoptedRecord : NetworkAdoptionFixture.legacyRecord
    record.withUnsafeBytes { bytes in
      let protected = bytes.bindMemory(to: UInt8.self)
      let multiple = seal_vault_begin_multiple_recipient_review_scan(protected.baseAddress, protected.count)
      if IOSVaultNetwork.selected == .mainnet {
        // Mainnet rejects the unsupported profile before deriving the account.
        XCTAssertEqual(multiple.status, 1)
        XCTAssertTrue(withUnsafeBytes(of: multiple.handle.bytes) { $0.allSatisfy { $0 == 0 } })
      } else {
        XCTAssertEqual(multiple.status, 0)
        XCTAssertTrue(withUnsafeBytes(of: multiple.handle.bytes) { $0.contains { $0 != 0 } })
        XCTAssertEqual(seal_native_cancel_handle(multiple.handle), 0)
      }
      let batch = seal_vault_begin_independent_batch_review_scan(protected.baseAddress, protected.count)
      if IOSVaultNetwork.selected == .mainnet {
        // Mainnet rejects the unsupported profile before deriving the account.
        XCTAssertEqual(batch.status, 1)
        XCTAssertTrue(withUnsafeBytes(of: batch.handle.bytes) { $0.allSatisfy { $0 == 0 } })
      } else {
        XCTAssertEqual(batch.status, 0)
        XCTAssertTrue(withUnsafeBytes(of: batch.handle.bytes) { $0.contains { $0 != 0 } })
        XCTAssertEqual(seal_native_cancel_handle(batch.handle), 0)
      }
    }
  }

  func testRemovalUsesExactNoninteractiveIdentityAndVerifiesCustodyBeforeMarker() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    marker.onRemoval = { keychain.events.append("marker-delete"); XCTAssertFalse(keychain.present) }
    XCTAssertNil(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "marker-delete", "key-absence"])
    XCTAssertEqual(keychain.contexts.count, 11)
    XCTAssertEqual(keychain.metadataQueries,
                   IOSVaultIdentity.known + [.bound(.selected)] + IOSVaultIdentity.known + IOSVaultIdentity.known)
    XCTAssertFalse(marker.present)
    XCTAssertEqual(keychain.neighbor, Data("public-neighbor-fixture".utf8))
    keychain.events.removeAll()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .missing)
    XCTAssertTrue(keychain.events.isEmpty)
  }

  func testRemovalPreservesExpectationForEveryKeychainDeleteOrAbsenceFailure() {
    for status in [errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable, errSecUserCanceled, errSecDecode, errSecParam] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      keychain.deleteStatus = status
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertEqual(keychain.events, ["key-delete"])
      XCTAssertTrue(marker.present)
    }
    for status in [errSecSuccess, errSecAuthFailed, errSecInteractionNotAllowed, errSecNotAvailable, errSecDecode, errSecParam] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      keychain.observationStatuses = [status]
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertEqual(keychain.events, ["key-delete", "key-absence"])
      XCTAssertTrue(marker.present)
    }
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.observationStatuses = [errSecItemNotFound]
    keychain.observationResult = [:] as CFDictionary
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
    XCTAssertTrue(marker.present)
  }

  func testRemovalRefusesMalformedExpectationAndUnconfirmedDeletionWithoutReadingSecrets() {
    for failure in [IOSVaultFailure.corrupt, .unavailable, .storage] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      marker.readFailure = failure
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(marker.present)
    }
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.deleteNoop = true
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
    XCTAssertTrue(keychain.present)
    XCTAssertTrue(marker.present)
  }

  func testExplicitRemovalCanFinishMissingCustodyButNeverRepairsAnAbsentMarker() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.present = false
    keychain.deleteStatus = errSecItemNotFound
    XCTAssertNil(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure)
    XCTAssertFalse(marker.present)
    let orphan = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: orphan, expectations: marker).failure, .missing)
    XCTAssertTrue(orphan.present)
    XCTAssertTrue(orphan.events.isEmpty)
  }

  func testRemovalCannotReportSuccessAfterMarkerOrFinalAbsenceFailure() {
    for afterUnlink in [false, true] {
      let keychain = RemovalKeychain()
      let marker = SyntheticVaultExpectations(present: true)
      marker.removalFailure = !afterUnlink
      marker.failAfterRemoval = afterUnlink
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
      XCTAssertFalse(keychain.present)
      XCTAssertEqual(marker.present, !afterUnlink)
      XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence"])
    }
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    keychain.observationStatuses = [errSecItemNotFound, errSecItemNotFound, errSecNotAvailable]
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, expectations: marker).failure, .storage)
    XCTAssertFalse(marker.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
  }

  func testFileRemovalDeletesOnlyTheValidFixedMarkerAndNeverCreatesStorage() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    XCTAssertThrowsError(try marker.removeVerified())
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    try marker.commitNew()
    let neighbor = directory.appendingPathComponent("neighbor")
    try Data("neighbor-fixture".utf8).write(to: neighbor)
    try marker.removeVerified()
    XCTAssertFalse(try marker.read())
    XCTAssertEqual(try Data(contentsOf: neighbor), Data("neighbor-fixture".utf8))
    XCTAssertThrowsError(try marker.removeVerified())
  }

  func testFileRemovalFailureCutsNeverClaimSuccessAndPreserveNeighbors() throws {
    for stage in ["open", "unlink", "sync", "absence", "directory", "close"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let neighbor = marker.directory.appendingPathComponent("neighbor")
      try Data("neighbor-fixture".utf8).write(to: neighbor)
      var reached = false
      marker.testBeforeRemoval = { step in
        if step == stage { reached = true; throw IOSVaultFailure.storage }
      }
      XCTAssertThrowsError(try marker.removeVerified())
      XCTAssertTrue(reached)
      XCTAssertEqual(try marker.read(), ["open", "unlink"].contains(stage))
      XCTAssertEqual(try Data(contentsOf: neighbor), Data("neighbor-fixture".utf8))
    }
  }

  func testPreparedFileRemovalHoldsReadOnlyIdentityUntilExplicitClose() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let path = marker.directory.appendingPathComponent("vault.expected")
    let before = try Data(contentsOf: path)
    let prepared = try marker.prepareRemoval()
    try prepared.requireCurrent()
    try prepared.close(); try prepared.close()
    XCTAssertEqual(try Data(contentsOf: path), before)
    XCTAssertTrue(try marker.read())
    let keychain = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertTrue(keychain.events.isEmpty)
    XCTAssertTrue(keychain.present)
  }

  func testPreparedFileRemovalRefusesReplacementBeforeAnyKeychainMutation() throws {
    for directorySwap in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let prepared = try marker.prepareRemoval()
      let original = directorySwap ? marker.directory : marker.directory.appendingPathComponent("vault.expected")
      let retained = root.appendingPathComponent("retained")
      try FileManager.default.moveItem(at: original, to: retained)
      try marker.commitNew()
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(keychain.present)
      XCTAssertTrue(try marker.read())
      XCTAssertTrue(FileManager.default.fileExists(atPath: retained.path))
    }
  }

  func testPreparedFileRemovalRefusesAlteredMarkerBeforeAnyKeychainMutation() throws {
    for variant in ["bytes", "mode", "hardlink", "protection", "backup"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let prepared = try marker.prepareRemoval()
      let path = marker.directory.appendingPathComponent("vault.expected")
      switch variant {
      case "bytes":
        let descriptor = open(path.path, O_WRONLY | O_NOFOLLOW)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        let bytes = Data(repeating: 0, count: 16)
        let count = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        XCTAssertEqual(count, 16); XCTAssertEqual(Darwin.close(descriptor), 0)
      case "mode": XCTAssertEqual(chmod(path.path, 0o644), 0)
      case "hardlink": XCTAssertEqual(link(path.path, marker.directory.appendingPathComponent("alias").path), 0)
      case "protection": try protection.remove(path)
      default:
        var url = path; var attributes = URLResourceValues(); attributes.isExcludedFromBackup = false
        try url.setResourceValues(attributes)
      }
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(keychain.present)
      XCTAssertTrue(FileManager.default.fileExists(atPath: path.path))
    }
  }

  func testPreparedFileRemovalRechecksIdentityAfterPathBasedAttributeLookup() throws {
    for directorySwap in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let prepared = try marker.prepareRemoval()
      let original = directorySwap ? marker.directory : marker.directory.appendingPathComponent("vault.expected")
      var reached = false
      protection.onVerify = { url in
        guard url == original else { return }
        protection.onVerify = nil; reached = true
        try FileManager.default.moveItem(at: original, to: root.appendingPathComponent("retained"))
        try marker.commitNew()
      }
      let keychain = RemovalKeychain()
      XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
      XCTAssertTrue(reached)
      XCTAssertTrue(keychain.events.isEmpty)
      XCTAssertTrue(try marker.read())
    }
  }

  func testPreparedFileRemovalPreservesReplacementAfterKeychainDeletion() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let prepared = try marker.prepareRemoval()
    let keychain = RemovalKeychain()
    keychain.onDelete = {
      let path = marker.directory.appendingPathComponent("vault.expected")
      try FileManager.default.moveItem(at: path, to: root.appendingPathComponent("retained"))
      try marker.commitNew()
    }
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertFalse(keychain.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence"])
    XCTAssertTrue(try marker.read())
  }

  func testPreparedFileRemovalCannotAcceptDirectoryReplacementAtFinalCheck() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let prepared = try marker.prepareRemoval()
    var reached = false
    marker.testBeforeRemoval = { step in
      guard step == "directory" else { return }
      reached = true
      try FileManager.default.moveItem(at: marker.directory, to: root.appendingPathComponent("retained"))
      try marker.commitNew()
    }
    let keychain = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertTrue(reached)
    XCTAssertFalse(keychain.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence"])
    XCTAssertTrue(try marker.read())
  }

  func testPreparedFileRemovalCloseFailureCannotPublishSuccessOrRetryConsumedDescriptors() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
    try marker.commitNew()
    let prepared = try marker.prepareRemoval()
    var closeAttempts = 0
    marker.testBeforeRemoval = { step in
      if step == "close" { closeAttempts += 1; throw IOSVaultFailure.storage }
    }
    let keychain = RemovalKeychain()
    XCTAssertEqual(IOSVaultRemoval.perform(keychain: keychain, prepared: prepared).failure, .storage)
    XCTAssertEqual(closeAttempts, 1)
    XCTAssertFalse(try marker.read())
    XCTAssertFalse(keychain.present)
    try prepared.close()
    XCTAssertEqual(closeAttempts, 1)
    XCTAssertThrowsError(try prepared.requireAbsent())
  }

  func testFileRemovalRefusesCorruptRelaxedLinkedOrSpecialMarkers() throws {
    for variant in ["corrupt", "mode", "hardlink", "symlink", "fifo", "directory", "protection", "backup"] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: root.appendingPathComponent("vault"), testProtection: protection)
      try marker.commitNew()
      let path = marker.directory.appendingPathComponent("vault.expected")
      let neighbor = marker.directory.appendingPathComponent("neighbor")
      try Data("neighbor-fixture".utf8).write(to: neighbor)
      switch variant {
      case "corrupt": try Data(repeating: 0, count: 16).write(to: path)
      case "mode": XCTAssertEqual(chmod(path.path, 0o644), 0)
      case "hardlink": XCTAssertEqual(link(path.path, marker.directory.appendingPathComponent("alias").path), 0)
      case "symlink": XCTAssertEqual(unlink(path.path), 0); XCTAssertEqual(symlink(neighbor.path, path.path), 0)
      case "fifo": XCTAssertEqual(unlink(path.path), 0); XCTAssertEqual(mkfifo(path.path, 0o600), 0)
      case "directory": XCTAssertEqual(unlink(path.path), 0); XCTAssertEqual(mkdir(path.path, 0o700), 0)
      case "protection": try protection.remove(path)
      default:
        var url = path; var values = URLResourceValues(); values.isExcludedFromBackup = false
        try url.setResourceValues(values)
      }
      XCTAssertThrowsError(try marker.removeVerified())
      var info = stat()
      XCTAssertEqual(lstat(path.path, &info), 0)
      XCTAssertEqual(try Data(contentsOf: neighbor), Data("neighbor-fixture".utf8))
    }
  }

  func testConfirmedRemovalDrainsAcrossBackgroundAndRejectsReentrantUse() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    let entered = expectation(description: "removal entered")
    let finished = expectation(description: "removal finished")
    let cancelled = expectation(description: "cancel joined removal drain")
    let drain = DispatchSemaphore(value: 0)
    marker.onRemoval = { entered.fulfill(); _ = drain.wait(timeout: .now() + 8) }
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertNil(result.failure); XCTAssertFalse(coordinator.isBusy); finished.fulfill()
      }
    }
    wait(for: [entered], timeout: 8)
    onMain {
      XCTAssertTrue(coordinator.isBusy)
      coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .busy) }
      coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) }
      coordinator.didEnterBackground()
      coordinator.cancel { XCTAssertNil($0.failure); cancelled.fulfill() }
      XCTAssertTrue(coordinator.isBusy)
    }
    drain.signal()
    wait(for: [finished, cancelled], timeout: 8)
    XCTAssertFalse(marker.present)
    XCTAssertEqual(keychain.events, ["key-delete", "key-absence", "key-absence", "key-absence"])
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .custodyMissing))
  }

  func testRemovalFailureLatchesCoordinatorClosedEvenIfPublicStorageAppearsEmpty() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations(present: true)
    marker.failAfterRemoval = true
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    let finished = expectation(description: "failed removal drained")
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertEqual(result.failure, .storage); XCTAssertTrue(coordinator.hasCleanupFault); finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertFalse(keychain.present)
    XCTAssertFalse(marker.present)
    let events = keychain.events
    onMain {
      coordinator.didEnterBackground(); coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { XCTAssertEqual($0.failure, .storage) }
      coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) }
    }
    XCTAssertEqual(keychain.events, events)
  }

  func testAcceptedRemovalWithoutExpectationReportsTerminalStorageFailure() {
    let keychain = RemovalKeychain()
    let marker = SyntheticVaultExpectations()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    let finished = expectation(description: "missing expectation removal failed closed")
    onMain {
      coordinator.didBecomeActive()
      coordinator.removeConfirmedVault { result in
        XCTAssertEqual(result.failure, .storage)
        XCTAssertTrue(coordinator.hasCleanupFault)
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertTrue(keychain.events.isEmpty)
    XCTAssertTrue(keychain.present)
  }

  private func receiveCases() -> [[String: Any]] {
    let document = try! JSONSerialization.jsonObject(with: fixture("receive-addresses", "json")) as! [String: Any]
    let cases = document["cases"] as! [[String: Any]]
    XCTAssertEqual(cases.count, 6)
    return cases
  }

  private func addressOwner(_ coordinator: IOSVaultCoordinator, registry: IOSCameraAdmissionRegistry,
                            clock: VaultTestClock, foreground: @escaping () -> Bool = { true },
                            begin: @escaping () -> SealVaultScanResult = seal_address_scan_begin) -> IOSVaultAddressScan {
    IOSVaultAddressScan(coordinator: coordinator, now: clock.now, foreground: foreground,
      cameraOccupied: { registry.hasOwner }, beginNative: begin,
      registerCamera: { registry.beginScan($0, purpose: .receiveAddress) },
      clearCamera: { registry.clearHandle($0)?() }, cancelNative: seal_native_cancel_handle, revoke: { _ in })
  }

  private func acceptAddress(_ owner: IOSVaultAddressScan, registry: IOSCameraAdmissionRegistry,
                             address: String, id: String = "address") -> String {
    var handle = ""
    onMain {
      owner.start(id: id) { handle = try! $0.get() }
      let camera = registry.reserve(viewId: 80, handle: handle)!
      XCTAssertEqual(camera.purpose, .receiveAddress)
      XCTAssertTrue(registry.attach(camera) {})
      XCTAssertFalse(owner.acceptCandidate(handle, text: "zcash:" + address) { XCTFail("A URI cannot complete address capture"); return true })
      XCTAssertTrue(owner.allowsCamera(handle))
      XCTAssertTrue(owner.acceptCandidate(handle, text: address) { registry.complete(camera) })
      XCTAssertFalse(registry.hasOwner)
      owner.verify(id: id) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.cameraStopped(handle))
    }
    return handle
  }

  private func acknowledgeAddress(_ owner: IOSVaultAddressScan, id: String = "address", expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "address cleanup joined by exact hidden ACK")
    onMain { owner.acknowledgeHidden(id: id) { XCTAssertEqual($0.failure, expected); done.fulfill() } }
    wait(for: [done], timeout: 8)
  }

  private func revealPhrase(_ coordinator: IOSVaultCoordinator, deadline: TimeInterval = IOSMonotonicClock.now() + 120,
                            id: String = "phrase", expected: IOSVaultFailure? = nil,
                            conceal: @escaping (IOSVaultFailure) -> Void = { _ in }) -> IOSPhraseWords? {
    let done = expectation(description: "protected native phrase read")
    var words: IOSPhraseWords?
    onMain { coordinator.revealPhrase(id: id, deadline: deadline, conceal: conceal) { result in
      XCTAssertEqual(result.failure, expected); words = try? result.get(); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return words
  }
  private func closePhrase(_ coordinator: IOSVaultCoordinator, id: String = "phrase", expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "exact phrase cleanup and worker drain")
    onMain { coordinator.closePhrase(id: id) { XCTAssertEqual($0.failure, expected); done.fulfill() } }
    wait(for: [done], timeout: 8)
  }

  func testProtectedPhraseReadUsesFreshContextsExactOwnerAndOnlyIndividualIndices() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    for _ in 0..<2 {
      let words = try XCTUnwrap(revealPhrase(coordinator))
      XCTAssertTrue(coordinator.isBusy)
      for position in 0..<24 { XCTAssertEqual(words.wordIndex(at: position), position == 23 ? 102 : 0) }
      XCTAssertNil(words.wordIndex(at: -1)); XCTAssertNil(words.wordIndex(at: 24))
      XCTAssertEqual(seal_phrase_reveal_begin().status, 4)
      XCTAssertEqual(seal_vault_create().status, 4)
      closePhrase(coordinator)
      XCTAssertNil(words.wordIndex(at: 0)); XCTAssertFalse(coordinator.isBusy)
    }
    XCTAssertEqual(keychain.contexts.count, 2)
    XCTAssertFalse(keychain.metadataPolicies.isEmpty)
    XCTAssertTrue(keychain.metadataPolicies.allSatisfy { $0.noninteractive && $0.reuse == 0 })
    XCTAssertFalse(keychain.contexts[0] === keychain.contexts[1])
    XCTAssertEqual(Set(keychain.readPolicies.map(\.context)).count, 2)
    let metadataContexts = Set(keychain.metadataPolicies.map { ObjectIdentifier($0.context) })
    XCTAssertTrue(keychain.readPolicies.allSatisfy {
      !$0.noninteractive && $0.reuse == 0 && $0.reason == "Authenticate to view your recovery words."
        && !metadataContexts.contains($0.context)
    })
    XCTAssertEqual(sessions.phraseBegins, 2); XCTAssertEqual(sessions.phraseWrites, 2)
    XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseDenialRetiresExactOwnerWithoutReadingWordsOrReset() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    keychain.copyFailure = errSecAuthFailed
    XCTAssertNil(revealPhrase(coordinator, expected: .denied))
    XCTAssertFalse(coordinator.isBusy); XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.phraseWrites, 0); XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
    keychain.copyFailure = nil
    XCTAssertNotNil(revealPhrase(coordinator)); closePhrase(coordinator)
  }

  func testPhraseConcealPrecedesErasureAndExactCancellation() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    var words: IOSPhraseWords?, events: [String] = []
    words = try XCTUnwrap(revealPhrase(coordinator, conceal: { _ in
      XCTAssertEqual(words?.wordIndex(at: 23), 102); events.append("conceal")
    }))
    sessions.onCancel = { XCTAssertNil(words?.wordIndex(at: 23)); events.append("cancel") }
    closePhrase(coordinator)
    XCTAssertEqual(events, ["conceal", "cancel"]); XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseExpectedAuthenticationHandoffWaitsForActiveDelivery() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let reading = expectation(description: "fresh key access"), computed = expectation(description: "word derivation done")
    let resume = DispatchSemaphore(value: 0), delivered = expectation(description: "active native delivery")
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    sessions.afterPhraseWrite = { computed.fulfill() }
    var deliveries = 0
    onMain { coordinator.revealPhrase(id: "phrase", deadline: IOSMonotonicClock.now() + 120, conceal: { _ in }) { result in
      XCTAssertNil(result.failure); deliveries += 1; delivered.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain { XCTAssertTrue(coordinator.willResignActive(allowIdleReset: false)) }
    resume.signal(); wait(for: [computed], timeout: 8)
    onMain { XCTAssertEqual(deliveries, 0); coordinator.didBecomeActive() }
    wait(for: [delivered], timeout: 8)
    closePhrase(coordinator)
    XCTAssertEqual(deliveries, 1); XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseBackgroundDuringAuthBlocksReplacementUntilWorkerDrainAndRejectsLateRead() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let reading = expectation(description: "blocked Keychain"), cancelled = expectation(description: "late read rejected")
    let resume = DispatchSemaphore(value: 0), drained = expectation(description: "exact close acknowledged")
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    var acknowledged = false
    onMain { coordinator.revealPhrase(id: "phrase", deadline: IOSMonotonicClock.now() + 120, conceal: { _ in }) {
      XCTAssertEqual($0.failure, .cancelled); cancelled.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground(allowIdleReset: false)
      coordinator.closePhrase(id: "phrase") { XCTAssertNil($0.failure); acknowledged = true; drained.fulfill() }
      coordinator.didBecomeActive()
      coordinator.revealPhrase(id: "replacement", deadline: IOSMonotonicClock.now() + 120, conceal: { _ in }) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertFalse(acknowledged); XCTAssertTrue(coordinator.isBusy)
    }
    resume.signal(); wait(for: [cancelled, drained], timeout: 8)
    XCTAssertEqual(sessions.phraseWrites, 0); XCTAssertEqual(sessions.resets, 0); XCTAssertFalse(coordinator.isBusy)
  }

  func testPhraseCancellationDuringNativeWriteErasesLateBufferBeforeDrain() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let writing = expectation(description: "native output borrowed"), cancelled = expectation(description: "late result rejected")
    let resume = DispatchSemaphore(value: 0), drained = expectation(description: "serial drain")
    sessions.beforePhraseWrite = { writing.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    var acknowledged = false
    onMain { coordinator.revealPhrase(id: "phrase", deadline: IOSMonotonicClock.now() + 120, conceal: { _ in }) {
      XCTAssertEqual($0.failure, .cancelled); cancelled.fulfill()
    } }
    wait(for: [writing], timeout: 8)
    onMain {
      coordinator.closePhrase(id: "phrase") { XCTAssertNil($0.failure); acknowledged = true; drained.fulfill() }
      XCTAssertFalse(acknowledged); XCTAssertTrue(coordinator.isBusy)
    }
    resume.signal(); wait(for: [cancelled, drained], timeout: 8)
    XCTAssertFalse(coordinator.isBusy); XCTAssertEqual(sessions.resets, 0)
  }

  func testPhraseDeadlineBeforeReadAfterDerivationAndDuringPresentationNeverRefreshes() throws {
    for phase in 0..<3 {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
      if phase == 0 { keychain.onCopy = { clock.set(220) } }
      if phase == 1 { sessions.afterPhraseWrite = { clock.set(220) } }
      let words = revealPhrase(coordinator, deadline: 220, expected: phase < 2 ? .expired : nil)
      if phase == 2 {
        XCTAssertEqual(try XCTUnwrap(words).wordIndex(at: 23), 102)
        clock.set(220); XCTAssertNil(words?.wordIndex(at: 23)); closePhrase(coordinator)
      }
      XCTAssertFalse(coordinator.isBusy); XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testPhraseKnownBeginRejectionDoesNotAccessKeychainOrResetAnotherOwner() {
    for status: UInt32 in [4, 7] {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      sessions.phraseBeginOverride = { SealPhraseBeginResult(status: status, handle: SealNativeToken()) }
      XCTAssertNil(revealPhrase(coordinator, expected: status == 4 ? .busy : .unavailable))
      XCTAssertTrue(keychain.readPolicies.isEmpty); XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testPhraseAmbiguousBeginLatchesFaultWithoutGlobalResetOrKeyAccess() {
    for (status, nonzero): (UInt32, Bool) in [(0, false), (4, true), (9, false), (99, false)] {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      sessions.phraseBeginOverride = {
        var token = SealNativeToken(); if nonzero { withUnsafeMutableBytes(of: &token) { $0[0] = 1 } }
        return SealPhraseBeginResult(status: status, handle: token)
      }
      XCTAssertNil(revealPhrase(coordinator, expected: .storage))
      XCTAssertTrue(coordinator.hasCleanupFault); XCTAssertTrue(keychain.readPolicies.isEmpty); XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testPhraseMalformedOutputAndUnknownCancellationBlockFurtherCustody() {
    for fault in 0..<3 {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      if fault < 2 { sessions.phraseWriteOverride = { output in output[0] = 255; return fault == 0 ? 0 : 5 } }
      if fault == 2 { sessions.cancelStatus = 99 }
      _ = revealPhrase(coordinator, expected: fault < 2 ? .storage : nil)
      if fault == 2 { closePhrase(coordinator, expected: .storage) }
      XCTAssertTrue(coordinator.hasCleanupFault); XCTAssertEqual(sessions.resets, 0)
      // Test teardown owns the fixture process owner, never a product reset fallback.
      XCTAssertTrue(IOSNativeOwner.reset())
    }
  }

  func testStalePhraseCloseDoesNotCancelOrJoinReplacementOrAccountOwner() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    _ = revealPhrase(coordinator, id: "first"); closePhrase(coordinator, id: "first")
    let words = revealPhrase(coordinator, id: "second")
    onMain { coordinator.closePhrase(id: "first") { XCTAssertEqual(try? $0.get(), false) } }
    XCTAssertEqual(words?.wordIndex(at: 23), 102); XCTAssertTrue(coordinator.isBusy)
    closePhrase(coordinator, id: "second")
    let exported = expectation(description: "account owner retained")
    onMain { coordinator.exportAccount { XCTAssertNil($0.failure); exported.fulfill() } }
    wait(for: [exported], timeout: 8)
    onMain { coordinator.closePhrase(id: "second") { XCTAssertEqual(try? $0.get(), false) } }
    XCTAssertTrue(coordinator.isBusy); discard(coordinator)
    XCTAssertEqual(sessions.resets, 1)
  }

  func testPhraseNativeAllocationIsZeroedOnCloseDeadlineAndMalformedWriter() throws {
    let clock = VaultTestClock()
    for mode in 0..<3 {
      var pointer: UnsafeMutablePointer<UInt8>?
      let result = IOSPhraseWords.reveal(deadline: 220, now: clock.now) { output in
        pointer = output.baseAddress; output[47] = mode == 2 ? 255 : 102
        if mode == 2 { output[46] = 255 }
        return 0
      }
      if mode == 2 { XCTAssertEqual(result.failure, .storage); continue }
      let words = try result.get()
      XCTAssertEqual(words.wordIndex(at: 23), 102)
      if mode == 0 { words.close() } else { clock.set(220); XCTAssertNil(words.wordIndex(at: 23)) }
      XCTAssertTrue((0..<48).allSatisfy { pointer![$0] == 0 })
      XCTAssertNil(words.wordIndex(at: 23))
    }
  }

  func testPhrasePublicationRechecksCaptureAfterRenderingBeforeUnshielding() throws {
    for captureCheck in [3, 4] {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator)
      let done = expectation(description: "capture changed during render fails closed")
      var controller: IOSPhraseViewController!, window: UIWindow!, previous: UIWindow?, checks = 0
      onMain {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
        previous = scene.windows.first { $0.isKeyWindow }
        let presenter = UIViewController(); window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
        controller = IOSPhraseViewController(id: "phrase", coordinator: coordinator,
          storageOwner: try! coordinator.storageGate.reserveOwner()) { result in
          XCTAssertEqual(result.failure, .unavailable)
          XCTAssertTrue(controller.testShieldVisible)
          XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).allSatisfy { !$0.isAccessibilityElement || $0.accessibilityValue == nil })
          XCTAssertNil(presenter.presentedViewController); XCTAssertFalse(coordinator.isBusy); done.fulfill()
        }
        controller.setTestCapture { checks += 1; return checks < captureCheck ? .safe : .captured }
        presenter.present(controller, animated: false)
      }
      wait(for: [done], timeout: 8)
      XCTAssertGreaterThanOrEqual(checks, captureCheck); XCTAssertEqual(sessions.cancellations, 1); XCTAssertEqual(sessions.resets, 0)
      onMain { window.isHidden = true; previous?.makeKey() }
    }
  }

  func testNativePhraseChannelUsesExactIdsBlocksResetAndRepliesAfterDismissal() throws {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    let messenger = NativeBridgeTestMessenger()
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let id = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
    let closed = expectation(description: "launch terminal after native dismissal")
    let read = expectation(description: "phrase protected read starts after native presentation")
    var window: UIWindow!, previous: UIWindow?, presenter: UIViewController!
    keychain.onCopy = { read.fulfill() }
    onMain {
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }!
      previous = scene.windows.first { $0.isKeyWindow }
      presenter = UIViewController(); window = UIWindow(windowScene: scene); window.rootViewController = presenter; window.makeKeyAndVisible()
      bridge.configure(messenger: messenger, presenter: { presenter }); bridge.didBecomeActive()
      messenger.call("launchPhraseView", arguments: ["version": true, "id": id]) { XCTAssertEqual(($0 as? FlutterError)?.code, "invalid_argument") }
      messenger.call("launchPhraseView", arguments: ["version": 1, "id": id]) { response in
        let reply = response as? [String: Any]
        XCTAssertEqual(Set(reply?.keys.map { $0 } ?? []), ["version", "id", "status"])
        XCTAssertEqual(reply?["id"] as? String, id); XCTAssertEqual(reply?["status"] as? String, "cancelled")
        XCTAssertNil(presenter.presentedViewController); XCTAssertFalse(bridge.hasPrivatePresentation); XCTAssertFalse(coordinator.isBusy)
        closed.fulfill()
      }
    }
    wait(for: [read], timeout: 8)
    let visible = expectation(for: NSPredicate { _, _ in
      var ready = false
      self.onMain { ready = NativeRecoveryTestUI.descendants(window).filter { $0.accessibilityLabel == "Recovery word 1" }.count == 1 }
      return ready
    }, evaluatedWith: presenter)
    wait(for: [visible], timeout: 8)
    let first = expectation(description: "first exact close"), second = expectation(description: "joined exact close")
    onMain {
      messenger.call("cancelPhraseView", arguments: ["version": 1, "id": other]) {
        XCTAssertEqual(($0 as? [String: Any])?["status"] as? String, "absent")
        XCTAssertTrue(bridge.hasPrivatePresentation); XCTAssertTrue(coordinator.isBusy)
      }
      messenger.call("nativeCall", arguments: FlutterStandardTypedData(bytes: Data(#"{"op":"reset"}"#.utf8))) {
        XCTAssertEqual(($0 as? FlutterError)?.code, "session_pending")
      }
      for done in [first, second] {
        messenger.call("cancelPhraseView", arguments: ["version": 1, "id": id]) { reply in
          XCTAssertEqual((reply as? [String: Any])?["status"] as? String, "closed")
          XCTAssertNil(presenter.presentedViewController); done.fulfill()
        }
      }
      let controller = presenter.presentedViewController as! IOSPhraseViewController
      XCTAssertTrue(controller.testShieldVisible)
      XCTAssertTrue(NativeRecoveryTestUI.descendants(controller.view).allSatisfy { $0.accessibilityLabel != "Recovery word 1" })
    }
    wait(for: [closed, first, second], timeout: 8)
    XCTAssertEqual(sessions.resets, 0); XCTAssertEqual(sessions.cancellations, 1)
    onMain { window.isHidden = true; previous?.makeKey() }
  }

  func testProtectedAddressCheckStartsKeylessAndVerifiesAllSixOriginalVaultCases() {
    for entry in receiveCases() {
      let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: clock.now() + 300)
      let registry = IOSCameraAdmissionRegistry()
      let owner = addressOwner(coordinator, registry: registry, clock: clock)
      let address = entry["address"] as! String
      let handle = acceptAddress(owner, registry: registry, address: address)
      XCTAssertTrue(keychain.readPolicies.isEmpty)
      let done = expectation(description: "fresh protected address derivation and exact cleanup")
      onMain { owner.verify(id: "address") { result in
        let value = try! result.get()
        XCTAssertEqual(Set(value.keys), ["handle", "network", "accountIndex", "ownership", "address"])
        XCTAssertEqual(value["handle"] as? String, handle)
        XCTAssertEqual(value["network"] as? String, IOSVaultNetwork.selected.label)
        XCTAssertEqual(value["address"] as? String, address)
        let expected = entry["ownership"] as! String
        XCTAssertEqual(value["ownership"] as? String, expected == "not_owned" ? "notOwned" : expected)
        done.fulfill()
      } }
      wait(for: [done], timeout: 8)
      XCTAssertEqual(keychain.readPolicies.count, 1)
      XCTAssertEqual(keychain.readPolicies.first?.reason, "Authenticate to verify this receiving address.")
      XCTAssertEqual(keychain.readPolicies.first?.reuse, 0)
      XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(coordinator.isBusy)
      onMain {
        XCTAssertTrue(owner.hasOwner)
        owner.acknowledgeHidden(id: "address") { XCTAssertEqual($0.failure, .busy) }
        owner.cancel(id: "address")
      }
      acknowledgeAddress(owner)
      XCTAssertFalse(owner.hasOwner)
    }
  }

  func testAddressProtectedReadDenialUsesExactRetirementWithoutSigningOrReset() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    keychain.copyFailure = errSecAuthFailed
    let denied = expectation(description: "address key access denied")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .denied); denied.fulfill() } }
    wait(for: [denied], timeout: 8)
    acknowledgeAddress(current)
    XCTAssertEqual(sessions.begins, 0); XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressOriginalDeadlineRejectsAfterNativeDerivationBeforePublication() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeAddressDelivery: { clock.set(220) })
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    let expired = expectation(description: "original address deadline reached after compute")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .expired); expired.fulfill() } }
    wait(for: [expired], timeout: 8); acknowledgeAddress(current)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressBackgroundDuringProtectedReadDrainsBeforeHiddenAckAndNeverPublishes() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    var active = true
    let owner = addressOwner(coordinator, registry: registry, clock: clock, foreground: { active })
    _ = acceptAddress(owner, registry: registry, address: receiveCases()[1]["address"] as! String)
    let reading = expectation(description: "address protected read pending"), resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    let cancelled = expectation(description: "late address read rejected"), hidden = expectation(description: "address drain ACK")
    var acknowledged = false
    onMain { owner.verify(id: "address") { XCTAssertEqual($0.failure, .cancelled); cancelled.fulfill() } }
    wait(for: [reading], timeout: 8)
    onMain {
      active = false; owner.interrupt(); coordinator.didEnterBackground(allowIdleReset: false)
      owner.acknowledgeHidden(id: "address") { result in XCTAssertNil(result.failure); acknowledged = true; hidden.fulfill() }
      XCTAssertFalse(acknowledged)
      XCTAssertTrue(owner.hasOwner)
    }
    resume.signal(); wait(for: [cancelled, hidden], timeout: 8)
    XCTAssertFalse(owner.hasOwner); XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressExpectedProtectedReadHandoffWaitsForResumeAndPreservesOneOperation() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let processed = expectation(description: "address native derivation finished under cover")
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
      beforeAddressDelivery: { processed.fulfill() })
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    var active = true
    let owner = addressOwner(coordinator, registry: registry, clock: clock, foreground: { active })
    _ = acceptAddress(owner, registry: registry, address: receiveCases()[1]["address"] as! String)
    let reading = expectation(description: "fresh native authentication pending"), resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    let delivered = expectation(description: "address result delivered only after resume")
    var deliveries = 0
    onMain { owner.verify(id: "address") { XCTAssertNil($0.failure); deliveries += 1; delivered.fulfill() } }
    wait(for: [reading], timeout: 8)
    onMain { active = false; let handoff = coordinator.willResignActive(allowIdleReset: false); XCTAssertTrue(handoff); owner.interrupt(protectedReadHandoff: handoff) }
    resume.signal(); wait(for: [processed], timeout: 8)
    XCTAssertEqual(deliveries, 0)
    onMain { active = true; coordinator.didBecomeActive() }
    wait(for: [delivered], timeout: 8)
    onMain { owner.cancel(id: "address") }; acknowledgeAddress(owner)
    XCTAssertEqual(deliveries, 1); XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressUnknownExactCleanupSuppressesResultAndLatchesCustodyFault() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }; create(coordinator, deadline: 400)
    let registry = IOSCameraAdmissionRegistry()
    let current = addressOwner(coordinator, registry: registry, clock: clock)
    _ = acceptAddress(current, registry: registry, address: receiveCases()[1]["address"] as! String)
    sessions.cancelStatus = 9
    let failed = expectation(description: "unknown address cleanup blocks publication")
    onMain { current.verify(id: "address") { XCTAssertEqual($0.failure, .storage); failed.fulfill() } }
    wait(for: [failed], timeout: 8); acknowledgeAddress(current, expected: .storage)
    XCTAssertTrue(current.hasCleanupFault); XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testAddressCompletionIsReservedBeforeReentryAndStopAcknowledgementCannotReviveCancellation() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    let registry = IOSCameraAdmissionRegistry(), clock = VaultTestClock()
    let owner = addressOwner(coordinator, registry: registry, clock: clock)
    onMain {
      var handle = ""; owner.start(id: "address") { handle = try! $0.get() }
      XCTAssertFalse(owner.acceptCandidate(handle, text: receiveCases()[1]["address"] as! String) {
        XCTAssertFalse(owner.acceptCandidate(handle, text: receiveCases()[1]["address"] as! String) { true })
        owner.cancel(id: "address"); return true
      })
      XCTAssertFalse(owner.cameraStopped(handle))
    }
    acknowledgeAddress(owner)
  }

  func testNativeAddressChannelOwnsPurposeStopsBeforeReadAndRejectsRawCandidateArguments() {
    let keychain = SyntheticVaultKeychain(), sessions = FaultVaultSessions(), admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "cd", count: 32), arguments: [String: Any] = ["version": 1, "id": String(repeating: "cd", count: 32)]
    let start = bridgeCall(messenger, "startVaultAddressScan", arguments) as! [String: Any]
    let handle = start["handle"] as! String
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual((bridgeCall(messenger, "verifyVaultAddress", ["version": 1, "id": id, "address": "forbidden"]) as? FlutterError)?.code, "invalid_argument")
    var camera: IOSCameraAdmission!
    onMain { camera = bridge.reserveCamera(viewId: 90, handle: handle); XCTAssertEqual(camera.purpose, .receiveAddress); XCTAssertTrue(bridge.attachCamera(camera) {}) }
    let accepted = expectation(description: "native canonical address accepted without camera payload export")
    onMain { bridge.submitScanFrame(admission: camera, fragment: receiveCases()[1]["address"] as! String) { data in
      let value = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      XCTAssertEqual(Set(value.keys), ["ok", "handle", "status"])
      XCTAssertEqual(value["status"] as? String, "addressAccepted"); accepted.fulfill()
    } }
    wait(for: [accepted], timeout: 8)
    XCTAssertEqual((bridgeCall(messenger, "verifyVaultAddress", arguments) as? FlutterError)?.code, "vault_busy")
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    onMain { XCTAssertTrue(bridge.confirmAddressCameraStopped(camera)) }
    let value = bridgeCall(messenger, "verifyVaultAddress", arguments) as! [String: Any]
    XCTAssertEqual(Set(value.keys), ["version", "id", "verification"])
    XCTAssertEqual((value["verification"] as? [String: Any])?["ownership"] as? String, "external")
    let reset = FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: ["op": "reset"]))
    XCTAssertEqual((bridgeCall(messenger, "nativeCall", reset) as? FlutterError)?.code, "session_pending")
    XCTAssertEqual((bridgeCall(messenger, "cancelVaultAddressScan", arguments) as? [String: Any])?["status"] as? String, "revoked")
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultAddressScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    XCTAssertEqual(sessions.resets, 0)
  }

  override func setUp() {
    super.setUp()
    _ = nativeJSON(["op": "reset"])
  }

  override func tearDown() {
    _ = nativeJSON(["op": "reset"])
    super.tearDown()
  }

  func testQueuedGenericAdmissionAndResultAreInvalidatedByCustodyTransition() {
    let admission = IOSRustAdmission()
    let queued = admission.ticket()
    XCTAssertEqual(admission.dispatch(queued) { 1 }, 1)
    admission.transition {}
    XCTAssertFalse(admission.isCurrent(queued))
    var called = false
    XCTAssertNil(admission.dispatch(queued) { called = true })
    XCTAssertFalse(called)
    let current = admission.ticket()
    XCTAssertEqual(admission.dispatch(current) { 2 }, 2)
  }

  func testAccountRevealAcceptsOnlyExactVersionAndOpaqueLowercaseIdentity() {
    let id = String(repeating: "a", count: 64)
    XCTAssertEqual(IOSAccountReveal.parse(["version": 1, "id": id]), id)
    let invalid: [[String: Any]] = [
      ["version": true, "id": id], ["version": 1.0, "id": id],
      ["version": 2, "id": id], ["version": 1, "id": id.uppercased()],
      ["version": 1, "id": id + "\n"], ["version": 1, "id": "a"],
      ["version": 1, "id": id, "secret": "forbidden"],
    ]
    for value in invalid { XCTAssertNil(IOSAccountReveal.parse(value)) }
  }

  func testProtectedAccountRevealExportsAndRendersTheExactPairingContext() throws {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)

    let displayBytes = try XCTUnwrap(export(coordinator))
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertEqual(sessions.exportedProtectedRecords.count, 1)
    let pairingBytes = try XCTUnwrap(sessions.renderedPairings.first)

    let historical = sessions.exportedProtectedRecords[0].withUnsafeBytes {
      seal_vault_export($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
    }
    defer { seal_mobile_free(historical.response) }
    XCTAssertEqual(historical.status, 0)
    let historicalBytes = Data(bytes: historical.response.data!, count: historical.response.len)
    let pairing = try TestPairingEnvelope(pairingBytes)
    let base = try TestAccountExport(historicalBytes)
    XCTAssertEqual(pairing.baseAccount, historicalBytes)
    XCTAssertEqual(pairing.baseCommitment, base.accountCommitment)
    XCTAssertEqual(pairing.contextBaseCommitment, base.accountCommitment)
    XCTAssertFalse(pairing.saplingDfvk.isEmpty)
    XCTAssertEqual(pairing.reviewContextCommitment.count, 32)
    XCTAssertEqual(pairing.transparentAccountPublicKey.count, 65)
    XCTAssertTrue([2, 3].contains(pairing.transparentAccountPublicKey[32]))

    let display = try XCTUnwrap(
      JSONSerialization.jsonObject(with: displayBytes) as? [String: Any]
    )
    XCTAssertEqual(Set(display.keys), [
      "ok", "kind", "protocolVersion", "network", "accountIndex", "frames",
    ])
    XCTAssertEqual(display["ok"] as? Bool, true)
    XCTAssertEqual(display["kind"] as? String, "account")
    XCTAssertEqual(display["protocolVersion"] as? Int, 1)
    XCTAssertEqual(display["network"] as? String, IOSVaultNetwork.selected.label)
    XCTAssertEqual(display["accountIndex"] as? Int, 0)
    XCTAssertNil(display["accountCommitment"])
    XCTAssertNil(display["seedFingerprint"])
    let frames = try XCTUnwrap(display["frames"] as? [[String: Any]])
    let evidence = try TestPairingQr.evidence(frames: frames, expected: pairingBytes)
    let attachment = XCTAttachment(data: evidence, uniformTypeIdentifier: "public.json")
    attachment.name = "native-pairing-qr-evidence.json"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertEqual(nativeJSON(["op": "displayaccount", "account": pairingBytes.hex])["ok"] as? Bool, false)
  }

  func testAccountPairingDoesNotReachNativeExportWhenAuthenticationFails() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    keychain.copyFailure = errSecAuthFailed
    XCTAssertNil(export(coordinator, expected: .denied))
    XCTAssertEqual(sessions.pairingExports, 0)
    XCTAssertEqual(sessions.pairingRenders, 0)
    XCTAssertEqual(keychain.readPolicies.count, 1)
    XCTAssertFalse(keychain.readPolicies[0].noninteractive)
    XCTAssertEqual(keychain.readPolicies[0].reuse, 0)
  }

  func testCancelledLatePairingRenderCannotPublishOrRetireAReplacement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(
      testKeychain: SyntheticVaultKeychain(),
      testExpectations: SyntheticVaultExpectations(), sessions: sessions
    )
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let rendering = expectation(description: "pairing renderer entered")
    let terminal = expectation(description: "cancelled pairing owner retired")
    let release = DispatchSemaphore(value: 0)
    sessions.beforePairingRender = {
      rendering.fulfill()
      _ = release.wait(timeout: .now() + 8)
    }
    var callbacks = 0
    onMain { coordinator.exportAccount { result in
      XCTAssertEqual(result.failure, .cancelled)
      callbacks += 1
      terminal.fulfill()
    } }
    wait(for: [rendering], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    release.signal()
    wait(for: [terminal], timeout: 8)
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.pairingExports, 1)
    XCTAssertEqual(sessions.pairingRenders, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)

    sessions.beforePairingRender = nil
    onMain { coordinator.didBecomeActive() }
    XCTAssertNotNil(export(coordinator))
    XCTAssertEqual(sessions.pairingExports, 2)
    XCTAssertEqual(sessions.pairingRenders, 2)
    XCTAssertEqual(callbacks, 1)
  }

  func testCompletedReviewBindingIsExactImmutableAndClosedWithItsOwner() {
    let handle = String(repeating: "ab", count: 32)
    var source: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32)]
    let binding = IOSVaultReviewBinding.fromCompleted(source, handle: handle)!
    source["requestDigest"] = String(repeating: "04", count: 32)
    XCTAssertTrue(binding.matches(reviewBinding(handle)))
    XCTAssertFalse(binding.matches(IOSVaultReviewBinding.fromCompleted(source, handle: handle)!))
    XCTAssertEqual(binding.withBinding { withUnsafeBytes(of: $0) { Data($0) } },
      Data(repeating: 0xab, count: 32) + Data(repeating: 1, count: 32) + Data(repeating: 2, count: 32) + Data(repeating: 3, count: 32))
    binding.close()
    XCTAssertNil(binding.withBinding { _ in true })
    XCTAssertFalse(binding.matchesHandle(handle))
  }

  func testReviewScanProfilesHaveClosedWireIdentities() {
    XCTAssertEqual(IOSVaultReviewProfile.ordinary.wireName, "ordinary_v1")
    XCTAssertEqual(IOSVaultReviewProfile.multipleRecipientV1.wireName, "multiple_recipient_v1")
    XCTAssertEqual(IOSVaultReviewProfile.independentTransactionBatchV1.wireName, "independent_transaction_batch_v1")
  }

  func testCompletedReviewBindingRequiresTheOwnedProfileShape() {
    let handle = String(repeating: "ab", count: 32)
    let ordinary: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32)]
    var multiple = ordinary
    multiple["profile"] = "multiple_recipient_v1"
    let batch: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "profile": "independent_transaction_batch_v1", "batchDigest": String(repeating: "04", count: 32),
      "reviewHash": String(repeating: "05", count: 32)]
    XCTAssertNotNil(IOSVaultReviewBinding.fromCompleted(ordinary, handle: handle, profile: .ordinary))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(multiple, handle: handle, profile: .ordinary))
    XCTAssertNotNil(IOSVaultReviewBinding.fromCompleted(multiple, handle: handle, profile: .multipleRecipientV1))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(ordinary, handle: handle, profile: .multipleRecipientV1))
    XCTAssertNotNil(IOSVaultReviewBinding.fromCompleted(batch, handle: handle, profile: .independentTransactionBatchV1))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(multiple, handle: handle, profile: .independentTransactionBatchV1))
  }

  func testMalformedCompletedReviewBindingCannotReachReview() {
    let handle = String(repeating: "ab", count: 32)
    let source: [String: Any] = ["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32)]
    let invalid: [(String, Any)] = [("ok", 1), ("review", "invalid"), ("handle", handle.uppercased()),
      ("requestDigest", String(repeating: "a", count: 63)), ("reviewHash", String(repeating: "a", count: 64) + "\n"),
      ("effectHash", String(repeating: "AB", count: 32)), ("extra", true)]
    for (key, value) in invalid {
      var candidate = source
      candidate[key] = value
      XCTAssertNil(IOSVaultReviewBinding.fromCompleted(candidate, handle: handle))
    }
    var missing = source
    missing.removeValue(forKey: "effectHash")
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(missing, handle: handle))
    XCTAssertNil(IOSVaultReviewBinding.fromCompleted(source, handle: String(repeating: "cd", count: 32)))
  }

  func testCancelledAccountAcknowledgementJoinsCleanupAndPreservesFailure() {
    let owner = IOSAccountCleanup()
    owner.reserve("first")
    var observed: IOSVaultFailure?
    var callbacks = 0
    XCTAssertFalse(owner.join("stale") { _ in XCTFail("Different id joined cleanup") })
    XCTAssertTrue(owner.join("first") { result in
      callbacks += 1
      if case .failure(let failure) = result { observed = failure }
    })
    XCTAssertEqual(callbacks, 0)
    XCTAssertTrue(owner.isBusy)
    owner.finish("first", .failure(.storage))
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(observed, .storage)
    XCTAssertFalse(owner.isBusy)
    owner.reserve("replacement")
    owner.finish("first", .success(()))
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(owner.join("first") { _ in XCTFail("Stale id consumed replacement") })
  }

  func testCompletedCleanupWaitsForExactHiddenFrameAcknowledgement() {
    let owner = IOSAccountCleanup()
    owner.reserve("first")
    owner.finish("first", .failure(.storage))
    XCTAssertTrue(owner.isBusy)
    XCTAssertFalse(owner.join("wrong") { _ in XCTFail("Different id acknowledged display") })
    var observed: IOSVaultFailure?
    XCTAssertTrue(owner.join("first") { if case .failure(let failure) = $0 { observed = failure } })
    XCTAssertEqual(observed, .storage)
    XCTAssertFalse(owner.isBusy)
  }

  func testAuthenticationHandoffIsLimitedToProtectedReadAndNeverBackground() {
    let lifetime = IOSVaultLifetime()
    lifetime.didBecomeActive()
    let first = lifetime.reserve()!
    XCTAssertTrue(lifetime.beginProtectedRead(first))
    XCTAssertTrue(lifetime.willResignActive())
    lifetime.endProtectedRead(first)
    XCTAssertTrue(lifetime.isCurrent(first))
    XCTAssertFalse(lifetime.finishIfActive(first))
    // Another interruption after the OS read returned must cancel this intent.
    XCTAssertFalse(lifetime.willResignActive())
    XCTAssertFalse(lifetime.isCurrent(first))
    lifetime.didBecomeActive()
    let second = lifetime.reserve()!
    XCTAssertTrue(lifetime.beginProtectedRead(second))
    XCTAssertTrue(lifetime.willResignActive())
    lifetime.didEnterBackground()
    XCTAssertFalse(lifetime.isCurrent(second))
    lifetime.didBecomeActive()
    let replacement = lifetime.reserve()!
    lifetime.cancel(second)
    XCTAssertTrue(lifetime.isCurrent(replacement))
    XCTAssertTrue(lifetime.finishIfActive(replacement))
  }

  func testStaleOrInactiveCreationCannotReachCommit() {
    let lifetime = IOSVaultLifetime()
    lifetime.didBecomeActive()
    let old = lifetime.reserve()!
    XCTAssertFalse(lifetime.willResignActive())
    var commits = 0
    XCTAssertNil(lifetime.commitIfActive(old) { commits += 1 })
    lifetime.didBecomeActive()
    let current = lifetime.reserve()!
    XCTAssertNil(lifetime.commitIfActive(old) { commits += 1 })
    XCTAssertEqual(lifetime.commitIfActive(current) { commits += 1; return commits }, 1)
  }

  func testCreateExportAndDuplicateCreationPreserveFirstProtectedRecord() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    let metadata = keychain.additionMetadata[0]
    XCTAssertEqual(metadata[kSecAttrSynchronizable as String] as? Bool, false)
    XCTAssertEqual(metadata[kSecUseDataProtectionKeychain as String] as? Bool, true)
    // Fresh custody uses only the identity bound to the build network.
    XCTAssertEqual(metadata[kSecAttrService as String] as? String, "com.chainapsis.seal.vault.v2")
    XCTAssertEqual(metadata[kSecAttrAccount as String] as? String,
                   "bip39-english-24-\(IOSVaultNetwork.selected.label)-0")
    XCTAssertNotNil(metadata[kSecAttrAccessControl as String])
    XCTAssertEqual(metadata[kSecAttrGeneric as String] as? Data, IOSVaultQueries.policyMarker)
    XCTAssertTrue(keychain.creationPolicies[0].noninteractive)
    XCTAssertEqual(keychain.creationPolicies[0].reuse, 0)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    create(coordinator, expected: .alreadyExists)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    XCTAssertEqual(keychain.additionMetadata.count, 1)
    XCTAssertEqual(keychain.contexts.count, 2)
    XCTAssertFalse(keychain.contexts[0] === keychain.contexts[1])
    for policy in keychain.readPolicies {
      XCTAssertEqual(policy.reuse, 0)
      XCTAssertFalse(policy.reason.isEmpty)
    }
    for context in keychain.contexts {
      var error: NSError?
      XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
    }
  }

  func testWrongBackupAnswerCannotReachKeychainAndConsumesDraft() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    let (token, _) = draft()
    let done = expectation(description: "wrong backup ended")
    onMain {
      Data(repeating: 255, count: 6).withUnsafeBytes {
        coordinator.createConfirmedDraft(token: token, answers: $0, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .native)
          done.fulfill()
        }
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(keychain.additionMetadata.count, 0)
    let result = seal_vault_words(token)
    defer { seal_mobile_free(result.response) }
    XCTAssertNotEqual(result.status, 0)
  }

  func testInventoryUsesOnlyNoninteractiveAttributesAndNeverReturnsSecretData() {
    let expectations = SyntheticVaultExpectations(present: true)
    let keychain = InventoryKeychain()
    let access = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil)!
    let attributes: [String: Any] = [
      kSecAttrService as String: IOSVaultIdentity.bound(.selected).service,
      kSecAttrAccount as String: IOSVaultIdentity.bound(.selected).account,
      kSecAttrSynchronizable as String: false,
      kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
      kSecAttrAccessControl as String: access,
      kSecAttrGeneric as String: IOSVaultQueries.policyMarker,
    ]
    keychain.result = attributes as CFDictionary
    let healthy = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
    XCTAssertEqual(healthy.state, .locked)
    XCTAssertNil(healthy.issue)
    XCTAssertTrue(healthy.recoveryEligible)
    XCTAssertEqual(Set(healthy.wire.keys), ["version", "state", "profile", "recoveryEligible"])
    expectations.present = false
    let unmarked = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
    XCTAssertEqual(unmarked.state, .inconsistent)
    XCTAssertEqual(unmarked.issue, .markerMissing)
    expectations.present = true
    XCTAssertEqual(IOSVaultInventory.locked.wire["profile"] as? String, "ios-keychain-user-presence")
    XCTAssertEqual(Set(IOSVaultInventory.locked.wire.keys), ["version", "state", "profile"])
    for (key, value, issue) in [
      (kSecAttrService as String, "wrong" as Any, IOSVaultInspectionIssue.serviceMismatch),
      (kSecAttrAccount as String, "wrong" as Any, .accountMismatch),
      (kSecAttrSynchronizable as String, true as Any, .synchronizationMismatch),
      (kSecAttrAccessible as String, kSecAttrAccessibleAfterFirstUnlock as Any, .accessibilityMismatch),
      (kSecAttrAccessControl as String, "invalid" as Any, .accessControlMismatch),
      (kSecAttrGeneric as String, Data() as Any, .policyMismatch),
      (kSecValueData as String, Data([0]) as Any, .unexpectedData),
    ] {
      var altered = attributes; altered[key] = value
      keychain.result = altered as CFDictionary
      let observed = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
      XCTAssertEqual(observed.state, .inconsistent)
      XCTAssertEqual(observed.issue, issue)
      XCTAssertEqual(observed.wire["inspectionCode"] as? String, issue.rawValue)
      XCTAssertFalse(observed.recoveryEligible)
      XCTAssertEqual(Set(observed.wire.keys), ["version", "state", "inspectionCode", "recoveryEligible"])
    }
    for key in attributes.keys {
      var altered = attributes; altered.removeValue(forKey: key)
      keychain.result = altered as CFDictionary
      XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain, expectations: expectations), .inconsistent)
    }
    keychain.result = Data([0]) as CFData
    let invalid = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
    XCTAssertEqual(invalid.state, .inconsistent)
    XCTAssertEqual(invalid.issue, .attributesInvalid)
    XCTAssertEqual(keychain.copies, 63)
    for context in keychain.contexts {
      var error: NSError?
      XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
    }
  }

  func testFailedInventoryNeverTreatsAuthenticationOrStorageFailureAsAnEmptyVault() {
    let expectations = SyntheticVaultExpectations()
    let keychain = InventoryKeychain()
    for (status, expected, issue) in [
      (errSecItemNotFound, IOSVaultInventory.empty, nil as IOSVaultInspectionIssue?),
      (errSecDecode, .corrupt, .keychainCorrupt),
      (errSecInteractionNotAllowed, .inconsistent, .markerMissing),
      (errSecNotAvailable, .unavailable, .keychainUnavailable),
      (errSecAuthFailed, .unavailable, .keychainFailure),
      (errSecMissingEntitlement, .unavailable, .keychainFailure),
      (errSecParam, .unavailable, .keychainFailure),
      (errSecUserCanceled, .unavailable, .keychainFailure),
    ] {
      let before = keychain.copyTrace.count
      keychain.status = status
      let observed = IOSVaultInventory.observe(keychain: keychain, expectations: expectations)
      XCTAssertEqual(observed.state, expected)
      XCTAssertEqual(observed.issue, issue)
      let trace = Array(keychain.copyTrace.dropFirst(before))
      let selected = IOSVaultIdentity.bound(.selected)
      let selectedIndex = IOSVaultIdentity.known.firstIndex(of: selected)!
      let scansEveryIdentity = status == errSecItemNotFound || status == errSecInteractionNotAllowed
      let expectedIdentities = scansEveryIdentity
        ? IOSVaultIdentity.known
        : Array(IOSVaultIdentity.known.prefix(selectedIndex + 1))
      XCTAssertEqual(trace.map(\.identity), expectedIdentities)
      XCTAssertEqual(trace[selectedIndex].status, status)
      for (index, entry) in trace.enumerated() where index != selectedIndex {
        XCTAssertEqual(entry.status, errSecItemNotFound)
      }
    }
    XCTAssertEqual(Set(IOSVaultInventory.empty.wire.keys), ["version", "state"])
  }

  func testDeliberateInventoryAuthenticatesOnlyAttributesAndClosesItsExactOwner() {
    let keychain = InventoryKeychain()
    keychain.permitsAuthentication = true
    keychain.result = protectedInventoryAttributes()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(present: true), storageGate: gate)
    let finished = expectation(description: "authenticated attributes inspection ended")
    onMain {
      coordinator.didBecomeActive()
      coordinator.inspectInventory { result in
        let observation = try? result.get()
        XCTAssertEqual(observation?.state, .locked)
        XCTAssertNil(observation?.issue)
        XCTAssertFalse(coordinator.isBusy)
        do { let use = try gate.acquireObservation(); use.close() }
        catch { XCTFail("Inspection retained storage admission") }
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(keychain.copies, 4)
    for context in keychain.contexts {
      var error: NSError?
      XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
      XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
    }
  }

  func testInventoryAuthenticationWaitsForForegroundWithoutStartingAnotherQuery() {
    let keychain = InventoryKeychain()
    keychain.permitsAuthentication = true
    keychain.result = protectedInventoryAttributes()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(present: true))
    let inspected = expectation(description: "attributes arrived during expected authentication inactivity")
    let finished = expectation(description: "inspection published only after foreground return")
    var delivered = false
    keychain.onCopy = {
      self.onMain {
        XCTAssertTrue(coordinator.willResignActive(allowIdleReset: false))
        inspected.fulfill()
      }
    }
    onMain {
      coordinator.didBecomeActive()
      coordinator.inspectInventory { result in
        XCTAssertEqual(try? result.get().state, .locked)
        delivered = true
        finished.fulfill()
      }
    }
    wait(for: [inspected], timeout: 8)
    onMain { XCTAssertFalse(delivered); coordinator.didBecomeActive() }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(keychain.copies, 4)
  }

  func testBackgroundDuringInventoryAuthenticationDiscardsLateHealthyAttributesAndDrains() {
    let keychain = InventoryKeychain()
    keychain.permitsAuthentication = true
    keychain.result = protectedInventoryAttributes()
    let gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(present: true), storageGate: gate)
    let finished = expectation(description: "cancelled metadata worker drained")
    keychain.onCopy = {
      self.onMain {
        coordinator.didEnterBackground(allowIdleReset: false)
        XCTAssertTrue(coordinator.isBusy)
        do {
          let use = try gate.acquireObservation(); use.close()
          XCTFail("Metadata worker has not drained")
        } catch { XCTAssertEqual(error as? IOSVaultFailure, .busy) }
      }
    }
    onMain {
      coordinator.didBecomeActive()
      coordinator.inspectInventory { result in
        if case .failure(.cancelled) = result {} else { XCTFail("Late metadata escaped background cancellation") }
        XCTAssertFalse(coordinator.isBusy)
        do { let use = try gate.acquireObservation(); use.close() }
        catch { XCTFail("Cancelled inspection did not drain") }
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual(keychain.copies, 4)
  }

  func testAuthenticatedInventoryPreservesExactCancellationAndDenialAfterCleanup() {
    for (status, expected): (OSStatus, IOSVaultFailure) in [
      (errSecUserCanceled, .cancelled), (errSecAuthFailed, .denied),
    ] {
      let keychain = InventoryKeychain()
      keychain.permitsAuthentication = true
      keychain.status = status
      keychain.result = protectedInventoryAttributes()
      let gate = IOSVaultStorageGate()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain,
        testExpectations: SyntheticVaultExpectations(present: true), storageGate: gate)
      let finished = expectation(description: "authenticated provider outcome retired")
      onMain {
        coordinator.didBecomeActive()
        coordinator.inspectInventory { result in
          XCTAssertEqual(result.failure, expected)
          XCTAssertFalse(coordinator.isBusy)
          do { let use = try gate.acquireObservation(); use.close() }
          catch { XCTFail("Authenticated provider outcome retained storage admission") }
          finished.fulfill()
        }
      }
      wait(for: [finished], timeout: 8)
      let selected = IOSVaultIdentity.bound(.selected)
      let selectedIndex = IOSVaultIdentity.known.firstIndex(of: selected)!
      let expectedIdentities = Array(IOSVaultIdentity.known.prefix(selectedIndex + 1))
      XCTAssertEqual(keychain.copyTrace.map(\.identity), expectedIdentities)
      XCTAssertEqual(keychain.copyTrace.map(\.status),
                     Array(repeating: errSecItemNotFound, count: selectedIndex) + [status])
      XCTAssertEqual(keychain.copyTrace.last?.identity, selected)
      XCTAssertEqual(keychain.copyTrace.count, expectedIdentities.count)
      XCTAssertEqual(keychain.copies, keychain.copyTrace.count)
      XCTAssertEqual(keychain.contexts.count, keychain.copyTrace.count)
      XCTAssertTrue(keychain.copyTrace.allSatisfy {
        $0.returnsAttributes && !$0.hasReturnData && !$0.hasReturnReference
          && !$0.hasReturnPersistentReference && !$0.hasAuthenticationUI && !$0.interactionNotAllowed
      })
      XCTAssertEqual(Set(keychain.copyTrace.map(\.context)).count, 1)
      for context in keychain.contexts {
        var error: NSError?
        XCTAssertFalse(context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error))
        XCTAssertEqual(error?.code, LAError.invalidContext.rawValue)
      }
    }
  }

  func testAlteredAuthenticatedInventoryNeverCreatesLockedAuthority() {
    let keychain = InventoryKeychain()
    keychain.permitsAuthentication = true
    var attributes = protectedInventoryAttributes() as! [String: Any]
    attributes[kSecAttrGeneric as String] = Data()
    keychain.result = attributes as CFDictionary
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(present: true))
    let finished = expectation(description: "altered authenticated inventory refused")
    onMain {
      coordinator.didBecomeActive()
      coordinator.inspectInventory { result in
        let observation = try? result.get()
        XCTAssertEqual(observation?.state, .inconsistent)
        XCTAssertEqual(observation?.issue, .policyMismatch)
        XCTAssertFalse(coordinator.isBusy)
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
  }

  func testInspectionChannelSeparatesAuthenticationOutcomesFromUnknownProviderFailure() {
    let keychain = InventoryKeychain()
    keychain.permitsAuthentication = true
    keychain.result = protectedInventoryAttributes()
    let admission = IOSRustAdmission(), gate = IOSVaultStorageGate()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain,
      testExpectations: SyntheticVaultExpectations(present: true), admission: admission, storageGate: gate)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }

    for (status, code) in [(errSecUserCanceled, "vault_cancelled"), (errSecAuthFailed, "vault_denied")] {
      keychain.status = status
      let reply = bridgeCall(messenger, "vaultInspect", nil)
      XCTAssertEqual((reply as? FlutterError)?.code, code)
      XCTAssertFalse(reply is [String: Any], "Authentication failure published an inventory map")
      XCTAssertFalse(coordinator.isBusy)
      do { let use = try gate.acquireObservation(); use.close() }
      catch { XCTFail("Inspection channel replied before storage admission reopened") }
    }

    keychain.status = errSecParam
    let unavailable = bridgeCall(messenger, "vaultInspect", nil) as? [String: Any]
    XCTAssertEqual(unavailable?["state"] as? String, IOSVaultInventory.unavailable.rawValue)
    XCTAssertEqual(unavailable?["inspectionCode"] as? String, IOSVaultInspectionIssue.keychainFailure.rawValue)
    XCTAssertNil(unavailable?["profile"])
    XCTAssertFalse(coordinator.isBusy)
  }

  func testExpectationDistinguishesMissingCustodyAndNeverMasksProviderFailure() {
    let keychain = InventoryKeychain()
    let marker = SyntheticVaultExpectations()
    keychain.status = errSecItemNotFound
    XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain, expectations: marker), .empty)
    marker.present = true
    let missing = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(missing.state, .missing)
    XCTAssertEqual(missing.issue, .keychainMissing)
    keychain.status = errSecNotAvailable
    XCTAssertEqual(IOSVaultInventory.inspect(keychain: keychain, expectations: marker), .unavailable)
    let copies = keychain.copies
    marker.readFailure = .corrupt
    let corrupt = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(corrupt.state, .corrupt)
    XCTAssertEqual(corrupt.issue, .markerCorrupt)
    marker.readFailure = .unavailable
    let unavailable = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(unavailable.state, .unavailable)
    XCTAssertEqual(unavailable.issue, .markerUnavailable)
    XCTAssertEqual(keychain.copies, copies)
    XCTAssertEqual(Set(IOSVaultInventory.missing.wire.keys), ["version", "state"])
  }

  func testExpectationCommitFailureReconcilesOnlyTheAuthorizedCreation() {
    for afterWrite in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let marker = SyntheticVaultExpectations()
      marker.commitFailure = !afterWrite
      marker.failAfterWrite = afterWrite
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, expected: .storage)
      XCTAssertEqual(keychain.additionMetadata.count, 1)
      XCTAssertEqual(marker.present, afterWrite)
      XCTAssertEqual(marker.pending?.state, .authorized)
      // A fresh coordinator may finish only the exact journaled transaction.
      marker.commitFailure = false
      marker.failAfterWrite = false
      let reopened = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { reopened.didBecomeActive() }
      create(reopened, expected: .alreadyExists)
      XCTAssertEqual(keychain.additionMetadata.count, 1)
      XCTAssertTrue(marker.present)
      XCTAssertNil(marker.pending)
      XCTAssertEqual(export(reopened), currentAccountPairingDisplayFixture())
    }
  }

  func testCreationJournalReconciliationPreservesAmbiguousStates() throws {
    func journal(_ state: IOSVaultPendingCreationState, _ network: IOSVaultNetwork = .selected) throws
      -> IOSVaultPendingCreation {
      try IOSVaultPendingCreation(state: state, network: network,
        transactionId: Data([7] + Array(repeating: 0, count: IOSVaultPendingCreation.transactionBytes - 1)))
    }

    do {
      let marker = SyntheticVaultExpectations(); marker.pending = try journal(.prepared)
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: marker)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertNil(marker.pending); XCTAssertFalse(marker.present)
    }
    do {
      let marker = SyntheticVaultExpectations(); marker.pending = try journal(.authorized)
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: marker)
      XCTAssertFalse(coordinator.hasCleanupFault); XCTAssertNil(marker.pending); XCTAssertFalse(marker.present)
    }
    do {
      let keychain = SyntheticVaultKeychain(), marker = SyntheticVaultExpectations()
      let original = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { original.didBecomeActive() }
      marker.commitFailure = true
      create(original, expected: .storage)
      marker.commitFailure = false
      let reopened = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      XCTAssertFalse(reopened.hasCleanupFault); XCTAssertTrue(marker.present); XCTAssertNil(marker.pending)
    }
    do {
      let keychain = SyntheticVaultKeychain(), marker = SyntheticVaultExpectations()
      let original = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      onMain { original.didBecomeActive() }
      marker.commitFailure = true
      create(original, expected: .storage)
      marker.commitFailure = false
      marker.pending = try journal(.prepared)
      let reopened = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      XCTAssertTrue(reopened.hasCleanupFault)
      XCTAssertNotNil(marker.pending)
      XCTAssertFalse(marker.present)
    }
    do {
      let marker = SyntheticVaultExpectations(); marker.pending = try journal(.authorized, .mainnet)
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: marker,
                                            network: .testnet)
      XCTAssertTrue(coordinator.hasCleanupFault); XCTAssertNotNil(marker.pending)
    }
    do {
      let keychain = NetworkVaultKeychain(), marker = SyntheticVaultExpectations(present: true)
      let identity = IOSVaultIdentity.bound(.testnet)
      keychain.seed(identity, NetworkAdoptionFixture.adoptedRecord)
      marker.explicitForm = .bound(.mainnet, adopted: false)
      marker.pending = try journal(.authorized, .testnet)
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker,
                                            network: .testnet)
      XCTAssertTrue(coordinator.hasCleanupFault)
      XCTAssertNotNil(marker.pending)
      XCTAssertEqual(marker.explicitForm, .bound(.mainnet, adopted: false))
      XCTAssertEqual(keychain.data(identity), NetworkAdoptionFixture.adoptedRecord)
    }
  }

  func testCreationJournalMayRestoreMarkerButDoesNotPromoteK03ToLocked() throws {
    let keychain = NetworkVaultKeychain(), marker = SyntheticVaultExpectations()
    let identity = IOSVaultIdentity.bound(.selected)
    keychain.seed(identity, NetworkAdoptionFixture.adoptedRecord)
    keychain.inventoryStatus[NetworkVaultKeychain.key(identity)] = errSecInteractionNotAllowed
    marker.pending = try IOSVaultPendingCreation(state: .authorized, network: .selected,
      transactionId: Data([11] + Array(repeating: 0, count: IOSVaultPendingCreation.transactionBytes - 1)))
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertTrue(marker.present)
    XCTAssertNil(marker.pending)
    let observed = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(observed.state, .unavailable)
    XCTAssertEqual(observed.issue, .interactionRequired)
    XCTAssertFalse(observed.recoveryEligible)
  }

  func testMarkerlessSelectedItemWithoutJournalIsNeverAdoptedOrDeleted() {
    let keychain = NetworkVaultKeychain(), marker = SyntheticVaultExpectations()
    let identity = IOSVaultIdentity.bound(.selected)
    keychain.seed(identity, NetworkAdoptionFixture.adoptedRecord)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertFalse(marker.present)
    XCTAssertNil(marker.pending)
    XCTAssertEqual(keychain.data(identity), NetworkAdoptionFixture.adoptedRecord)
    let observed = IOSVaultInventory.observe(keychain: keychain, expectations: marker)
    XCTAssertEqual(observed.state, .inconsistent)
    XCTAssertEqual(observed.issue, .markerMissing)
  }

  func testBadOrDisappearingExpectationPreventsProtectedUseAndNeverRepairsIt() {
    let keychain = SyntheticVaultKeychain()
    let marker = SyntheticVaultExpectations()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    for failure in [IOSVaultFailure.corrupt, .unavailable] {
      marker.readFailure = failure
      XCTAssertNil(export(coordinator, expected: failure.custodyReadFailure))
      XCTAssertEqual(keychain.contexts.count, 0)
    }
    marker.readFailure = nil
    marker.present = false
    XCTAssertNil(export(coordinator, expected: .custodyMissing))
    XCTAssertEqual(keychain.contexts.count, 0)
    marker.present = true
    keychain.onCopy = { marker.present = false }
    XCTAssertNil(export(coordinator, expected: .custodyCorrupt))
    XCTAssertEqual(keychain.contexts.count, 1)
    XCTAssertEqual(keychain.additionMetadata.count, 1)
  }

  func testExpectationCodecRejectsEveryExpandedOrAlteredField() throws {
    for network in [IOSVaultNetwork.mainnet, .testnet] {
      let bytes = IOSVaultExpectationCodec.encode(network)
      XCTAssertEqual(bytes, Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 2, 3, UInt8(network.rawValue), 0, 0, 0, 0]))
      XCTAssertEqual(try IOSVaultExpectationCodec.decode(bytes), .bound(network, adopted: false))
      for index in bytes.indices {
        var altered = bytes
        altered[index] ^= 1
        // The origin byte is the only field with a second valid value.
        if index == 12 {
          XCTAssertEqual(try IOSVaultExpectationCodec.decode(altered), .bound(network, adopted: true))
        } else {
          XCTAssertThrowsError(try IOSVaultExpectationCodec.validate(altered)) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
        }
      }
    }
    XCTAssertEqual(IOSVaultExpectationCodec.legacy, Data([83, 69, 65, 76, 69, 88, 80, 0, 0, 1, 3, 0, 0, 0, 0, 0]))
    XCTAssertEqual(try IOSVaultExpectationCodec.decode(IOSVaultExpectationCodec.legacy), .legacy)
    for length in [0, 15, 17, 32] {
      XCTAssertThrowsError(try IOSVaultExpectationCodec.validate(Data(repeating: 0, count: length)))
    }
  }

  func testCreationJournalCodecBindsStateNetworkTransactionAndDigest() throws {
    for network in [IOSVaultNetwork.mainnet, .testnet] {
      for state in [IOSVaultPendingCreationState.prepared, .authorized] {
        let value = try IOSVaultPendingCreation(state: state, network: network,
          transactionId: Data([UInt8(network.rawValue), state.rawValue] +
            Array(repeating: 9, count: IOSVaultPendingCreation.transactionBytes - 2)))
        let encoded = IOSVaultPendingCreationCodec.encode(value)
        XCTAssertEqual(encoded.count, IOSVaultPendingCreationCodec.bytes)
        XCTAssertEqual(try IOSVaultPendingCreationCodec.decode(encoded), value)
        for index in encoded.indices {
          var altered = encoded; altered[index] ^= 1
          XCTAssertThrowsError(try IOSVaultPendingCreationCodec.decode(altered)) {
            XCTAssertEqual($0 as? IOSVaultFailure, .corrupt)
          }
        }
      }
    }
    XCTAssertThrowsError(try IOSVaultPendingCreation(state: .prepared, network: .selected,
      transactionId: Data(repeating: 0, count: IOSVaultPendingCreation.transactionBytes)))
  }

  func testFileCreationJournalPublishesTransitionsAndBlocksRemovalUntilDeleted() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    let prepared = try marker.prepareCreation(.selected)
    XCTAssertEqual(try marker.readPendingCreation(), prepared)
    XCTAssertThrowsError(try marker.prepareRemoval()) { XCTAssertEqual($0 as? IOSVaultFailure, .storage) }
    let authorized = try marker.authorizeCreation(prepared)
    XCTAssertEqual(authorized.state, .authorized)
    XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
    let path = directory.appendingPathComponent("vault.creation.pending")
    XCTAssertEqual(try path.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
    XCTAssertNoThrow(try protection.verify(path))
    XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: path.path)[.posixPermissions] as? NSNumber)?.intValue,
                   0o600)
    try marker.deleteCreation(authorized)
    XCTAssertNil(try marker.readPendingCreation())
    XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
  }

  func testFileCreationJournalPreservesMalformedAndForeignTemporaryState() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    let prepared = try marker.prepareCreation(.selected)
    let pending = directory.appendingPathComponent("vault.creation.pending")
    var corrupt = try Data(contentsOf: pending); corrupt[corrupt.startIndex] ^= 1
    try corrupt.write(to: pending)
    try protection.apply(pending)
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: pending.path))
    try IOSVaultPendingCreationCodec.encode(prepared).write(to: pending)
    try protection.apply(pending)
    let foreign = directory.appendingPathComponent(".creation-foreign.prepare.tmp")
    try Data([1]).write(to: foreign)
    XCTAssertEqual(chmod(foreign.path, 0o600), 0)
    try protection.apply(foreign)
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
    XCTAssertEqual(try marker.readPendingCreation(), prepared)
  }

  func testFileCreationJournalRecoversExactInterruptedPublications() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    let prepared = try marker.prepareCreation(.selected)
    try marker.deleteCreation(prepared)
    let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
    let prepareTemporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
    try IOSVaultPendingCreationCodec.encode(prepared).write(to: prepareTemporary)
    XCTAssertEqual(chmod(prepareTemporary.path, 0o600), 0)
    try protection.apply(prepareTemporary)
    // The prepare file did not reach its fixed-name publication point, so it
    // cannot precede a Keychain mutation and is safely retired on restart.
    XCTAssertNil(try marker.recoverCreationJournal())
    XCTAssertFalse(FileManager.default.fileExists(atPath: prepareTemporary.path))

    let published = try marker.prepareCreation(.selected)
    XCTAssertEqual(published.state, .prepared)

    let publishedId = published.transactionId.map { String(format: "%02x", $0) }.joined()
    let authorized = try IOSVaultPendingCreation(state: .authorized, network: published.network,
      transactionId: published.transactionId)
    let authorizeTemporary = directory.appendingPathComponent(".creation-\(publishedId).authorize.tmp")
    try IOSVaultPendingCreationCodec.encode(authorized).write(to: authorizeTemporary)
    XCTAssertEqual(chmod(authorizeTemporary.path, 0o600), 0)
    try protection.apply(authorizeTemporary)
    var excluded = authorizeTemporary
    var exclusion = URLResourceValues(); exclusion.isExcludedFromBackup = true
    try excluded.setResourceValues(exclusion)
    XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
    XCTAssertFalse(FileManager.default.fileExists(atPath: authorizeTemporary.path))
    XCTAssertEqual(try marker.readPendingCreation(), authorized)
  }

  func testFileCreationJournalRetiresBoundedPreKeyWriteCuts() throws {
    let variants = [Data(), Data([1, 2, 3]), Data(repeating: 0xa5, count: IOSVaultPendingCreationCodec.bytes)]
    for bytes in variants {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      try marker.deleteCreation(prepared)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      // Deliberately do not apply child protection: this models interruption
      // immediately after exclusive inode creation. The protected parent and
      // safe held inode still prove that no journal publication occurred.
      XCTAssertNil(try marker.recoverCreationJournal())
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertNil(try marker.readPendingCreation())
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalRetiresPartialAuthorizationBeforeSwap() throws {
    for bytes in [Data(), Data([4, 5]), Data(repeating: 0x5a, count: IOSVaultPendingCreationCodec.bytes)] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).authorize.tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      XCTAssertEqual(try marker.recoverCreationJournal(), prepared)
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertEqual(try marker.readPendingCreation(), prepared)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testCoordinatorRestartConvergesPreKeyWriteCutsWithoutCreatingCustody() throws {
    for authorizeCut in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      if !authorizeCut { try marker.deleteCreation(prepared) }
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let kind = authorizeCut ? "authorize" : "prepare"
      let temporary = directory.appendingPathComponent(".creation-\(id).\(kind).tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data([1]),
        attributes: [.posixPermissions: 0o600]))
      let keychain = SyntheticVaultKeychain()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertTrue(keychain.additionMetadata.isEmpty)
      XCTAssertNil(try marker.readPendingCreation())
      XCTAssertNil(try marker.readForm())
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
    }
  }

  func testFileCreationJournalRequiresExactPostSwapResidue() throws {
    for validResidue in [true, false] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
      let prepared = try marker.prepareCreation(.selected)
      let authorized = try marker.authorizeCreation(prepared)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      let temporary = directory.appendingPathComponent(".creation-\(id).authorize.tmp")
      let bytes = validResidue ? IOSVaultPendingCreationCodec.encode(prepared) : Data(repeating: 7,
        count: IOSVaultPendingCreationCodec.bytes)
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      try protection.apply(temporary)
      var excluded = temporary
      var exclusion = URLResourceValues(); exclusion.isExcludedFromBackup = true
      try excluded.setResourceValues(exclusion)
      if validResidue {
        XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      } else {
        XCTAssertThrowsError(try marker.recoverCreationJournal())
        XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
      }
      XCTAssertEqual(try marker.readPendingCreation(), authorized)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalPreservesUnsafeAndAmbiguousPreKeyFiles() throws {
    enum UnsafeVariant { case symlink, hardlink, publicMode, oversized, multiple, foreign, zeroId }
    for variant in [UnsafeVariant.symlink, .hardlink, .publicMode, .oversized, .multiple, .foreign, .zeroId] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let protection = SyntheticVaultFileProtection()
      let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
      let prepared = try marker.prepareCreation(.selected)
      try marker.deleteCreation(prepared)
      let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
      var temporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
      switch variant {
      case .symlink:
        try FileManager.default.createSymbolicLink(at: temporary,
          withDestinationURL: directory.appendingPathComponent("missing"))
      case .hardlink:
        let source = directory.appendingPathComponent("source")
        XCTAssertTrue(FileManager.default.createFile(atPath: source.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
        XCTAssertEqual(link(source.path, temporary.path), 0)
      case .publicMode:
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o644]))
      case .oversized:
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path,
          contents: Data(repeating: 1, count: IOSVaultPendingCreationCodec.bytes + 1),
          attributes: [.posixPermissions: 0o600]))
      case .multiple:
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
        let other = directory.appendingPathComponent(".creation-\(String(repeating: "1", count: 64)).prepare.tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: other.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
      case .foreign:
        temporary = directory.appendingPathComponent(".creation-foreign.prepare.tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
      case .zeroId:
        temporary = directory.appendingPathComponent(".creation-\(String(repeating: "0", count: 64)).prepare.tmp")
        XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
          attributes: [.posixPermissions: 0o600]))
      }
      XCTAssertThrowsError(try marker.recoverCreationJournal())
      var preserved = stat()
      XCTAssertEqual(lstat(temporary.path, &preserved), 0)
      XCTAssertNil(try marker.readPendingCreation())
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalPreservesPreKeyFileWhenParentMetadataFails() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let marker = IOSFileVaultExpectations(testDirectory: directory,
      testProtection: SyntheticVaultFileProtection())
    let prepared = try marker.prepareCreation(.selected)
    try marker.deleteCreation(prepared)
    let id = prepared.transactionId.map { String(format: "%02x", $0) }.joined()
    let temporary = directory.appendingPathComponent(".creation-\(id).prepare.tmp")
    XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
      attributes: [.posixPermissions: 0o600]))
    XCTAssertEqual(chmod(directory.path, 0o755), 0)
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
  }

  func testFileCreationJournalRetiresBoundedMarkerWriteCutsOnlyForAuthorizedCreation() throws {
    for bytes in [Data(), Data([8, 9]), Data(repeating: 0xcc, count: IOSVaultExpectationCodec.bytes)] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      let authorized = try marker.authorizeCreation(prepared)
      let temporary = directory.appendingPathComponent(".creation-marker-\(UUID().uuidString).tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      XCTAssertEqual(try marker.recoverCreationJournal(), authorized)
      XCTAssertFalse(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertEqual(try marker.readPendingCreation(), authorized)
      XCTAssertNil(try marker.readForm())
    }
  }

  func testFileCreationJournalPreservesUnsafeOrUnboundMarkerTemporary() throws {
    for authorized in [false, true] {
      let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      defer { try? FileManager.default.removeItem(at: root) }
      let directory = root.appendingPathComponent("vault", isDirectory: true)
      let marker = IOSFileVaultExpectations(testDirectory: directory,
        testProtection: SyntheticVaultFileProtection())
      let prepared = try marker.prepareCreation(.selected)
      if authorized { _ = try marker.authorizeCreation(prepared) }
      let temporary = directory.appendingPathComponent(".creation-marker-\(UUID().uuidString).tmp")
      XCTAssertTrue(FileManager.default.createFile(atPath: temporary.path, contents: Data(),
        attributes: [.posixPermissions: authorized ? 0o644 : 0o600]))
      XCTAssertThrowsError(try marker.recoverCreationJournal())
      XCTAssertTrue(FileManager.default.fileExists(atPath: temporary.path))
      XCTAssertEqual(try marker.readPendingCreation()?.state, authorized ? .authorized : .prepared)
      XCTAssertNil(try marker.readForm())
    }

    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let marker = IOSFileVaultExpectations(testDirectory: directory,
      testProtection: SyntheticVaultFileProtection())
    let prepared = try marker.prepareCreation(.selected)
    _ = try marker.authorizeCreation(prepared)
    let foreign = directory.appendingPathComponent(".creation-marker-foreign.tmp")
    XCTAssertTrue(FileManager.default.createFile(atPath: foreign.path, contents: Data(),
      attributes: [.posixPermissions: 0o600]))
    XCTAssertThrowsError(try marker.recoverCreationJournal())
    XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
  }

  func testProductionFileExpectationNeverSubstitutesMissingSystemProtection() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = IOSFileVaultExpectations(directory: root.appendingPathComponent("vault", isDirectory: true), network: .selected)
    do {
      try marker.commitNew()
      XCTAssertTrue(try marker.read())
      let attributes = try FileManager.default.attributesOfItem(atPath: marker.directory.path)
      let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue ?? (attributes[.protectionKey] as? String)
      XCTAssertEqual(protection, FileProtectionType.complete.rawValue)
    } catch {
      let attributes = try FileManager.default.attributesOfItem(atPath: marker.directory.path)
      let protection = (attributes[.protectionKey] as? FileProtectionType)?.rawValue ?? (attributes[.protectionKey] as? String)
      XCTAssertNotEqual(protection, FileProtectionType.complete.rawValue)
      XCTAssertEqual(error as? IOSVaultFailure, .storage)
      XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
      XCTAssertFalse(FileManager.default.fileExists(atPath: marker.directory.appendingPathComponent("vault.expected").path))
    }
  }

  func testFileExpectationPersistsPrivatelyAndInspectionNeverCreatesOrReplacesIt() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appendingPathComponent("vault", isDirectory: true)
    let protection = SyntheticVaultFileProtection()
    let marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
    XCTAssertFalse(try marker.read())
    XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    try marker.commitNew()
    let path = directory.appendingPathComponent("vault.expected")
    let bytes = try Data(contentsOf: path)
    let modified = try FileManager.default.attributesOfItem(atPath: path.path)[.modificationDate] as! Date
    XCTAssertTrue(try IOSFileVaultExpectations(testDirectory: directory, testProtection: protection).read())
    XCTAssertEqual(try Data(contentsOf: path), IOSVaultExpectationCodec.encode(.selected))
    XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path.path)[.modificationDate] as? Date, modified)
    XCTAssertThrowsError(try marker.commitNew())
    XCTAssertEqual(try Data(contentsOf: path), bytes)
    for url in [directory, path] {
      XCTAssertEqual(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
      XCTAssertNoThrow(try protection.verify(url))
      try protection.remove(url)
      XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
      try protection.apply(url)
      var altered = url
      var values = URLResourceValues()
      values.isExcludedFromBackup = false
      try altered.setResourceValues(values)
      XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
      values.isExcludedFromBackup = true
      try altered.setResourceValues(values)
    }
    // Malformed contents, relaxed permissions and links stay failed closed.
    XCTAssertEqual(chmod(directory.path, 0o755), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(chmod(directory.path, 0o700), 0)
    try Data(repeating: 0, count: 16).write(to: path)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    try bytes.write(to: path)
    XCTAssertEqual(chmod(path.path, 0o644), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(chmod(path.path, 0o600), 0)
    let alias = directory.appendingPathComponent("alias")
    XCTAssertEqual(link(path.path, alias.path), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(unlink(alias.path), 0)
    XCTAssertEqual(unlink(path.path), 0)
    XCTAssertEqual(symlink(alias.path, path.path), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
    XCTAssertEqual(unlink(path.path), 0)
    XCTAssertEqual(mkfifo(path.path, 0o600), 0)
    XCTAssertThrowsError(try marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .corrupt) }
  }

  func testBackgroundAfterConfirmationCannotCommitLateMaterial() {
    let keychain = SyntheticVaultKeychain()
    let derived = expectation(description: "confirmed before commit")
    let resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), beforeCreateCommit: {
      derived.fulfill()
      _ = resume.wait(timeout: .now() + 8)
    })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    var callbacks = 0
    onMain {
      answers.withUnsafeBytes {
        coordinator.createConfirmedDraft(token: token, answers: $0, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .cancelled)
          callbacks += 1
        }
      }
    }
    wait(for: [derived], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    onMain { coordinator.didBecomeActive() }
    resume.signal()
    awaitCleanup(coordinator)
    // This subsequent worker result is queued after the old commit callback,
    // so awaiting it also drains that callback before the no-add assertion.
    XCTAssertNil(export(coordinator, expected: .custodyMissing))
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(keychain.additionMetadata.count, 0)
  }

  func testCustodyWireCodesAreDistinctFromDraftAndOperationFailures() {
    XCTAssertEqual(IOSVaultFailure.custodyMissing.channelCode, "vault_custody_missing")
    XCTAssertEqual(IOSVaultFailure.custodyCorrupt.channelCode, "vault_custody_corrupt")
    XCTAssertEqual(IOSVaultFailure.corrupt.channelCode, "vault_corrupt")
    XCTAssertEqual(IOSVaultFailure.native.channelCode, "vault_native")
    XCTAssertEqual(IOSVaultFailure.alreadyExists.channelCode, "vault_already_exists")
    XCTAssertEqual(IOSVaultFailure.resourceLimit.channelCode, "vault_resource_limit")
  }

  func testSemanticProtectedRecordCorruptionStopsEveryPurposeBeforeNativeUse() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    var finishes = 0
    sessions.finishOverride = {
      finishes += 1
      return SealNativeFinishResult(status: 1, response: SealMobileBuffer(data: nil, len: 0))
    }
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    keychain.replaceSyntheticRecord(Data(repeating: 255, count: 80))
    XCTAssertNil(export(coordinator, expected: .custodyCorrupt))
    XCTAssertNil(scan(coordinator, expected: .custodyCorrupt))
    XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
    XCTAssertEqual(sessions.phraseWrites, 0)
    let address = Array((receiveCases()[1]["address"] as! String).utf8)
    let candidate = address.withUnsafeBufferPointer { IOSAddressBytes($0) }
    defer { candidate.close() }
    var addressHandle = seal_address_scan_begin().handle
    defer { withUnsafeMutableBytes(of: &addressHandle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    let addressDone = expectation(description: "protected record rejected before address purpose")
    onMain { coordinator.verifyAddress(handle: addressHandle, candidate: candidate, deadline: IOSMonotonicClock.now() + 120) {
      XCTAssertEqual($0.failure, .custodyCorrupt); addressDone.fulfill()
    } }
    wait(for: [addressDone], timeout: 8)
    let reviewed = reviewedSigningOperation()
    let done = expectation(description: "protected record rejected before signing")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
      XCTAssertEqual($0.failure, .custodyCorrupt); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(finishes, 0)
    XCTAssertTrue(sessions.renderedResponses.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testGenericNativeRejectionAfterValidProtectedReadIsNeverCustodyCorruption() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    sessions.phraseWriteOverride = { _ in 1 }
    XCTAssertNil(revealPhrase(coordinator, expected: .native))
    XCTAssertEqual(sessions.phraseWrites, 1)
    var finishes = 0
    sessions.finishOverride = {
      finishes += 1
      return SealNativeFinishResult(status: 1, response: SealMobileBuffer(data: nil, len: 0))
    }
    let reviewed = reviewedSigningOperation()
    let done = expectation(description: "generic rejection remains operation local")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
      XCTAssertEqual($0.failure, .native); done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(finishes, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
  }

  func testNativeAddressStatusOneDoesNotClassifyValidCustodyAsCorrupt() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }; create(coordinator)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    let address = Array((receiveCases()[1]["address"] as! String).utf8)
    address.withUnsafeBufferPointer { candidate in
      var result = SealAddressVerificationResult()
      result.status = 1
      XCTAssertEqual(IOSAddressVerificationResult.accept(&result, expected: candidate).failure, .native)
    }
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testDeniedMissingAndCorruptItemsFailWithoutDisclosure() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .custodyMissing))
    create(coordinator)
    for (status, failure): (OSStatus, IOSVaultFailure) in [
      (errSecUserCanceled, .cancelled), (errSecAuthFailed, .denied),
      (errSecInteractionNotAllowed, .unavailable), (errSecDecode, .custodyCorrupt),
    ] {
      keychain.copyFailure = status
      XCTAssertNil(export(coordinator, expected: failure))
    }
    keychain.copyFailure = nil
    for length in [0, 79, 80, 81, 4096] {
      keychain.replaceSyntheticRecord(Data(repeating: 255, count: length))
      XCTAssertNil(export(coordinator, expected: .custodyCorrupt))
    }
  }

  func testProtectedReadHandoffWithholdsResultUntilActive() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reading = expectation(description: "OS copy pending")
    let readReturned = expectation(description: "OS copy returned")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = {
      reading.fulfill()
      _ = resume.wait(timeout: .now() + 8)
      DispatchQueue.main.async { readReturned.fulfill() }
    }
    var exports = 0
    let done = expectation(description: "delivered when active")
    onMain {
      coordinator.exportAccount { result in
        XCTAssertEqual((try? result.get())?.withBytes { Data(buffer: $0) }, self.currentAccountPairingDisplayFixture())
        exports += 1
        done.fulfill()
      }
    }
    wait(for: [reading], timeout: 8)
    onMain { XCTAssertTrue(coordinator.willResignActive()) }
    resume.signal()
    wait(for: [readReturned], timeout: 8)
    XCTAssertEqual(exports, 0)
    onMain { coordinator.didBecomeActive() }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(exports, 1)
    XCTAssertTrue(coordinator.isBusy)
    discard(coordinator)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testBackgroundCancelsCopyAndLateCallbackPreservesReplacement() {
    let keychain = SyntheticVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reading = expectation(description: "first copy pending")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = {
      reading.fulfill()
      _ = resume.wait(timeout: .now() + 8)
    }
    var cancelled = 0
    onMain {
      coordinator.exportAccount { result in
        XCTAssertEqual(result.failure, .cancelled)
        cancelled += 1
      }
    }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didBecomeActive()
    }
    keychain.onCopy = nil
    resume.signal()
    awaitCleanup(coordinator)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    XCTAssertEqual(cancelled, 1)
  }

  func testActualNativeSigningRetainsResponseUntilExplicitDiscard() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reviewed = reviewedSigningOperation()
    let binding = reviewed.binding
    let done = expectation(description: "actual Rust signing")
    onMain {
      coordinator.finishSigning(binding: binding, deadline: reviewed.deadline) { result in
        XCTAssertNil(result.failure)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertTrue(coordinator.isBusy)
    XCTAssertEqual(nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
                               "request": fixture("request", "cbor").hex])["error"] as? String,
                   "session_pending")
    let response = render(coordinator)!
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    let attachment = XCTAttachment(data: sessions.renderedResponses.first!, uniformTypeIdentifier: "public.data")
    attachment.name = "native-vault-signing-response.cbor"
    attachment.lifetime = .keepAlways
    add(attachment)
    discard(coordinator)
    XCTAssertNil(response.withBytes { $0.count })
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
                               "request": fixture("request", "cbor").hex])["ok"] as? Bool, true)
  }

  func testWrongSigningHandlePreservesCurrentReviewWithoutReadOrReset() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reviewed = reviewedSigningOperation()
    let binding = reviewed.binding
    var wrong = binding
    withUnsafeMutableBytes(of: &wrong.handle.bytes) { $0[0] ^= 1 }
    onMain {
      coordinator.finishSigning(binding: wrong, deadline: reviewed.deadline) {
        XCTAssertEqual($0.failure, .native)
      }
    }
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertFalse(coordinator.hasCleanupFault)
    let handle = withUnsafeBytes(of: binding.handle.bytes) { Data($0).hex }
    XCTAssertEqual(nativeJSON(["op": "review", "handle": handle])["ok"] as? Bool, true)
    let done = expectation(description: "unrelated review remains signable")
    onMain {
      coordinator.finishSigning(binding: binding, deadline: reviewed.deadline) {
        XCTAssertNil($0.failure)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    discard(coordinator)
  }

  func testNativeOnlyResponseConversionRetainsOneDisplayAndNeverReSigns() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    signReady(coordinator)
    let display = render(coordinator)!
    let value = display.withBytes { try! JSONSerialization.jsonObject(with: Data(buffer: $0)) as! [String: Any] }!
    XCTAssertEqual(value["kind"] as? String, "signingResponse")
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    XCTAssertEqual(keychain.readPolicies.count, 1)
    onMain {
      XCTAssertTrue(coordinator.isBusy)
      coordinator.renderSigningResponse { XCTAssertEqual($0.failure, .busy) }
      coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
        XCTAssertEqual($0.failure, .busy)
      }
    }
    discard(coordinator)
    XCTAssertNil(display.withBytes { $0.count })
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(sessions.begins, 1)
  }

  func testApprovalParserRejectsNoncanonicalVersionIdentityAndBindings() {
    let source: [String: Any] = ["version": 1, "id": String(repeating: "ab", count: 32), "handle": String(repeating: "cd", count: 32),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32), "effectHash": String(repeating: "03", count: 32)]
    let approval = IOSVaultReviewApproval.parse(source)!
    approval.close()
    XCTAssertNil(approval.binding.withBinding { _ in true })
    for (key, value) in [("version", true), ("version", 1.0), ("id", String(repeating: "AB", count: 32)),
                         ("handle", String(repeating: "x", count: 64)), ("requestDigest", "a"),
                         ("reviewHash", String(repeating: "a", count: 64) + "\n"), ("effectHash", String(repeating: "AB", count: 32)), ("extra", true)] as [(String, Any)] {
      var candidate = source; candidate[key] = value
      XCTAssertNil(IOSVaultReviewApproval.parse(candidate))
    }
    var missing = source; missing.removeValue(forKey: "effectHash")
    XCTAssertNil(IOSVaultReviewApproval.parse(missing))
  }

  func testTransactionApprovalUsesTheStoredOrdinaryOrMultipleOwnerProfileOnly() {
    let admittedProfiles: [IOSVaultReviewProfile] = IOSVaultNetwork.selected == .mainnet
      ? [.ordinary] : [.ordinary, .multipleRecipientV1]
    for profile in admittedProfiles {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let id = String(repeating: "ab", count: 32)
      let handle = startReview(owner, id: id, profile: profile)!
      let fields: [String: Any] = ["version": 1, "id": id, "handle": handle,
        "requestDigest": String(repeating: "01", count: 32),
        "reviewHash": String(repeating: "02", count: 32),
        "effectHash": String(repeating: "03", count: 32)]

      onMain {
        XCTAssertNil(owner.parseTransactionApproval(
          fields.merging(["handle": String(repeating: "ee", count: 32)]) { _, replacement in replacement }
        ))
        XCTAssertNil(owner.parseTransactionApproval(
          fields.merging(["reviewHash": String(repeating: "f", count: 63)]) { _, replacement in replacement }
        ))
        let changedHash = owner.parseTransactionApproval(
          fields.merging(["reviewHash": String(repeating: "ee", count: 32)]) { _, replacement in replacement }
        )!
        XCTAssertEqual(changedHash.binding.profile, profile)
        changedHash.close()
      }

      let stale = expectation(description: "stored profile keeps stale id in the approval guard")
      onMain {
        let approval = owner.parseTransactionApproval(
          fields.merging(["id": String(repeating: "ee", count: 32)]) { _, replacement in replacement }
        )!
        XCTAssertEqual(approval.binding.profile, profile)
        owner.approve(approval) { XCTAssertEqual($0.failure, .cancelled); stale.fulfill() }
      }
      wait(for: [stale], timeout: 8)

      let current = expectation(description: "stored profile reaches the current owner guard")
      onMain {
        let approval = owner.parseTransactionApproval(fields)!
        XCTAssertEqual(approval.binding.profile, profile)
        owner.approve(approval) { XCTAssertEqual($0.failure, .busy); current.fulfill() }
      }
      wait(for: [current], timeout: 8)
      onMain { XCTAssertTrue(owner.cancel(id: id)) }
      acknowledgeReview(owner, id: id)
    }

    if IOSVaultNetwork.selected == .testnet {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(),
        testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let id = String(repeating: "ab", count: 32)
      let handle = startReview(owner, id: id, profile: .independentTransactionBatchV1)!
      let generic: [String: Any] = ["version": 1, "id": id, "handle": handle,
        "requestDigest": String(repeating: "01", count: 32),
        "reviewHash": String(repeating: "02", count: 32),
        "effectHash": String(repeating: "03", count: 32)]
      onMain {
        XCTAssertNil(owner.parseTransactionApproval(generic))
        XCTAssertTrue(owner.cancel(id: id))
      }
      acknowledgeReview(owner, id: id)
    }
  }

  func testStaleApprovalPreservesReviewAndEveryCurrentBindingMismatchPreventsRead() {
    for field in ["id", "handle", "requestDigest", "reviewHash", "effectHash"] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let fields = completedReview(owner, registry: registry)
      var changed = fields; changed[field] = String(repeating: "ee", count: 32)
      let completed = expectation(description: "incorrect approval never accesses key")
      onMain { owner.approve(IOSVaultReviewApproval.parse(changed)!) {
        XCTAssertEqual($0.failure, field == "id" || field == "handle" ? .cancelled : .native); completed.fulfill()
      } }
      wait(for: [completed], timeout: 8)
      XCTAssertEqual(keychain.readPolicies.count, 1)
      XCTAssertEqual(sessions.begins, 0)
      if field == "id" || field == "handle" { onMain { XCTAssertTrue(owner.cancel(id: fields["id"] as! String)) } }
      acknowledgeReview(owner, id: fields["id"] as! String)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testNativeApprovalUsesFreshReadOneResponseAndDistinctHiddenAck() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let fields = completedReview(owner, registry: registry)
    let ready = expectation(description: "approved exact native request becomes QR display")
    var display: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain {
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { result in
        XCTAssertNil(result.failure); display = try? result.get(); callbacks += 1; ready.fulfill()
      }
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { XCTAssertEqual($0.failure, .busy) }
    }
    wait(for: [ready], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, 2)
    XCTAssertEqual(sessions.begins, 1)
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    onMain {
      owner.approve(IOSVaultReviewApproval.parse(fields)!) { XCTAssertEqual($0.failure, .busy) }
      owner.acknowledgeHidden(id: fields["id"] as! String) { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.cancel(id: fields["id"] as! String))
      XCTAssertNil(display?.withBytes { $0.count })
      XCTAssertTrue(owner.hasOwner)
    }
    acknowledgeReview(owner, id: fields["id"] as! String)
    XCTAssertFalse(owner.hasOwner)
    XCTAssertEqual(callbacks, 1)
    XCTAssertEqual(sessions.resets, 0)
    let attachment = XCTAttachment(data: sessions.renderedResponses.first!, uniformTypeIdentifier: "public.data")
    attachment.name = "native-approved-signing-response.cbor"; attachment.lifetime = .keepAlways; add(attachment)
  }

  func testApprovalOnlyExactProtectedReadCanSurviveInactivityAndBackgroundAlwaysRetires() {
    for background in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      var foreground = true
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, foreground: { foreground })
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let fields = completedReview(owner, registry: registry)
      let entered = expectation(description: "fresh protected read awaits authentication")
      let resume = DispatchSemaphore(value: 0)
      keychain.onCopy = { entered.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      let completed = expectation(description: "approval completes once")
      onMain { owner.approve(IOSVaultReviewApproval.parse(fields)!) {
        XCTAssertEqual($0.failure, background ? .cancelled : nil); completed.fulfill()
      } }
      wait(for: [entered], timeout: 8)
      onMain {
        foreground = false
        let handoff = coordinator.willResignActive(allowIdleReset: false)
        XCTAssertTrue(handoff)
        owner.interrupt(protectedReadHandoff: handoff)
        XCTAssertTrue(owner.hasOwner)
        XCTAssertTrue(sessions.renderedResponses.isEmpty)
        if background {
          owner.interrupt()
          coordinator.didEnterBackground(allowIdleReset: false)
        }
      }
      keychain.onCopy = nil
      resume.signal()
      onMain { foreground = true; coordinator.didBecomeActive() }
      wait(for: [completed], timeout: 8)
      if !background { onMain { owner.cancel(id: fields["id"] as! String) } }
      acknowledgeReview(owner, id: fields["id"] as! String)
      XCTAssertEqual(sessions.renderedResponses.count, background ? 0 : 1)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testApprovalOriginalDeadlineBoundsAuthenticationAndResponseConversion() {
    for point in 0...2 {
      let clock = VaultTestClock()
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, now: clock.now)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      let fields = completedReview(owner, registry: registry)
      if point == 0 { clock.set(220) }
      if point == 1 { keychain.onCopy = { clock.set(220) } }
      if point == 2 { sessions.afterRender = { clock.set(220) } }
      let done = expectation(description: "original approval deadline cannot renew")
      onMain { owner.approve(IOSVaultReviewApproval.parse(fields)!) {
        XCTAssertEqual($0.failure, .expired); done.fulfill()
      } }
      wait(for: [done], timeout: 8)
      acknowledgeReview(owner, id: fields["id"] as! String)
      XCTAssertEqual(sessions.begins, point == 0 ? 0 : 1)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testEmptyOrOversizedNativeSigningResponseCannotPublishReadiness() {
    for oversized in [false, true] {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      sessions.finishOverride = {
        let buffer = oversized ? seal_vault_dictionary().response : SealMobileBuffer(data: nil, len: 0)
        if oversized { XCTAssertGreaterThan(buffer.len, 1536) }
        return SealNativeFinishResult(status: 0, response: buffer)
      }
      let reviewed = reviewedSigningOperation()
      let rejected = expectation(description: "invalid response shape cannot signal readiness")
      onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) {
        XCTAssertEqual($0.failure, .native); rejected.fulfill()
      } }
      wait(for: [rejected], timeout: 8)
      XCTAssertTrue(sessions.renderedResponses.isEmpty)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      let replacement = seal_vault_create()
      XCTAssertEqual(replacement.status, 0)
      XCTAssertEqual(seal_vault_abort(replacement.lease), 0)
    }
  }

  func testMalformedNativeDisplayAllocationCannotPublishOrRetainLease() {
    for nonemptyFailure in [false, true] {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      signReady(coordinator)
      sessions.renderOverride = {
        let buffer = nonemptyFailure ? seal_vault_dictionary().response : SealMobileBuffer(data: nil, len: 0)
        return SealNativeDisplayResult(status: nonemptyFailure ? 9 : 0, display: buffer)
      }
      XCTAssertNil(render(coordinator, expected: .native))
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      let replacement = seal_vault_create()
      XCTAssertEqual(replacement.status, 0)
      XCTAssertEqual(seal_vault_abort(replacement.lease), 0)
    }
  }

  func testCancellationDuringConversionAndAfterNativeCommitWithholdsLateDisplay() {
    for afterCommit in [false, true] {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      signReady(coordinator)
      let entered = expectation(description: "response conversion worker paused")
      let resume = DispatchSemaphore(value: 0)
      let barrier = { entered.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      if afterCommit { sessions.afterRender = barrier } else { sessions.beforeRender = barrier }
      let terminal = expectation(description: "late display cannot publish")
      var callbacks = 0
      onMain { coordinator.renderSigningResponse {
        XCTAssertEqual($0.failure, .cancelled)
        callbacks += 1
        terminal.fulfill()
      } }
      wait(for: [entered], timeout: 8)
      let clean = expectation(description: "cleanup waits for conversion worker")
      var cleaned = false
      let started = IOSMonotonicClock.now()
      onMain {
        coordinator.cancel { XCTAssertNil($0.failure); cleaned = true; clean.fulfill() }
        XCTAssertTrue(coordinator.isBusy)
        coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) }
        coordinator.renderSigningResponse { XCTAssertEqual($0.failure, .busy) }
      }
      XCTAssertLessThan(IOSMonotonicClock.now() - started, 1)
      XCTAssertFalse(cleaned)
      resume.signal()
      wait(for: [terminal, clean], timeout: 8)
      XCTAssertEqual(callbacks, 1)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(sessions.begins, 1)
      let replacement = seal_vault_create()
      XCTAssertEqual(replacement.status, 0)
      XCTAssertEqual(seal_vault_abort(replacement.lease), 0)
    }
  }

  func testOriginalDeadlineDuringResponseConversionWithholdsOutputWithoutUiTimer() {
    for afterCommit in [false, true] {
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      signReady(coordinator, deadline: 150)
      if afterCommit { sessions.afterRender = { clock.set(150) } }
      else { sessions.beforeRender = { clock.set(150) } }
      XCTAssertNil(render(coordinator, expected: .expired))
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertFalse(coordinator.hasCleanupFault)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(sessions.begins, 1)
    }
  }

  func testConversionFailureUsesExactAbsentLeaseProofAndNeverGlobalReset() {
    for status in [UInt32(0), 5, 6, 9, 77] {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      signReady(coordinator)
      sessions.renderFailure = 9
      sessions.abortAfterRender = status != 0
      sessions.abortStatus = status == 0 ? nil : status
      let unknown = ![UInt32(0), 5, 6].contains(status)
      XCTAssertNil(render(coordinator, expected: unknown ? .storage : .native))
      XCTAssertEqual(coordinator.hasCleanupFault, unknown)
      XCTAssertFalse(coordinator.isBusy)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertEqual(sessions.begins, 1)
    }
  }

  func testResponsePublicationCanReentrantlyCancelWithoutRetainingDisplay() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    signReady(coordinator)
    let delivered = expectation(description: "display callback runs once")
    let cleaned = expectation(description: "reentrant cancel drains")
    var display: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain { coordinator.renderSigningResponse {
      XCTAssertNil($0.failure)
      display = try? $0.get()
      callbacks += 1
      coordinator.cancel { XCTAssertNil($0.failure); cleaned.fulfill() }
      XCTAssertNil(display?.withBytes { $0.count })
      delivered.fulfill()
    } }
    wait(for: [delivered, cleaned], timeout: 8)
    XCTAssertEqual(callbacks, 1)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testInvalidSigningDeadlinesCannotBeginOrRetrieve() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain {
      coordinator.didBecomeActive()
      let deadlines: [TimeInterval] = [99, 100, 220.01, .infinity, -.infinity, .nan]
      for deadline in deadlines {
        coordinator.finishSigning(binding: SealNativeBinding(), deadline: deadline) {
          XCTAssertEqual($0.failure, .expired)
        }
      }
    }
    XCTAssertEqual(sessions.begins, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertTrue(keychain.contexts.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testSigningOriginalDeadlineExpiresDuringProtectedReadWithoutUiTimer() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    keychain.onCopy = { clock.set(100.05) }
    let done = expectation(description: "late protected read cannot sign")
    onMain {
      coordinator.finishSigning(binding: reviewedBinding(), deadline: 100.05) {
        XCTAssertEqual($0.failure, .expired)
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, 1)
    XCTAssertFalse(coordinator.isBusy)
    let draft = seal_vault_create()
    XCTAssertEqual(draft.status, 0)
    XCTAssertEqual(seal_vault_abort(draft.lease), 0)
  }

  func testKnownBeginRejectionsNeverResetButUnknownStatusBlocksCustody() {
    let rejections: [(UInt32, IOSVaultFailure)] = [(1, .native), (2, .native), (3, .native),
      (4, .busy), (5, .expired), (7, .unavailable), (9, .storage), (100, .storage)]
    for (status, expected) in rejections {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      sessions.beginStatus = status
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain {
        coordinator.didBecomeActive()
        coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, expected)
        }
      }
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertTrue(keychain.contexts.isEmpty)
      XCTAssertEqual(coordinator.hasCleanupFault, expected == .storage)
      if expected == .storage {
        onMain { coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) } }
      }
    }
  }

  func testMalformedBeginStatusTokenPairsBlockBeforeProtectedRetrieval() {
    let statuses: [UInt32] = [0, 1, 2, 3, 4, 5, 7]
    for status in statuses {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      sessions.beginStatus = status
      sessions.beginHasToken = status != 0
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      onMain {
        coordinator.didBecomeActive()
        coordinator.finishSigning(binding: SealNativeBinding(), deadline: IOSMonotonicClock.now() + 120) {
          XCTAssertEqual($0.failure, .storage)
        }
        coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) }
      }
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertTrue(keychain.contexts.isEmpty)
      XCTAssertTrue(coordinator.hasCleanupFault)
      XCTAssertFalse(coordinator.isBusy)
    }
  }

  func testNativeRecoveryControlsRestoreExportAndSignTheOriginalRequest() throws {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let done = expectation(description: "native restore controls protect the fixture")
    let shown = expectation(description: "native recovery presented")
    var ui: NativeRecoveryTestUI?
    var failure: Error?
    onMain {
      coordinator.didBecomeActive()
      let root = try! coordinator.storageGate.reserveOwner()
      let controller = IOSRecoveryViewController(testMode: .restore,
        committer: IOSRecoveryVaultCommitter(coordinator: coordinator,
          storageOwner: root), capture: { .safe }) { result in
          XCTAssertNil(result.failure); root.close(); done.fulfill()
        }
      do {
        ui = try NativeRecoveryTestUI(controller, shown: { shown.fulfill() })
      } catch { failure = error; controller.close() }
    }
    defer { onMain { ui?.hide() } }
    if let failure { throw failure }
    wait(for: [shown], timeout: 8)
    onMain {
      do {
        let restore = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
        restore.name = "native-recovery-restore.png"; restore.lifetime = .keepAlways; add(restore)
        try ui!.restoreAndConfirm()
        let confirm = XCTAttachment(data: ui!.capture(), uniformTypeIdentifier: "public.png")
        confirm.name = "native-recovery-confirm.png"; confirm.lifetime = .keepAlways; add(confirm)
        try ui!.click("Protect vault")
      } catch { failure = error; ui?.controller.close() }
    }
    if let failure { throw failure }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
    let signed = expectation(description: "restored native vault signs original PCZT")
    let reviewed = reviewedSigningOperation()
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
      XCTAssertNil(result.failure); signed.fulfill()
    } }
    wait(for: [signed], timeout: 8)
    let handle = render(coordinator)
    XCTAssertEqual(sessions.renderedResponses.count, 1)
    let response = try XCTUnwrap(sessions.renderedResponses.first)
    let attachment = XCTAttachment(data: response, uniformTypeIdentifier: "public.data")
    attachment.name = "native-recovery-signing-response.cbor"; attachment.lifetime = .keepAlways; add(attachment)
    discard(coordinator)
    XCTAssertNil(handle?.withBytes { $0.count })
  }

  func testOriginalDeadlineGatesReadAndCommitWithoutRunningTheUITimer() {
    let clock = VaultTestClock()
    let lifetime = IOSVaultLifetime(now: clock.now)
    lifetime.didBecomeActive()
    let ticket = lifetime.reserve(deadline: 100.1)!
    clock.set(100.1)
    XCTAssertEqual(lifetime.currentFailure(ticket), .expired)
    XCTAssertFalse(lifetime.beginProtectedRead(ticket))
    XCTAssertNil(lifetime.commitIfActive(ticket) { XCTFail("Expired material must not persist") })
    XCTAssertFalse(lifetime.finishIfActive(ticket))
    lifetime.cancel(ticket)
    XCTAssertNil(lifetime.reserve(deadline: 100.1))
  }

  func testConfirmationCannotPersistAfterOriginalRecoveryDeadline() {
    let keychain = SyntheticVaultKeychain()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now,
                                          beforeCreateCommit: { clock.set(100.2) })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    let done = expectation(description: "original recovery deadline preserved")
    onMain {
      answers.withUnsafeBytes { bytes in
        XCTAssertTrue(coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: 100.1) { result in
          XCTAssertEqual(result.failure, .expired)
          done.fulfill()
        })
      }
    }
    wait(for: [done], timeout: 8)
    XCTAssertTrue(keychain.additionMetadata.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testCancelDuringConfirmationWaitsForCleanupAndBlocksReplacement() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    sessions.abortStatus = 9
    sessions.resetSucceeds = false
    let derived = expectation(description: "worker derivation complete")
    let release = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeCreateCommit: { derived.fulfill(); _ = release.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    var callbacks = 0
    let cancelled = expectation(description: "terminal storage failure")
    onMain {
      answers.withUnsafeBytes { bytes in
        coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .storage)
          callbacks += 1
        }
      }
    }
    wait(for: [derived], timeout: 8)
    let started = IOSMonotonicClock.now()
    onMain {
      coordinator.cancel { result in
        XCTAssertEqual(result.failure, .storage)
        cancelled.fulfill()
      }
      XCTAssertTrue(coordinator.isBusy)
      coordinator.exportAccount { XCTAssertEqual($0.failure, .busy) }
    }
    XCTAssertLessThan(IOSMonotonicClock.now() - started, 1)
    XCTAssertEqual(callbacks, 0)
    release.signal()
    wait(for: [cancelled], timeout: 8)
    onMain {
      XCTAssertTrue(coordinator.hasCleanupFault)
      coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) }
      XCTAssertEqual(callbacks, 1)
    }
    XCTAssertEqual(sessions.resets, 1)
    XCTAssertTrue(keychain.additionMetadata.isEmpty)
    XCTAssertTrue(keychain.contexts.isEmpty)
  }

  func testUnknownAbortRequiresOneVerifiedResetBeforeCleanCancellation() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    sessions.abortStatus = 6
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    let done = expectation(description: "native cancellation acknowledged")
    onMain {
      answers.withUnsafeBytes { bytes in
        coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, .cancelled)
          done.fulfill()
        }
      }
      coordinator.cancel()
      XCTAssertTrue(coordinator.isBusy)
    }
    wait(for: [done], timeout: 8)
    XCTAssertEqual(sessions.resets, 1)
    XCTAssertFalse(coordinator.hasCleanupFault)
    create(coordinator)
    XCTAssertEqual(export(coordinator), currentAccountPairingDisplayFixture())
  }

  func testBackgroundDuringPendingCleanupCannotStartAnUnacknowledgedSecondReset() {
    let sessions = FaultVaultSessions()
    sessions.resetSucceeds = false
    let derived = expectation(description: "confirmation worker paused")
    let release = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeCreateCommit: { derived.fulfill(); _ = release.wait(timeout: .now() + 8) })
    onMain { coordinator.didBecomeActive() }
    let (token, answers) = draft()
    let done = expectation(description: "failed cleanup acknowledged once")
    onMain {
      answers.withUnsafeBytes { bytes in
        coordinator.createConfirmedDraft(token: token, answers: bytes, deadline: IOSMonotonicClock.now() + 300) {
          XCTAssertEqual($0.failure, .storage)
          done.fulfill()
        }
      }
    }
    wait(for: [derived], timeout: 8)
    onMain {
      coordinator.cancel()
      XCTAssertEqual(sessions.resets, 1)
      sessions.resetSucceeds = true
      coordinator.didEnterBackground()
      XCTAssertEqual(sessions.resets, 1)
      XCTAssertTrue(coordinator.isBusy)
    }
    release.signal()
    wait(for: [done], timeout: 8)
    XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertEqual(sessions.resets, 1)
  }

  func testViewingKeyBackgroundRetirementAlsoClearsAnExistingGenericReview() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    _ = reviewedBinding()
    let done = expectation(description: "viewing key delivered")
    onMain { coordinator.exportAccount { result in
      XCTAssertNil(result.failure)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain { coordinator.didEnterBackground() }
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.resets, 1)
    XCTAssertEqual(nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
      "request": fixture("request", "cbor").hex])["ok"] as? Bool, true)
  }

  func testCompletedInactiveCleanupIsNotRepeatedByBackgroundOrDuplicateCallbacks() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let delivered = expectation(description: "account reveal ready")
    onMain { coordinator.exportAccount { _ in delivered.fulfill() } }
    wait(for: [delivered], timeout: 8)
    onMain { XCTAssertFalse(coordinator.willResignActive()) }
    awaitCleanup(coordinator)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didEnterBackground()
      XCTAssertFalse(coordinator.willResignActive())
      XCTAssertEqual(sessions.resets, 1)
      coordinator.didBecomeActive()
      coordinator.didEnterBackground()
      XCTAssertEqual(sessions.resets, 2)
    }
  }

  func testFailedRespondedLeaseCleanupErasesRetainedHandleAndLatchesStorageFault() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let done = expectation(description: "native response owned")
    let reviewed = reviewedSigningOperation()
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: reviewed.deadline) { result in
      XCTAssertNil(result.failure)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    let handle = render(coordinator)
    XCTAssertNotNil(handle?.withBytes { $0.count })
    sessions.abortStatus = 9
    sessions.resetSucceeds = false
    discard(coordinator, expected: .storage)
    XCTAssertNil(handle?.withBytes { $0.count })
    XCTAssertTrue(coordinator.hasCleanupFault)
    onMain { coordinator.exportAccount { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
  }

  func testBackgroundErasesDeliveredViewingKeyHandleWithoutSecondCompletion() {
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let done = expectation(description: "viewing-key owner delivered once")
    var handle: IOSVaultDisplayBuffer?
    var callbacks = 0
    onMain { coordinator.exportAccount { result in
      handle = try? result.get()
      callbacks += 1
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      XCTAssertNil(handle?.withBytes { $0.count })
    }
    awaitCleanup(coordinator)
    XCTAssertEqual(callbacks, 1)
  }

  func testCustodyAdmissionTicketIncludesTransitionAndRejectsStaleScanAdoption() {
    let admission = IOSRustAdmission()
    let previous = admission.ticket()
    let captured = admission.transitionWithTicket { $0 }
    XCTAssertFalse(admission.isCurrent(previous))
    XCTAssertTrue(admission.isCurrent(captured))
    XCTAssertEqual(admission.dispatch(captured) { 7 }, 7)
    admission.transition {}
    var adopted = false
    XCTAssertNil(admission.dispatch(captured) { adopted = true })
    XCTAssertFalse(adopted)
  }

  func testProtectedScanReturnsOnlyNativeHandleAndPreservesOriginalDeadline() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let owner = scan(coordinator, deadline: 220)!
    XCTAssertEqual(owner.deadline, 220)
    let handle = owner.copyHandle()!
    XCTAssertEqual(withUnsafeBytes(of: handle.bytes) { $0.count }, 32)
    XCTAssertEqual(seal_native_status(handle), 6)
    XCTAssertEqual(keychain.readPolicies.last?.reuse, 0)
    XCTAssertEqual(keychain.readPolicies.last?.reason, "Authenticate to review a request for this account.")
    XCTAssertEqual(nativeJSON(["op": "scanbegin", "account": fixture("account-export", "cbor").hex])["error"] as? String, "session_pending")
    XCTAssertEqual(seal_vault_create().status, 4)
    XCTAssertTrue(coordinator.isBusy)
    awaitCleanup(coordinator)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
  }

  func testProtectedScanTransfersExactOwnershipWithoutGlobalReset() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    onMain { coordinator.transferReviewScan(handle: SealNativeToken()) { XCTAssertEqual($0.failure, .cancelled) } }
    XCTAssertNotNil(owner.copyHandle())
    XCTAssertTrue(coordinator.isBusy)
    let transferred = expectation(description: "protected read drained without reset")
    onMain { coordinator.transferReviewScan(handle: handle) { result in
      XCTAssertNil(result.failure)
      transferred.fulfill()
    } }
    wait(for: [transferred], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(nativeJSON(["op": "scanbegin", "account": fixture("account-export", "cbor").hex])["error"] as? String, "session_pending")
    XCTAssertEqual(seal_native_cancel_handle(handle), 0)
    let replacement = scan(coordinator)!
    let nextHandle = replacement.copyHandle()!
    XCTAssertNotEqual(withUnsafeBytes(of: handle.bytes) { Data($0) }, withUnsafeBytes(of: nextHandle.bytes) { Data($0) })
    XCTAssertEqual(seal_native_cancel_handle(handle), 2)
    XCTAssertNotNil(replacement.copyHandle())
    XCTAssertEqual(seal_vault_create().status, 4)
    awaitCleanup(coordinator)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testRejectedProtectedScanPreservesStorageAndAnOccupiedRequest() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    keychain.copyFailure = errSecAuthFailed
    XCTAssertNil(scan(coordinator, expected: .denied))
    keychain.copyFailure = nil
    for length in [0, 79, 80, 81] {
      keychain.replaceSyntheticRecord(Data(repeating: 255, count: length))
      XCTAssertNil(scan(coordinator, expected: .custodyCorrupt))
    }
    let (token, answers) = draft()
    let confirmed = answers.withUnsafeBytes { seal_vault_confirm(token, $0.baseAddress, $0.count) }
    defer { seal_mobile_free(confirmed.response) }
    XCTAssertEqual(confirmed.status, 0)
    keychain.replaceSyntheticRecord(Data(bytes: confirmed.response.data!, count: confirmed.response.len))
    let binding = reviewedBinding()
    XCTAssertNil(scan(coordinator, expected: .native))
    let original = seal_native_begin(binding)
    XCTAssertEqual(original.status, 0)
    XCTAssertEqual(seal_native_abort(original.lease, 1), 0)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.hasCleanupFault)
    let owner = scan(coordinator)!
    XCTAssertNotNil(owner.copyHandle())
    awaitCleanup(coordinator)
  }

  func testBackgroundBeforeScanAdoptionRejectsLateProtectedCopyUntilDrain() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let reading = expectation(description: "protected read pending")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    let cancelled = expectation(description: "late read rejected after drain")
    onMain { coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
      XCTAssertEqual(result.failure, .cancelled)
      cancelled.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didBecomeActive()
      coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .busy) }
    }
    keychain.onCopy = nil
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(sessions.cancellations, 0)
    XCTAssertEqual(sessions.resets, 0)
    let replacement = scan(coordinator)!
    XCTAssertNotNil(replacement.copyHandle())
    awaitCleanup(coordinator)
  }

  func testBackgroundAfterNativeScanAdoptionCancelsExactHandleBeforeReplacement() {
    let sessions = FaultVaultSessions()
    let derived = expectation(description: "native scan adopted before main delivery")
    let resume = DispatchSemaphore(value: 0)
    var first = true
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeReviewDelivery: {
        if first { first = false; derived.fulfill(); _ = resume.wait(timeout: .now() + 8) }
      })
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let cancelled = expectation(description: "exact late scan cleanup acknowledged")
    onMain { coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { result in
      XCTAssertEqual(result.failure, .cancelled)
      cancelled.fulfill()
    } }
    wait(for: [derived], timeout: 8)
    XCTAssertEqual(seal_vault_create().status, 4)
    onMain {
      coordinator.didEnterBackground()
      coordinator.didBecomeActive()
      coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .busy) }
    }
    resume.signal()
    wait(for: [cancelled], timeout: 8)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    let replacement = scan(coordinator)!
    XCTAssertNotNil(replacement.copyHandle())
    awaitCleanup(coordinator)
  }

  func testScanDeadlineBeforeOrAfterNativeAdoptionDoesNotWaitForTimer() {
    for afterAdoption in [false, true] {
      let keychain = SyntheticVaultKeychain()
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions,
        beforeReviewDelivery: { if afterAdoption { clock.set(220) } })
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      if !afterAdoption { keychain.onCopy = { clock.set(220) } }
      XCTAssertNil(scan(coordinator, deadline: 220, expected: .expired))
      XCTAssertEqual(sessions.cancellations, afterAdoption ? 1 : 0)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(coordinator.isBusy)
      let draft = seal_vault_create()
      XCTAssertEqual(draft.status, 0)
      XCTAssertEqual(seal_vault_abort(draft.lease), 0)
    }
  }

  func testDeliveredScanCannotTransferAfterOriginalDeadline() {
    let clock = VaultTestClock()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let owner = scan(coordinator, deadline: 220)!
    let handle = owner.copyHandle()!
    clock.set(220)
    let done = expectation(description: "expired transfer cleans originating handle")
    onMain { coordinator.transferReviewScan(handle: handle) { result in
      XCTAssertEqual(result.failure, .expired)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    XCTAssertNil(owner.copyHandle())
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testUnconfirmedScanCleanupLatchesFaultWithoutResetFallback() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let owner = scan(coordinator)!
    let handle = owner.copyHandle()!
    sessions.cancelStatus = 9
    awaitCleanup(coordinator, expected: .storage)
    XCTAssertTrue(coordinator.hasCleanupFault)
    XCTAssertNotNil(owner.copyHandle())
    onMain { coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 120) { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
    sessions.cancelStatus = nil
    XCTAssertTrue(owner.close())
    XCTAssertEqual(seal_native_status(handle), 6)
    XCTAssertTrue(coordinator.hasCleanupFault)
  }

  func testInvalidScanResultsNeverResolveCleanupUncertainty() {
    for (status, nonzero) in [(UInt32(0), false), (5, false), (1, true), (9, true)] {
      var cancelled = 0
      let owner = IOSVaultScanHandleOwner(deadline: 220) { _ in cancelled += 1; return 0 }
      XCTAssertTrue(owner.beginAdoption())
      var result = SealVaultScanResult()
      result.status = status
      if nonzero { withUnsafeMutableBytes(of: &result.handle.bytes) { $0.initializeMemory(as: UInt8.self, repeating: 7) } }
      XCTAssertEqual(owner.accept(result).failure, .storage)
      XCTAssertNil(owner.copyHandle())
      XCTAssertFalse(owner.close())
      XCTAssertEqual(cancelled, nonzero ? 1 : 0)
      XCTAssertFalse(owner.close())
      XCTAssertEqual(cancelled, nonzero ? 1 : 0)
    }
    for (status, failure): (UInt32, IOSVaultFailure) in [
      (1, .native), (4, .native), (9, .native), (11, .networkMismatch), (12, .adoptionRequired),
    ] {
      let owner = IOSVaultScanHandleOwner(deadline: 220) { _ in XCTFail("Rejected input has no handle to cancel"); return 9 }
      XCTAssertTrue(owner.beginAdoption())
      var result = SealVaultScanResult()
      result.status = status
      XCTAssertEqual(owner.accept(result).failure, failure)
      XCTAssertTrue(owner.close())
    }
  }

  func testCameraRegistryRejectsOccupiedScanAndStaleViewAfterReplacement() {
    let registry = IOSCameraAdmissionRegistry()
    let first = String(repeating: "a", count: 64)
    let second = String(repeating: "b", count: 64)
    XCTAssertTrue(registry.beginScan(first, purpose: .requestReview))
    XCTAssertFalse(registry.beginScan(second, purpose: .requestReview))
    let old = registry.reserve(viewId: 1, handle: first)!
    var closed = 0
    XCTAssertTrue(registry.attach(old) { closed += 1 })
    XCTAssertFalse(registry.attach(old) { XCTFail("Duplicate attachment") })
    XCTAssertNil(registry.reserve(viewId: 2, handle: first))
    registry.invalidate()?()
    XCTAssertEqual(closed, 1)
    XCTAssertTrue(registry.beginScan(second, purpose: .requestReview))
    let replacement = registry.reserve(viewId: 1, handle: second)!
    XCTAssertTrue(registry.attach(replacement) { closed += 1 })
    XCTAssertFalse(registry.isActive(old))
    XCTAssertFalse(registry.release(old))
    XCTAssertFalse(registry.complete(old))
    XCTAssertFalse(registry.attach(old) {})
    XCTAssertNil(registry.clearHandle(first))
    XCTAssertTrue(registry.isActive(replacement))
    XCTAssertEqual(closed, 1)
    XCTAssertTrue(registry.complete(replacement))
    XCTAssertFalse(registry.release(replacement))
    XCTAssertFalse(registry.hasOwner)
  }

  func testReviewOwnerRequiresRevocationThenExactHiddenAcknowledgement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    var events: [String] = []
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions) { id in events.append("shield:\(id)") }
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let first = startReview(owner, id: "first")!
    let camera = registry.reserve(viewId: 7, handle: first)!
    XCTAssertTrue(registry.attach(camera) { events.append("camera-closed") })
    onMain {
      owner.acknowledgeHidden(id: "first") { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.allowsCamera(first))
      owner.start(id: "second") { XCTAssertEqual($0.failure, .busy) }
      XCTAssertTrue(owner.cancel(id: "first"))
      XCTAssertTrue(owner.hasOwner)
      XCTAssertTrue(owner.requiresPrivacyCover)
      XCTAssertEqual(events, ["shield:first", "camera-closed"])
      owner.acknowledgeHidden(id: "stale") { XCTAssertEqual(try? $0.get(), false) }
      XCTAssertTrue(owner.hasOwner)
      XCTAssertFalse(owner.allowsCamera(first))
    }
    acknowledgeReview(owner, id: "first")
    XCTAssertFalse(owner.hasOwner)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
    let second = startReview(owner, id: "second")!
    onMain {
      XCTAssertFalse(owner.cancel(id: "first"))
      owner.acknowledgeHidden(id: "first") { XCTAssertEqual(try? $0.get(), false) }
      XCTAssertTrue(owner.allowsCamera(second))
      XCTAssertTrue(owner.cancel(id: "second"))
    }
    acknowledgeReview(owner, id: "second")
    XCTAssertEqual(sessions.cancellations, 2)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerLifecycleCancelsExactRequestWithoutIdleReset() {
    for reviewing in [false, true] {
      let sessions = FaultVaultSessions()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
      onMain { coordinator.didBecomeActive() }
      create(coordinator)
      let handle = startReview(owner, id: "current")!
      let camera = registry.reserve(viewId: 4, handle: handle)!
      onMain {
        if reviewing { XCTAssertTrue(owner.completeReview(handle, binding: reviewBinding(handle)) { registry.complete(camera) }) }
        XCTAssertFalse(coordinator.willResignActive(allowIdleReset: false))
        owner.interrupt()
        coordinator.didEnterBackground(allowIdleReset: false)
        owner.interrupt()
        coordinator.didEnterBackground(allowIdleReset: false)
        XCTAssertTrue(owner.requiresPrivacyCover)
      }
      acknowledgeReview(owner, id: "current")
      XCTAssertEqual(sessions.cancellations, 1)
      XCTAssertEqual(sessions.resets, 0)
      XCTAssertFalse(owner.hasCleanupFault)
      onMain { coordinator.didBecomeActive() }
      _ = startReview(owner, id: "replacement")
      onMain { XCTAssertFalse(owner.cancel(id: "current")); owner.cancel(id: "replacement") }
      acknowledgeReview(owner, id: "replacement")
    }
  }

  func testCompletedReviewOwnsBindingAndRejectsReentrantHandoffUntilRetirement() {
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let handle = startReview(owner, id: "current")!
    let camera = registry.reserve(viewId: 10, handle: handle)!
    XCTAssertTrue(registry.attach(camera) {})
    let binding = reviewBinding(handle)
    let duplicate = reviewBinding(handle)
    onMain {
      XCTAssertTrue(owner.completeReview(handle, binding: binding) {
        XCTAssertFalse(owner.completeReview(handle, binding: duplicate) { XCTFail("Reentrant completion"); return false })
        return registry.complete(camera)
      })
      XCTAssertNil(duplicate.withBinding { _ in true })
      XCTAssertNotNil(binding.withBinding { _ in true })
      XCTAssertFalse(owner.allowsCamera(handle))
      XCTAssertTrue(owner.cancel(id: "current"))
      XCTAssertNil(binding.withBinding { _ in true })
    }
    acknowledgeReview(owner, id: "current")
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerAuthInactivityPreservesOriginalDeadlineAndWaitsForActiveScene() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let clock = VaultTestClock()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    var foreground = true
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, now: clock.now, foreground: { foreground })
    onMain { coordinator.didBecomeActive() }
    create(coordinator, deadline: 400)
    let reading = expectation(description: "Keychain read owns the expected handoff")
    let resume = DispatchSemaphore(value: 0)
    keychain.onCopy = { reading.fulfill(); _ = resume.wait(timeout: .now() + 8) }
    let published = expectation(description: "active scene receives the original scan")
    var handle: String?
    onMain { owner.start(id: "current") { result in
      XCTAssertNil(result.failure); handle = try? result.get(); published.fulfill()
    } }
    wait(for: [reading], timeout: 8)
    onMain {
      foreground = false
      XCTAssertTrue(coordinator.willResignActive(allowIdleReset: false))
      owner.interrupt(protectedReadHandoff: true)
      XCTAssertTrue(owner.hasOwner)
      XCTAssertFalse(owner.requiresPrivacyCover)
    }
    keychain.onCopy = nil
    resume.signal()
    let deferred = expectation(description: "read finishes while scene is inactive")
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { XCTAssertNil(handle); deferred.fulfill() }
    wait(for: [deferred], timeout: 8)
    onMain { foreground = true; clock.set(219); coordinator.didBecomeActive() }
    wait(for: [published], timeout: 8)
    onMain {
      XCTAssertTrue(owner.allowsCamera(handle!))
      clock.set(220)
      XCTAssertFalse(owner.allowsCamera(handle!))
      XCTAssertTrue(owner.requiresPrivacyCover)
    }
    acknowledgeReview(owner, id: "current")
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerTransferDrainCancellationSuppressesPublicationAndWaitsForCleanup() {
    let sessions = FaultVaultSessions()
    let draining = expectation(description: "transfer releases protected custody on its worker")
    let resume = DispatchSemaphore(value: 0)
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), sessions: sessions,
      beforeScanTransferDrain: { draining.fulfill(); _ = resume.wait(timeout: .now() + 8) })
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let cancelled = expectation(description: "start never publishes after revocation")
    onMain { owner.start(id: "current") { result in
      XCTAssertEqual(result.failure, .cancelled); cancelled.fulfill()
    } }
    wait(for: [draining], timeout: 8)
    var acknowledged = false
    let ack = expectation(description: "hidden ACK waits for serial custody drain")
    onMain {
      owner.interrupt()
      owner.acknowledgeHidden(id: "current") { result in
        XCTAssertEqual(try? result.get(), true); acknowledged = true; ack.fulfill()
      }
      XCTAssertTrue(coordinator.isBusy)
      XCTAssertTrue(owner.hasOwner)
      XCTAssertFalse(acknowledged)
      owner.start(id: "replacement") { XCTAssertEqual($0.failure, .busy) }
    }
    resume.signal()
    wait(for: [cancelled, ack], timeout: 8)
    XCTAssertFalse(owner.hasOwner)
    XCTAssertFalse(registry.hasOwner)
    XCTAssertEqual(sessions.cancellations, 1)
    XCTAssertEqual(sessions.resets, 0)
  }

  func testReviewOwnerFinalCameraCommitRechecksDeadlineAndReentrantRevocation() {
    for deadlineCrossing in [false, true] {
      let sessions = FaultVaultSessions()
      let clock = VaultTestClock()
      let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), now: clock.now, sessions: sessions)
      let registry = IOSCameraAdmissionRegistry()
      let owner = reviewOwner(coordinator, registry: registry, sessions: sessions, now: clock.now)
      onMain { coordinator.didBecomeActive() }
      create(coordinator, deadline: 400)
      let handle = startReview(owner, id: "current")!
      let camera = registry.reserve(viewId: 3, handle: handle)!
      onMain {
        XCTAssertFalse(owner.completeReview(handle, binding: reviewBinding(handle)) {
          XCTAssertTrue(registry.complete(camera))
          if deadlineCrossing { clock.set(220) } else { owner.interrupt() }
          return true
        })
        XCTAssertTrue(owner.hasOwner)
        XCTAssertTrue(owner.requiresPrivacyCover)
        XCTAssertFalse(owner.allowsCamera(handle))
      }
      acknowledgeReview(owner, id: "current")
      XCTAssertEqual(sessions.cancellations, 1)
      XCTAssertEqual(sessions.resets, 0)
    }
  }

  func testReviewOwnerOccupiedCameraRejectsBeforeKeychainAndCleanupFaultNeverResets() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), sessions: sessions)
    let registry = IOSCameraAdmissionRegistry()
    let owner = reviewOwner(coordinator, registry: registry, sessions: sessions)
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let existing = nativeJSON(["op": "scanbegin", "account": fixture("account-export", "cbor").hex])["handle"] as! String
    XCTAssertTrue(registry.beginScan(existing, purpose: .requestReview))
    onMain { owner.start(id: "rejected") { XCTAssertEqual($0.failure, .busy) } }
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual(nativeJSON(["op": "cancel", "handle": existing])["ok"] as? Bool, true)
    registry.clearHandle(existing)?()
    _ = startReview(owner, id: "current")
    sessions.cancelStatus = 9
    onMain { owner.cancel(id: "current") }
    acknowledgeReview(owner, id: "current", expected: .storage)
    XCTAssertTrue(owner.hasCleanupFault)
    XCTAssertTrue(owner.requiresPrivacyCover)
    onMain { owner.start(id: "replacement") { XCTAssertEqual($0.failure, .storage) } }
    XCTAssertEqual(sessions.resets, 0)
    sessions.cancelStatus = nil
    _ = nativeJSON(["op": "reset"])
  }

  func testNativeReviewChannelRequiresPermissionAndSeparateHiddenAck() {
    let keychain = SyntheticVaultKeychain()
    let sessions = FaultVaultSessions()
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    var permitted = false
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { permitted })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "a", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    XCTAssertEqual((bridgeCall(messenger, "startVaultReviewScan", arguments) as? FlutterError)?.code, "vault_unavailable")
    XCTAssertTrue(keychain.readPolicies.isEmpty)
    XCTAssertEqual((bridgeCall(messenger, "startVaultReviewScan", ["version": true, "id": id]) as? FlutterError)?.code, "invalid_argument")
    permitted = true
    let reply = bridgeCall(messenger, "startVaultReviewScan", arguments) as! [String: Any]
    XCTAssertEqual(Set(reply.keys), ["version", "id", "handle"])
    XCTAssertEqual(reply["id"] as? String, id)
    let handle = reply["handle"] as! String
    XCTAssertTrue(IOSQrFrameValidator.isValidHandle(handle))
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? FlutterError)?.code, "vault_busy")
    let reset = FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: ["op": "reset"]))
    XCTAssertEqual((bridgeCall(messenger, "nativeCall", reset) as? FlutterError)?.code, "session_pending")
    var events: [String] = []
    let shield = NotificationCenter.default.addObserver(forName: NativeBridge.accountDisplayRevoked,
      object: nil, queue: .main) { _ in events.append("shield") }
    defer { NotificationCenter.default.removeObserver(shield) }
    messenger.outbound = { call in
      XCTAssertEqual(call.method, "privacyRevoked")
      let event = call.arguments as! [String: Any]
      XCTAssertEqual(event["kind"] as? String, "reviewScan")
      XCTAssertEqual(event["id"] as? String, id)
      events.append("revoked")
    }
    var camera: IOSCameraAdmission!
    onMain {
      camera = bridge.reserveCamera(viewId: 8, handle: handle)
      XCTAssertNotNil(camera)
      XCTAssertTrue(bridge.attachCamera(camera) { events.append("camera-closed") })
      XCTAssertTrue(bridge.canStartCamera(camera))
    }
    XCTAssertEqual((bridgeCall(messenger, "cancelVaultReviewScan", arguments) as? [String: Any])?["status"] as? String, "revoked")
    onMain {
      XCTAssertTrue(bridge.requiresPrivacyCover)
      XCTAssertFalse(bridge.canStartCamera(camera))
    }
    XCTAssertEqual(events, ["shield", "revoked", "camera-closed"])
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover); XCTAssertFalse(bridge.hasPrivatePresentation) }
    XCTAssertEqual(sessions.resets, 0)
  }

  func testLinkedTexSharedSpendUsesFreshProtectedReviewAndSignThenExactResponseAck() {
    guard seal_signer_network() == 2 else { return }
    let keychain = SyntheticVaultKeychain()
    let gate = IOSVaultStorageGate()
    let vault = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate
    )
    onMain { vault.didBecomeActive() }
    create(vault)
    var canonicalResponse: Data?
    vault.beforeSharedSpendResponseRender = { canonicalResponse = Data(buffer: $0) }

    var events: [[String: Any]] = []
    let coordinator = IOSSharedSpendCoordinator(
      foreground: { true },
      review: { handle, deadline, owner, completion in
        vault.withStorageOwner(owner) {
          vault.reviewSharedSpend(handle: handle, deadline: deadline, completion: completion)
        }
      },
      finish: { binding, deadline, owner, completion in
        vault.withStorageOwner(owner) {
          vault.finishSharedSpend(binding: binding, deadline: deadline, completion: completion)
        }
      },
      render: { lease, response, binding, deadline, owner, completion in
        vault.withStorageOwner(owner) {
          vault.renderSharedSpend(
            lease: lease, response: response, binding: binding,
            deadline: deadline, completion: completion
          )
        }
      },
      cancelProtected: { vault.cancel(completion: $0) },
      abortHandle: seal_native_cancel_handle,
      abortLease: { seal_native_abort($0, 1) },
      clearCamera: { _ in }, event: { events.append($0) }
    )

    var begin = seal_spend_scan_begin()
    defer { withUnsafeMutableBytes(of: &begin.handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    XCTAssertEqual(begin.status, 0)
    let id = String(repeating: "9", count: 64)
    var handle = ""
    onMain {
      handle = try! coordinator.adopt(
        id: id, begin: begin, storageOwner: try! gate.reserveOwner()
      ).get().handle
    }
    let fixture = try! JSONSerialization.jsonObject(
      with: linkedTexFixture("request-frames", "json")
    ) as! [String: Any]
    var terminal = SealSpendScanResult()
    for frame in fixture["frames"] as! [String] {
      let bytes = Array(frame.utf8)
      terminal = bytes.withUnsafeBufferPointer {
        seal_spend_scan_frame(begin.handle, $0.baseAddress, $0.count)
      }
      onMain { XCTAssertNotNil(coordinator.acceptFrame(terminal, handle: handle)) }
    }
    XCTAssertEqual(terminal.status, 0)
    XCTAssertEqual(seal_request_profile(begin.handle), 2)
    onMain {
      XCTAssertTrue(coordinator.cameraStopped(
        handle: handle, nativeStatus: seal_spend_camera_stopped(begin.handle)
      ) { true })
    }

    let reviewed = expectation(description: "linked TEX review authenticated")
    onMain { coordinator.acknowledgeHidden(id: id) { result in
      XCTAssertNotNil(try? result.get()); reviewed.fulfill()
    } }
    wait(for: [reviewed], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, 1)
    XCTAssertEqual(keychain.readPolicies.first?.reuse, 0)
    XCTAssertTrue(keychain.readPolicies.first?.reason.contains("review") == true)
    let reviewEvent = events.last!
    let result = reviewEvent["result"] as! [String: Any]
    XCTAssertEqual(result["profile"] as? String, "linked_tex_v1")
    let binding = result["binding"] as! [String: Any]
    XCTAssertEqual(Set(binding.keys), ["profile", "handle", "linkedDigest", "reviewHash"])

    var changed = binding
    changed["reviewHash"] = String(repeating: "0", count: 64)
    var changedFailure: IOSVaultFailure?
    onMain { coordinator.finish(id: id, binding: changed) { changedFailure = $0.failure } }
    XCTAssertEqual(changedFailure, .native)
    XCTAssertEqual(keychain.readPolicies.count, 1, "Changed binding must fail before signing authentication")

    let signed = expectation(description: "linked TEX pair signed and rendered")
    var response: [String: Any]?
    onMain { coordinator.finish(id: id, binding: binding) { outcome in
      response = try? outcome.get(); signed.fulfill()
    } }
    wait(for: [signed], timeout: 8)
    let responseEvidence = try! XCTUnwrap(canonicalResponse)
    let attachment = XCTAttachment(data: responseEvidence, uniformTypeIdentifier: "public.data")
    attachment.name = "native-linked-tex-signing-response.cbor"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertEqual(keychain.readPolicies.count, 2)
    XCTAssertNotEqual(keychain.readPolicies[0].context, keychain.readPolicies[1].context)
    XCTAssertEqual(keychain.readPolicies[1].reuse, 0)
    XCTAssertTrue(keychain.readPolicies[1].reason.contains("sign") == true)
    let displayId = response!["displayId"] as! String
    let frameCount = response!["frameCount"] as! Int
    XCTAssertGreaterThan(frameCount, 0)
    onMain {
      for index in 0..<frameCount {
        let frame = try! coordinator.frame(id: id, displayId: displayId, index: index).get()
        XCTAssertEqual(frame["displayId"] as? String, displayId)
        XCTAssertNotNil(frame["modules"] as? String)
      }
    }

    let concealed = expectation(description: "exact linked TEX response retired")
    onMain {
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: id, displayId: displayId) { outcome in
        XCTAssertEqual(try? outcome.get(), true); concealed.fulfill()
      })
    }
    wait(for: [concealed], timeout: 8)
    XCTAssertFalse(coordinator.hasOwner)
    XCTAssertFalse(gate.hasForeignOwner(nil))
    var replacement = seal_spend_scan_begin()
    XCTAssertEqual(replacement.status, 0)
    XCTAssertEqual(seal_native_cancel_handle(replacement.handle), 0)
    withUnsafeMutableBytes(of: &replacement.handle) {
      _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
    }
  }

  func testTransparentOperationUsesActualCABIWithFreshProtectedReviewAndSign() {
    guard seal_signer_network() == 2 else { return }
    let keychain = SyntheticVaultKeychain()
    let gate = IOSVaultStorageGate()
    let vault = IOSVaultCoordinator(
      testKeychain: keychain, testExpectations: SyntheticVaultExpectations(), storageGate: gate
    )
    onMain { vault.didBecomeActive() }
    create(vault)
    var canonicalResponse: Data?
    vault.beforeSharedSpendResponseRender = { canonicalResponse = Data(buffer: $0) }

    var events: [[String: Any]] = []
    let coordinator = IOSSharedSpendCoordinator(
      foreground: { true },
      review: { handle, deadline, owner, completion in
        vault.withStorageOwner(owner) {
          vault.reviewSharedSpend(handle: handle, deadline: deadline, completion: completion)
        }
      },
      finish: { binding, deadline, owner, completion in
        vault.withStorageOwner(owner) {
          vault.finishSharedSpend(binding: binding, deadline: deadline, completion: completion)
        }
      },
      render: { lease, response, binding, deadline, owner, completion in
        vault.withStorageOwner(owner) {
          vault.renderSharedSpend(
            lease: lease, response: response, binding: binding,
            deadline: deadline, completion: completion
          )
        }
      },
      cancelProtected: { vault.cancel(completion: $0) },
      abortHandle: seal_native_cancel_handle,
      abortLease: { seal_native_abort($0, 1) },
      clearCamera: { _ in }, event: { events.append($0) }
    )

    var begin = seal_spend_scan_begin()
    defer { withUnsafeMutableBytes(of: &begin.handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    XCTAssertEqual(begin.status, 0)
    let id = String(repeating: "8", count: 64)
    var handle = ""
    onMain {
      handle = try! coordinator.adopt(
        id: id, begin: begin, storageOwner: try! gate.reserveOwner()
      ).get().handle
    }
    let frames = try! JSONSerialization.jsonObject(
      with: transparentOperationFixture("request-frames", "json")
    ) as! [String]
    var terminal = SealSpendScanResult()
    for frame in frames {
      let bytes = Array(frame.utf8)
      terminal = bytes.withUnsafeBufferPointer {
        seal_spend_scan_frame(begin.handle, $0.baseAddress, $0.count)
      }
      onMain { XCTAssertNotNil(coordinator.acceptFrame(terminal, handle: handle)) }
    }
    XCTAssertEqual(terminal.status, 0)
    XCTAssertEqual(seal_request_profile(begin.handle), 3)
    onMain {
      XCTAssertTrue(coordinator.cameraStopped(
        handle: handle, nativeStatus: seal_spend_camera_stopped(begin.handle)
      ) { true })
    }

    let reviewed = expectation(description: "transparent operation review authenticated")
    onMain { coordinator.acknowledgeHidden(id: id) { result in
      XCTAssertNotNil(try? result.get()); reviewed.fulfill()
    } }
    wait(for: [reviewed], timeout: 8)
    XCTAssertEqual(keychain.readPolicies.count, 1)
    XCTAssertEqual(keychain.readPolicies.first?.reuse, 0)
    XCTAssertTrue(keychain.readPolicies.first?.reason.contains("review") == true)
    let reviewEvent = events.last!
    let result = reviewEvent["result"] as! [String: Any]
    XCTAssertEqual(result["profile"] as? String, "transparent_operation_v1")
    let review = result["review"] as! [String: Any]
    XCTAssertEqual(review["presentation_kind"] as? String, "shielding")
    XCTAssertEqual(review["amount_zat"] as? Int, 235_000)
    XCTAssertEqual(review["total_fee_zat"] as? Int, 15_000)
    XCTAssertEqual(review["total_debit_zat"] as? Int, 15_000)
    XCTAssertTrue(review["recipient"] is NSNull)
    let binding = result["binding"] as! [String: Any]
    XCTAssertEqual(Set(binding.keys), ["profile", "handle", "operationDigest", "reviewHash"])

    var changed = binding
    changed["reviewHash"] = String(repeating: "0", count: 64)
    var changedFailure: IOSVaultFailure?
    onMain { coordinator.finish(id: id, binding: changed) { changedFailure = $0.failure } }
    XCTAssertEqual(changedFailure, .native)
    XCTAssertEqual(keychain.readPolicies.count, 1, "Changed binding must fail before signing authentication")

    let signed = expectation(description: "transparent operation signed and rendered")
    var response: [String: Any]?
    onMain { coordinator.finish(id: id, binding: binding) { outcome in
      response = try? outcome.get(); signed.fulfill()
    } }
    wait(for: [signed], timeout: 8)
    let responseEvidence = try! XCTUnwrap(canonicalResponse)
    XCTAssertLessThanOrEqual(responseEvidence.count, 8 * 1024)
    XCTAssertEqual(responseEvidence, transparentOperationFixture("response", "cbor"))
    let attachment = XCTAttachment(data: responseEvidence, uniformTypeIdentifier: "public.data")
    attachment.name = "native-transparent-operation-response.cbor"
    attachment.lifetime = .keepAlways
    add(attachment)
    XCTAssertEqual(keychain.readPolicies.count, 2)
    XCTAssertNotEqual(keychain.readPolicies[0].context, keychain.readPolicies[1].context)
    XCTAssertEqual(keychain.readPolicies[1].reuse, 0)
    XCTAssertTrue(keychain.readPolicies[1].reason.contains("sign") == true)
    let displayId = response!["displayId"] as! String
    let frameCount = response!["frameCount"] as! Int
    XCTAssertGreaterThan(frameCount, 0)
    XCTAssertLessThanOrEqual(frameCount, 24)
    onMain {
      for index in 0..<frameCount {
        let frame = try! coordinator.frame(id: id, displayId: displayId, index: index).get()
        XCTAssertEqual(frame["displayId"] as? String, displayId)
        XCTAssertNotNil(frame["modules"] as? String)
      }
    }

    let concealed = expectation(description: "exact transparent response retired")
    onMain {
      XCTAssertTrue(coordinator.acknowledgeConcealed(id: id, displayId: displayId) { outcome in
        XCTAssertEqual(try? outcome.get(), true); concealed.fulfill()
      })
    }
    wait(for: [concealed], timeout: 8)
    XCTAssertFalse(coordinator.hasOwner)
    XCTAssertFalse(gate.hasForeignOwner(nil))
    var replacement = seal_spend_scan_begin()
    XCTAssertEqual(replacement.status, 0)
    XCTAssertEqual(seal_native_cancel_handle(replacement.handle), 0)
    withUnsafeMutableBytes(of: &replacement.handle) {
      _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
    }
  }

  func testLinkedTexMainnetBuildRejectsForeignTestnetFixtureBeforeProtectedReview() {
    guard seal_signer_network() == 1 else { return }
    var begin = seal_spend_scan_begin()
    defer { withUnsafeMutableBytes(of: &begin.handle) { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) } }
    XCTAssertEqual(begin.status, 0)
    let fixture = try! JSONSerialization.jsonObject(
      with: linkedTexFixture("request-frames", "json")
    ) as! [String: Any]
    var terminal = SealSpendScanResult()
    for frame in fixture["frames"] as! [String] {
      let bytes = Array(frame.utf8)
      terminal = bytes.withUnsafeBufferPointer {
        seal_spend_scan_frame(begin.handle, $0.baseAddress, $0.count)
      }
    }
    XCTAssertEqual(terminal.status, 1)
    XCTAssertEqual(seal_request_profile(begin.handle), 0)
    var replacement = seal_spend_scan_begin()
    XCTAssertEqual(replacement.status, 0)
    XCTAssertEqual(seal_native_cancel_handle(replacement.handle), 0)
    withUnsafeMutableBytes(of: &replacement.handle) {
      _ = memset_s($0.baseAddress, $0.count, 0, $0.count)
    }
  }

  func testNativeGenericCameraLifecycleExactCleanupPreservesReplacement() {
    let admission = IOSRustAdmission()
    let sessions = FaultVaultSessions()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission, sessions: sessions)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    let begin = FlutterStandardTypedData(bytes: try! JSONSerialization.data(withJSONObject: [
      "op": "scanbegin", "account": fixture("account-export", "cbor").hex,
    ]))
    func startGeneric() -> String {
      let response = bridgeCall(messenger, "nativeCall", begin) as! FlutterStandardTypedData
      let value = try! JSONSerialization.jsonObject(with: response.data) as! [String: Any]
      XCTAssertEqual(value["ok"] as? Bool, true)
      return value["handle"] as! String
    }
    let first = startGeneric()
    var old: IOSCameraAdmission!
    var closed = 0
    onMain {
      old = bridge.reserveCamera(viewId: 1, handle: first)
      XCTAssertTrue(bridge.attachCamera(old) { closed += 1 })
      bridge.willResignActive()
      bridge.willResignActive()
      bridge.resetSensitiveState()
      bridge.resetSensitiveState()
    }
    XCTAssertEqual(sessions.resets, 0)
    XCTAssertEqual(closed, 1)
    let available = seal_vault_create()
    XCTAssertEqual(available.status, 0)
    XCTAssertEqual(seal_vault_abort(available.lease), 0)
    onMain { bridge.didBecomeActive() }
    let second = startGeneric()
    onMain {
      let current = bridge.reserveCamera(viewId: 1, handle: second)!
      XCTAssertTrue(bridge.attachCamera(current) {})
      bridge.releaseCamera(old)
      XCTAssertTrue(bridge.canStartCamera(current))
      XCTAssertEqual(seal_vault_create().status, 4)
      bridge.releaseCamera(current)
      XCTAssertFalse(bridge.canStartCamera(current))
    }
    XCTAssertEqual(sessions.resets, 0)
  }

  func testNativeReviewCameraRejectsMalformedRequestAndRetainsCoverUntilAck() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "b", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    let reply = bridgeCall(messenger, "startVaultReviewScan", arguments) as! [String: Any]
    let finished = expectation(description: "actual native parser rejects a malformed camera request")
    var camera: IOSCameraAdmission!
    onMain {
      camera = bridge.reserveCamera(viewId: 9, handle: reply["handle"] as! String)
      XCTAssertTrue(bridge.attachCamera(camera) {})
      bridge.submitScanFrame(admission: camera, fragment: "malformed") { response in
        let value = try! JSONSerialization.jsonObject(with: response) as! [String: Any]
        XCTAssertEqual(value["ok"] as? Bool, false)
        XCTAssertTrue(bridge.requiresPrivacyCover)
        finished.fulfill()
      }
    }
    wait(for: [finished], timeout: 8)
    XCTAssertEqual((bridgeCall(messenger, "acknowledgeVaultReviewScanHidden", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover); bridge.releaseCamera(camera) }
  }

  func testNativeAccountPrivacyEventCarriesExactPurposeAndIdentity() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: SyntheticVaultKeychain(), testExpectations: SyntheticVaultExpectations(), admission: admission)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testPresentationSafe: { true }, testCameraAuthorized: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    create(coordinator)
    let id = String(repeating: "c", count: 64)
    let arguments: [String: Any] = ["version": 1, "id": id]
    let reply = bridgeCall(messenger, "revealAccount", arguments) as! [String: Any]
    XCTAssertEqual(reply["id"] as? String, id)
    XCTAssertNotNil(reply["display"] as? FlutterStandardTypedData)
    var observed: [String: Any]?
    messenger.outbound = { call in
      XCTAssertEqual(call.method, "privacyRevoked")
      observed = call.arguments as? [String: Any]
    }
    onMain { bridge.willResignActive(); XCTAssertTrue(bridge.requiresPrivacyCover) }
    XCTAssertEqual(Set(observed!.keys), ["version", "kind", "id"])
    XCTAssertEqual(observed?["kind"] as? String, "account")
    XCTAssertEqual(observed?["id"] as? String, id)
    let stale = ["version": 1, "id": String(repeating: "d", count: 64)] as [String: Any]
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", stale) as? [String: Any])?["status"] as? String, "absent")
    onMain { XCTAssertTrue(bridge.requiresPrivacyCover) }
    XCTAssertEqual((bridgeCall(messenger, "cancelAccountReveal", arguments) as? [String: Any])?["status"] as? String, "closed")
    onMain { XCTAssertFalse(bridge.requiresPrivacyCover) }
  }

  private func bridgeCall(_ messenger: NativeBridgeTestMessenger, _ method: String, _ arguments: Any?) -> Any? {
    let done = expectation(description: "native MethodChannel replies to \(method)")
    var value: Any?
    onMain { messenger.call(method, arguments: arguments) { value = $0; done.fulfill() } }
    wait(for: [done], timeout: 8)
    return value
  }

  private func reviewOwner(_ coordinator: IOSVaultCoordinator, registry: IOSCameraAdmissionRegistry,
                           sessions: FaultVaultSessions, now: @escaping () -> TimeInterval = IOSMonotonicClock.now,
                           foreground: @escaping () -> Bool = { true }, revoke: @escaping (String) -> Void = { _ in }) -> IOSVaultReviewScan {
    IOSVaultReviewScan(coordinator: coordinator, now: now, foreground: foreground,
      cameraOccupied: { registry.hasOwner }, registerCamera: { registry.beginScan($0, purpose: .requestReview) },
      clearCamera: { registry.clearHandle($0)?() }, cancelNative: sessions.cancelHandle, revoke: revoke)
  }

  private func startReview(
    _ owner: IOSVaultReviewScan,
    id: String,
    profile: IOSVaultReviewProfile = .ordinary
  ) -> String? {
    let done = expectation(description: "protected scan reaches its native camera owner")
    var handle: String?
    onMain {
      owner.start(id: id, profile: profile) { result in
        XCTAssertNil(result.failure); handle = try? result.get(); done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    return handle
  }

  private func completedReview(_ owner: IOSVaultReviewScan, registry: IOSCameraAdmissionRegistry) -> [String: Any] {
    let id = String(repeating: "ab", count: 32)
    guard let handle = startReview(owner, id: id),
          let camera = registry.reserve(viewId: 1, handle: handle),
          let input = try? JSONSerialization.jsonObject(with: fixture("request-frames", "json")) as? [String: Any],
          let frames = input["frames"] as? [String] else {
      XCTFail("selected-network review fixture is invalid")
      return [:]
    }
    var terminal: [String: Any] = [:]
    for fragment in frames {
      terminal = nativeJSON(["op": "scanframe", "handle": handle, "fragment": fragment])
      XCTAssertEqual(terminal["ok"] as? Bool, true)
    }
    guard let binding = IOSVaultReviewBinding.fromCompleted(terminal, handle: handle) else {
      XCTFail("selected-network review fixture did not complete")
      return [:]
    }
    onMain { XCTAssertTrue(owner.completeReview(handle, binding: binding) { registry.complete(camera) }) }
    return ["version": 1, "id": id, "handle": handle, "requestDigest": terminal["requestDigest"]!,
      "reviewHash": terminal["reviewHash"]!, "effectHash": terminal["effectHash"]!]
  }

  private func acknowledgeReview(_ owner: IOSVaultReviewScan, id: String, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "exact hidden ACK joins terminal native cleanup")
    onMain { owner.acknowledgeHidden(id: id) { result in XCTAssertEqual(result.failure, expected); done.fulfill() } }
    wait(for: [done], timeout: 8)
  }

  @discardableResult
  private func scan(_ coordinator: IOSVaultCoordinator, deadline: TimeInterval = IOSMonotonicClock.now() + 120,
                    expected: IOSVaultFailure? = nil) -> IOSVaultScanHandleOwner? {
    let done = expectation(description: "protected local scan prepared")
    var owner: IOSVaultScanHandleOwner?
    onMain { coordinator.beginReviewScan(deadline: deadline) { result in
      XCTAssertEqual(result.failure, expected)
      owner = try? result.get()
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return owner
  }

  private func create(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil,
                      deadline: TimeInterval? = nil) {
    let (token, answers) = draft()
    let done = expectation(description: "confirmed vault stored")
    onMain {
      answers.withUnsafeBytes {
        coordinator.createConfirmedDraft(token: token, answers: $0, deadline: deadline ?? IOSMonotonicClock.now() + 300) { result in
          XCTAssertEqual(result.failure, expected)
          done.fulfill()
        }
      }
    }
    wait(for: [done], timeout: 8)
  }

  @discardableResult
  private func export(
    _ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil
  ) -> Data? {
    let done = expectation(description: "protected account export")
    var value: Data?
    var handle: IOSVaultDisplayBuffer?
    onMain {
      coordinator.exportAccount { result in
        XCTAssertEqual(result.failure, expected)
        handle = try? result.get()
        value = handle?.withBytes { Data(buffer: $0) }
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    if let handle {
      discard(coordinator)
      XCTAssertNil(handle.withBytes { $0.count })
    }
    return value
  }

  private func discard(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "owned response and native lease released")
    onMain { coordinator.discardResponse { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func render(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) -> IOSVaultDisplayBuffer? {
    let done = expectation(description: "native response moves once into QR conversion")
    var value: IOSVaultDisplayBuffer?
    onMain { coordinator.renderSigningResponse { result in
      XCTAssertEqual(result.failure, expected)
      value = try? result.get()
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
    return value
  }

  private func signReady(_ coordinator: IOSVaultCoordinator, deadline: TimeInterval? = nil) {
    let reviewed = reviewedSigningOperation()
    let ready = expectation(description: "native signing readiness exposes no raw response")
    onMain { coordinator.finishSigning(binding: reviewed.binding, deadline: deadline ?? reviewed.deadline) {
      XCTAssertNil($0.failure)
      ready.fulfill()
    } }
    wait(for: [ready], timeout: 8)
  }

  private func awaitCleanup(_ coordinator: IOSVaultCoordinator, expected: IOSVaultFailure? = nil) {
    let done = expectation(description: "native worker cleanup acknowledged")
    onMain { coordinator.cancel { result in
      XCTAssertEqual(result.failure, expected)
      done.fulfill()
    } }
    wait(for: [done], timeout: 8)
  }

  private func draft() -> (SealNativeToken, Data) {
    let words = Data(repeating: 0, count: 47) + Data([102])
    let draft = words.withUnsafeBytes { seal_vault_restore($0.baseAddress, $0.count) }
    XCTAssertEqual(draft.status, 0)
    let challenge = seal_vault_challenge(draft.lease)
    defer { seal_mobile_free(challenge.response) }
    XCTAssertEqual(challenge.status, 0)
    XCTAssertEqual(challenge.response.len, 3)
    let positions = UnsafeBufferPointer(start: challenge.response.data!, count: 3)
    let answers = Data(positions.flatMap { [UInt8(0), $0 == 23 ? UInt8(102) : UInt8(0)] })
    return (draft.lease, answers)
  }

  private func reviewedSigningOperation() -> (binding: SealNativeBinding, deadline: TimeInterval) {
    let deadline = IOSMonotonicClock.now() + 120
    return (reviewedBinding(), deadline)
  }

  private func reviewBinding(_ handle: String) -> IOSVaultReviewBinding {
    IOSVaultReviewBinding.fromCompleted(["ok": true, "handle": handle, "review": [String: Any](),
      "requestDigest": String(repeating: "01", count: 32), "reviewHash": String(repeating: "02", count: 32),
      "effectHash": String(repeating: "03", count: 32)], handle: handle)!
  }

  private func reviewedBinding() -> SealNativeBinding {
    let review = nativeJSON(["op": "open", "account": fixture("account-export", "cbor").hex,
                             "request": fixture("request", "cbor").hex])
    XCTAssertEqual(review["ok"] as? Bool, true)
    var binding = SealNativeBinding()
    func copy<T>(_ key: String, _ value: inout T) -> Bool {
      guard let hex = review[key] as? String, hex.count == MemoryLayout<T>.size * 2 else {
        XCTFail("selected-network review omitted \(key)")
        return false
      }
      var bytes = [UInt8]()
      bytes.reserveCapacity(MemoryLayout<T>.size)
      for index in stride(from: 0, to: hex.count, by: 2) {
        let start = hex.index(hex.startIndex, offsetBy: index)
        let end = hex.index(start, offsetBy: 2)
        guard let byte = UInt8(hex[start..<end], radix: 16) else {
          XCTFail("selected-network review returned invalid hex for \(key)")
          return false
        }
        bytes.append(byte)
      }
      withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: bytes) }
      return true
    }
    guard copy("handle", &binding.handle.bytes),
          copy("requestDigest", &binding.request_digest),
          copy("reviewHash", &binding.review_hash),
          copy("effectHash", &binding.effect_hash) else { return SealNativeBinding() }
    return binding
  }

  private func fixture(_ name: String, _ ext: String) -> Data {
    let bundle = Bundle(for: VaultTests.self)
    let selectedName = IOSVaultNetwork.selected == .mainnet ? "mainnet-\(name)" : name
    let manifestName = IOSVaultNetwork.selected == .mainnet ? "mainnet-manifest" : "testnet-manifest"
    guard let url = bundle.url(forResource: selectedName, withExtension: ext),
          let manifestURL = bundle.url(forResource: manifestName, withExtension: "json"),
          let data = try? Data(contentsOf: url),
          let manifestData = try? Data(contentsOf: manifestURL),
          let manifest = try? JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
          manifest["network"] as? String == IOSVaultNetwork.selected.label,
          let files = manifest["files"] as? [String: Any],
          let entry = files["\(selectedName).\(ext)"] as? [String: Any],
          entry["bytes"] as? Int == data.count,
          let expectedHash = entry["sha256"] as? String,
          Data(SHA256.hash(data: data)).map({ String(format: "%02x", $0) }).joined() == expectedHash else {
      XCTFail("missing or altered \(IOSVaultNetwork.selected.label) fixture \(selectedName).\(ext)")
      return Data()
    }
    return data
  }

  private func linkedTexFixture(_ name: String, _ ext: String) -> Data {
    let bundle = Bundle(for: VaultTests.self)
    let url = bundle.url(
      forResource: name, withExtension: ext, subdirectory: "linked-tex-native-vault"
    )!
    return try! Data(contentsOf: url)
  }

  private func transparentOperationFixture(_ name: String, _ ext: String) -> Data {
    let bundle = Bundle(for: VaultTests.self)
    let url = bundle.url(
      forResource: name, withExtension: ext, subdirectory: "shield-ephemeral-testnet"
    )!
    return try! Data(contentsOf: url)
  }

  private func currentAccountPairingDisplayFixture() -> Data {
    let record = IOSVaultNetwork.selected == .mainnet
      ? NetworkAdoptionFixture.adoptedRecord : NetworkAdoptionFixture.legacyRecord
    let pairing = record.withUnsafeBytes {
      seal_vault_export_pairing_context($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
    }
    defer { seal_mobile_free(pairing.response) }
    XCTAssertEqual(pairing.status, 0)
    let rendered = seal_vault_render_pairing_context(pairing.response.data, pairing.response.len)
    defer { seal_mobile_free(rendered.display) }
    XCTAssertEqual(rendered.status, 0)
    return Data(bytes: rendered.display.data!, count: rendered.display.len)
  }

  private func nativeJSON(_ object: [String: Any]) -> [String: Any] {
    let data = try! JSONSerialization.data(withJSONObject: object)
    return data.withUnsafeBytes {
      let response = seal_mobile_call($0.baseAddress, $0.count)
      defer { seal_mobile_free(response) }
      let result = Data(bytes: response.data!, count: response.len)
      return try! JSONSerialization.jsonObject(with: result) as! [String: Any]
    }
  }

  private func onMain(_ action: () -> Void) {
    if Thread.isMainThread { action() } else { DispatchQueue.main.sync(execute: action) }
  }
}

// Public synthetic BIP39 entropy-zero records. The testnet record is the
// deployed legacy shape; the mainnet record is its exact adoption output.
private enum NetworkAdoptionFixture {
  static let legacyRecord = bytes("565a4f464656310000010200000000010000000000000000000000000000000000000000000000000000000000000000275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44")
  static let adoptedRecord = bytes("565a4f4646563100000101000000000100000000000000000000000000000000000000000000000000000000000000000213d2bcd0895a303067930e5bda1fe79057b95da0b42fff7adefdd915ca44df")
  static let id = String(repeating: "a", count: 64)
  static let reason = "Authenticate to keep using this vault on Zcash Mainnet."
  static let reconcileReason = "Authenticate to finish this vault's Zcash Mainnet update."

  static func bytes(_ hex: String) -> Data {
    Data(stride(from: 0, to: hex.count, by: 2).map { index -> UInt8 in
      let start = hex.index(hex.startIndex, offsetBy: index)
      return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
    })
  }

  static func attributes(_ identity: IOSVaultIdentity) -> [String: Any] {
    var values = IOSVaultQueries.addition(Data([0]) as CFData, context: LAContext(), identity: identity)! as! [String: Any]
    values.removeValue(forKey: kSecValueData as String)
    values.removeValue(forKey: kSecUseAuthenticationContext as String)
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    return values
  }

  /// A protected, backup-excluded real marker file with exact bytes.
  static func writeMarker(_ bytes: Data, in directory: URL, protection: SyntheticVaultFileProtection) throws {
    let excluded: URLResourceValues = { var values = URLResourceValues(); values.isExcludedFromBackup = true; return values }()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    try protection.apply(directory)
    var folder = directory; try folder.setResourceValues(excluded)
    let path = directory.appendingPathComponent("vault.expected")
    XCTAssertTrue(FileManager.default.createFile(atPath: path.path, contents: bytes, attributes: [.posixPermissions: 0o600]))
    try protection.apply(path)
    var file = path; try file.setResourceValues(excluded)
  }
}

/// Test-only Keychain keyed by service and account. No OS authentication is
/// modelled; reads record the exact context and reason only.
private final class NetworkVaultKeychain: IOSVaultKeychain {
  private struct Item { var data: Data; var attributes: [String: Any] }
  private let lock = NSLock()
  private var items: [String: Item] = [:]
  private(set) var events: [String] = []
  private(set) var reads: [(identity: String, context: LAContext, reason: String)] = []
  var readStatus: [String: OSStatus] = [:]
  var inventoryStatus: [String: OSStatus] = [:]
  var deleteStatus: [String: OSStatus] = [:]
  var addStatus: OSStatus?
  var onRead: ((String) -> Void)?
  var onInventory: ((String) -> Void)?

  static func key(_ identity: IOSVaultIdentity) -> String { "\(identity.service)|\(identity.account)" }
  private static func key(_ values: [String: Any]) -> String {
    "\(values[kSecAttrService as String] as! String)|\(values[kSecAttrAccount as String] as! String)"
  }

  func seed(_ identity: IOSVaultIdentity, _ data: Data) {
    lock.lock(); defer { lock.unlock() }
    items[Self.key(identity)] = Item(data: data, attributes: NetworkAdoptionFixture.attributes(identity))
  }
  func data(_ identity: IOSVaultIdentity) -> Data? {
    lock.lock(); defer { lock.unlock() }
    return items[Self.key(identity)]?.data
  }
  func attributes(_ identity: IOSVaultIdentity) -> [String: Any]? {
    lock.lock(); defer { lock.unlock() }
    return items[Self.key(identity)]?.attributes
  }
  var identities: Set<String> { lock.lock(); defer { lock.unlock() }; return Set(items.keys) }

  func add(_ query: CFDictionary) -> OSStatus {
    var values = query as! [String: Any]
    let context = values.removeValue(forKey: kSecUseAuthenticationContext as String) as! LAContext
    XCTAssertTrue(context.interactionNotAllowed)
    XCTAssertEqual(context.touchIDAuthenticationAllowableReuseDuration, 0)
    let key = Self.key(values)
    lock.lock(); defer { lock.unlock() }
    events.append("add:\(key)")
    if let addStatus { return addStatus }
    guard items[key] == nil else { return errSecDuplicateItem }
    let value = values.removeValue(forKey: kSecValueData as String) as! CFData
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
    items[key] = Item(data: Data(bytes: CFDataGetBytePtr(value)!, count: CFDataGetLength(value)), attributes: values)
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    let context = values[kSecUseAuthenticationContext as String] as! LAContext
    let key = Self.key(values)
    guard values[kSecReturnData as String] as? Bool == true else {
      XCTAssertNil(values[kSecReturnData as String])
      lock.lock()
      let item = items[key]
      let status = inventoryStatus[key]
      let hook = onInventory
      lock.unlock()
      hook?(key)
      if let status, item != nil { return (status, nil) }
      return item.map { (errSecSuccess, $0.attributes as CFDictionary) } ?? (errSecItemNotFound, nil)
    }
    XCTAssertFalse(context.interactionNotAllowed)
    lock.lock()
    events.append("read:\(key)")
    reads.append((key, context, context.localizedReason))
    let status = readStatus[key]
    let item = items[key]
    let hook = onRead
    lock.unlock()
    hook?(key)
    if let status { return (status, nil) }
    return item.map { (errSecSuccess, $0.data as CFData) } ?? (errSecItemNotFound, nil)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    XCTAssertNil(values[kSecValueData as String])
    let key = Self.key(values)
    lock.lock(); defer { lock.unlock() }
    events.append("delete:\(key)")
    if let status = deleteStatus[key] { return status }
    return items.removeValue(forKey: key) == nil ? errSecItemNotFound : errSecSuccess
  }
}

/// Simulates the mainnet adoption ABI over the test-linked library. Every
/// other native call, including phrase derivation and integrity, is real.
private final class AdoptionVaultSessions: IOSVaultNativeSessions {
  private let lock = NSLock()
  private let token: SealNativeToken = {
    var value = SealNativeToken()
    withUnsafeMutableBytes(of: &value.bytes) { _ = $0.initializeMemory(as: UInt8.self, repeating: 0x5a) }
    return value
  }()
  private var active = false
  var beginStatus: UInt32?
  var adoptStatus: UInt32?
  var verifyStatus: UInt32?
  var adoptedRecord = NetworkAdoptionFixture.adoptedRecord
  private(set) var begins = 0, adoptions = 0, verifications = 0, retirements = 0
  var isActive: Bool { lock.lock(); defer { lock.unlock() }; return active }

  private func exact(_ handle: SealNativeToken) -> Bool {
    withUnsafeBytes(of: handle.bytes) { a in withUnsafeBytes(of: token.bytes) { a.elementsEqual($0) } }
  }
  func beginAdoption() -> SealAdoptionBeginResult {
    lock.lock(); defer { lock.unlock() }
    begins += 1
    if let beginStatus { return SealAdoptionBeginResult(status: beginStatus, handle: SealNativeToken()) }
    guard !active else { return SealAdoptionBeginResult(status: 4, handle: SealNativeToken()) }
    active = true
    return SealAdoptionBeginResult(status: 0, handle: token)
  }
  func adopt(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    lock.lock(); defer { lock.unlock() }
    adoptions += 1
    output.initialize(repeating: 0)
    guard active, exact(handle) else { return 2 }
    if let adoptStatus { active = false; return adoptStatus }
    guard Data(buffer: protected) == NetworkAdoptionFixture.legacyRecord else { active = false; return 11 }
    _ = adoptedRecord.copyBytes(to: output)
    return 0
  }
  func verifyAdoption(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    lock.lock(); defer { lock.unlock() }
    verifications += 1
    guard active, exact(handle) else { return 2 }
    if let verifyStatus { active = false; return verifyStatus }
    guard Data(buffer: protected) == adoptedRecord else { active = false; return 3 }
    return 0
  }
  /// The mainnet library's typing for these two public records.
  func networkStatus(_ protected: UnsafeBufferPointer<UInt8>) -> UInt32 {
    switch Data(buffer: protected) {
    case NetworkAdoptionFixture.adoptedRecord: return 0
    case NetworkAdoptionFixture.legacyRecord: return 12
    default: return seal_vault_network_status(protected.baseAddress, protected.count)
    }
  }
  func cancelHandle(_ handle: SealNativeToken) -> UInt32 {
    lock.lock()
    if exact(handle) {
      defer { lock.unlock() }
      retirements += 1
      let released = active
      active = false
      return released ? 0 : 2
    }
    lock.unlock()
    return seal_native_cancel_handle(handle)
  }
  func begin(_ binding: SealNativeBinding) -> SealNativeLeaseResult { seal_native_begin(binding) }
  func beginIndependentBatch(_ binding: SealNativeBatchBinding) -> SealNativeLeaseResult {
    seal_native_begin_independent_batch(binding)
  }
  func beginPhrase() -> SealPhraseBeginResult { seal_phrase_reveal_begin() }
  func beginReviewScan(_ profile: IOSVaultReviewProfile, _ protected: UnsafeBufferPointer<UInt8>) -> SealVaultScanResult {
    seal_vault_begin_review_scan(protected.baseAddress, protected.count)
  }
  func revealPhrase(_ handle: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    seal_vault_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
  }
  func finish(_ lease: SealNativeToken, _ protected: UnsafeBufferPointer<UInt8>) -> SealNativeFinishResult {
    seal_native_finish(lease, protected.baseAddress, protected.count)
  }
  func renderResponse(_ lease: SealNativeToken, _ response: UnsafeBufferPointer<UInt8>) -> SealNativeDisplayResult {
    seal_native_render_response(lease, response.baseAddress, response.count)
  }
  func abortDraft(_ token: SealNativeToken) -> UInt32 { seal_vault_abort(token) }
  func abortSigning(_ lease: SealNativeToken) -> UInt32 { seal_native_abort(lease, 1) }
  func reset() -> Bool { IOSNativeOwner.reset() }
}

/// Network custody binding and the bounded adoption of the deployed record.
/// Simulator/host results are not OS authentication or physical evidence.
extension VaultTests {
  private struct AdoptionHarness {
    let root: URL
    let directory: URL
    let protection = SyntheticVaultFileProtection()
    let keychain = NetworkVaultKeychain()
    let sessions = AdoptionVaultSessions()
    let marker: IOSFileVaultExpectations
    let network: IOSVaultNetwork

    init(network: IOSVaultNetwork = .mainnet, legacy: Bool = true) throws {
      root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
      directory = root.appendingPathComponent("vault", isDirectory: true)
      self.network = network
      marker = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection, network: network)
      if legacy {
        try NetworkAdoptionFixture.writeMarker(IOSVaultExpectationCodec.legacy, in: directory, protection: protection)
        keychain.seed(.legacy, NetworkAdoptionFixture.legacyRecord)
      }
    }

    func coordinator(now: @escaping () -> TimeInterval = IOSMonotonicClock.now) -> IOSVaultCoordinator {
      IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker, now: now, sessions: sessions, network: network)
    }
    func markerBytes() throws -> Data { try Data(contentsOf: directory.appendingPathComponent("vault.expected")) }
    func inventory() -> IOSVaultInventoryObservation {
      IOSVaultInventory.observe(keychain: keychain, expectations: marker, network: network)
    }
    /// The original contract is intact: exact legacy marker and record, no
    /// bound item and no adoption owner.
    func requireLegacyPreserved(file: StaticString = #filePath, line: UInt = #line) throws {
      XCTAssertEqual(try markerBytes(), IOSVaultExpectationCodec.legacy, file: file, line: line)
      XCTAssertEqual(keychain.data(.legacy), NetworkAdoptionFixture.legacyRecord, file: file, line: line)
      XCTAssertNil(keychain.data(.bound(.mainnet)), file: file, line: line)
      XCTAssertEqual(inventory().state, .adoptionRequired, file: file, line: line)
      XCTAssertFalse(sessions.isActive, file: file, line: line)
    }
    func cleanup() { try? FileManager.default.removeItem(at: root) }
  }

  /// Drives one intent through the native consent step the sheet would take.
  /// With a harness, it proves no protected read, Rust adoption or storage
  /// event happened before that consent and that the evidence is one-use.
  @discardableResult
  private func adopt(_ coordinator: IOSVaultCoordinator, id: String = NetworkAdoptionFixture.id,
                     expected: IOSVaultFailure? = nil, disclosure: IOSAdoptionDisclosure? = nil,
                     harness: AdoptionHarness? = nil) -> Bool {
    let done = expectation(description: "adoption terminal reply")
    var adopted = false
    let reads = harness?.keychain.reads.count, events = harness?.keychain.events.count
    let adoptions = harness?.sessions.adoptions
    onMain {
      coordinator.adoptNetwork(id: id, deadline: IOSMonotonicClock.now() + 120, awaitConsent: { consent in
        if let harness {
          XCTAssertEqual(harness.keychain.reads.count, reads)
          XCTAssertEqual(harness.keychain.events.count, events)
          XCTAssertEqual(harness.sessions.adoptions, adoptions)
          XCTAssertTrue(harness.sessions.isActive)
        }
        if let disclosure { XCTAssertEqual(consent.disclosure, disclosure) }
        XCTAssertEqual(consent.id, id)
        XCTAssertTrue(consent.isIssued)
        XCTAssertTrue(coordinator.confirmAdoption(consent))
        XCTAssertFalse(consent.isIssued)
        XCTAssertFalse(coordinator.confirmAdoption(consent))
      }) { result in
        XCTAssertEqual(result.failure, expected)
        if case .success = result { adopted = true }
        done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    return adopted
  }

  func testMainnetInventoryRecognisesOnlyTheExactDeployedRecordAndNeverReportsEmpty() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let required = h.inventory()
    XCTAssertEqual(required.state, .adoptionRequired)
    XCTAssertNil(required.issue)
    XCTAssertTrue(required.recoveryEligible)
    XCTAssertEqual(required.wire["state"] as? String, "adoptionRequired")
    XCTAssertEqual(required.wire["profile"] as? String, "ios-keychain-user-presence")
    XCTAssertEqual(required.wire["recoveryEligible"] as? Bool, true)
    // A staged item from an interrupted attempt is not authoritative.
    h.keychain.seed(.bound(.mainnet), Data(repeating: 7, count: 80))
    let staged = h.inventory()
    XCTAssertEqual(staged.state, .adoptionRequired)
    XCTAssertFalse(staged.recoveryEligible)
    // A testnet build cannot adopt the otherwise exact unbound record and
    // never sees it empty. Use a clean legacy-only inventory; the staged
    // Mainnet item above is deliberately an unexpected extra on Testnet.
    let testnetHarness = try AdoptionHarness(network: .testnet)
    defer { testnetHarness.cleanup() }
    let foreign = testnetHarness.inventory()
    XCTAssertEqual(foreign.state, .networkMismatch)
    XCTAssertEqual(foreign.issue, .legacyNotAdoptable)
    XCTAssertTrue(foreign.recoveryEligible)
    XCTAssertThrowsError(try testnetHarness.marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .networkMismatch) }
    XCTAssertThrowsError(try h.marker.read()) { XCTAssertEqual($0 as? IOSVaultFailure, .adoptionRequired) }
    // Any altered legacy attribute is inconsistent, not adoptable.
    var altered = NetworkAdoptionFixture.attributes(.legacy)
    altered[kSecAttrGeneric as String] = IOSVaultIdentity.bound(.mainnet).marker
    let keychain = InventoryKeychain()
    keychain.result = altered as CFDictionary
    let inconsistent = IOSVaultInventory.observe(keychain: keychain, expectations: h.marker, network: .mainnet)
    XCTAssertEqual(inconsistent.state, .inconsistent)
    XCTAssertEqual(inconsistent.issue, .policyMismatch)
    // A legacy marker without its item is missing custody.
    let empty = NetworkVaultKeychain()
    XCTAssertEqual(IOSVaultInventory.observe(keychain: empty, expectations: h.marker, network: .mainnet).state, .missing)
    // An unmarked legacy item is inconsistent on either build.
    let unmarked = NetworkVaultKeychain()
    unmarked.seed(.legacy, NetworkAdoptionFixture.legacyRecord)
    for network in [IOSVaultNetwork.mainnet, .testnet] {
      XCTAssertEqual(IOSVaultInventory.observe(keychain: unmarked, expectations: SyntheticVaultExpectations(),
                                               network: network).state, .inconsistent)
    }
  }

  func testBoundCustodyForAnotherNetworkIsATypedMismatch() throws {
    let h = try AdoptionHarness(network: .testnet, legacy: false)
    defer { h.cleanup() }
    try NetworkAdoptionFixture.writeMarker(IOSVaultExpectationCodec.encode(.mainnet), in: h.directory, protection: h.protection)
    h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
    let observed = h.inventory()
    XCTAssertEqual(observed.state, .networkMismatch)
    XCTAssertEqual(observed.issue, .foreignNetwork)
    XCTAssertTrue(observed.recoveryEligible)
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .networkMismatch))
    XCTAssertTrue(h.keychain.reads.isEmpty)
    XCTAssertEqual(h.keychain.data(.bound(.mainnet)), NetworkAdoptionFixture.adoptedRecord)
  }

  func testMarkerlessOppositeNetworkItemNeverLooksEmptyOrAllowsCreation() throws {
    for (network, orphan) in [(IOSVaultNetwork.mainnet, IOSVaultNetwork.testnet),
                              (.testnet, .mainnet)] {
      let h = try AdoptionHarness(network: network, legacy: false)
      defer { h.cleanup() }
      h.keychain.seed(.bound(orphan), NetworkAdoptionFixture.legacyRecord)
      let observed = h.inventory()
      XCTAssertEqual(observed.state, .inconsistent)
      XCTAssertEqual(observed.issue, .markerMissing)
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      create(coordinator, expected: .alreadyExists)
      XCTAssertEqual(h.keychain.identities, [NetworkVaultKeychain.key(.bound(orphan))])
      XCTAssertFalse(FileManager.default.fileExists(atPath: h.directory.appendingPathComponent("vault.expected").path))
    }
  }

  func testSelectedMarkerWithForeignResidueIsInconsistentAndCannotBeRead() throws {
    let h = try AdoptionHarness(network: .mainnet, legacy: false)
    defer { h.cleanup() }
    try h.marker.commitNew()
    h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
    h.keychain.seed(.bound(.testnet), NetworkAdoptionFixture.legacyRecord)
    let observed = h.inventory()
    XCTAssertEqual(observed.state, .inconsistent)
    XCTAssertEqual(observed.issue, .unexpectedIdentity)
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .custodyCorrupt))
    XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
    XCTAssertTrue(h.keychain.reads.isEmpty)
  }

  func testLegacyRecordBlocksNormalUseBeforeAuthenticationButPhraseStaysNeutral() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    XCTAssertNil(export(coordinator, expected: .adoptionRequired))
    create(coordinator, expected: .alreadyExists)
    XCTAssertTrue(h.keychain.reads.isEmpty)
    let words = try XCTUnwrap(revealPhrase(coordinator))
    for position in 0..<24 { XCTAssertEqual(words.wordIndex(at: position), position == 23 ? 102 : 0) }
    closePhrase(coordinator)
    XCTAssertEqual(h.keychain.reads.map(\.identity), [NetworkVaultKeychain.key(.legacy)])
    try h.requireLegacyPreserved()
    XCTAssertEqual(h.sessions.begins, 0)
  }

  func testPhraseUsesExactLegacyOrForeignBoundIdentityWithoutRebinding() throws {
    do {
      let h = try AdoptionHarness(network: .testnet)
      defer { h.cleanup() }
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      XCTAssertNil(export(coordinator, expected: .networkMismatch))
      let words = try XCTUnwrap(revealPhrase(coordinator))
      for position in 0..<24 { XCTAssertEqual(words.wordIndex(at: position), position == 23 ? 102 : 0) }
      closePhrase(coordinator)
      XCTAssertEqual(h.keychain.reads.map(\.identity), [NetworkVaultKeychain.key(.legacy)])
      XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.legacy)
      XCTAssertEqual(h.keychain.identities, [NetworkVaultKeychain.key(.legacy)])
    }
    do {
      let h = try AdoptionHarness(network: .testnet, legacy: false)
      defer { h.cleanup() }
      try NetworkAdoptionFixture.writeMarker(IOSVaultExpectationCodec.encode(.mainnet),
                                             in: h.directory, protection: h.protection)
      h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      XCTAssertNil(export(coordinator, expected: .networkMismatch))
      XCTAssertNotNil(revealPhrase(coordinator))
      closePhrase(coordinator)
      XCTAssertEqual(h.keychain.reads.map(\.identity), [NetworkVaultKeychain.key(.bound(.mainnet))])
      XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.encode(.mainnet))
      XCTAssertEqual(h.keychain.identities, [NetworkVaultKeychain.key(.bound(.mainnet))])
    }
  }

  func testPhraseRejectsMultipleIdentitiesAndPostAuthenticationIdentityDrift() throws {
    do {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
      XCTAssertTrue(h.keychain.reads.isEmpty)
    }
    do {
      let h = try AdoptionHarness(network: .testnet, legacy: false)
      defer { h.cleanup() }
      try NetworkAdoptionFixture.writeMarker(IOSVaultExpectationCodec.encode(.mainnet),
                                             in: h.directory, protection: h.protection)
      h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
      h.keychain.onRead = { _ in
        h.keychain.seed(.bound(.testnet), NetworkAdoptionFixture.legacyRecord)
      }
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      XCTAssertNil(revealPhrase(coordinator, expected: .custodyCorrupt))
      XCTAssertEqual(h.keychain.reads.count, 1)
    }
  }

  func testValidRecordForAnotherNetworkAtTheBoundIdentityIsTypedNotCorrupt() {
    let keychain = SyntheticVaultKeychain(), marker = SyntheticVaultExpectations()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: marker, sessions: FaultVaultSessions())
    onMain { coordinator.didBecomeActive() }
    create(coordinator)
    let foreign = IOSVaultNetwork.selected == .mainnet
      ? NetworkAdoptionFixture.legacyRecord : NetworkAdoptionFixture.adoptedRecord
    keychain.replaceSyntheticRecord(foreign)
    let expected: IOSVaultFailure = IOSVaultNetwork.selected == .mainnet
      ? .adoptionRequired : .networkMismatch
    XCTAssertNil(export(coordinator, expected: expected))
    XCTAssertTrue(marker.present)
    XCTAssertNotNil(revealPhrase(coordinator))
    closePhrase(coordinator)
  }

  func testAdoptionCommitsTheVerifiedBoundRecordThenRetiresLegacyCustody() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    XCTAssertTrue(adopt(coordinator, disclosure: .useOnMainnet, harness: h))
    // Persistent state: one bound mainnet item with the exact adopted record.
    XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.encode(.mainnet, adopted: true))
    XCTAssertEqual(h.keychain.identities, [NetworkVaultKeychain.key(.bound(.mainnet))])
    XCTAssertEqual(h.keychain.data(.bound(.mainnet)), NetworkAdoptionFixture.adoptedRecord)
    let attributes = try XCTUnwrap(h.keychain.attributes(.bound(.mainnet)))
    XCTAssertEqual(attributes[kSecAttrService as String] as? String, "com.chainapsis.seal.vault.v2")
    XCTAssertEqual(attributes[kSecAttrAccount as String] as? String, "bip39-english-24-mainnet-0")
    XCTAssertEqual(attributes[kSecAttrGeneric as String] as? Data,
                   Data("seal-vault-v2/bip39-english-24/mainnet/0/80/user-presence".utf8))
    XCTAssertEqual(attributes[kSecAttrSynchronizable as String] as? Bool, false)
    XCTAssertEqual(attributes[kSecUseDataProtectionKeychain as String] as? Bool, true)
    XCTAssertNotNil(attributes[kSecAttrAccessControl as String])
    // One fresh context: authenticated legacy read, then the staged readback.
    let legacyKey = NetworkVaultKeychain.key(.legacy), boundKey = NetworkVaultKeychain.key(.bound(.mainnet))
    XCTAssertEqual(h.keychain.reads.map(\.identity), [legacyKey, boundKey])
    XCTAssertTrue(h.keychain.reads[0].context === h.keychain.reads[1].context)
    XCTAssertEqual(h.keychain.reads[0].reason, NetworkAdoptionFixture.reason)
    // The old item is removed only after the commit and the verified readback.
    XCTAssertEqual(h.keychain.events, ["read:\(legacyKey)", "add:\(boundKey)",
                                       "read:\(boundKey)", "delete:\(legacyKey)"])
    XCTAssertEqual(h.sessions.adoptions, 1); XCTAssertEqual(h.sessions.verifications, 1)
    XCTAssertEqual(h.sessions.retirements, 1); XCTAssertFalse(h.sessions.isActive)
    XCTAssertFalse(coordinator.isBusy)
    XCTAssertEqual(h.inventory().state, .locked)
    // Entropy is preserved: the adopted record derives the same public words.
    let words = try XCTUnwrap(revealPhrase(coordinator))
    for position in 0..<24 { XCTAssertEqual(words.wordIndex(at: position), position == 23 ? 102 : 0) }
    closePhrase(coordinator)
    // A replay of the same intent is not an adoption.
    adopt(coordinator, expected: .adoptionNotRequired)
    XCTAssertEqual(h.keychain.data(.bound(.mainnet)), NetworkAdoptionFixture.adoptedRecord)
    XCTAssertFalse(coordinator.isBusy)
  }

  func testDenialCancellationAndEveryPrecommitFailurePreserveTheLegacyContract() throws {
    let boundKey = NetworkVaultKeychain.key(.bound(.mainnet)), legacyKey = NetworkVaultKeychain.key(.legacy)
    let cases: [(String, IOSVaultFailure, (AdoptionHarness) -> Void)] = [
      ("cancel", .cancelled, { $0.keychain.readStatus[legacyKey] = errSecUserCanceled }),
      ("deny", .denied, { $0.keychain.readStatus[legacyKey] = errSecAuthFailed }),
      ("not adoptable", .networkMismatch, { $0.sessions.adoptStatus = 11 }),
      ("stage", .storage, { $0.keychain.addStatus = errSecInteractionNotAllowed }),
      ("readback cancel", .cancelled, { $0.keychain.readStatus[boundKey] = errSecUserCanceled }),
      ("readback deny", .denied, { $0.keychain.readStatus[boundKey] = errSecAuthFailed }),
      ("readback missing", .storage, { $0.keychain.readStatus[boundKey] = errSecItemNotFound }),
      ("different readback", .storage, { $0.sessions.verifyStatus = 3 }),
      ("swap", .storage, { $0.marker.testAdoptionStep = { if $0 == "swap" { throw IOSVaultFailure.storage } } }),
    ]
    for (name, failure, configure) in cases {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      configure(h)
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      adopt(coordinator, expected: failure, disclosure: .useOnMainnet, harness: h)
      XCTAssertFalse(coordinator.isBusy, name)
      XCTAssertFalse(coordinator.hasCleanupFault, name)
      h.keychain.readStatus = [:]; h.keychain.addStatus = nil
      try h.requireLegacyPreserved()
      XCTAssertEqual(h.sessions.retirements, 1, name)
      // The original contract remains usable and adoption can be retried.
      h.sessions.adoptStatus = nil; h.sessions.verifyStatus = nil; h.marker.testAdoptionStep = nil
      XCTAssertTrue(adopt(coordinator), name)
      XCTAssertEqual(h.inventory().state, .locked, name)
    }
  }

  func testConcurrentBoundPublicationDuringStageIsNeverOwnedOrRolledBack() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let boundKey = NetworkVaultKeychain.key(.bound(.mainnet))
    var boundInventoryReads = 0
    h.keychain.onInventory = { key in
      guard key == boundKey else { return }
      boundInventoryReads += 1
      // Two read-only preflights observe absence. Publish immediately after
      // the stage step's own absence result, before its add reaches Keychain.
      if boundInventoryReads == 3 {
        h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
      }
    }
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    adopt(coordinator, expected: .storage, disclosure: .useOnMainnet, harness: h)
    XCTAssertEqual(h.keychain.data(.bound(.mainnet)), NetworkAdoptionFixture.adoptedRecord)
    XCTAssertEqual(h.keychain.data(.legacy), NetworkAdoptionFixture.legacyRecord)
    XCTAssertFalse(h.keychain.events.contains("delete:\(boundKey)"))
    XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.legacy)
    XCTAssertEqual(h.inventory().state, .adoptionRequired)
    XCTAssertFalse(h.inventory().recoveryEligible)
  }

  func testBackgroundIsOrderedBeforeOrAfterTheCommitPoint() throws {
    do {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      let coordinator = h.coordinator()
      coordinator.beforeAdoptionCommit = { DispatchQueue.main.sync { coordinator.didEnterBackground(allowIdleReset: false) } }
      onMain { coordinator.didBecomeActive() }
      adopt(coordinator, expected: .cancelled)
      try h.requireLegacyPreserved()
      XCTAssertFalse(coordinator.isBusy)
    }
    do {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      let coordinator = h.coordinator()
      h.marker.testAdoptionStep = { step in
        if step == "retire-marker" { DispatchQueue.main.async { coordinator.didEnterBackground(allowIdleReset: false) } }
      }
      onMain { coordinator.didBecomeActive() }
      // The commit completes; a later cancellation reports it, not a cancel.
      XCTAssertTrue(adopt(coordinator))
      XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.encode(.mainnet, adopted: true))
      XCTAssertNil(h.keychain.data(.legacy))
      XCTAssertEqual(h.inventory().state, .locked)
    }
  }

  func testUncertainCommitBlocksUseUntilRestartThenReconcilesWithoutReset() throws {
    for step in ["retire-marker", "sync"] {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      h.marker.testAdoptionStep = { if $0 == step { throw IOSVaultFailure.storage } }
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      adopt(coordinator, expected: .adoptionUncertain)
      // Nothing is rolled back or deleted after the commit point.
      XCTAssertNotNil(h.keychain.data(.legacy))
      XCTAssertEqual(h.keychain.data(.bound(.mainnet)), NetworkAdoptionFixture.adoptedRecord)
      XCTAssertNil(export(coordinator, expected: .adoptionUncertain))
      adopt(coordinator, expected: .adoptionUncertain)
      XCTAssertNil(revealPhrase(coordinator, expected: .adoptionUncertain))
      // A restarted process reads the committed marker and blocks normal use.
      h.marker.testAdoptionStep = nil
      let restarted = h.coordinator()
      onMain { restarted.didBecomeActive() }
      let incomplete = h.inventory()
      XCTAssertEqual(incomplete.state, .adoptionIncomplete)
      XCTAssertEqual(incomplete.issue, .legacyResidue)
      XCTAssertFalse(incomplete.recoveryEligible)
      XCTAssertNil(export(restarted, expected: .adoptionIncomplete))
      // Reconciliation proves the bound record before retiring legacy custody.
      // Its disclosure and prompt do not claim a pending network change.
      let readsBefore = h.keychain.reads.count
      XCTAssertTrue(adopt(restarted, disclosure: .finishUpdate, harness: h))
      XCTAssertEqual(h.keychain.reads.dropFirst(readsBefore).map(\.identity), [NetworkVaultKeychain.key(.bound(.mainnet))])
      XCTAssertEqual(h.keychain.reads.last?.reason, NetworkAdoptionFixture.reconcileReason)
      XCTAssertNil(h.keychain.data(.legacy))
      XCTAssertEqual(h.inventory().state, .locked)
    }
  }

  func testFailedLegacyRetirementIsCommittedAndReconciledExplicitly() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    h.keychain.deleteStatus[NetworkVaultKeychain.key(.legacy)] = errSecInteractionNotAllowed
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    adopt(coordinator, expected: .adoptionIncomplete)
    XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.encode(.mainnet, adopted: true))
    let incomplete = h.inventory()
    XCTAssertEqual(incomplete.state, .adoptionIncomplete)
    XCTAssertFalse(incomplete.recoveryEligible)
    XCTAssertNil(export(coordinator, expected: .adoptionIncomplete))
    // A failed reconciliation read leaves the committed state untouched.
    h.keychain.readStatus[NetworkVaultKeychain.key(.bound(.mainnet))] = errSecUserCanceled
    adopt(coordinator, expected: .cancelled, disclosure: .finishUpdate, harness: h)
    XCTAssertNotNil(h.keychain.data(.legacy))
    h.keychain.readStatus = [:]
    h.keychain.deleteStatus = [:]
    XCTAssertTrue(adopt(coordinator, disclosure: .finishUpdate, harness: h))
    XCTAssertEqual(h.inventory().state, .locked)
  }

  func testInterruptedStagingIsPreservedAndMustMatchAFreshValidatedLegacyRead() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    h.keychain.seed(.bound(.mainnet), Data(repeating: 9, count: 80))
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    adopt(coordinator, expected: .storage)
    XCTAssertEqual(h.keychain.data(.bound(.mainnet)), Data(repeating: 9, count: 80))
    XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.legacy)
    h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
    XCTAssertTrue(adopt(coordinator))
    XCTAssertEqual(h.keychain.data(.bound(.mainnet)), NetworkAdoptionFixture.adoptedRecord)
    XCTAssertEqual(h.inventory().state, .locked)
  }

  func testAdoptionRefusesTestnetBuildsBoundOrMissingCustodyWithoutMutation() throws {
    do {
      let h = try AdoptionHarness(network: .testnet)
      defer { h.cleanup() }
      h.sessions.beginStatus = 11
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      adopt(coordinator, expected: .networkMismatch)
      XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.legacy)
      XCTAssertTrue(h.keychain.reads.isEmpty)
      XCTAssertFalse(coordinator.isBusy)
    }
    do {
      let h = try AdoptionHarness(legacy: false)
      defer { h.cleanup() }
      try h.marker.commitNew()
      h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      adopt(coordinator, expected: .adoptionNotRequired)
      XCTAssertTrue(h.keychain.reads.isEmpty)
      XCTAssertEqual(h.keychain.events, [])
      XCTAssertEqual(h.sessions.retirements, 1)
    }
    do {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      _ = h.keychain.delete(IOSVaultQueries.removal(context: LAContext(), identity: .legacy))
      let coordinator = h.coordinator()
      onMain { coordinator.didBecomeActive() }
      adopt(coordinator, expected: .custodyMissing)
      XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.legacy)
      XCTAssertTrue(h.keychain.reads.isEmpty)
    }
  }

  func testExactIdCancellationAndBusyOwnerRejectForeignRequests() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let coordinator = h.coordinator()
    var foreign: Bool?, exact: Bool?
    h.keychain.onRead = { _ in
      DispatchQueue.main.sync {
        foreign = coordinator.cancelAdoption(id: String(repeating: "b", count: 64))
        exact = coordinator.cancelAdoption(id: NetworkAdoptionFixture.id)
      }
    }
    onMain { coordinator.didBecomeActive() }
    adopt(coordinator, expected: .cancelled)
    XCTAssertEqual(foreign, false); XCTAssertEqual(exact, true)
    try h.requireLegacyPreserved()
    h.keychain.onRead = nil
    // A concurrent adoption intent cannot replace an active owner.
    let done = expectation(description: "busy second intent")
    onMain {
      coordinator.adoptNetwork(id: NetworkAdoptionFixture.id, deadline: IOSMonotonicClock.now() + 120,
                               awaitConsent: { _ in }) { _ in }
      coordinator.adoptNetwork(id: String(repeating: "c", count: 64), deadline: IOSMonotonicClock.now() + 120,
                               awaitConsent: { _ in XCTFail("A busy intent never receives consent") }) {
        XCTAssertEqual($0.failure, .busy); done.fulfill()
      }
    }
    wait(for: [done], timeout: 8)
    awaitCleanup(coordinator)
    XCTAssertFalse(coordinator.isBusy)
    // The original deadline is bounded before any reservation.
    let late = expectation(description: "unbounded deadline rejected")
    onMain { coordinator.adoptNetwork(id: NetworkAdoptionFixture.id, deadline: IOSMonotonicClock.now() + 121,
                                      awaitConsent: { _ in XCTFail("Unbounded intent never receives consent") }) {
      XCTAssertEqual($0.failure, .expired); late.fulfill()
    } }
    wait(for: [late], timeout: 8)
    try h.requireLegacyPreserved()
  }

  func testRemovalRetiresEveryIdentityOwnedByTheHeldMarkerForm() throws {
    for form in [IOSVaultExpectationForm.legacy, .bound(.mainnet, adopted: true)] {
      let h = try AdoptionHarness(legacy: false)
      defer { h.cleanup() }
      let bytes: Data
      if case .legacy = form { bytes = IOSVaultExpectationCodec.legacy } else { bytes = IOSVaultExpectationCodec.encode(.mainnet, adopted: true) }
      try NetworkAdoptionFixture.writeMarker(bytes, in: h.directory, protection: h.protection)
      h.keychain.seed(.legacy, NetworkAdoptionFixture.legacyRecord)
      h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
      h.keychain.seed(.bound(.testnet), NetworkAdoptionFixture.legacyRecord)
      let prepared = try IOSVaultStorage.withLock { try h.marker.prepareRemoval() }
      XCTAssertEqual(prepared.form, form)
      XCTAssertNoThrow(try IOSVaultRemoval.perform(keychain: h.keychain, prepared: prepared).get())
      XCTAssertTrue(h.keychain.identities.isEmpty)
      XCTAssertEqual(h.inventory().state, .empty)
    }
  }

  func testRemovalPreservesMarkerOnPartialKnownIdentityFailureAndRetryCompletes() throws {
    let h = try AdoptionHarness(legacy: false)
    defer { h.cleanup() }
    try NetworkAdoptionFixture.writeMarker(IOSVaultExpectationCodec.encode(.mainnet),
                                           in: h.directory, protection: h.protection)
    h.keychain.seed(.legacy, NetworkAdoptionFixture.legacyRecord)
    h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
    h.keychain.seed(.bound(.testnet), NetworkAdoptionFixture.legacyRecord)
    h.keychain.deleteStatus[NetworkVaultKeychain.key(.bound(.mainnet))] = errSecNotAvailable
    var prepared = try IOSVaultStorage.withLock { try h.marker.prepareRemoval() }
    XCTAssertThrowsError(try IOSVaultRemoval.perform(keychain: h.keychain, prepared: prepared).get())
    XCTAssertEqual(try h.markerBytes(), IOSVaultExpectationCodec.encode(.mainnet))
    XCTAssertNil(h.keychain.data(.legacy))
    XCTAssertNotNil(h.keychain.data(.bound(.mainnet)))
    XCTAssertNotNil(h.keychain.data(.bound(.testnet)))
    h.keychain.deleteStatus = [:]
    prepared = try IOSVaultStorage.withLock { try h.marker.prepareRemoval() }
    XCTAssertNoThrow(try IOSVaultRemoval.perform(keychain: h.keychain, prepared: prepared).get())
    XCTAssertTrue(h.keychain.identities.isEmpty)
    XCTAssertEqual(h.inventory().state, .empty)
  }

  func testAdoptionChannelAcceptsOnlyAnExactVersionAndIdentifier() {
    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: NetworkVaultKeychain(), testExpectations: SyntheticVaultExpectations(),
                                          admission: admission, sessions: AdoptionVaultSessions(), network: .mainnet)
    let bridge = NativeBridge(testVault: coordinator, admission: admission)
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    for arguments: Any? in [nil, ["version": 1], ["version": 1, "id": "short"], ["version": true, "id": NetworkAdoptionFixture.id],
                            ["version": 1, "id": NetworkAdoptionFixture.id, "consent": true],
                            ["version": 1, "id": NetworkAdoptionFixture.id, "network": "mainnet"]] {
      for method in ["adoptVaultNetwork", "cancelVaultAdoption"] {
        XCTAssertEqual((bridgeCall(messenger, method, arguments) as? FlutterError)?.code, "invalid_argument")
      }
    }
    let absent = bridgeCall(messenger, "cancelVaultAdoption", ["version": 1, "id": NetworkAdoptionFixture.id]) as? [String: Any]
    XCTAssertEqual(absent?["status"] as? String, "absent")
  }

  func testAdoptionLaunchWithoutANativeSheetReservesNoOwner() {
    let admission = IOSRustAdmission(), sessions = AdoptionVaultSessions(), keychain = NetworkVaultKeychain()
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: SyntheticVaultExpectations(),
                                          admission: admission, sessions: sessions, network: .mainnet)
    let bridge = NativeBridge(testVault: coordinator, admission: admission, testPresentationSafe: { true })
    let messenger = NativeBridgeTestMessenger()
    onMain { bridge.configure(messenger: messenger, presenter: { nil }); bridge.didBecomeActive() }
    let launched = bridgeCall(messenger, "adoptVaultNetwork", ["version": 1, "id": NetworkAdoptionFixture.id])
    XCTAssertEqual((launched as? FlutterError)?.code, "vault_inactive")
    XCTAssertEqual(sessions.begins, 0)
    XCTAssertTrue(keychain.reads.isEmpty)
    XCTAssertFalse(coordinator.isBusy)
  }

  // MARK: Native consent evidence

  /// Starts an intent and returns its consent evidence without redeeming it.
  private func awaitConsent(_ coordinator: IOSVaultCoordinator, id: String = NetworkAdoptionFixture.id,
                            deadline: TimeInterval = IOSMonotonicClock.now() + 120,
                            completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) -> IOSAdoptionConsent? {
    let issued = expectation(description: "consent evidence issued")
    var evidence: IOSAdoptionConsent?
    onMain {
      coordinator.adoptNetwork(id: id, deadline: deadline, awaitConsent: { evidence = $0; issued.fulfill() },
                               completion: completion)
    }
    wait(for: [issued], timeout: 8)
    return evidence
  }

  func testNoProtectedReadRustAdoptionOrMutationPrecedesNativeConsent() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    let done = expectation(description: "cancelled before consent")
    let consent = try XCTUnwrap(awaitConsent(coordinator) { XCTAssertEqual($0.failure, .cancelled); done.fulfill() })
    // Owners are reserved; nothing protected or persistent has been touched.
    XCTAssertEqual(consent.disclosure, .useOnMainnet)
    XCTAssertEqual(consent.id, NetworkAdoptionFixture.id)
    XCTAssertTrue(consent.isIssued)
    XCTAssertTrue(h.sessions.isActive)
    XCTAssertTrue(coordinator.isBusy)
    XCTAssertTrue(h.keychain.reads.isEmpty)
    XCTAssertTrue(h.keychain.events.isEmpty)
    XCTAssertEqual(h.sessions.adoptions, 0)
    XCTAssertEqual(h.sessions.verifications, 0)
    // The exact cancellation retires the owner and revokes the evidence.
    onMain { XCTAssertTrue(coordinator.cancelAdoption(id: NetworkAdoptionFixture.id)) }
    wait(for: [done], timeout: 8)
    onMain {
      XCTAssertFalse(consent.isIssued)
      XCTAssertFalse(coordinator.confirmAdoption(consent))
    }
    XCTAssertEqual(h.sessions.retirements, 1)
    XCTAssertTrue(h.keychain.reads.isEmpty)
    try h.requireLegacyPreserved()
  }

  func testConsentEvidenceIsOneUseAndBoundToItsExactOwner() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    let first = expectation(description: "first owner cancelled")
    let stale = try XCTUnwrap(awaitConsent(coordinator) { XCTAssertEqual($0.failure, .cancelled); first.fulfill() })
    onMain { _ = coordinator.cancelAdoption(id: NetworkAdoptionFixture.id) }
    wait(for: [first], timeout: 8)
    // A second owner with the same id: the earlier evidence never redeems it.
    let second = expectation(description: "second owner adopted")
    let current = try XCTUnwrap(awaitConsent(coordinator) { XCTAssertNil($0.failure); second.fulfill() })
    XCTAssertFalse(stale === current)
    onMain {
      XCTAssertFalse(coordinator.confirmAdoption(stale))
      XCTAssertTrue(current.isIssued)
      XCTAssertTrue(coordinator.isBusy)
    }
    XCTAssertTrue(h.keychain.reads.isEmpty)
    onMain {
      XCTAssertTrue(coordinator.confirmAdoption(current))
      XCTAssertFalse(coordinator.confirmAdoption(current))
    }
    wait(for: [second], timeout: 8)
    // Exactly one fresh authenticated legacy read followed the consent.
    XCTAssertEqual(h.keychain.reads.map(\.identity),
                   [NetworkVaultKeychain.key(.legacy), NetworkVaultKeychain.key(.bound(.mainnet))])
    XCTAssertEqual(h.keychain.reads.first?.context.touchIDAuthenticationAllowableReuseDuration, 0)
    XCTAssertEqual(h.sessions.adoptions, 1)
    XCTAssertEqual(h.inventory().state, .locked)
  }

  func testBackgroundResignOrExpiryRevokesPendingConsentWithoutAuthentication() throws {
    for interruption in ["background", "resign", "expiry"] {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      let clock = VaultTestClock()
      let coordinator = h.coordinator(now: clock.now)
      onMain { coordinator.didBecomeActive() }
      let expected: IOSVaultFailure = interruption == "expiry" ? .expired : .cancelled
      let done = expectation(description: "pending consent \(interruption)")
      let consent = try XCTUnwrap(awaitConsent(coordinator, deadline: clock.now() + 120) {
        XCTAssertEqual($0.failure, expected, interruption); done.fulfill()
      })
      onMain {
        switch interruption {
        case "background": coordinator.didEnterBackground(allowIdleReset: false)
        case "resign": XCTAssertFalse(coordinator.willResignActive(allowIdleReset: false))
        default:
          clock.set(220)
          XCTAssertFalse(coordinator.confirmAdoption(consent), interruption)
        }
      }
      wait(for: [done], timeout: 8)
      onMain {
        XCTAssertFalse(consent.isIssued, interruption)
        coordinator.didBecomeActive()
        XCTAssertFalse(coordinator.confirmAdoption(consent), interruption)
      }
      XCTAssertTrue(h.keychain.reads.isEmpty, interruption)
      XCTAssertEqual(h.sessions.adoptions, 0, interruption)
      try h.requireLegacyPreserved()
    }
  }

  func testReconciliationConsentDisclosesNoPendingNetworkChange() throws {
    let h = try AdoptionHarness(legacy: false)
    defer { h.cleanup() }
    try NetworkAdoptionFixture.writeMarker(IOSVaultExpectationCodec.encode(.mainnet, adopted: true),
                                           in: h.directory, protection: h.protection)
    h.keychain.seed(.legacy, NetworkAdoptionFixture.legacyRecord)
    h.keychain.seed(.bound(.mainnet), NetworkAdoptionFixture.adoptedRecord)
    let coordinator = h.coordinator()
    onMain { coordinator.didBecomeActive() }
    let done = expectation(description: "reconciliation cancelled")
    let consent = try XCTUnwrap(awaitConsent(coordinator) { XCTAssertEqual($0.failure, .cancelled); done.fulfill() })
    XCTAssertEqual(consent.disclosure, .finishUpdate)
    let copy = IOSNetworkAdoptionViewController.copy(for: consent.disclosure)
    XCTAssertFalse((copy.body + [copy.title, copy.note, copy.action]).contains { $0.contains("Use on Mainnet") })
    XCTAssertTrue(copy.body.contains { $0.contains("Nothing about the network changes") })
    onMain { _ = coordinator.cancelAdoption(id: NetworkAdoptionFixture.id) }
    wait(for: [done], timeout: 8)
    XCTAssertTrue(h.keychain.reads.isEmpty)
    XCTAssertEqual(h.keychain.data(.legacy), NetworkAdoptionFixture.legacyRecord)
    XCTAssertEqual(h.inventory().state, .adoptionIncomplete)
  }

  func testAdoptionCopyDisclosesSameWordsAndPairingWithoutSecrets() {
    let copy = IOSNetworkAdoptionViewController.copy(for: .useOnMainnet)
    XCTAssertEqual(copy.action, "Use on Mainnet")
    XCTAssertTrue(copy.body.contains { $0.contains("recovery words stay the same") })
    XCTAssertTrue(copy.body.contains { $0.contains("do not need to pair again") })
    XCTAssertTrue(copy.body.contains { $0.contains("earlier copy stays in place") })
    XCTAssertEqual(copy.note,
                   "Keep your recovery backup available while this update finishes. This screen does not show recovery words.")
    XCTAssertFalse(copy.note.contains("cancel"))
    XCTAssertFalse(copy.note.contains("view"))
    XCTAssertEqual(IOSNetworkAdoptionViewController.copy(for: .finishUpdate).action, "Finish update")
  }

  // MARK: Native flow ordering (sheet stand-in; no UIKit presentation)

  private final class AdoptionFlowRig {
    var foreground = true, presentationCurrent = true, presentationFailure = false
    var dismissalResult: Result<Void, IOSVaultFailure> = .success(())
    var holdDismissal = false
    var presentations: [IOSAdoptionDisclosure] = [], disables = 0
    var confirm: (() -> Void)?, cancel: (() -> Void)?
    var pendingDismissal: ((Result<Void, IOSVaultFailure>) -> Void)?
    func flow(_ coordinator: IOSVaultCoordinator, id: String = NetworkAdoptionFixture.id) -> IOSVaultAdoptionFlow {
      IOSVaultAdoptionFlow(id: id,
        begin: { awaitConsent, completion in
          coordinator.adoptNetwork(id: id, deadline: IOSMonotonicClock.now() + 120,
                                   awaitConsent: awaitConsent, completion: completion)
        }, redeem: coordinator.confirmAdoption, cancelOwner: coordinator.cancelAdoption,
        foreground: { self.foreground }, presentationCurrent: { self.presentationCurrent },
        present: { disclosure, confirm, cancel in
          self.presentations.append(disclosure)
          if self.presentationFailure { throw IOSVaultFailure.inactive }
          self.confirm = confirm; self.cancel = cancel
        }, disable: { self.disables += 1; self.confirm = nil; self.cancel = nil },
        dismiss: { closed in
          if self.holdDismissal { self.pendingDismissal = closed } else { closed(self.dismissalResult) }
        })
    }
  }

  private func waitUntil(_ description: String, _ condition: @escaping () -> Bool) {
    let deadline = Date().addingTimeInterval(8)
    while !condition() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    XCTAssertTrue(condition(), description)
  }

  func testAdoptionFlowRedeemsOnlyAfterTheSheetActionAndDismissesBeforeReplying() throws {
    let h = try AdoptionHarness()
    defer { h.cleanup() }
    let coordinator = h.coordinator(), rig = AdoptionFlowRig(), registry = IOSVaultAdoptionRegistry()
    rig.holdDismissal = true
    onMain { coordinator.didBecomeActive() }
    var reply: Result<Void, IOSVaultFailure>?
    onMain { registry.launch(id: NetworkAdoptionFixture.id, create: { rig.flow(coordinator) }) { reply = $0 } }
    waitUntil("sheet presented") { rig.confirm != nil }
    XCTAssertEqual(rig.presentations, [.useOnMainnet])
    XCTAssertTrue(h.keychain.reads.isEmpty)
    // Another intent, id or channel cancellation for a foreign id cannot interfere.
    onMain {
      XCTAssertTrue(registry.hasOwner)
      XCTAssertFalse(registry.cancel(id: String(repeating: "b", count: 64)))
      registry.launch(id: String(repeating: "c", count: 64), create: { XCTFail("Replaced owner"); return rig.flow(coordinator) }) {
        XCTAssertEqual($0.failure, .busy)
      }
    }
    // An interruption after consent (an OS prompt) does not cancel through the flow.
    h.keychain.onRead = { _ in DispatchQueue.main.sync { registry.interrupt() } }
    onMain { rig.confirm?() }
    XCTAssertEqual(rig.disables, 1)
    XCTAssertNil(rig.cancel)
    waitUntil("terminal owner waits for dismissal") { rig.pendingDismissal != nil }
    XCTAssertNil(reply)
    XCTAssertTrue(registry.hasOwner)
    onMain { rig.pendingDismissal?(.success(())) }
    XCTAssertNil(reply?.failure)
    XCTAssertNotNil(reply)
    XCTAssertFalse(registry.hasOwner)
    XCTAssertEqual(h.inventory().state, .locked)
    XCTAssertEqual(h.keychain.reads.count, 2)
    // Exact-id replay returns the immutable outcome without a new owner.
    var replay: Result<Void, IOSVaultFailure>?
    onMain { registry.launch(id: NetworkAdoptionFixture.id, create: { XCTFail("Replay created"); return rig.flow(coordinator) }) { replay = $0 } }
    XCTAssertNotNil(replay); XCTAssertNil(replay?.failure)
    XCTAssertEqual(h.sessions.begins, 1)
  }

  func testAdoptionFlowCancelPresentationLossAndPresentFailureNeverAuthenticate() throws {
    for scenario in ["sheet cancel", "presentation lost", "present failed", "background", "channel cancel"] {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      let coordinator = h.coordinator(), rig = AdoptionFlowRig(), registry = IOSVaultAdoptionRegistry()
      rig.presentationFailure = scenario == "present failed"
      onMain { coordinator.didBecomeActive() }
      var reply: Result<Void, IOSVaultFailure>?
      onMain { registry.launch(id: NetworkAdoptionFixture.id, create: { rig.flow(coordinator) }) { reply = $0 } }
      waitUntil("presentation attempted \(scenario)") { !rig.presentations.isEmpty }
      onMain {
        switch scenario {
        case "sheet cancel": rig.cancel?()
        case "presentation lost": rig.presentationCurrent = false; rig.confirm?()
        case "background": registry.interrupt(); coordinator.didEnterBackground(allowIdleReset: false)
        case "channel cancel": XCTAssertTrue(registry.cancel(id: NetworkAdoptionFixture.id))
        default: break
        }
      }
      waitUntil("terminal reply \(scenario)") { reply != nil }
      XCTAssertEqual(reply?.failure, .cancelled, scenario)
      XCTAssertFalse(registry.hasOwner, scenario)
      XCTAssertTrue(h.keychain.reads.isEmpty, scenario)
      XCTAssertEqual(h.sessions.adoptions, 0, scenario)
      try h.requireLegacyPreserved()
    }
  }

  func testAdoptionFlowDismissalFailureNeverRewritesACommittedOutcome() throws {
    for commit in [false, true] {
      let h = try AdoptionHarness()
      defer { h.cleanup() }
      let coordinator = h.coordinator(), rig = AdoptionFlowRig(), registry = IOSVaultAdoptionRegistry()
      rig.dismissalResult = .failure(.storage)
      onMain { coordinator.didBecomeActive() }
      var reply: Result<Void, IOSVaultFailure>?
      onMain { registry.launch(id: NetworkAdoptionFixture.id, create: { rig.flow(coordinator) }) { reply = $0 } }
      waitUntil("sheet presented") { rig.confirm != nil }
      onMain { if commit { rig.confirm?() } else { rig.cancel?() } }
      waitUntil("terminal reply") { reply != nil }
      // A precommit outcome becomes a storage failure; the commit stays reported.
      XCTAssertEqual(reply?.failure, commit ? nil : .storage)
      XCTAssertEqual(h.inventory().state, commit ? .locked : .adoptionRequired)
    }
  }
}

private enum TestPairingDecodeError: Error {
  case invalid
  case emptyFrames
  case tooManyFrames(Int)
  case frameKeys(index: Int, keys: [String])
  case frameSize(index: Int, value: Any.Type?)
  case frameModules(index: Int, size: Int, value: Any.Type?)
  case frameModuleCount(index: Int, size: Int, count: Int)
  case frameModuleAlphabet(index: Int, size: Int)
}

private struct TestCborReader {
  private let bytes: [UInt8]
  private(set) var offset = 0

  init(_ data: Data) { bytes = Array(data) }

  mutating func array() throws -> Int { try value(major: 4) }
  mutating func unsigned() throws -> Int { try value(major: 0) }

  mutating func data() throws -> Data {
    let count = try value(major: 2)
    guard count >= 0, offset <= bytes.count, count <= bytes.count - offset else {
      throw TestPairingDecodeError.invalid
    }
    defer { offset += count }
    return Data(bytes[offset..<(offset + count)])
  }

  mutating func string() throws -> String {
    guard let value = String(data: try data(major: 3), encoding: .utf8) else {
      throw TestPairingDecodeError.invalid
    }
    return value
  }

  mutating func finish() throws {
    guard offset == bytes.count else { throw TestPairingDecodeError.invalid }
  }

  private mutating func data(major: UInt8) throws -> Data {
    let count = try value(major: major)
    guard count >= 0, offset <= bytes.count, count <= bytes.count - offset else {
      throw TestPairingDecodeError.invalid
    }
    defer { offset += count }
    return Data(bytes[offset..<(offset + count)])
  }

  private mutating func value(major: UInt8) throws -> Int {
    guard offset < bytes.count else { throw TestPairingDecodeError.invalid }
    let head = bytes[offset]
    offset += 1
    guard head >> 5 == major else { throw TestPairingDecodeError.invalid }
    let additional = head & 0x1f
    if additional < 24 { return Int(additional) }
    let count: Int
    switch additional {
    case 24: count = 1
    case 25: count = 2
    case 26: count = 4
    case 27: count = 8
    default: throw TestPairingDecodeError.invalid
    }
    guard offset <= bytes.count, count <= bytes.count - offset else {
      throw TestPairingDecodeError.invalid
    }
    var value: UInt64 = 0
    for byte in bytes[offset..<(offset + count)] { value = (value << 8) | UInt64(byte) }
    offset += count
    guard value <= UInt64(Int.max) else { throw TestPairingDecodeError.invalid }
    return Int(value)
  }
}

private struct TestAccountExport {
  let seedFingerprint: Data
  let accountCommitment: Data

  init(_ bytes: Data) throws {
    var reader = TestCborReader(bytes)
    guard try reader.array() == 8, try reader.unsigned() == 1,
          try reader.unsigned() == 1, [1, 2].contains(try reader.unsigned()),
          try reader.unsigned() == 0 else { throw TestPairingDecodeError.invalid }
    seedFingerprint = try reader.data()
    _ = try reader.string()
    _ = try reader.unsigned()
    accountCommitment = try reader.data()
    try reader.finish()
    guard seedFingerprint.count == 32, accountCommitment.count == 32 else {
      throw TestPairingDecodeError.invalid
    }
  }
}

private struct TestPairingEnvelope {
  let baseAccount: Data
  let baseCommitment: Data
  let contextBaseCommitment: Data
  let saplingDfvk: Data
  let reviewContextCommitment: Data
  let transparentAccountPublicKey: Data

  init(_ bytes: Data) throws {
    var reader = TestCborReader(bytes)
    guard try reader.array() == 5, try reader.unsigned() == 1,
          try reader.unsigned() == 9 else { throw TestPairingDecodeError.invalid }
    baseAccount = try reader.data()
    baseCommitment = try TestAccountExport(baseAccount).accountCommitment
    guard try reader.array() == 4 else { throw TestPairingDecodeError.invalid }
    contextBaseCommitment = try reader.data()
    saplingDfvk = try reader.data()
    _ = try reader.unsigned()
    reviewContextCommitment = try reader.data()
    guard try reader.array() == 2, try reader.unsigned() == 1 else {
      throw TestPairingDecodeError.invalid
    }
    transparentAccountPublicKey = try reader.data()
    try reader.finish()
    guard contextBaseCommitment.count == 32, reviewContextCommitment.count == 32,
          transparentAccountPublicKey.count == 65,
          [2, 3].contains(transparentAccountPublicKey[32]) else {
      throw TestPairingDecodeError.invalid
    }
  }
}

private enum TestPairingQr {
  static func evidence(frames: [[String: Any]], expected: Data) throws -> Data {
    guard !frames.isEmpty else { throw TestPairingDecodeError.emptyFrames }
    guard frames.count <= 6 else { throw TestPairingDecodeError.tooManyFrames(frames.count) }
    for (index, frame) in frames.enumerated() {
      try validateFrame(frame, index: index)
    }
    return try JSONSerialization.data(withJSONObject: [
      "schema": "seal.ios-pairing-qr-evidence.v1",
      "syntheticOnly": true,
      "expectedCbor": expected.hex,
      "frames": frames,
    ], options: [.prettyPrinted, .sortedKeys])
  }

  private static func validateFrame(_ frame: [String: Any], index: Int) throws {
    let keys = frame.keys.sorted()
    guard Set(keys) == ["size", "modules"] else {
      throw TestPairingDecodeError.frameKeys(index: index, keys: keys)
    }
    guard let size = frame["size"] as? Int, (21...117).contains(size) else {
      throw TestPairingDecodeError.frameSize(
        index: index, value: frame["size"].map { type(of: $0) }
      )
    }
    guard let modules = frame["modules"] as? String else {
      throw TestPairingDecodeError.frameModules(
        index: index, size: size, value: frame["modules"].map { type(of: $0) }
      )
    }
    guard modules.utf8.count == size * size else {
      throw TestPairingDecodeError.frameModuleCount(
        index: index, size: size, count: modules.utf8.count
      )
    }
    guard modules.utf8.allSatisfy({ $0 == 48 || $0 == 49 }) else {
      throw TestPairingDecodeError.frameModuleAlphabet(index: index, size: size)
    }
  }
}

private extension Data {
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}

private extension Result {
  var failure: Failure? {
    if case .failure(let failure) = self { return failure }
    return nil
  }
}
