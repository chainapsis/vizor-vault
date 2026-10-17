#if DEBUG && SEAL_APP_E2E && targetEnvironment(simulator)
import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security
import UIKit

private let iosNetworkAdoptionE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSNetworkAdoptionE2E.handleNotification(name)
}

/// An excluded Simulator harness for the public network-adoption fixtures.
/// It substitutes Keychain authentication and protection observations only;
/// the coordinator, native adoption sessions, marker implementation and UI are
/// the same implementations used by the application.
enum IOSNetworkAdoptionE2E {
  enum Scenario: String, CaseIterable {
    case consentCancel = "consent-cancel"
    case authDenied = "auth-denied"
    case backgroundConsent = "background-consent"
    case backgroundAuth = "background-auth"
    case success
    case postcommit
    case foreign
    case corruptMarker = "corrupt-marker"
    case corruptRecord = "corrupt-record"
    case reverse
    case unadoptable
  }

  private static let schema = "seal.ios-network-adoption-e2e.v1"
  private static let captureLabels = ["sheet", "terminal", "blocked", "complete", "resumed"]
  private static var current: Context?

  static var isEnabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--seal-network-adoption-e2e")
  }

  static func makeBridge() -> NativeBridge {
    precondition(isEnabled)
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--seal-adoption-scenario"), index + 1 < arguments.count,
          let scenario = Scenario(rawValue: arguments[index + 1]) else {
      preconditionFailure("Missing or invalid network-adoption scenario")
    }
    let resuming = arguments.contains("--seal-adoption-resume")
    precondition(!resuming || scenario == .postcommit)
    let testnetScenario = scenario == .reverse || scenario == .unadoptable
    precondition(testnetScenario == (IOSVaultNetwork.selected == .testnet),
                 "Adoption scenarios require Mainnet; reverse and unadoptable require Testnet")
    let context = Context(scenario: scenario, resuming: resuming)
    precondition(current == nil)
    current = context
    context.prepare()
    context.installCaptureObservers()
    context.capture(resuming ? "resumed" : "prepared", notify: true)

    let admission = IOSRustAdmission()
    let coordinator = IOSVaultCoordinator(testKeychain: context.keychain,
      testExpectations: context.expectations, admission: admission)
    context.coordinator = coordinator
    if scenario == .postcommit && !resuming {
      context.expectations.testAdoptionStep = { step in
        guard step == "retire-marker" else { return }
        context.recordEvent(kind: "fault", label: "postcommit-marker-swap")
        throw IOSVaultFailure.storage
      }
    }
    return NativeBridge(testVault: coordinator, admission: admission,
      testCapabilities: {
        ["platform": "ios", "status": "available", "physicalValidation": false,
         "details": ["Synthetic public adoption fixture. No OS custody evidence."],
         "profiles": [["id": "ios-keychain-user-presence", "status": "available",
                       "reason": "Excluded Simulator adoption adapter."]]]
      }, testInventoryObservation: {
        IOSVaultInventory.observe(keychain: context.keychain, expectations: context.expectations,
                                  network: IOSVaultNetwork.selected)
      })
  }

  fileprivate static func handleNotification(_ name: CFNotificationName?) {
    guard let current, let name else { return }
    let raw = name.rawValue as String
    guard raw.hasPrefix(current.notificationPrefix + "capture-") else { return }
    let label = String(raw.dropFirst((current.notificationPrefix + "capture-").count))
    guard captureLabels.contains(label) else { return }
    DispatchQueue.main.async { current.capture(label, notify: true) }
  }

  private final class Context {
    let scenario: Scenario
    let resuming: Bool
    let evidence: URL
    let state: URL
    let expectations: IOSFileVaultExpectations
    let protection: AdoptionFileProtection
    let keychain: AdoptionKeychain
    let notificationPrefix: String
    weak var coordinator: IOSVaultCoordinator?
    private var events: [[String: Any]] = []
    private var snapshots: [[String: Any]] = []
    private var sequence = 0

    init(scenario: Scenario, resuming: Bool) {
      self.scenario = scenario
      self.resuming = resuming
      let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      evidence = documents.appendingPathComponent("seal-ios-network-adoption-\(scenario.rawValue).json")
      state = documents.appendingPathComponent("seal-ios-network-adoption-state.json")
      notificationPrefix = "com.chainapsis.seal.network-adoption-e2e.\(scenario.rawValue)."
      let directory = IOSFileVaultExpectations.forApp().directory
      let marker = directory.appendingPathComponent("vault.expected")
      protection = AdoptionFileProtection(existing: resuming ? [directory, marker] : [])
      expectations = IOSFileVaultExpectations(testDirectory: directory, testProtection: protection)
      keychain = AdoptionKeychain(state: state, resuming: resuming)
      keychain.owner = self
    }

    func prepare() {
      precondition(Thread.isMainThread)
      let directory = expectations.directory
      if resuming {
        loadEvidence()
        keychain.restore()
        guard (try? expectations.readForm()) == .bound(.mainnet, adopted: true),
              keychain.identities == [.legacy, .bound(.mainnet)] else {
          preconditionFailure("Missing committed public adoption fixture")
        }
        recordEvent(kind: "process", label: "resume")
        return
      }
      for url in [evidence, state] where FileManager.default.fileExists(atPath: url.path) {
        try! FileManager.default.removeItem(at: url)
      }
      if FileManager.default.fileExists(atPath: directory.path) {
        try! FileManager.default.removeItem(at: directory)
      }
      let marker: Data
      switch scenario {
      case .foreign:
        marker = IOSVaultExpectationCodec.encode(.testnet)
        keychain.seed(.bound(.testnet), Fixtures.legacyRecord)
      case .reverse:
        marker = IOSVaultExpectationCodec.encode(.mainnet, adopted: true)
        keychain.seed(.bound(.mainnet), Fixtures.adoptedRecord)
      case .unadoptable:
        marker = IOSVaultExpectationCodec.legacy
        keychain.seed(.legacy, Fixtures.legacyRecord)
      case .corruptMarker:
        marker = Data(repeating: 0xa5, count: IOSVaultExpectationCodec.bytes)
        keychain.seed(.legacy, Fixtures.legacyRecord)
      case .corruptRecord:
        marker = IOSVaultExpectationCodec.legacy
        var corrupt = Fixtures.legacyRecord
        corrupt[corrupt.index(before: corrupt.endIndex)] ^= 0x01
        keychain.seed(.legacy, corrupt)
      default:
        marker = IOSVaultExpectationCodec.legacy
        keychain.seed(.legacy, Fixtures.legacyRecord)
      }
      writeMarker(marker)
      // A new public custody fixture has a fresh display generation as well.
      // Keep the persisted generation untouched for postcommit process resume.
      _ = try! IOSVaultPresentationStore.forApp().bindFresh(
        network: scenario == .reverse ? .mainnet : .testnet)
      recordEvent(kind: "process", label: "fresh")
    }

    func installCaptureObservers() {
      let center = CFNotificationCenterGetDarwinNotifyCenter()
      for label in IOSNetworkAdoptionE2E.captureLabels {
        CFNotificationCenterAddObserver(center, nil, iosNetworkAdoptionE2ENotificationCallback,
          "\(notificationPrefix)capture-\(label)" as CFString, nil, .deliverImmediately)
      }
    }

    func recordEvent(kind: String, label: String) {
      let append = {
        self.sequence += 1
        self.events.append(["sequence": self.sequence, "kind": kind, "label": label])
        self.writeEvidence()
      }
      if Thread.isMainThread { append() } else { DispatchQueue.main.async(execute: append) }
    }

    func keychainMutation(_ label: String) {
      recordEvent(kind: "keychain", label: label)
    }

    func capture(_ label: String, notify: Bool) {
      let perform = {
        precondition(label == "prepared" || IOSNetworkAdoptionE2E.captureLabels.contains(label))
        if label == "blocked" { self.verifyPostcommitGuards() }
        let snapshot = self.makeSnapshot(label: label)
        self.snapshots.removeAll { $0["label"] as? String == label }
        self.snapshots.append(snapshot)
        self.writeEvidence()
        if notify { self.post("\(label)-written") }
      }
      if Thread.isMainThread { perform() } else { DispatchQueue.main.async(execute: perform) }
    }

    private func verifyPostcommitGuards() {
      precondition(Thread.isMainThread && scenario == .postcommit && !resuming)
      guard let coordinator else { preconditionFailure("Missing postcommit coordinator") }
      let before = keychain.counts
      var callbacks = 0
      func requireUncertain<T>(_ operation: String, _ result: Result<T, IOSVaultFailure>) {
        callbacks += 1
        guard case .failure(.adoptionUncertain) = result else {
          preconditionFailure("Postcommit \(operation) was not blocked")
        }
        recordEvent(kind: "guard", label: "\(operation)-vault_adoption_uncertain")
      }
      coordinator.exportAccount(
        id: String(repeating: "a", count: 64),
        deadline: IOSMonotonicClock.now() + 30
      ) { requireUncertain("export", $0) }
      coordinator.beginReviewScan(deadline: IOSMonotonicClock.now() + 30) {
        requireUncertain("review", $0)
      }
      coordinator.revealPhrase(id: String(repeating: "b", count: 64),
        deadline: IOSMonotonicClock.now() + 30, conceal: { _ in }) {
          requireUncertain("phrase", $0)
        }
      coordinator.adoptNetwork(id: String(repeating: "c", count: 64),
        deadline: IOSMonotonicClock.now() + 30,
        awaitConsent: { _ in preconditionFailure("Blocked adoption requested consent") }) {
          requireUncertain("adoption", $0)
        }
      precondition(callbacks == 4 && keychain.counts == before,
                   "Postcommit guard probe touched synthetic custody")
    }

    private func makeSnapshot(label: String) -> [String: Any] {
      let observation = IOSVaultInventory.observe(keychain: keychain, expectations: expectations,
                                                  network: IOSVaultNetwork.selected)
      let form: String
      do {
        switch try expectations.readForm() {
        case nil: form = "absent"
        case .legacy?: form = "legacy"
        case .bound(let network, let adopted)?:
          form = "bound-\(network.label)-\(adopted ? "adopted" : "created")"
        }
      } catch IOSVaultFailure.corrupt { form = "corrupt" }
      catch { form = "unavailable" }
      let marker = try? Data(contentsOf: expectations.directory.appendingPathComponent("vault.expected"))
      let fixtureFacts = Fixtures.facts
      let counts = keychain.counts
      return [
        "label": label,
        "inventory": observation.state.rawValue,
        "inspectionCode": observation.issue?.rawValue ?? NSNull(),
        "form": form,
        "markerHex": marker?.hex ?? NSNull(),
        "records": keychain.recordEvidence,
        "fixture": fixtureFacts,
        "counts": [
          "adds": counts.adds, "deletes": counts.deletes,
          "inventoryReads": counts.inventoryReads,
          "protectedReads": counts.protectedReads, "authentications": counts.authentications,
        ],
      ]
    }

    private func writeMarker(_ bytes: Data) {
      let directory = expectations.directory
      try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      try! protection.apply(directory)
      try! excludeFromBackup(directory)
      let marker = directory.appendingPathComponent("vault.expected")
      precondition(FileManager.default.createFile(atPath: marker.path, contents: bytes,
        attributes: [.posixPermissions: 0o600]))
      try! protection.apply(marker)
      try! excludeFromBackup(marker)
    }

    private func excludeFromBackup(_ source: URL) throws {
      var url = source
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
    }

    private func loadEvidence() {
      let data = try! Data(contentsOf: evidence)
      let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(Set(object.keys) == ["schema", "syntheticCustodyOnly", "buildNetwork",
                                        "scenario", "events", "snapshots"])
      precondition(object["schema"] as? String == IOSNetworkAdoptionE2E.schema)
      precondition(object["scenario"] as? String == scenario.rawValue)
      precondition(object["syntheticCustodyOnly"] as? Bool == true)
      precondition(object["buildNetwork"] as? String == IOSVaultNetwork.selected.label)
      events = object["events"] as! [[String: Any]]
      snapshots = object["snapshots"] as! [[String: Any]]
      sequence = events.compactMap { $0["sequence"] as? Int }.max() ?? 0
    }

    private func writeEvidence() {
      precondition(Thread.isMainThread)
      let object: [String: Any] = [
        "schema": IOSNetworkAdoptionE2E.schema,
        "syntheticCustodyOnly": true,
        "buildNetwork": IOSVaultNetwork.selected.label,
        "scenario": scenario.rawValue,
        "events": events,
        "snapshots": snapshots,
      ]
      let data = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
      precondition(data.count <= 128 * 1024)
      try! data.write(to: evidence, options: [.atomic])
    }

    private func post(_ suffix: String) {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("\(notificationPrefix)\(suffix)" as CFString), nil, nil, true)
    }
  }

  private final class AdoptionFileProtection: IOSVaultExpectationTestProtection {
    private struct Identity: Hashable { let device: Int32; let inode: UInt64 }
    private var protected: Set<Identity> = []

    init(existing: [URL]) {
      for url in existing where FileManager.default.fileExists(atPath: url.path) {
        protected.insert(try! identity(url))
      }
    }

    func apply(_ url: URL) throws {
      try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                            ofItemAtPath: url.path)
      protected.insert(try identity(url))
    }

    func verify(_ url: URL) throws {
      guard protected.contains(try identity(url)) else { throw IOSVaultFailure.corrupt }
    }

    private func identity(_ url: URL) throws -> Identity {
      var info = stat()
      guard lstat(url.path, &info) == 0 else { throw IOSVaultFailure.unavailable }
      return Identity(device: info.st_dev, inode: info.st_ino)
    }
  }

  private final class AdoptionKeychain: IOSVaultKeychain {
    struct Counts: Equatable {
      let adds: Int
      let deletes: Int
      let inventoryReads: Int
      let protectedReads: Int
      let authentications: Int
    }
    private struct Item { let data: Data; let attributes: [String: Any] }
    private let lock = NSLock()
    private let state: URL
    private let resuming: Bool
    private var items: [IOSVaultIdentity: Item] = [:]
    // Retain the exact authorized context so allocator address reuse cannot
    // turn a later context into synthetic authentication reuse. This models
    // this coordinator's same-context contract, not real OS prompt behavior.
    private var authenticatedContexts: [ObjectIdentifier: LAContext] = [:]
    private var addCount = 0, deleteCount = 0, inventoryReadCount = 0, protectedReadCount = 0, authenticationCount = 0
    private var backgroundObserver: NSObjectProtocol?
    weak var owner: Context?

    init(state: URL, resuming: Bool) {
      self.state = state
      self.resuming = resuming
      backgroundObserver = NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
      ) { [weak self] _ in
        self?.clearAuthenticatedContexts()
      }
    }

    deinit {
      if let backgroundObserver { NotificationCenter.default.removeObserver(backgroundObserver) }
    }

    var identities: Set<IOSVaultIdentity> {
      lock.lock(); defer { lock.unlock() }
      return Set(items.keys)
    }

    var counts: Counts {
      lock.lock(); defer { lock.unlock() }
      return Counts(adds: addCount, deletes: deleteCount, inventoryReads: inventoryReadCount,
                    protectedReads: protectedReadCount, authentications: authenticationCount)
    }

    var recordEvidence: [[String: Any]] {
      lock.lock(); defer { lock.unlock() }
      return items.keys.sorted { Fixtures.tag($0) < Fixtures.tag($1) }.map { identity in
        let item = items[identity]!
        return [
          "identity": Fixtures.tag(identity), "size": item.data.count,
          "sha256": item.data.sha256,
          "matchesPublicFixture": Fixtures.expectedRecord(identity) == item.data,
          "protectionValid": Self.protectionValid(item.attributes, identity: identity),
        ]
      }
    }

    func seed(_ identity: IOSVaultIdentity, _ data: Data) {
      lock.lock()
      precondition(items[identity] == nil)
      items[identity] = Item(data: data, attributes: Fixtures.attributes(identity))
      persistLocked()
      lock.unlock()
    }

    func restore() {
      precondition(resuming)
      let data = try! Data(contentsOf: state)
      let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(Set(object.keys) == ["schema", "identities"])
      precondition(object["schema"] as? String == "seal.ios-network-adoption-state.v1")
      let tags = object["identities"] as! [String]
      precondition(tags == tags.sorted() && Set(tags).count == tags.count)
      lock.lock()
      for tag in tags {
        let identity = Fixtures.identity(tag)
        items[identity] = Item(data: Fixtures.expectedRecord(identity), attributes: Fixtures.attributes(identity))
      }
      lock.unlock()
    }

    func add(_ query: CFDictionary) -> OSStatus {
      var values = query as! [String: Any]
      guard let identity = Self.identity(values),
            let value = values.removeValue(forKey: kSecValueData as String),
            CFGetTypeID(value as CFTypeRef) == CFDataGetTypeID(),
            let context = values.removeValue(forKey: kSecUseAuthenticationContext as String) as? LAContext
      else { return errSecParam }
      precondition(context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
      let valueData = value as! CFData
      guard CFDataGetLength(valueData) == IOSVaultQueries.payloadBytes,
            let pointer = CFDataGetBytePtr(valueData) else { return errSecParam }
      let data = Data(bytes: pointer, count: IOSVaultQueries.payloadBytes)
      guard
            data == Fixtures.expectedRecord(identity),
            Self.protectionValid(values.merging([kSecAttrAccessible as String: kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly]) { current, _ in current }, identity: identity)
      else { return errSecParam }
      lock.lock()
      guard items[identity] == nil else { lock.unlock(); return errSecDuplicateItem }
      values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
      items[identity] = Item(data: data, attributes: values)
      addCount += 1
      persistLocked()
      lock.unlock()
      owner?.keychainMutation("added-\(Fixtures.tag(identity))")
      return errSecSuccess
    }

    func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
      let values = query as! [String: Any]
      guard let identity = Self.identity(values),
            let context = values[kSecUseAuthenticationContext as String] as? LAContext else { return (errSecParam, nil) }
      let inventory = values[kSecReturnAttributes as String] as? Bool == true
      let retrieval = values[kSecReturnData as String] as? Bool == true
      guard inventory != retrieval else { return (errSecParam, nil) }
      let contextIdentity = ObjectIdentifier(context)
      lock.lock()
      let item = items[identity]
      let contextAlreadyAuthenticated = authenticatedContexts[contextIdentity] === context
      if inventory { inventoryReadCount += 1 } else { protectedReadCount += 1 }
      lock.unlock()
      guard let item else { return (errSecItemNotFound, nil) }
      if inventory {
        precondition(context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
        return (errSecSuccess, item.attributes as CFDictionary)
      }
      precondition(!Thread.isMainThread && !context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
      owner?.keychainMutation("protected-read-started")
      if contextAlreadyAuthenticated {
        owner?.keychainMutation("protected-read-completed")
        return (errSecSuccess, item.data as CFData)
      }
      lock.lock(); authenticationCount += 1; lock.unlock()
      let (status, _) = IOSAppE2E.authorizePublicFixture()
      if status != errSecSuccess {
        lock.lock(); authenticatedContexts.removeValue(forKey: contextIdentity); lock.unlock()
        owner?.keychainMutation("protected-read-rejected")
        return (status, nil)
      }
      lock.lock(); authenticatedContexts[contextIdentity] = context; lock.unlock()
      owner?.keychainMutation("protected-read-completed")
      return (errSecSuccess, item.data as CFData)
    }

    func delete(_ query: CFDictionary) -> OSStatus {
      let values = query as! [String: Any]
      guard let identity = Self.identity(values),
            let context = values[kSecUseAuthenticationContext as String] as? LAContext else { return errSecParam }
      precondition(context.interactionNotAllowed && context.touchIDAuthenticationAllowableReuseDuration == 0)
      lock.lock()
      deleteCount += 1
      guard items.removeValue(forKey: identity) != nil else { lock.unlock(); return errSecItemNotFound }
      persistLocked()
      lock.unlock()
      owner?.keychainMutation(identity == .legacy ? "legacy-retired" : "deleted-\(Fixtures.tag(identity))")
      return errSecSuccess
    }

    private func clearAuthenticatedContexts() {
      lock.lock()
      authenticatedContexts.removeAll()
      lock.unlock()
    }

    private func persistLocked() {
      let tags = items.keys.map(Fixtures.tag).sorted()
      let data = try! JSONSerialization.data(withJSONObject: [
        "schema": "seal.ios-network-adoption-state.v1", "identities": tags,
      ], options: [.sortedKeys])
      precondition(data.count < 1024)
      try! data.write(to: state, options: [.atomic])
    }

    private static func identity(_ values: [String: Any]) -> IOSVaultIdentity? {
      guard values[kSecClass as String] as? String == kSecClassGenericPassword as String,
            values[kSecAttrSynchronizable as String] as? Bool == false,
            values[kSecUseDataProtectionKeychain as String] as? Bool == true,
            let service = values[kSecAttrService as String] as? String,
            let account = values[kSecAttrAccount as String] as? String else { return nil }
      return IOSVaultIdentity.known.first { $0.service == service && $0.account == account }
    }

    private static func protectionValid(_ values: [String: Any], identity: IOSVaultIdentity) -> Bool {
      values[kSecAttrService as String] as? String == identity.service
        && values[kSecAttrAccount as String] as? String == identity.account
        && values[kSecAttrSynchronizable as String] as? Bool == false
        && values[kSecUseDataProtectionKeychain as String] as? Bool == true
        && values[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly as String
        && values[kSecAttrGeneric as String] as? Data == identity.marker
        && values[kSecAttrAccessControl as String] != nil
    }
  }

  private enum Fixtures {
    static let legacyRecord = bytes("565a4f464656310000010200000000010000000000000000000000000000000000000000000000000000000000000000275e8f875703f3e575376f44233cff14d7feb0e4f9ec18838b0587a2c4129d44")
    static let adoptedRecord = bytes("565a4f4646563100000101000000000100000000000000000000000000000000000000000000000000000000000000000213d2bcd0895a303067930e5bda1fe79057b95da0b42fff7adefdd915ca44df")

    static var facts: [String: Any] {
      [
        "legacySha256": legacyRecord.sha256,
        "adoptedSha256": adoptedRecord.sha256,
        "sameEntropy": legacyRecord[16..<48] == adoptedRecord[16..<48],
        "account0": legacyRecord[11..<15].allSatisfy { $0 == 0 }
          && adoptedRecord[11..<15].allSatisfy { $0 == 0 },
      ]
    }

    static func expectedRecord(_ identity: IOSVaultIdentity) -> Data {
      identity == .bound(.mainnet) ? adoptedRecord : legacyRecord
    }

    static func attributes(_ identity: IOSVaultIdentity) -> [String: Any] {
      guard let access = SecAccessControlCreateWithFlags(
        nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly, .userPresence, nil
      ) else { preconditionFailure("Could not create synthetic adoption access control") }
      var result = IOSVaultQueries.identity(identity)
      result[kSecAttrAccessControl as String] = access
      result[kSecAttrGeneric as String] = identity.marker
      result[kSecAttrAccessible as String] = kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly
      return result
    }

    static func tag(_ identity: IOSVaultIdentity) -> String {
      if identity == .legacy { return "legacy-testnet" }
      if identity == .bound(.mainnet) { return "bound-mainnet" }
      if identity == .bound(.testnet) { return "bound-testnet" }
      preconditionFailure("Unknown vault identity")
    }

    static func identity(_ tag: String) -> IOSVaultIdentity {
      switch tag {
      case "legacy-testnet": return .legacy
      case "bound-mainnet": return .bound(.mainnet)
      case "bound-testnet": return .bound(.testnet)
      default: preconditionFailure("Unknown persisted adoption identity")
      }
    }

    private static func bytes(_ hex: String) -> Data {
      Data(stride(from: 0, to: hex.count, by: 2).map { index in
        let start = hex.index(hex.startIndex, offsetBy: index)
        return UInt8(hex[start..<hex.index(start, offsetBy: 2)], radix: 16)!
      })
    }
  }
}

private extension Data {
  var sha256: String { SHA256.hash(data: self).map { String(format: "%02x", $0) }.joined() }
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}
#endif
