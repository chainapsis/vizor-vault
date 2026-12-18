#if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
import AVFoundation
import CryptoKit
import Darwin
import Flutter
import Foundation
import LocalAuthentication
import Security
import UIKit

private let iosBasicRecoveryGateCallback: CFNotificationCallback = { _, _, name, _, _ in
  guard let name else { return }
  let request = name.rawValue as String
  DispatchQueue.main.async { IOSBasicRecoveryGate.receive(request) }
}

// Excluded BasicRecovery observer. Requests name checkpoints, never authorize
// operations. Only the explicit one-shot fault request mutates synthetic data.
private enum IOSBasicRecoveryGate {
  static var enabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-basic-recovery-e2e")
  }
  static let prefix = "com.keplr.vizor.vault.basic-recovery-e2e."
  static let steps = ["coldPending", "coldHome", "accountHidden", "addresses",
    "phraseCancelled", "phraseWrong", "phraseDone", "phraseClosed", "phraseInterrupted",
    "keep", "removeBack", "removeBackRetry", "removed", "emptyPending", "restored",
    "faultInjected", "faultPending", "fault", "guide", "guideBackground", "faultBack",
    "faultBackground", "coldFaultPending", "coldFault"]
  private static let location = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("vault-basic-recovery-gate.json")
  private static var checkpoints: [[String: Any]] = []
  private static var addresses: [[String: Any]] = []
  private static var processes: [[String: Any]] = []
  private static var readBaseline = 0
  private static var runtime: (() -> IOSAppE2ERuntimeSnapshot)?
  private static var addressSnapshot: (() -> [[String: Any]])?
  private static var authenticationSnapshot: (() -> [[String: Any]])?
  private static var backgroundObserver: NSObjectProtocol?
  private static var faultCoverObservations = 0
  private static var phraseDisclosures = 0
  private static var keychain: IOSAppE2EKeychain?

  static func configure(keychain: IOSAppE2EKeychain,
                        runtime: @escaping () -> IOSAppE2ERuntimeSnapshot,
                        addresses: @escaping () -> [[String: Any]],
                        authentication: @escaping () -> [[String: Any]]) {
    guard enabled else { return }
    precondition(Thread.isMainThread && Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    precondition(IOSAppE2E.welcomeFlow && iosPresentationE2EEnabled)
    self.keychain = keychain; self.runtime = runtime
    addressSnapshot = addresses; authenticationSnapshot = authentication
    if iosPresentationE2EResuming {
      let bytes = try! Data(contentsOf: location)
      precondition(bytes.count <= 64 * 1024)
      let saved = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
      precondition(Set(saved.keys) == ["schema", "checkpoints", "addresses", "authenticationEvents", "processes"])
      precondition(saved["schema"] as? String == "vault.ios-basic-recovery-gate.v1")
      processes = saved["processes"] as! [[String: Any]]
      precondition(!processes.isEmpty)
      checkpoints = saved["checkpoints"] as! [[String: Any]]
      self.addresses = saved["addresses"] as! [[String: Any]]
      precondition((saved["authenticationEvents"] as! [[String: Any]]).isEmpty)
    } else {
      precondition(!FileManager.default.fileExists(atPath: location.path))
    }
    for step in ["initialRestore"] + steps {
      CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
        iosBasicRecoveryGateCallback, (prefix + step) as CFString, nil, .deliverImmediately)
    }
    backgroundObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
        guard checkpoints.contains(where: { $0["step"] as? String == "faultInjected" }) else { return }
        // Inspect the actual native cover installed by SceneDelegate, not an
        // inferred background-state flag or a synthetic cover callback.
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
          .flatMap { $0.windows }.filter { $0.isKeyWindow }
        precondition(windows.count == 1)
        let window = windows[0]
        guard let cover = window.viewWithTag(IOSScanPreviewHost.privacyCoverTag) else {
          preconditionFailure("The fault screen backgrounded without the native cover")
        }
        precondition(cover.superview === window && !cover.isHidden && cover.alpha == 1 && cover.isOpaque)
        precondition(cover.frame.contains(window.bounds))
        faultCoverObservations += 1
      }
  }

  static func recordPhraseDisclosure(_ status: UInt32) {
    guard enabled, status == 0 else { return }
    phraseDisclosures += 1
  }

  private static func digest(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
  }

  private static func readFile(_ name: String, count: Int) -> (Data, UInt64) {
    let directory = IOSWalletFiles.forApp().directory
    var parent = stat()
    precondition(lstat(directory.path, &parent) == 0 && parent.st_mode & S_IFMT == S_IFDIR)
    precondition(parent.st_uid == getuid() && parent.st_mode & 0o777 == 0o700)
    let location = directory.appendingPathComponent(name)
    precondition(try! location.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    let descriptor = open(location.path, O_RDONLY | O_NOFOLLOW)
    precondition(descriptor >= 0)
    defer { precondition(close(descriptor) == 0) }
    var info = stat()
    precondition(fstat(descriptor, &info) == 0 && info.st_mode & S_IFMT == S_IFREG)
    precondition(info.st_uid == getuid() && info.st_nlink == 1 && info.st_mode & 0o777 == 0o600)
    precondition(info.st_size == count)
    var bytes = Data(count: count)
    let length = bytes.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, count) }
    precondition(length == count)
    return (bytes, UInt64(info.st_ino))
  }

  private static func attempts(root: Data) -> Int {
    let sealed = readFile("attempts.bin", count: IOSWalletFiles.counterBytes).0
    let box = try! ChaChaPoly.SealedBox(combined: sealed)
    let key = root.withUnsafeBytes { SymmetricKey(data: UnsafeRawBufferPointer(rebasing: $0[32..<64])) }
    var plain = try! ChaChaPoly.open(box, using: key,
      authenticating: Data("vault.multi-wallet.attempts.v1".utf8))
    defer { plain.resetBytes(in: 0..<plain.count) }
    precondition(plain.count == 100 && plain.prefix(8) == Data("VVMTRY01".utf8))
    precondition(plain[8..<24].elementsEqual(root[16..<32]))
    return plain[48..<52].reduce(0) { ($0 << 8) | Int($1) }
  }

  private static func injectDocumentFault() {
    precondition(!checkpoints.contains(where: { $0["step"] as? String == "faultInjected" }))
    precondition(nativeIdle())
    let before = readFile("wallets.bin", count: IOSWalletFiles.documentBytes)
    let location = IOSWalletFiles.forApp().directory.appendingPathComponent("wallets.bin")
    let descriptor = open(location.path, O_WRONLY | O_NOFOLLOW)
    precondition(descriptor >= 0)
    defer { precondition(close(descriptor) == 0) }
    var info = stat()
    precondition(fstat(descriptor, &info) == 0 && UInt64(info.st_ino) == before.1)
    precondition(info.st_nlink == 1 && info.st_uid == getuid() && info.st_size == IOSWalletFiles.documentBytes)
    var byte = before.0[12] ^ 1
    precondition(pwrite(descriptor, &byte, 1, 12) == 1 && fsync(descriptor) == 0)
    let after = readFile("wallets.bin", count: IOSWalletFiles.documentBytes)
    precondition(after.1 == before.1 && before.0.enumerated().allSatisfy {
      after.0[$0.offset] == ($0.offset == 12 ? $0.element ^ 1 : $0.element)
    })
  }

  private static func nativeIdle() -> Bool {
    guard let value = runtime?() else { return false }
    return !value.canonicalSigningOwner && !value.unifiedOwner && !value.addressOwner &&
      !value.unifiedPassive && !value.sharedOwner && value.sharedPhase == nil &&
      !value.responseLeaseRetained && !value.framesRetained && !value.cleanupFault &&
      !value.cameraOwner && !value.vaultBusy && !value.storageOwner &&
      !value.storageCleanupFault && !value.canonicalCleanupFault && !value.unifiedCleanupFault
  }

  static func receive(_ request: String) {
    precondition(enabled && Thread.isMainThread && checkpoints.count < steps.count)
    let step = String(request.dropFirst(prefix.count))
    if step == "initialRestore" {
      precondition(iosPresentationE2EFresh && processes.isEmpty && checkpoints.isEmpty)
      save(request, step: step)
      return
    }
    precondition(iosPresentationE2EResuming && step == steps[checkpoints.count])
    guard let keychain, var root = keychain.fixtureSnapshot() else { preconditionFailure("Missing synthetic Root64") }
    defer { root.resetBytes(in: 0..<root.count) }
    precondition(root.count == 64 && authenticationSnapshot?().isEmpty == true)
    if step == "faultInjected" { injectDocumentFault() }
    if step == "addresses" { addresses = addressSnapshot!() }
    let document = readFile("wallets.bin", count: IOSWalletFiles.documentBytes)
    let currentReads = keychain.reads
    checkpoints.append(["step": step, "protectedReads": currentReads,
      "readDelta": currentReads - readBaseline, "attemptFailures": attempts(root: root),
      "rootSha256": digest(root), "documentSha256": digest(document.0),
      "documentBytes": document.0.count, "documentInode": document.1,
      "nativeIdle": nativeIdle(), "phraseDisclosures": phraseDisclosures,
      "faultCoverObservations": faultCoverObservations,
      "faultOffset": checkpoints.contains(where: { $0["step"] as? String == "faultInjected" }) || step == "faultInjected" ? 12 : NSNull()])
    readBaseline = currentReads
    save(request, step: step)
  }

  private static func save(_ request: String, step: String) {
    if ["initialRestore", "removed", "faultBackground", "coldFault"].contains(step) {
      processes.append(IOSAppE2E.basicProcessEvidence(endingAt: step))
    }
    let object: [String: Any] = ["schema": "vault.ios-basic-recovery-gate.v1",
      "checkpoints": checkpoints, "addresses": addresses, "processes": processes,
      "authenticationEvents": authenticationSnapshot!()]
    let bytes = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    precondition(bytes.count <= 64 * 1024)
    try! bytes.write(to: location, options: .atomic)
    IOSAppE2E.flushEvidence()
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName((request + ".written") as CFString), nil, nil, true)
  }
}

private enum IOSRecoveryFixtureRole {
  static let recoverySave = "vault.native.recovery.save"
  static let recoveryBackupWritten = "vault.native.recovery.backup_written"
  static let recoveryCancel = "vault.native.recovery.cancel"
}

// Excluded R3 harness: generated words never leave the app process. The runner
// must verify its actual capture-disabled xctestrun before enabling this lane.
private let iosR3RecoveryCallback: CFNotificationCallback = { _, _, name, _, _ in
  guard let value = name?.rawValue as String? else { return }
  DispatchQueue.main.async { IOSR3RecoveryRelay.receive(value) }
}

private enum IOSR3RecoveryRelay {
  private enum Step {
    case button(String)
    case answer(wrong: Bool, status: UInt32, remaining: UInt32)
    case sameDraft
    case finish(saved: Bool)
  }
  static var enabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-r3-created-relay-e2e")
  }
  private static var selected: String {
    let args = ProcessInfo.processInfo.arguments
    guard let index = args.firstIndex(of: "--vault-r3-created-relay-e2e"), index + 1 < args.count else { return "" }
    return args[index + 1]
  }
  private static let cases = ["mismatch-save", "exhaust-restart", "exhaust-close", "show-again", "words-home"]
  private static var prefix: String {
    "com.keplr.vizor.vault.r3-recovery.\(ProcessInfo.processInfo.environment["VAULT_IOS_R3_NONCE"] ?? "")."
  }
  private final class Packet {
    let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: 48)
    init() { bytes.initialize(repeating: 0, count: 48) }
    func clear() { _ = memset_s(bytes, 48, 0, 48) }
    deinit { clear(); bytes.deallocate() }
  }
  private static let packet = Packet()
  private static var hasWords = false
  private static var quizChoice: Int?
  private static var liveDraft = false
  private static var creates = 0
  private static var wordPackets = 0
  private static var checks: [(UInt32, UInt32)] = []
  private static var events: [[String: Any]] = []
  private static var observers: [NSObjectProtocol] = []
  private static var snapshot: (() -> IOSAppE2ERuntimeSnapshot)?
  private static var inventory: (() -> IOSVaultInventory)?
  private static var initialCommits = 0
  private static var priorIdle = false
  private static var begun = false
  private static var ready = false
  private static var started = false
  private static var failed = false
  private static var closing = false
  private static var closed = false
  private static var homeObserved = false
  private static var epoch = 0
  private static var steps: [Step] = []

  static func configure(snapshot read: @escaping () -> IOSAppE2ERuntimeSnapshot,
                        inventory observe: @escaping () -> IOSVaultInventory) {
    guard enabled else { return }
    precondition(Thread.isMainThread && !begun && cases.contains(selected))
    let env = ProcessInfo.processInfo.environment
    precondition(Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    precondition(ProcessInfo.processInfo.arguments.filter { $0.hasPrefix("--vault-") }
      == ["--vault-app-e2e", "--vault-system-password-keyboard-e2e", "--vault-r3-created-relay-e2e"])
    precondition(env["VAULT_R3_CAPTURE_POLICY_CHECKED"] == "1")
    precondition(env["VAULT_IOS_R3_NONCE"]?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    precondition(!IOSCreationModeE2E.enabled && !iosPresentationE2EEnabled
      && !IOSSigningRoundE2E.enabled)
    begun = true; snapshot = read; inventory = observe
    initialCommits = IOSAppE2E.keychain.creations
    priorIdle = UIApplication.shared.isIdleTimerDisabled
    for action in ["continue", "contain"] {
      CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
        iosR3RecoveryCallback, (prefix + action) as CFString, nil, .deliverImmediately)
    }
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { _ in
        guard begun && !closed && creates > 0 else { return }
        clear(); epoch += 1
        if selected != "words-home" { contain("unexpected-inactive") }
      })
    observers.append(NotificationCenter.default.addObserver(
      forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
        guard begun && !closed && creates > 0 else { return }
        clear(); homeObserved = true
        record("actual-background")
        if selected == "words-home" { finish(saved: false) }
      })
    record("configured")
  }

  static var evidence: [String: Any] {
    ["schema": "vault.ios-r3-created-relay.v1", "case": selected,
     "nativeGeneratedDraft": true, "systemKeychainExercised": false,
     "osAuthenticationExercised": false, "wordExported": false,
     "explicitScreenshots": 0, "creates": creates, "wordPacketReads": wordPackets,
     "checks": checks.map { ["status": $0.0, "attemptsRemaining": $0.1] },
     "events": events, "failed": failed, "closed": closed]
  }
  private static func record(_ phase: String, _ facts: [String: Any] = [:]) {
    precondition(Thread.isMainThread)
    events.append(facts.merging(["phase": phase]) { _, new in new })
    IOSAppE2E.flushEvidence()
  }
  private static func signal(_ name: String) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName((prefix + name) as CFString), nil, nil, true)
  }
  private static func clear() {
    packet.clear(); hasWords = false; quizChoice = nil
  }
  static func created(_ result: VaultNativeLeaseResult) {
    precondition(Thread.isMainThread)
    if liveDraft { failed = true }
    clear()
    guard result.status == 0 else { failed = true; return }
    creates += 1; liveDraft = true
    record("created", ["count": creates])
  }
  static func captureWords(_ result: VaultNativeFinishResult) {
    precondition(Thread.isMainThread)
    guard liveDraft, result.status == 0, result.response.len == 48, let p = result.response.data,
          (0..<24).allSatisfy({ Int(p[$0 * 2]) * 256 + Int(p[$0 * 2 + 1]) < 2048 }) else {
      failed = true; clear(); return
    }
    packet.bytes.update(from: p, count: 48); hasWords = true; wordPackets += 1
    if !ready {
      let ticket = epoch
      awaitCondition(ticket: ticket, condition: {
        hasWords && control(IOSRecoveryFixtureRole.recoveryBackupWritten) != nil
      }) {
        guard UIApplication.shared.isIdleTimerDisabled else { contain("word-wake-missing"); return }
        ready = true
        record("words-ready", ["idleTimerDisabled": true])
        signal("words-ready")
      }
    }
  }
  static func observeQuiz(_ bytes: UnsafeBufferPointer<UInt8>) {
    precondition(Thread.isMainThread)
    guard liveDraft, hasWords, bytes.count == 22, bytes[0] == 1,
          bytes[1] <= 4, bytes[2] < 24 else { failed = true; clear(); return }
    quizChoice = nil
    let outcome = bytes[1]
    if outcome <= 2 {
      let word = packet.bytes.advanced(by: Int(bytes[2]) * 2)
      quizChoice = (0..<5).first { option in
        let offset = 12 + option * 2
        return bytes[offset] == word[0] && bytes[offset + 1] == word[1]
      }
      if quizChoice == nil { failed = true; clear(); return }
    }
    if outcome != 0 {
      let status: UInt32 = switch outcome {
      case 1: 1
      case 2: 24
      case 3: 25
      default: 0
      }
      checks.append((status, UInt32(bytes[3])))
      record("actual-rust-check", ["status": status, "attemptsRemaining": bytes[3], "wordIndex": bytes[2]])
    }
  }
  static func aborted(_ status: UInt32) {
    clear()
    if status == 0 || status == 5 { liveDraft = false }
    else { failed = true }
    record("actual-abort", ["status": status])
  }
  static func reset(_ success: Bool) {
    clear(); if success { liveDraft = false } else { failed = true }
    record("actual-reset", ["success": success])
  }

  fileprivate static func receive(_ value: String) {
    guard enabled, begun, !closed else { return }
    if value == prefix + "contain" { contain("runner-requested-containment"); return }
    guard value == prefix + "continue", ready, !started else { return }
    started = true
    if selected == "words-home" { signal("home-ready"); return }
    let written = Step.button(IOSRecoveryFixtureRole.recoveryBackupWritten)
    let cancel = Step.button(IOSRecoveryFixtureRole.recoveryCancel)
    let wrong2 = Step.answer(wrong: true, status: 24, remaining: 2)
    let wrong1 = Step.answer(wrong: true, status: 24, remaining: 1)
    let exhausted = Step.answer(wrong: true, status: 25, remaining: 0)
    func correct(_ remaining: UInt32) -> [Step] {
      Array(repeating: .answer(wrong: false, status: 1, remaining: remaining), count: 23)
        + [.answer(wrong: false, status: 0, remaining: remaining)]
    }
    switch selected {
    case "mismatch-save":
      steps = [written, wrong2] + correct(2)
        + [.button(IOSRecoveryFixtureRole.recoverySave), .finish(saved: true)]
    case "show-again":
      steps = [written, wrong2, wrong1, exhausted, written, .sameDraft, written] + correct(3)
        + [cancel, .finish(saved: false)]
    case "exhaust-restart":
      steps = [written, wrong2, wrong1, exhausted, written, .sameDraft, written,
               .answer(wrong: false, status: 1, remaining: 3), cancel, .finish(saved: false)]
    case "exhaust-close":
      steps = [written, wrong2, wrong1, exhausted, cancel, .finish(saved: false)]
    default: contain("invalid-scenario"); return
    }
    advance()
  }

  private static func advance() {
    guard !failed, !closing, !steps.isEmpty else { if failed { contain("relay-failed") }; return }
    let next = steps.removeFirst(), ticket = epoch
    switch next {
    case .button(let id):
      awaitCondition(ticket: ticket, condition: { control(id) != nil }) {
        guard let button = control(id) as? UIButton else { contain("button-unavailable"); return }
        if id == IOSRecoveryFixtureRole.recoverySave { clear() }
        button.sendActions(for: .touchUpInside)
        DispatchQueue.main.async { if ticket == epoch { advance() } }
      }
    case .answer(let wrong, let expectedStatus, let remaining):
      func optionButton() -> UIButton? {
        guard let correct = quizChoice else { return nil }
        let selected = wrong ? (correct + 1) % 5 : correct
        return control("vault.native.recovery.quiz_option_\(selected + 1)") as? UIButton
      }
      awaitCondition(ticket: ticket, condition: { optionButton() != nil }) {
        guard let button = optionButton(), hasWords else { contain("quiz-option-unavailable"); return }
        let before = checks.count
        button.sendActions(for: .touchUpInside)
        // Flutter semantics dispatch is asynchronous. Observe the real native
        // result before driving the next step, rather than tapping twice.
        awaitCondition(ticket: ticket, condition: { checks.count == before + 1 }) {
          guard let actual = checks.last, actual.0 == expectedStatus,
                actual.1 == remaining else { contain("rust-result-mismatch"); return }
          advance()
        }
      }
    case .sameDraft:
      awaitCondition(ticket: ticket, condition: {
        creates == 1 && hasWords && control(IOSRecoveryFixtureRole.recoveryBackupWritten) != nil
      }) {
        record("same-draft-after-exhaustion", ["exhausted": checks.last?.0 == 25, "creates": creates])
        advance()
      }
    case .finish(let saved): finish(saved: saved)
    }
  }

  private static func controllers() -> [UIViewController] {
    func descend(_ controller: UIViewController) -> [UIViewController] {
      [controller] + controller.children.flatMap(descend) + (controller.presentedViewController.map(descend) ?? [])
    }
    return UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }.filter { !$0.isHidden }.compactMap { $0.rootViewController }.flatMap(descend)
  }
  fileprivate static func recoveryController() -> IOSRecoveryOwner? {
    NativeBridge.shared.testRecoveryOwner
  }
  fileprivate static func control(_ identifier: String) -> UIControl? {
    guard UIApplication.shared.applicationState == .active,
          recoveryController()?.isCurrent == true else { return nil }
    let mapped: String
    switch identifier {
    case IOSRecoveryFixtureRole.recoveryBackupWritten: mapped = "vault.wordDisplay.continue"
    case IOSRecoveryFixtureRole.recoverySave: mapped = "vault.setup.backup.save"
    case IOSRecoveryFixtureRole.recoveryCancel: mapped = "vault.action.back"
    default:
      mapped = identifier.replacingOccurrences(of: "vault.native.recovery.quiz_option_",
                                               with: "vault.quizDisplay.option.")
    }
    var visited = Set<ObjectIdentifier>()
    func find(_ object: NSObject) -> NSObject? {
      guard visited.insert(ObjectIdentifier(object)).inserted else { return nil }
      if let view = object as? UIView, view.isHidden || view.alpha == 0 { return nil }
      if (object as? UIAccessibilityIdentification)?.accessibilityIdentifier == mapped,
         !object.accessibilityTraits.contains(.notEnabled) { return object }
      let count = object.accessibilityElementCount()
      if count > 0 && count < 4096 {
        for index in 0..<count {
          if let child = object.accessibilityElement(at: index) as? NSObject,
             let found = find(child) { return found }
        }
      }
      if let view = object as? UIView {
        for child in view.subviews { if let found = find(child) { return found } }
      }
      return nil
    }
    guard let node = controllers().compactMap({ $0.viewIfLoaded }).compactMap({ find($0) }).first else { return nil }
    let proxy = UIButton(type: .custom)
    proxy.addAction(UIAction { _ in _ = node.accessibilityActivate() }, for: .touchUpInside)
    return proxy
  }
  private static func awaitCondition(ticket: Int, condition: @escaping () -> Bool,
                                     deadline: TimeInterval = ProcessInfo.processInfo.systemUptime + 10,
                                     then action: @escaping () -> Void) {
    guard ticket == epoch, !closed else { return }
    if condition() { action(); return }
    guard ProcessInfo.processInfo.systemUptime < deadline else { contain("native-step-timeout"); return }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
      awaitCondition(ticket: ticket, condition: condition, deadline: deadline, then: action)
    }
  }
  private static func contain(_ reason: String) {
    guard !closed else { return }
    failed = true; epoch += 1; steps.removeAll(); clear()
    record(reason)
    recoveryController()?.interrupt() // Existing concealment/abort action; no guard bypass.
    finish(saved: false)
  }
  private static func finish(saved: Bool) {
    guard !closing, !closed else { return }
    closing = true; steps.removeAll(); clear()
    let deadline = ProcessInfo.processInfo.systemUptime + 15
    func observe() {
      guard !closed, let read = snapshot, let observeInventory = inventory else { return }
      let state = read(), commits = IOSAppE2E.keychain.creations - initialCommits
      if saved && commits == 1 { liveDraft = false }
      let clean = recoveryController() == nil && !liveDraft && !state.storageOwner && !state.vaultBusy
        && !state.storageCleanupFault && !state.cleanupFault && !state.canonicalCleanupFault && !state.unifiedCleanupFault
        && !state.canonicalSigningOwner && !state.sharedOwner && !state.unifiedOwner && !state.unifiedPassive
        && !state.addressOwner && !state.cameraOwner && !state.responseLeaseRetained && !state.framesRetained
      if clean {
        let value = observeInventory()
        let idleRestored = UIApplication.shared.isIdleTimerDisabled == priorIdle
        let good = !failed && idleRestored && commits == (saved ? 1 : 0)
          && value == (saved ? .locked : .empty) && (selected != "words-home" || homeObserved)
        failed = !good; closed = true; clear()
        observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
        for action in ["continue", "contain"] {
          CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
            CFNotificationName((prefix + action) as CFString), nil)
        }
        record("closed", ["passed": good, "buffersCleared": !hasWords && quizChoice == nil,
          "inventory": value.rawValue, "storeCommits": commits, "ownerZero": true, "idleRestored": idleRestored])
        if good { signal("passed") }
        signal("closed")
        return
      }
      if ProcessInfo.processInfo.systemUptime >= deadline {
        failed = true; clear(); record("cleanup-unconfirmed")
        // Deliberately no CLOSED/PASS signal: the runner must not query/capture.
        return
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: observe)
    }
    observe()
  }
}

private struct IOSR3RecoveryNative: IOSRecoveryNative {
  let direct: IOSDirectRecoveryNative
  func dictionary() -> VaultNativeFinishResult { direct.dictionary() }
  func create() -> VaultNativeLeaseResult { let r = direct.create(); IOSR3RecoveryRelay.created(r); return r }
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult { direct.restore(bytes) }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult { let r = direct.words(token); IOSR3RecoveryRelay.captureWords(r); return r }
  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try direct.beginQuiz(token) { frame in
      IOSR3RecoveryRelay.observeQuiz(frame)
      try receive(frame)
    }
  }
  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try direct.chooseQuiz(token, generation: generation, option: option) { frame in
      IOSR3RecoveryRelay.observeQuiz(frame)
      try receive(frame)
    }
  }
  func returnQuiz(_ token: VaultNativeToken) -> UInt32 { direct.returnQuiz(token) }
  func abort(_ token: VaultNativeToken) -> UInt32 { let r = direct.abort(token); IOSR3RecoveryRelay.aborted(r); return r }
  func reset() -> Bool { let r = direct.reset(); IOSR3RecoveryRelay.reset(r); return r }
}

private let iosAppE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSAppE2E.handleTwoAppNotification(name)
}

private let iosPresentationE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSAppE2E.handlePresentationNotification(name)
}

private let iosPassphraseE2ENotificationCallback: CFNotificationCallback = { _, _, name, _, _ in
  IOSAppE2E.handlePassphraseNotification(name)
}

private let iosSigningRoundFinalHomeCallback: CFNotificationCallback = { _, _, _, _, _ in
  IOSSigningRoundE2E.observeFinalHome()
}

private let iosSigningRoundSelectedPINCallback: CFNotificationCallback = { _, _, _, _, _ in
  IOSSigningRoundE2E.recordSelectedPINPrompt()
}

private let iosUnifiedScanExitCallback: CFNotificationCallback = { _, _, _, _, _ in
  DispatchQueue.main.async { IOSUnifiedScanE2E.observeExit() }
}

// Opt-in and Simulator-only. Retain timing in memory until XCTest requests it,
// so frame delivery does not wait on disk or contain QR bytes.
enum IOSFirstScanProbe {
  private static let output: URL? = {
    guard let path = ProcessInfo.processInfo.environment["VAULT_IOS_FIRST_SCAN_PROBE"],
          path.hasPrefix("/") else { return nil }
    let url = URL(fileURLWithPath: path)
    let suffix = ".first-scan.json"
    let name = url.lastPathComponent
    guard name.hasSuffix(suffix),
          UUID(uuidString: String(name.dropLast(suffix.count))) != nil else { return nil }
    return url
  }()
  private static let signal = "com.keplr.vizor.vault.first-scan-probe.flush" as CFString
  private static var events: [[String: Any]] = []

  static var enabled: Bool { output != nil }

  static func configure() {
    guard enabled else { return }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
      { _, _, _, _, _ in DispatchQueue.main.async { IOSFirstScanProbe.flush() } },
      signal, nil, .deliverImmediately)
  }

  static func record(_ event: String, _ facts: [String: Any] = [:]) {
    guard enabled else { return }
    precondition(Thread.isMainThread)
    guard events.count < 512 else { return }
    var row = facts
    row["event"] = event
    row["uptimeNs"] = DispatchTime.now().uptimeNanoseconds
    events.append(row)
  }

  private static func flush() {
    guard let output else { return }
    do {
      let data = try JSONSerialization.data(withJSONObject: events, options: [.sortedKeys])
      try data.write(to: output, options: [.atomic])
    } catch {
      NSLog("First scan probe could not flush")
    }
  }

  static func recordSelectedReply(_ event: String, _ reply: [String: Any]?) {
    guard enabled else { return }
    var fields: [String: Any] = [:]
    if let revision = reply?["revision"] as? Int64 { fields["revision"] = revision }
    if let status = code(reply?["status"]) { fields["status"] = status }
    if let phase = reply?["phase"] as? String,
       ["scanning", "scanReady", "error", "revoked"].contains(phase) { fields["phase"] = phase }
    if let code = code(reply?["code"]) { fields["code"] = code }
    record(event, fields)
  }

  static func code(_ value: Any?) -> String? {
    guard let value = value as? String,
          value.range(of: "^[a-z0-9_]{1,96}$", options: .regularExpression) != nil else { return nil }
    return value
  }
}

private enum IOSUnifiedScanE2E {
  static var basicRecovery: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-basic-recovery-e2e")
  }
  static var supplement: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-unified-scan-supplement")
  }
  static var partialCancelRescanSingle: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-unified-partial-cancel-rescan-e2e")
  }
  static var partialCancelRescanRound: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-unified-partial-cancel-rescan-round-e2e")
  }
  static var partialCancelRescan: Bool {
    partialCancelRescanSingle || partialCancelRescanRound
  }
  private static var prefix: String?
  private static var supplementIndex = 0
  private static var baselineReads: Int?
  private static var snapshot: (() -> IOSAppE2ERuntimeSnapshot)?
  private(set) static var exits: [[String: Any]] = []
  static var hasPendingCapture: Bool { prefix != nil }

  static func configure(_ read: @escaping () -> IOSAppE2ERuntimeSnapshot) {
    guard supplement || basicRecovery || partialCancelRescan || IOSAppE2E.isSourcePartBoundaryEnabled else { return }
    snapshot = read
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
      iosUnifiedScanExitCallback, "com.keplr.vizor.vault.unified-scan-e2e.observe-exit" as CFString,
      nil, .deliverImmediately)
  }

  static func observeExit() {
    precondition(Thread.isMainThread)
    let value = snapshot!()
    let clean = !value.canonicalSigningOwner && !value.sharedOwner && !value.addressOwner &&
      !value.unifiedOwner && !value.unifiedPassive && !value.cameraOwner && !value.vaultBusy
    let additionalReads = IOSAppE2E.keychain.reads - baselineReads!
    let sourceParts = IOSAppE2E.isSourcePartBoundaryEnabled
    let expectedReads = sourceParts ? IOSAppE2E.sourcePartExpectedExitReads : 0
    let sourceClean = !value.storageOwner && !value.storageCleanupFault &&
      !value.canonicalCleanupFault && !value.unifiedCleanupFault && !value.cleanupFault &&
      !value.responseLeaseRetained && !value.framesRetained
    if sourceParts { precondition(clean && sourceClean && additionalReads == expectedReads) }
    exits.append(["canonicalOwnerPresent": value.canonicalSigningOwner, "addressOwnerPresent": value.addressOwner,
      "sharedOwnerPresent": value.sharedOwner,
      "unifiedOwnerPresent": value.unifiedOwner, "unifiedPassivePresent": value.unifiedPassive,
      "cameraOwnerPresent": value.cameraOwner, "vaultBusy": value.vaultBusy,
      "additionalProtectedReads": additionalReads])
    if sourceParts {
      exits[exits.count - 1]["storageOwnerPresent"] = value.storageOwner
      exits[exits.count - 1]["cleanupFault"] = !sourceClean
      exits[exits.count - 1]["responseRetained"] = value.responseLeaseRetained
      exits[exits.count - 1]["framesRetained"] = value.framesRetained
      IOSAppE2E.recordSourcePartHomeExit()
      appendLifecycle("homeOwnerZeroObserved")
    }
    if clean { prefix = nil }
    IOSAppE2E.flushEvidence()
    if clean && additionalReads == expectedReads {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.keplr.vizor.vault.unified-scan-e2e.exit-zero" as CFString), nil, nil, true)
    }
  }

  static func unsupported() {
    records[records.count - 1]["unsupportedObserved"] = true
    appendLifecycle("unsupportedObserved")
    if supplement {
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.keplr.vizor.vault.unified-scan-e2e.unknown-observed" as CFString), nil, nil, true)
    }
  }

  private(set) static var records: [[String: Any]] = []

  static func begin(admission: IOSCameraAdmission) -> (frames: [String], address: Int?) {
    let handle = admission.handle
    let sourceParts = IOSAppE2E.isSourcePartBoundaryEnabled
    precondition(Thread.isMainThread && (IOSSigningRoundE2E.enabled || supplement || basicRecovery || sourceParts))
    precondition(prefix == nil && records.count < 8)
    let authorized = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    precondition(authorized)
    let frames: [String]
    let address: Int?
    if sourceParts {
      precondition(!IOSSigningRoundE2E.enabled && !supplement && admission.purpose == .unified)
      frames = IOSAppE2E.beginUnifiedSourcePartBoundary(admission: admission)
      address = nil
    } else if supplement || basicRecovery {
      let sequence = basicRecovery
        ? ["rotated_external", "rotated_external", "internal_change", "other_account"]
        : ["rotated_external", "internal_change", "other_account", "unknown"]
      precondition(supplementIndex < sequence.count)
      let name = sequence[supplementIndex]; supplementIndex += 1
      if name == "unknown" { frames = ["not a vault QR"]; address = nil }
      else {
        let input = IOSAppE2E.beginAddress(handle, name: name)
        frames = [input.1]; address = input.0
      }
    } else if partialCancelRescanSingle {
      let url = Bundle.main.url(
        forResource: "request-frames",
        withExtension: "json",
        subdirectory: "vault-app-e2e"
      )!
      let data = try! Data(contentsOf: url)
      precondition(data.count <= 96 * 1024)
      let decoded = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(decoded["message"] as? String == "SigningRequest")
      frames = decoded["frames"] as! [String]
      precondition(
        (1...128).contains(frames.count) &&
          frames.allSatisfy(IOSQrFrameValidator.isValidFragment)
      )
      address = nil
    } else {
      IOSAppE2E.recordUnifiedSigningScanStartForE2E()
      frames = IOSSigningRoundE2E.nextFrames(); address = nil
    }
    if baselineReads == nil || sourceParts { baselineReads = IOSAppE2E.keychain.reads }
    IOSFirstScanProbe.record("publicFixtureSelected", ["frameCount": frames.count])
    prefix = frames.first!
    records.append([
      "cameraAuthorized": authorized,
      "evidenceScope": "synthetic_logical_capture",
      "physicalCameraEvidence": false,
      "neutralFragments": 1,
      "logicalLifecycleOrder": [],
    ])
    if sourceParts { records[records.count - 1]["firstFragmentReinjected"] = false }
    return (frames, address)
  }

  static func beginCanonicalPaired() {
    precondition(Thread.isMainThread && IOSCanonicalPairedE2E.isEnabled)
    precondition(prefix == nil && records.isEmpty)
    precondition(AVCaptureDevice.authorizationStatus(for: .video) == .authorized)
    records.append([
      "cameraAuthorized": true,
      "evidenceScope": "synthetic_logical_capture",
      "physicalCameraEvidence": false,
      "neutralFragments": 1,
      "logicalLifecycleOrder": [],
    ])
  }

  static func bindCanonicalPairedPrefix(_ frame: String) {
    precondition(Thread.isMainThread && IOSCanonicalPairedE2E.isEnabled)
    precondition(prefix == nil && records.count == 1)
    prefix = frame
  }

  private static func appendLifecycle(_ event: String) {
    precondition(Thread.isMainThread && !records.isEmpty)
    var order = records[records.count - 1]["logicalLifecycleOrder"] as! [String]
    precondition(!order.contains(event))
    order.append(event)
    records[records.count - 1]["logicalLifecycleOrder"] = order
  }

  static func sourcePartNativeAdoptionObserved(rejected: Bool) {
    precondition(IOSAppE2E.isSourcePartBoundaryEnabled)
    appendLifecycle(rejected ? "nativeAdoptionRejected" : "nativeAdoptionProgress")
  }

  static func sourcePartTerminalClosedObserved() {
    precondition(Thread.isMainThread && IOSAppE2E.isSourcePartBoundaryEnabled)
    appendLifecycle("nativeTerminalClosedObserved")
  }

  static func sourcePartRootAcknowledged() {
    precondition(Thread.isMainThread && IOSAppE2E.isSourcePartBoundaryEnabled
      && records.last?["rootReleaseCallbackObserved"] as? Bool == true
      && records.last?["rootReleased"] == nil)
    records[records.count - 1]["rootReleased"] = true
    appendLifecycle("captureRootReleased")
  }

  static func stopped(confirmed: Bool) {
    precondition(Thread.isMainThread && confirmed && !records.isEmpty)
    precondition(records[records.count - 1]["closedCount"] == nil)
    records[records.count - 1]["closedCount"] = 1
    records[records.count - 1]["stopConfirmed"] = confirmed
    records[records.count - 1]["stopEvidence"] = "CLOSED"
    appendLifecycle("syntheticCameraClosed")
  }

  static func hidden(_ value: [String: Any]) {
    precondition(Thread.isMainThread && prefix != nil)
    let session = value["session"] as! [String: Any]
    precondition(value["handle"] as? String != session["handle"] as? String)
    let selection = value["selection"] as! String
    let terminal = selection == "address" || value["requestState"] as? String == "scanReady"
    if terminal { precondition(records[records.count - 1]["closedCount"] as? Int == 1) }
    else { precondition(records[records.count - 1]["closedCount"] == nil) }
    records[records.count - 1]["hiddenAdoptionObserved"] = true
    records[records.count - 1]["selection"] = selection
    records[records.count - 1]["terminalCapture"] = terminal
    records[records.count - 1]["selectedHandle"] = session["handle"] as! String
    // This callback observes the native adopt reply after the frozen first
    // fragment was consumed. It is not the later rendered-presentation ACK.
    appendLifecycle("nativePrefixConsumed")
  }

  static func selected() {
    precondition(Thread.isMainThread && records.last?["hiddenAdoptionObserved"] as? Bool == true)
    records[records.count - 1]["selectedAckObserved"] = true
    appendLifecycle("nativeSelectionAckAccepted")
    if records.last?["selection"] as? String == "address" {
      prefix = nil
      records[records.count - 1]["firstFragmentReinjected"] = false
    }
  }

  static func selectedTail(_ frames: [String]) -> [String] {
    guard let first = prefix else {
      preconditionFailure("Every signing request requires a fresh unified scan")
    }
    precondition(frames.first == first && records.last?["selectedAckObserved"] as? Bool == true)
    let tail = Array(frames.dropFirst())
    records[records.count - 1]["selectedTailFirstOrdinal"] = 2
    records[records.count - 1]["selectedTailCount"] = tail.count
    records[records.count - 1]["firstFragmentReinjected"] = false
    IOSFirstScanProbe.record("selectedTailResumed", ["frameCount": tail.count])
    appendLifecycle("selectedTailResumed")
    prefix = nil
    return tail
  }

  static var shouldHoldSelectedTail: Bool {
    partialCancelRescan && records.count == 1
  }

  static func captureInstalled(
    source: IOSCaptureConsumer,
    identity: IOSStableCaptureIdentity
  ) {
    precondition(Thread.isMainThread && source.purpose == .unifiedRequestCandidate)
    precondition(IOSUnifiedScanCommand.identity(source.handle) != nil)
    precondition(source.epoch > 0 && identity.token > 0)
    records[records.count - 1]["captureInstalled"] = true
    records[records.count - 1]["captureToken"] = identity.token
    records[records.count - 1]["captureViewId"] = identity.viewId
    records[records.count - 1]["captureGeneration"] = identity.generation
    records[records.count - 1]["sourceEpoch"] = source.epoch
    records[records.count - 1]["sourceHandle"] = source.handle
    if IOSAppE2E.isSourcePartBoundaryEnabled {
      records[records.count - 1]["sourceRoot"] = String(describing: identity.root)
      records[records.count - 1]["sourceSession"] = String(describing: identity.session)
      records[records.count - 1]["sourcePreview"] = String(describing: identity.preview)
    }
    appendLifecycle("captureInstalled")
  }

  static func sourceFenced(_ record: IOSCaptureCleanupRecord) {
    precondition(Thread.isMainThread && record.sourceQuiescent)
    records[records.count - 1]["sourceFenced"] = true
    appendLifecycle("sourceFenced")
  }

  static func transferred(
    _ record: IOSCaptureCleanupRecord,
    admission: IOSCameraAdmission,
    session: ObjectIdentifier
  ) {
    let selected = record.currentConsumer
    precondition(Thread.isMainThread && selected.purpose == .requestReview)
    precondition(selected.handle == admission.handle && selected.epoch == record.source.epoch + 1)
    precondition(record.identity.token == admission.token &&
      record.identity.viewId == admission.viewId &&
      record.identity.generation == admission.generation)
    precondition(record.identity.session == session)
    records[records.count - 1]["sameCaptureTransferred"] = true
    records[records.count - 1]["sameStableSessionAttested"] = true
    records[records.count - 1]["selectedEpoch"] = selected.epoch
    records[records.count - 1]["selectedCaptureToken"] = admission.token
    records[records.count - 1]["selectedCaptureViewId"] = admission.viewId
    records[records.count - 1]["selectedCaptureGeneration"] = admission.generation
    precondition(records.last?["selectedHandle"] as? String == admission.handle)
    if IOSAppE2E.isSourcePartBoundaryEnabled {
      records[records.count - 1]["selectedRoot"] = String(describing: record.identity.root)
      records[records.count - 1]["selectedSession"] = String(describing: session)
      records[records.count - 1]["selectedPreview"] = String(describing: record.identity.preview)
    }
    appendLifecycle("sameCaptureTransferred")
  }

  static func captureFactsClosed(_ record: IOSCaptureCleanupRecord, wasRunning: Bool) {
    precondition(Thread.isMainThread && record.captureClosedAppDrained)
    records[records.count - 1]["captureFactsClosed"] = true
    records[records.count - 1]["wasRunning"] = wasRunning
    appendLifecycle("captureClosedAppDrained")
  }

  static func captureRootReleased(_ record: IOSCaptureCleanupRecord) {
    precondition(Thread.isMainThread)
    precondition(record.renderedHiddenAcknowledged)
    precondition(records[records.count - 1]["captureFactsClosed"] as? Bool == true)
    precondition(records[records.count - 1]["rootReleased"] == nil)
    let current = record.currentConsumer
    let terminal = record.terminalSource
    let selection = records[records.count - 1]["selection"] as? String
    let selectedAck = records[records.count - 1]["selectedAckObserved"] as? Bool == true
    if current.purpose == .requestReview {
      precondition(terminal == nil && selection == "request" && selectedAck)
      records[records.count - 1]["captureConsumerAtRelease"] = "selected_request"
      appendLifecycle("transferredRequestRenderedHiddenAcknowledged")
    } else if current.purpose == .unifiedRequestCandidate,
              terminal?.purpose == .unifiedAddress {
      // A terminal address binds the selected hidden owner without transferring
      // camera ingress. The immutable source remains the capture consumer.
      precondition(selection == "address" && selectedAck)
      records[records.count - 1]["captureConsumerAtRelease"] = "source_terminal_address"
      appendLifecycle("terminalAddressRenderedHiddenAcknowledged")
    } else {
      precondition(current.purpose == .unifiedRequestCandidate && terminal == nil)
      precondition(selection == nil && !selectedAck)
      precondition(records[records.count - 1]["unsupportedObserved"] as? Bool == true ||
        IOSAppE2E.sourcePartNeutralLimitRejected || IOSCanonicalPairedE2E.refusalObserved)
      records[records.count - 1]["captureConsumerAtRelease"] = "source_unselected"
      appendLifecycle("unselectedSourceRenderedHiddenAcknowledged")
    }
    records[records.count - 1]["releasedCaptureToken"] = record.identity.token
    if IOSAppE2E.isSourcePartBoundaryEnabled {
      precondition(records.last?["rootReleaseCallbackObserved"] == nil)
      records[records.count - 1]["rootReleaseCallbackObserved"] = true
      appendLifecycle("captureRootReleaseCallback")
    } else {
      records[records.count - 1]["rootReleased"] = true
      appendLifecycle("captureRootReleased")
    }
  }
}

private var iosPresentationE2EEnabled: Bool {
  ProcessInfo.processInfo.arguments.contains("--vault-presentation-preferences-e2e")
}

private var iosPresentationE2EResuming: Bool {
  ProcessInfo.processInfo.arguments.contains("--vault-presentation-resume")
}

private var iosPresentationE2EFresh: Bool {
  ProcessInfo.processInfo.arguments.contains("--vault-presentation-fresh")
}

private var iosColdEntryE2E: Bool {
  ProcessInfo.processInfo.arguments.contains("--vault-cold-entry-e2e")
}

// This lane exercises a genuinely generated create draft, then restores the
// accepted public fixture after restart and removal. Custody remains synthetic.
private enum IOSCreationModeE2E {
  static var enabled: Bool { ProcessInfo.processInfo.arguments.contains("--vault-create-mode-e2e") }
  static var resuming: Bool { ProcessInfo.processInfo.arguments.contains("--vault-create-mode-resume") }
  static var phase: String { resuming ? "resume" : "fresh" }
  static var createDraftCalls = 0
  static var restoreDraftCalls = 0
  static var runId: String { requiredEnvironment("VAULT_IOS_CREATION_RUN_ID") }
  static var nonce: String { requiredEnvironment("VAULT_IOS_CREATION_NONCE") }
  static var directory: URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
  }
  static var fixture: URL { directory.appendingPathComponent("vault-create-mode-public-vault.bin") }
  static func evidence(_ phase: String) -> URL {
    directory.appendingPathComponent("vault-create-mode-\(phase).json")
  }
  static func validateLaunch() {
    precondition(enabled && Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    precondition(!iosPresentationE2EEnabled)
    _ = runId; _ = nonce
    if resuming {
      let bytes = try! Data(contentsOf: evidence("fresh"))
      precondition(bytes.count <= 64 * 1024)
      let record = try! JSONSerialization.jsonObject(with: bytes) as! [String: Any]
      precondition(record["runId"] as? String == runId && record["nonce"] as? String == nonce)
      precondition(record["createDraftCalls"] as? Int == 1 && record["storeCommits"] as? Int == 1)
      let expectedRootReads = IOSAppE2E.welcomeFlow ? 2 : 1
      precondition(record["protectedReads"] as? Int == expectedRootReads && record["removals"] as? Int == 0)
      if IOSAppE2E.welcomeFlow {
        precondition((record["authenticationEvents"] as? [[String: Any]])?.isEmpty == true)
      }
    } else {
      for file in [fixture, evidence("fresh"), evidence("resume")] {
        if FileManager.default.fileExists(atPath: file.path) { try! FileManager.default.removeItem(at: file) }
      }
    }
  }
  private static func requiredEnvironment(_ name: String) -> String {
    let value = ProcessInfo.processInfo.environment[name] ?? ""
    precondition(value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    return value
  }
}

// Capture-only review fixture. The displayed words are the checked-in public
// BIP39 vector, while the Rust owner remains a restored draft. A generated
// draft supplies only an opaque three-position UI challenge and is aborted
// before the public restore begins; this lane never claims generated-backup
// verification. The committer adapter below hands the restored token to the
// original protected PIN/store transaction.
private enum IOSFlowMotionCaptureE2E {
  static var enabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-flow-motion-capture-e2e")
  }

  static let publicWords = Data(repeating: 0, count: 47) + Data([102])
}

private final class IOSFlowMotionRecoveryNative: IOSRecoveryNative {
  private let direct: IOSDirectRecoveryNative
  // This capture adapter only presents and stores the fixed public restored fixture.
  private var index: UInt8?
  private var generation: UInt64 = 0
  private var attempts: UInt8 = 3
  private var decoys: [UInt16] = []

  init(direct: IOSDirectRecoveryNative) { self.direct = direct }

  func dictionary() -> VaultNativeFinishResult { direct.dictionary() }
  func create() -> VaultNativeLeaseResult {
    precondition(Thread.isMainThread && IOSFlowMotionCaptureE2E.enabled)
    index = nil
    return IOSFlowMotionCaptureE2E.publicWords.withUnsafeBytes { direct.restore($0) }
  }
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult {
    direct.restore(bytes)
  }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult { direct.words(token) }

  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    guard index == nil else { throw IOSVaultFailure.bindingMismatch }
    let result = direct.dictionary()
    defer { vault_mobile_free(result.response) }
    guard result.status == 0, let data = result.response.data else { throw IOSVaultFailure.native }
    let dictionary = String(decoding: UnsafeBufferPointer(start: data, count: result.response.len), as: UTF8.self)
      .split(separator: "\n")
    decoys = try "bcdefghijklm".map { initial in
      guard let index = dictionary.firstIndex(where: { $0.first == initial }) else {
        throw IOSVaultFailure.native
      }
      return UInt16(index)
    }
    index = 0
    attempts = 3
    try frame(outcome: 0, index: 0, receive: receive)
  }

  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    guard let index, attempts > 0, generation == self.generation, option < 5 else {
      throw IOSVaultFailure.bindingMismatch
    }
    if option == 0 {
      if index == 23 {
        self.index = nil
        try frame(outcome: 4, index: index, receive: receive)
      } else {
        self.index = index + 1
        try frame(outcome: 1, index: index + 1, receive: receive)
      }
    } else {
      attempts -= 1
      try frame(outcome: attempts == 0 ? 3 : 2, index: index, receive: receive)
    }
  }

  func returnQuiz(_ token: VaultNativeToken) -> UInt32 {
    guard index != nil, attempts == 0 else { return 1 }
    index = nil
    return 0
  }

  private func frame(
    outcome: UInt8, index: UInt8, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    generation += 1
    var frame = [UInt8(1), outcome, index, attempts] + withUnsafeBytes(of: generation.bigEndian) { Array($0) }
    let offset = Int(3 - attempts) * 4
    let words = outcome >= 3 ? Array(repeating: UInt16(0), count: 5)
      : [index == 23 ? UInt16(102) : 0] + decoys[offset..<(offset + 4)]
    frame += words.flatMap { [UInt8($0 >> 8), UInt8(truncatingIfNeeded: $0)] }
    try frame.withUnsafeBufferPointer(receive)
  }

  func abort(_ token: VaultNativeToken) -> UInt32 { direct.abort(token) }
  func reset() -> Bool { direct.reset() }
}

/// Delays only an accepted result's delivery. Native work and cleanup keep
/// their original deadlines and outcome; expiration never fabricates a result.
final class IOSSetupBusyCaptureResultGate<Value> {
  private let budget: TimeInterval
  private let onHeld: () -> Void
  private let onExpired: () -> Void
  private let onDelivered: () -> Void
  private var completion: ((Value) -> Void)?
  private var admission: Bool?
  private var pending: Value?
  private var releaseRequested = false
  private var held = false
  private var delivered = false
  private var expiry: DispatchWorkItem?

  init(budget: TimeInterval, onHeld: @escaping () -> Void,
       onExpired: @escaping () -> Void, onDelivered: @escaping () -> Void,
       completion: @escaping (Value) -> Void) {
    precondition(Thread.isMainThread && budget.isFinite && budget > 0)
    self.budget = budget; self.onHeld = onHeld; self.onExpired = onExpired
    self.onDelivered = onDelivered; self.completion = completion
  }

  deinit { expiry?.cancel() }

  func resolveAdmission(_ accepted: Bool) {
    precondition(Thread.isMainThread && admission == nil)
    admission = accepted
    if accepted && !releaseRequested {
      let work = DispatchWorkItem { [weak self] in
        guard let self, !self.delivered, !self.releaseRequested else { return }
        self.onExpired()
        self.release()
      }
      expiry = work
      DispatchQueue.main.asyncAfter(deadline: .now() + budget, execute: work)
    }
    settleIfReady()
  }

  func receive(_ result: Value) {
    precondition(Thread.isMainThread)
    guard !delivered, pending == nil else { return }
    pending = result
    settleIfReady()
  }

  /// Cancellation calls this before forwarding to the original committer so
  /// an already-settled terminal cannot be overtaken by its cleanup waiter.
  func release() {
    precondition(Thread.isMainThread)
    releaseRequested = true
    expiry?.cancel(); expiry = nil
    settleIfReady()
  }

  private func settleIfReady() {
    guard !delivered, let admission, let result = pending else { return }
    if admission && !releaseRequested {
      if !held { held = true; onHeld() }
      return
    }
    delivered = true; pending = nil
    expiry?.cancel(); expiry = nil
    let callback = completion; completion = nil
    onDelivered()
    callback?(result)
  }
}

private let iosSetupBusyCaptureReleaseCallback: CFNotificationCallback = { _, _, _, _, _ in
  DispatchQueue.main.async { IOSSetupBusyCaptureE2E.release() }
}

/// This public-fixture seam holds accepted-result delivery, not a storage
/// worker. The real committer has already chosen any result reported as held.
private enum IOSSetupBusyCaptureE2E {
  typealias Outcome = Result<Void, IOSVaultFailure>
  private typealias Gate = IOSSetupBusyCaptureResultGate<Outcome>
  private static var current: Gate?
  private static var installed = false
  private static var used = false
  static var enabled: Bool {
    IOSFlowMotionCaptureE2E.enabled &&
      ProcessInfo.processInfo.arguments.contains("--vault-setup-busy-capture-e2e")
  }
  private static var prefix: String {
    let run = ProcessInfo.processInfo.environment["VAULT_SETUP_BUSY_CAPTURE_RUN_ID"] ?? ""
    precondition(run.range(of: "^[0-9a-f]{32}$", options: .regularExpression) != nil,
      "A setup busy capture requires its public run nonce")
    return "com.keplr.vizor.vault.setup-busy.\(run)."
  }

  static func submit(_ submission: (@escaping (Outcome) -> Void) -> Bool,
                     completion: @escaping (Outcome) -> Void) -> Bool {
    precondition(Thread.isMainThread && enabled && current == nil && !used)
    used = true
    if !installed {
      installed = true
      CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
        iosSetupBusyCaptureReleaseCallback, (prefix + "release") as CFString, nil, .deliverImmediately)
    }
    weak var owned: Gate?
    let gate = Gate(budget: 20, onHeld: { post("held") },
      onExpired: { post("timed-out") }, onDelivered: {
        if let owned, current === owned { current = nil }
        post("delivered")
      }, completion: completion)
    owned = gate
    current = gate
    let accepted = submission { gate.receive($0) }
    gate.resolveAdmission(accepted)
    if accepted { post("accepted") }
    else if current === gate { current = nil }
    return accepted
  }

  static func release() {
    guard enabled else { return }
    current?.release()
  }

  private static func post(_ phase: String) {
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName((prefix + phase) as CFString), nil, nil, true)
  }
}

private final class IOSFlowMotionRecoveryCommitter: IOSRecoveryCommitter {
  private let original: IOSRecoveryCommitter
  init(original: IOSRecoveryCommitter) { self.original = original }

  func beginSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    original.beginSetup(completion: completion)
  }
  func resumeSetupCredential() throws { try original.resumeSetupCredential() }
  func cancelSetup(completion: @escaping (Result<Void, IOSVaultFailure>) -> Void) {
    IOSSetupBusyCaptureE2E.release()
    original.cancelSetup(completion: completion)
  }

  func protectRecovery(
    token: VaultNativeToken,
    answers: UnsafeRawBufferPointer,
    deadline: TimeInterval,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    if IOSSetupBusyCaptureE2E.enabled {
      return IOSSetupBusyCaptureE2E.submit({ callback in
        self.original.completeRestoredDraft(token: token, deadline: deadline, completion: callback)
      }, completion: completion)
    }
    return original.completeRestoredDraft(
      token: token,
      deadline: deadline, completion: completion)
  }
  func completeRestoredDraft(
    token: VaultNativeToken,
    deadline: TimeInterval,
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) -> Bool {
    original.completeRestoredDraft(
      token: token,
      deadline: deadline, completion: completion)
  }
  func cancelRecovery(
    completion: @escaping (Result<Void, IOSVaultFailure>) -> Void
  ) {
    IOSSetupBusyCaptureE2E.release()
    original.cancelRecovery(completion: completion)
  }

}

/// Canonical signing-round coverage for the isolated Simulator app. The
/// camera adapter injects only decoded public UR strings from the accepted
/// fixture corpus. Custody uses the production multi-wallet transaction and
/// signing authorization uses the actual native PIN controller with a public
/// fixture PIN; no synthetic OS-authentication alert participates.
private enum IOSSigningRoundE2E {
  enum Profile: String {
    case ordinary, twoRound = "two-round", hiddenContext = "hidden-context"
    case pq16
    case votingSingle = "voting-single", votingMulti = "voting-multi"
  }
  enum LifecycleCase: String {
    case review, retainedResponse = "retained-response", hiddenContext = "hidden-context"
  }

  private static let lock = NSLock()
  private static var scans = 0
  private static var reviews = 0
  private static var approvals = 0
  private static var finishes = 0
  private static var redisplays = 0
  private static var selectedPINPrompts = 0
  private static var scanBaselines: [[String: Int]] = []
  private static var nativeResults: [[String: Any]] = []
  private static var finalHome: [String: Any]?
  private static var finalHomeSnapshot: (() -> IOSAppE2ERuntimeSnapshot)?

  static func configureFinalHomeSnapshot(_ snapshot: @escaping () -> IOSAppE2ERuntimeSnapshot) {
    guard let profile, profile != .hiddenContext, lifecycleCase == nil else { return }
    finalHomeSnapshot = snapshot
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), nil, iosSigningRoundFinalHomeCallback,
      "com.keplr.vizor.vault.signing-round-e2e.final-home" as CFString, nil, .deliverImmediately)
  }

  static func observeFinalHome() {
    DispatchQueue.main.async {
      precondition(finalHome == nil)
      guard let snapshot = finalHomeSnapshot?() else {
        preconditionFailure("Missing canonical final-Home snapshot")
      }
      lock.lock()
      finalHome = [
        "source": "NativeBridge.signingRounds.hasOwner", "witness": "post-done-home",
        "canonicalOwnerPresent": snapshot.canonicalSigningOwner, "observations": 1,
        "unifiedOwnerPresent": snapshot.unifiedOwner, "unifiedPassivePresent": snapshot.unifiedPassive,
      ]
      lock.unlock()
      IOSAppE2E.flushEvidence()
      let retained = snapshot.canonicalSigningOwner || snapshot.unifiedOwner || snapshot.unifiedPassive
      let result = retained ? "owner-retained" : "owner-zero"
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.keplr.vizor.vault.signing-round-e2e.final-home-\(result)" as CFString),
        nil, nil, true)
    }
  }

  private static var backgroundDrain: [String: Any]?
  private static var backgroundObserved = false
  private static var backgroundCompletionVerified = false
  private static var selectedAuthorizations: [[String: Int]] = []

  static let profile: Profile? = {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--vault-signing-round-e2e") else { return nil }
    guard index + 1 < arguments.count, let profile = Profile(rawValue: arguments[index + 1]) else {
      preconditionFailure("Missing or invalid signing-round AppE2E profile")
    }
    return profile
  }()
  static let includesSaplingCycle = ProcessInfo.processInfo.arguments.contains("--vault-signing-round-sapling-cycle")
  private static var expectedSigningCycles: Int { includesSaplingCycle ? 3 : (usesSingleReview ? 1 : 2) }
  static var enabled: Bool { profile != nil }
  static var usesHiddenContext: Bool { profile == .hiddenContext }
  // Setup reads Root64 once for the PIN check and once for slot staging.
  // Enabling Testnet reads once for selected-wallet credential verification
  // and once more to derive the target network.
  // The System Keychain route snapshots its actual count at the first scan.
  // Signing still proves the exact +2 Root64 read, +1 selected PIN and
  // +1 native-finish deltas. Opening a hidden wallet adds one read in the
  // synthetic-custody lane, and the hidden-context lifecycle test also
  // exports its account QR with a PIN, whose selected credential verification
  // adds one more read.
  private static var systemSetupProtectedReads: Int?
  private static var setupProtectedReads: Int {
    if IOSSystemKeychainE2E.enabled {
      guard let systemSetupProtectedReads else {
        preconditionFailure("System Keychain setup read baseline was not captured")
      }
      return systemSetupProtectedReads
    }
    return usesHiddenContext ? 6 : 4
  }
  private static var usesSingleReview: Bool {
    profile == .ordinary || profile == .pq16 || profile == .votingSingle || profile == .votingMulti
  }
  static let lifecycleCase: LifecycleCase? = {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--vault-signing-round-lifecycle-e2e") else {
      return nil
    }
    guard index + 1 < arguments.count,
          let value = LifecycleCase(rawValue: arguments[index + 1]) else {
      preconditionFailure("Missing or invalid signing-round lifecycle AppE2E case")
    }
    return value
  }()

  static func validateLaunch() {
    precondition(enabled && Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    precondition(!IOSCreationModeE2E.enabled)
    if includesSaplingCycle {
      precondition(profile == .ordinary && lifecycleCase == nil && !IOSSystemKeychainE2E.enabled
        && !IOSUnifiedScanE2E.partialCancelRescanRound && !IOSFlowMotionCaptureE2E.enabled)
      precondition(pairing(caseName: "base-owned-sapling-ironwood") == pairing(caseName: "base-ordinary-ironwood"))
      precondition(pairing(caseName: "base-external-sapling-ironwood") == pairing(caseName: "base-ordinary-ironwood"))
    }
    if usesHiddenContext {
      precondition(digest(pairing(caseName: "nfkd-hidden-owned-transparent-two-round"))
        == "467764c6187019581b591f2fe2f998fd268b6de857c9edefc92b808cc2f4cb69")
      precondition(lifecycleCase == .hiddenContext)
    } else {
      let ordinary = pairing(caseName: "base-ordinary-ironwood")
      let linked = pairing(caseName: "base-owned-transparent-two-round")
      precondition(ordinary == linked)
      precondition(digest(ordinary) == "847dab6b54bf145b236b10b435095878c09ed14508ab2af977909bb7368f8abf")
      if lifecycleCase != nil { precondition(profile == .ordinary) }
    }
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), nil,
      iosSigningRoundSelectedPINCallback,
      "com.keplr.vizor.vault.signing-round-e2e.selected-pin-presented" as CFString,
      nil, .deliverImmediately)
  }

  static func recordSelectedPINPrompt() {
    lock.lock()
    let expected = expectedSigningCycles
    precondition(selectedPINPrompts < expected)
    selectedPINPrompts += 1
    let current = selectedPINPrompts
    lock.unlock()
    NSLog("VAULT_SIGNING_ROUND_E2E selected_pin_prompt=%d expected=%d", current, expected)
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func recordScanStart(
    protectedReads: Int, authenticationPresented: Int, authenticationResolved: Int
  ) {
    lock.lock(); defer { lock.unlock() }
    precondition(IOSVaultNetwork.selected == .testnet)
    if IOSSystemKeychainE2E.enabled && scanBaselines.isEmpty {
      precondition(systemSetupProtectedReads == nil)
      precondition(scans == 0 && reviews == 0 && approvals == 0 && finishes == 0)
      precondition(selectedPINPrompts == 0)
      precondition(IOSSystemKeychainE2E.keychain.additions == 1)
      precondition(protectedReads > 0
        && protectedReads == IOSSystemKeychainE2E.keychain.protectedReads)
      systemSetupProtectedReads = protectedReads
    }
    let partialCancelRescan = IOSUnifiedScanE2E.partialCancelRescanRound
    if partialCancelRescan {
      precondition(scanBaselines.count < 2 && scans == scanBaselines.count)
      precondition(approvals == 0 && finishes == 0)
    }
    let expected = partialCancelRescan
      ? setupProtectedReads : (scanBaselines.count * 2) + setupProtectedReads
    precondition(protectedReads == expected,
      "Protected read baseline mismatch: actual \(protectedReads), expected \(expected)")
    precondition(authenticationPresented == 0 && authenticationResolved == 0)
    scanBaselines.append([
      "protectedReads": protectedReads,
      "authenticationPresented": authenticationPresented,
      "authenticationResolved": authenticationResolved,
      "selectedPINPrompts": selectedPINPrompts,
    ])
  }

  static func recordBackgroundDrain(
    ownerPresent: Bool, cleanupFault: Bool, protectedReads: Int,
    authenticationPresented: Int, authenticationResolved: Int,
    passphraseContextStatus: UInt32, passphraseContextKind: UInt32
  ) {
    lock.lock(); defer { lock.unlock() }
    guard let lifecycleCase else { return }
    backgroundObserved = true
    guard backgroundDrain == nil else { return }
    let expectedPhase: String
    switch lifecycleCase {
    case .review:
      guard scans == 1, reviews == 1, approvals == 0, finishes == 0 else { return }
      expectedPhase = "review"
      precondition(protectedReads == setupProtectedReads
        && authenticationPresented == 0 && authenticationResolved == 0)
    case .retainedResponse:
      guard scans == 1, reviews == 1, approvals == 1, finishes == 1,
            redisplays == 1 else { return }
      expectedPhase = "retainedResponse"
      let expected = setupProtectedReads + 2
      precondition(protectedReads == expected
        && authenticationPresented == 0 && authenticationResolved == 0)
    case .hiddenContext:
      guard scans == 2, reviews == 2, approvals == 2, finishes == 2,
            redisplays == 2 else { return }
      expectedPhase = "hiddenContext"
      let expected = setupProtectedReads + 4
      precondition(protectedReads == expected
        && authenticationPresented == 0 && authenticationResolved == 0)
      precondition(passphraseContextStatus == 0 && passphraseContextKind == 1)
    }
    precondition(!ownerPresent && !cleanupFault)
    backgroundDrain = [
      "case": lifecycleCase.rawValue, "preDrainPhase": expectedPhase,
      "ownerPresentAfterDrain": ownerPresent, "cleanupFaultAfterDrain": cleanupFault,
      "protectedReads": protectedReads,
      "authenticationPresented": authenticationPresented,
      "authenticationResolved": authenticationResolved,
      "passphraseContextStatusAfterDrain": Int(passphraseContextStatus),
      "passphraseContextKindAfterDrain": Int(passphraseContextKind),
      "physicalAuthenticationClaimed": false,
    ]
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func verifyBackgroundDrainOnForeground() {
    lock.lock(); defer { lock.unlock() }
    guard let lifecycleCase, backgroundObserved, !backgroundCompletionVerified else { return }
    guard let receipt = backgroundDrain else {
      preconditionFailure("Missing canonical signing-round background drain receipt")
    }
    precondition(receipt["case"] as? String == lifecycleCase.rawValue)
    precondition(receipt["ownerPresentAfterDrain"] as? Bool == false)
    precondition(receipt["cleanupFaultAfterDrain"] as? Bool == false)
    if lifecycleCase == .hiddenContext {
      precondition(receipt["passphraseContextStatusAfterDrain"] as? Int == 0)
      precondition(receipt["passphraseContextKindAfterDrain"] as? Int == 1)
    }
    backgroundCompletionVerified = true
    NSLog("VAULT_SIGNING_ROUND_E2E background_drain_verified case=%@", lifecycleCase.rawValue)
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func nextFrames(advance: Bool = true) -> [String] {
    precondition(Thread.isMainThread)
    lock.lock()
    let index = scans
    precondition(scanBaselines.count == index + (advance ? 1 : 0))
    if advance { scans += 1 }
    lock.unlock()
    let selected: (caseName: String, round: Int)
    switch (profile, index) {
    case (.ordinary, 1) where includesSaplingCycle:
      selected = ("base-owned-sapling-ironwood", 0)
    case (.ordinary, 2) where includesSaplingCycle:
      selected = ("base-external-sapling-ironwood", 0)
    case (.ordinary, 0), (.ordinary, 1):
      selected = ("base-ordinary-ironwood", 0)
    case (.pq16, 0):
      selected = ("pq16", 0)
    case (.votingSingle, 0), (.votingSingle, 1):
      selected = ("voting-single", 0)
    case (.votingMulti, 0), (.votingMulti, 1):
      selected = ("voting-multi", 0)
    case (.twoRound, 0):
      selected = ("base-owned-transparent-two-round", 0)
    case (.twoRound, 1):
      selected = ("base-owned-transparent-two-round", 1)
    case (.hiddenContext, 0):
      selected = ("nfkd-hidden-owned-transparent-two-round", 0)
    case (.hiddenContext, 1):
      selected = ("nfkd-hidden-owned-transparent-two-round", 1)
    default:
      preconditionFailure("Unexpected signing-round AppE2E scan")
    }
    let name = String(format: "%03d-request-frames", selected.round)
    let directory = "vault-app-e2e/signing-round-v1/\(selected.caseName)/rounds"
    let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: directory)!
    let data = try! Data(contentsOf: url)
    precondition(data.count <= 96 * 1024)
    let source = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    precondition(Set(source.keys) == ["schema", "message", "fragmentDataBytes", "frames", "urType"])
    precondition(source["schema"] as? String == "vault.signing-round-app-e2e-frames.v1")
    precondition(source["urType"] as? String == "vv-round-request")
    precondition(source["message"] as? String == "SigningRoundRequest")
    precondition(source["fragmentDataBytes"] as? Int == 200)
    let frames = source["frames"] as! [String]
    let expected: Int
    switch selected.caseName {
    case "pq16": expected = 18
    case "voting-single": expected = 11
    case "voting-multi": expected = 21
    case "base-ordinary-ironwood": expected = 8
    case "base-owned-sapling-ironwood": expected = 29
    case "base-external-sapling-ironwood": expected = 30
    default: expected = selected.round == 0 ? 8 : 3
    }
    precondition(frames.count == expected && frames.allSatisfy(IOSQrFrameValidator.isValidFragment))
    let urType = source["urType"] as! String
    precondition(frames.allSatisfy { frame in
      frame.hasPrefix("ur:\(urType)/") && Array(frame.utf8).withUnsafeBufferPointer {
        vault_ur_message_type($0.baseAddress, $0.count) == 4
      }
    })
    return frames
  }

  static func recordReview(protectedReads: Int, result: VaultRoundReviewResult) {
    lock.lock()
    if IOSUnifiedScanE2E.partialCancelRescanRound {
      precondition(scans == 2 && scanBaselines.count == 2 && reviews == 0)
      precondition(approvals == 0 && finishes == 0)
      precondition(protectedReads == setupProtectedReads
        && protectedReads == scanBaselines[scans - 1]["protectedReads"]!)
    } else {
      precondition(scanBaselines.count > reviews)
      precondition(protectedReads == scanBaselines[reviews]["protectedReads"]!)
    }
    if includesSaplingCycle && reviews > 0 {
      let external = reviews == 2
      precondition(result.status == 0 && result.review_json.data != nil && result.review_json.len > 0)
      let json = try! JSONSerialization.jsonObject(with: Data(bytes: result.review_json.data!, count: result.review_json.len)) as! [String: Any]
      let content = json["content"] as! [String: Any]
      precondition(content["fee_zat"] as? Int == 20_000 && content["total_leaving_zat"] as? Int == (external ? 2_000_000 : 20_000))
      let pools = content["pools"] as! [[String: Any]]
      precondition(pools.count == 4 && pools.first { $0["pool"] as? String == "sapling" }?["input_zat"] as? Int == 2_000_000)
      let ironwood = pools.first { $0["pool"] as? String == "ironwood" }!
      precondition(ironwood[external ? "external_output_zat" : "owned_output_zat"] as? Int == 1_980_000)
      let member = (content["members"] as! [[String: Any]])[0]["review"] as! [String: Any]
      let signatures = member["required_signatures"] as! [[String: Any]]
      precondition(signatures.count == 2 && signatures.allSatisfy { $0["pool"] as? String == "sapling" })
      precondition(member["external_payment_zat"] as? Int == (external ? 1_980_000 : 0))
      let outputs = member["outputs"] as! [[String: Any]]
      precondition(outputs.filter { $0["role"] as? String == "external_payment" }.count == (external ? 1 : 0))
      precondition(outputs.allSatisfy { $0["pool"] as? String != "transparent" })
    }
    reviews += 1
    precondition(reviews <= expectedSigningCycles)
    if !usesSingleReview && reviews == 2 {
      precondition(scans == 2 && approvals == 1 && finishes == 1 && redisplays == 1)
    }
    recordNativeResultLocked(
      stage: "review", status: result.status,
      usable: nonzero(result.review))
    lock.unlock()
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func recordApproval(protectedReads: Int, result: VaultRoundLeaseResult) {
    lock.lock()
    precondition(scanBaselines.count > approvals)
    precondition(protectedReads == scanBaselines[approvals]["protectedReads"]!)
    approvals += 1
    precondition(approvals <= expectedSigningCycles)
    recordNativeResultLocked(
      stage: "approve", status: result.status,
      usable: nonzero(result.lease))
    lock.unlock()
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func recordFinish(
    protectedReads: Int, authenticationPresented: Int,
    authenticationResolved: Int, result: VaultRoundResponseResult
  ) {
    lock.lock()
    precondition(scanBaselines.count > finishes)
    let baseline = scanBaselines[finishes]
    let rootRecordReadDelta = protectedReads - baseline["protectedReads"]!
    let selectedPasscodePromptDelta = selectedPINPrompts - baseline["selectedPINPrompts"]!
    let syntheticOsAuthenticationPromptDelta =
      authenticationPresented - baseline["authenticationPresented"]!
    let syntheticOsAuthenticationResolutionDelta =
      authenticationResolved - baseline["authenticationResolved"]!
    // Only this capture adds one rejected PIN before the successful attempt.
    // Keep every ordinary signing lane's exact two-read assertion unchanged.
    let expectedRootReads = IOSFlowMotionCaptureE2E.enabled &&
      ProcessInfo.processInfo.environment["VAULT_FLOW_CAPTURE_VARIANT"] == "walkthrough"
      ? 3 : 2
    precondition(rootRecordReadDelta == expectedRootReads
      && selectedPasscodePromptDelta == 1
      && syntheticOsAuthenticationPromptDelta == 0
      && syntheticOsAuthenticationResolutionDelta == 0
      && approvals == finishes + 1,
      "Root reads \(rootRecordReadDelta), expected \(expectedRootReads); selected prompts \(selectedPasscodePromptDelta)")
    finishes += 1
    precondition(finishes <= expectedSigningCycles)
    precondition(selectedPINPrompts == finishes)
    selectedAuthorizations.append([
      "rootRecordReadDelta": rootRecordReadDelta,
      "selectedPasscodePromptDelta": selectedPasscodePromptDelta,
      "syntheticOsAuthenticationPromptDelta": syntheticOsAuthenticationPromptDelta,
    ])
    precondition(selectedAuthorizations.count == finishes)
    recordNativeResultLocked(
      stage: "finish", status: result.status,
      usable: nonzero(result.response.display) && nonzero(result.response.acknowledgement))
    lock.unlock()
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func recordRedisplay(protectedReads: Int, result: VaultRoundDisplayResult) {
    lock.lock()
    redisplays += 1
    if includesSaplingCycle {
      precondition(redisplays <= expectedSigningCycles)
      precondition(scans == redisplays && reviews == redisplays)
      precondition(approvals == redisplays && finishes == redisplays)
      precondition(protectedReads == scanBaselines[redisplays - 1]["protectedReads"]! + 2)
    } else if redisplays == 2 {
      let expectedSignatures = expectedSigningCycles
      precondition(scans == 2 && reviews == expectedSignatures)
      precondition(approvals == expectedSignatures && finishes == expectedSignatures)
      precondition(protectedReads
        == scanBaselines[expectedSignatures - 1]["protectedReads"]! + 2)
    } else {
      precondition(redisplays == 1)
    }
    recordNativeResultLocked(
      stage: "redisplay", status: result.status,
      usable: result.metadata_json.data != nil && result.metadata_json.len > 0)
    lock.unlock()
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  static func recordHiddenAcknowledgement(
    status: UInt32, outcome: UInt32
  ) {
    guard enabled else { return }
    lock.lock()
    var entry: [String: Any] = [
      "stage": "hiddenAck", "status": status,
      "usable": outcome == 1 || outcome == 2,
    ]
    entry["outcome"] = outcome
    nativeResults.append(entry)
    NSLog(
      "VAULT_SIGNING_ROUND_E2E stage=hiddenAck status=%u usable=%@ outcome=%u",
      status, (outcome == 1 || outcome == 2) ? "true" : "false", outcome)
    lock.unlock()
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
  }

  private static func recordNativeResultLocked(
    stage: String, status: UInt32, usable: Bool
  ) {
    nativeResults.append(["stage": stage, "status": status, "usable": usable])
    NSLog("VAULT_SIGNING_ROUND_E2E stage=%@ status=%u usable=%@",
      stage, status, usable ? "true" : "false")
  }

  private static func nonzero(_ token: VaultNativeToken) -> Bool {
    withUnsafeBytes(of: token) { $0.contains { $0 != 0 } }
  }

  static func evidence() -> [String: Any] {
    lock.lock(); defer { lock.unlock() }
    let expectedSelectedPINPrompts = expectedSigningCycles
    return [
      "profile": profile!.rawValue, "includesSaplingCycle": includesSaplingCycle, "scanCount": scans, "reviewCalls": reviews,
      "approveCalls": approvals, "finishCalls": finishes, "redisplayCalls": redisplays,
      "finalHome": finalHome.map { $0 as Any } ?? NSNull(),
      "scanBaselines": scanBaselines, "unifiedHandoffs": IOSUnifiedScanE2E.records,
      "nativeResults": nativeResults,
      "selectedPINPrompts": selectedPINPrompts,
      "expectedSelectedPINPrompts": expectedSelectedPINPrompts,
      "setupProtectedReads": IOSSystemKeychainE2E.enabled
        ? systemSetupProtectedReads.map { $0 as Any } ?? NSNull()
        : setupProtectedReads,
      "selectedAuthorizations": selectedAuthorizations,
      "syntheticOSAuthenticationPrompts": 0,
      "backgroundDrain": backgroundDrain.map { $0 as Any } ?? NSNull(),
      "backgroundCompletionVerified": backgroundCompletionVerified,
      "pairingSha256": usesHiddenContext
        ? "467764c6187019581b591f2fe2f998fd268b6de857c9edefc92b808cc2f4cb69"
        : "847dab6b54bf145b236b10b435095878c09ed14508ab2af977909bb7368f8abf",
    ]
  }

  private static func pairing(caseName: String) -> Data {
    let url = Bundle.main.url(
      forResource: "account-export", withExtension: "cbor",
      subdirectory: "vault-app-e2e/signing-round-v1/\(caseName)")!
    let data = try! Data(contentsOf: url)
    precondition(!data.isEmpty && data.count <= 16 * 1024)
    return data
  }

  private static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
}

/// One focused U2 lane uses Security.framework and the product ciphertext
/// store end to end. The wrapper below observes the exact system results; it
/// never changes a query or returned attribute and never retains root bytes.
private final class IOSObservedSystemKeychain: IOSVaultKeychain {
  private let system = IOSSystemVaultKeychain()
  private let lock = NSLock()
  private var additionCount = 0
  private var protectedReadCount = 0
  private var inventoryReadCount = 0
  private var deletionCount = 0
  private var fixturePreparation: [String: Any]?
  private var latestAttributes: [String: Any]?

  var additions: Int { locked { additionCount } }
  var protectedReads: Int { locked { protectedReadCount } }
  var inventoryReads: Int { locked { inventoryReadCount } }
  var deletions: Int { locked { deletionCount } }

  func prepareEmptyOwnedKeychain() {
    precondition(IOSSystemKeychainE2E.enabled
      && Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    let query = IOSWalletRootQueries.removal()
    precondition(matchesRootIdentity(query as! [String: Any]))
    let prior = system.copy(IOSWalletRootQueries.retrieval(returnData: false))
    let status = system.delete(query)
    precondition(status == errSecSuccess || status == errSecItemNotFound)
    locked {
      fixturePreparation = ["priorMetadataStatus": Int(prior.0),
                            "scopedRootDeletionStatus": Int(status)]
    }
  }

  func add(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    precondition(matchesRootIdentity(values))
    precondition(values[kSecAttrAccessControl as String] == nil)
    precondition((values[kSecAttrAccessible as String] as? String)
      == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
    guard let raw = values[kSecValueData as String],
          CFGetTypeID(raw as CFTypeRef) == CFDataGetTypeID(),
          CFDataGetLength(unsafeBitCast(raw as CFTypeRef, to: CFData.self))
            == IOSWalletRootQueries.recordBytes else { return errSecParam }
    let status = system.add(query)
    if status == errSecSuccess { locked { additionCount += 1 } }
    return status
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    precondition(matchesRootIdentity(values))
    let wantsData = values[kSecReturnData as String] as? Bool == true
    let result = system.copy(query)
    guard result.0 == errSecSuccess, let object = result.1,
          CFGetTypeID(object) == CFDictionaryGetTypeID() else { return result }
    let attributes = unsafeBitCast(object, to: CFDictionary.self)
    do {
      _ = try IOSWalletRootQueries.validate(attributes, requireData: wantsData)
    } catch {
      preconditionFailure("System Keychain returned attributes rejected by the product validator")
    }
    let snapshot = Self.attributeEvidence(attributes, includesData: wantsData)
    locked {
      latestAttributes = snapshot
      if wantsData { protectedReadCount += 1 } else { inventoryReadCount += 1 }
    }
    return result
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    precondition(matchesRootIdentity(values))
    let status = system.delete(query)
    if status == errSecSuccess { locked { deletionCount += 1 } }
    return status
  }

  var evidence: [String: Any] {
    locked {
      [
        "adapter": "IOSSystemVaultKeychain-observed-without-mutation",
        "systemSecurityFramework": true,
        "queryOrAttributesRewritten": false,
        "rootBytesRetainedByHarness": false,
        "additions": additionCount,
        "protectedReads": protectedReadCount,
        "inventoryReads": inventoryReadCount,
        "deletions": deletionCount,
        "fixturePreparation": fixturePreparation.map { $0 as Any } ?? NSNull(),
        "latestAttributes": latestAttributes.map { $0 as Any } ?? NSNull(),
      ]
    }
  }

  private func matchesRootIdentity(_ values: [String: Any]) -> Bool {
    let contextKey = kSecUseAuthenticationContext as String
    guard let context = values[contextKey] as? LAContext,
          context.interactionNotAllowed else { return false }
    // The product creates a fresh query-only context for every operation.
    // Compare the stable identity fields, not two distinct LAContext objects.
    return IOSWalletRootQueries.identity().filter { $0.key != contextKey }.allSatisfy { key, expected in
      guard let actual = values[key] else { return false }
      return (actual as? NSObject)?.isEqual(expected) == true
    }
  }

  private func locked<T>(_ body: () -> T) -> T {
    lock.lock(); defer { lock.unlock() }
    return body()
  }

  private static func attributeEvidence(
    _ attributes: CFDictionary, includesData: Bool
  ) -> [String: Any] {
    let values = attributes as! [String: Any]
    let sync = values[kSecAttrSynchronizable as String]
    let access = values[kSecAttrAccessControl as String]
    var result: [String: Any] = [
      "includesData": includesData,
      "serviceMatches": (values[kSecAttrService as String] as? String)
        == IOSWalletRootIdentity.bound.service,
      "accountMatches": (values[kSecAttrAccount as String] as? String)
        == IOSWalletRootIdentity.bound.account,
      "accessibleMatches": (values[kSecAttrAccessible as String] as? String)
        == (kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String),
      "markerType": cfTypeName(values[kSecAttrGeneric as String]),
      "synchronizableType": cfTypeName(sync),
      "accessControlType": cfTypeName(access),
      "accessControlPresent": access != nil,
    ]
    if let sync {
      let reference = sync as CFTypeRef
      if CFGetTypeID(reference) == CFBooleanGetTypeID() {
        result["synchronizableValue"] = CFBooleanGetValue(
          unsafeBitCast(reference, to: CFBoolean.self))
      } else if CFGetTypeID(reference) == CFNumberGetTypeID() {
        var number = 0.0
        precondition(CFNumberGetValue(
          unsafeBitCast(reference, to: CFNumber.self), .doubleType, &number))
        result["synchronizableValue"] = number
      }
    }
    if includesData, let raw = values[kSecValueData as String],
       CFGetTypeID(raw as CFTypeRef) == CFDataGetTypeID() {
      result["dataBytes"] = CFDataGetLength(
        unsafeBitCast(raw as CFTypeRef, to: CFData.self))
    }
    return result
  }

  private static func cfTypeName(_ value: Any?) -> String {
    guard let value else { return "absent" }
    let type = CFGetTypeID(value as CFTypeRef)
    if type == CFBooleanGetTypeID() { return "CFBoolean" }
    if type == CFNumberGetTypeID() { return "CFNumber" }
    if type == CFStringGetTypeID() { return "CFString" }
    if type == CFDataGetTypeID() { return "CFData" }
    if type == SecAccessControlGetTypeID() { return "SecAccessControl" }
    return "CFType(\(type))"
  }
}

private enum IOSSystemKeychainE2E {
  static var enabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-system-keychain-e2e")
  }
  static let keychain = IOSObservedSystemKeychain()
  static var resumingAfterLastRemoval: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-system-keychain-resume-empty-e2e")
  }
  static var resumingStoredWallet: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-system-keychain-resume-stored-e2e")
  }
  private static var inventoryHistory: [[String: Any]] = []
  static var completedCreatedQuizWordCount = 0
  static var runId: String {
    ProcessInfo.processInfo.environment["VAULT_IOS_SYSTEM_KEYCHAIN_RUN_ID"] ?? ""
  }

  static func validateLaunch() {
    guard enabled else { return }
    precondition(Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    precondition(IOSSigningRoundE2E.profile == .ordinary)
    precondition(IOSSigningRoundE2E.lifecycleCase == nil)
    precondition(runId.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil)
    precondition(!IOSCreationModeE2E.enabled)
  }

  static func recordInventory(_ observation: IOSVaultInventoryObservation) {
    guard enabled else { return }
    let entry: [String: Any] = ["inventory": observation.wire, "keychain": keychain.evidence]
    inventoryHistory.append(entry)
    var payload: [String: Any] = [
      "schema": "vault.ios-system-keychain.inventory.v2", "runId": runId,
      "pid": ProcessInfo.processInfo.processIdentifier,
      "resumingAfterLastRemoval": resumingAfterLastRemoval,
      "resumingStoredWallet": resumingStoredWallet,
      "inventory": observation.wire, "keychain": keychain.evidence,
      "history": inventoryHistory,
      "retainedRootProtectionProfile": "ios-keychain-device-passcode",
    ]
    if IOSCreationModeRecoveryNative.actualStore {
      payload["completedCreatedQuizWordCount"] = completedCreatedQuizWordCount
    }
    let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
    let path = directory.appendingPathComponent(
      "vault-system-keychain-inventory-\(ProcessInfo.processInfo.processIdentifier).json")
    try! JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]).write(to: path)
  }

  static var evidence: [String: Any] {
    [
      "schema": "vault.ios-system-keychain-restore-sign.v1",
      "runId": runId,
      "systemKeychainExercised": true,
      "systemCiphertextStorageExercised": true,
      "simulatorDataProtectionObservable": false,
      "physicalDataProtectionValidated": false,
      "fileProtectionSetterExecuted": true,
      "fileProtectionMetadataVerifier": "test-only Simulator POSIX and backup-exclusion check",
      "actualFilePermissionsAndBackupExclusion": true,
      "actualFullFsync": true,
      "syntheticKeychain": false,
      "syntheticStorage": false,
      "syntheticAuthentication": false,
      "nativeRecovery": IOSCreationModeRecoveryNative.actualStore
        ? "IOSDirectRecoveryNative with capture-disabled quiz actor" : "IOSDirectRecoveryNative",
      "walletCreationRoute": IOSCreationModeRecoveryNative.actualStore
        ? "created-native-quiz" : "restore-known-public-recovery-phrase",
      "generatedCreateRouteExercised": IOSCreationModeRecoveryNative.actualStore,
      "rootStore": "IOSWalletRootStore",
      "pinAuthorization": "IOSWalletPINAttemptFlow and Rust one-time grant",
      "keychain": keychain.evidence,
    ]
  }
}

/// Exercises the actual first-run creation quiz from the visible native controls.
/// The selected option stays in this Simulator process. XCTest receives a
/// completion signal after the last choice has retired the word controls.
private final class IOSCreationModeRecoveryNative: IOSRecoveryNative {
  let direct: IOSDirectRecoveryNative
  private var ready = false
  private var correctOption: Int?
  private var answered = 0
  private var complete = false

  init(direct: IOSDirectRecoveryNative) { self.direct = direct }

  static var actualStore: Bool {
    IOSSystemKeychainE2E.enabled &&
      ProcessInfo.processInfo.arguments.contains("--vault-system-keychain-created-quiz-e2e")
  }

  private static var runId: String {
    actualStore ? IOSSystemKeychainE2E.runId : IOSCreationModeE2E.runId
  }

  func dictionary() -> VaultNativeFinishResult { direct.dictionary() }
  func create() -> VaultNativeLeaseResult {
    precondition(Thread.isMainThread && (Self.actualStore ||
      (IOSCreationModeE2E.enabled && !IOSCreationModeE2E.resuming)))
    if IOSCreationModeE2E.enabled { IOSCreationModeE2E.createDraftCalls += 1 }
    let result = direct.create()
    IOSAppE2E.flushEvidence()
    return result
  }
  func restore(_ bytes: UnsafeRawBufferPointer) -> VaultNativeLeaseResult {
    precondition(Thread.isMainThread && IOSCreationModeE2E.enabled && IOSCreationModeE2E.resuming)
    IOSCreationModeE2E.restoreDraftCalls += 1
    let result = direct.restore(bytes)
    IOSAppE2E.flushEvidence()
    return result
  }
  func words(_ token: VaultNativeToken) -> VaultNativeFinishResult {
    let result = direct.words(token)
    if !ready && !IOSCreationModeE2E.resuming && result.status == 0 && result.response.len == 48 {
      ready = true
      DispatchQueue.main.async { [weak self] in
        self?.drive(deadline: ProcessInfo.processInfo.systemUptime + 20, start: true)
      }
    }
    return result
  }

  func beginQuiz(
    _ token: VaultNativeToken, receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try direct.beginQuiz(token) { frame in
      try observe(frame, owner: token, expected: 0, word: 0)
      try receive(frame)
    }
  }

  func chooseQuiz(
    _ token: VaultNativeToken, generation: UInt64, option: UInt8,
    receive: (UnsafeBufferPointer<UInt8>) throws -> Void
  ) throws {
    try direct.chooseQuiz(token, generation: generation, option: option) { frame in
      let next = answered + 1
      try observe(frame, owner: token, expected: next == 24 ? 4 : 1, word: min(23, next))
      try receive(frame)
      answered = next
      complete = next == 24
    }
  }

  private func observe(
    _ frame: UnsafeBufferPointer<UInt8>, owner: VaultNativeToken, expected: UInt8, word: Int
  ) throws {
    guard frame.count == 22, frame[1] == expected, Int(frame[2]) == word, frame[3] == 3 else {
      throw IOSVaultFailure.native
    }
    correctOption = nil
    guard expected < 4 else { return }
    let words = direct.words(owner)
    defer { vault_mobile_free(words.response) }
    guard words.status == 0, words.response.len == 48, let data = words.response.data else {
      throw IOSVaultFailure.native
    }
    let index = data.advanced(by: word * 2)
    correctOption = (0..<5).first { position in
      let offset = 12 + position * 2
      return frame[offset] == index[0] && frame[offset + 1] == index[1]
    }
    guard correctOption != nil else { throw IOSVaultFailure.native }
  }

  private func drive(deadline: TimeInterval, start: Bool) {
    guard UIApplication.shared.applicationState == .active,
          ProcessInfo.processInfo.systemUptime < deadline else {
      IOSR3RecoveryRelay.recoveryController()?.interrupt()
      return
    }
    if complete && answered == 24 {
      if Self.actualStore { IOSSystemKeychainE2E.completedCreatedQuizWordCount = answered }
      let signal = "com.keplr.vizor.vault.created-quiz.\(Self.runId)"
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName(signal as CFString), nil, nil, true)
      return
    }
    let id = start ? IOSRecoveryFixtureRole.recoveryBackupWritten
      : correctOption.map { "vault.native.recovery.quiz_option_\($0 + 1)" }
    if let id, let button = IOSR3RecoveryRelay.control(id) as? UIButton {
      button.sendActions(for: .touchUpInside)
      DispatchQueue.main.async { [weak self] in self?.drive(deadline: deadline, start: false) }
    } else {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
        self?.drive(deadline: deadline, start: start)
      }
    }
  }

  func returnQuiz(_ token: VaultNativeToken) -> UInt32 { direct.returnQuiz(token) }
  func abort(_ token: VaultNativeToken) -> UInt32 { correctOption = nil; return direct.abort(token) }
  func reset() -> Bool { correctOption = nil; return direct.reset() }
}

// Compiled only for the isolated Simulator app. No system Keychain operation
// is performed; the only stored phrase comes from public test UI input. The
// focused presentation-preferences lane persists those public fixture bytes
// across one process restart so it can exercise the actual app reload path.
// Simulator file protection observations are synthetic; syscalls, backup
// exclusion and the system protection setter still execute on actual files.
private final class IOSAppE2EFileProtection: IOSVaultExpectationTestProtection {
  private struct Identity: Hashable { let device: Int32; let inode: UInt64 }
  private var protected: Set<Identity> = []
  init(existing: [URL] = []) {
    for url in existing where FileManager.default.fileExists(atPath: url.path) {
      protected.insert(try! identity(url))
    }
  }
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
  }
  func remove(_ url: URL) throws { protected.remove(try identity(url)) }
}

enum IOSAppE2E {
  static var waitsForSigningRoundBackgroundDrain: Bool {
    IOSSigningRoundE2E.usesHiddenContext
  }

  static func postSigningRoundBackgroundDrainComplete() {
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName(
        "com.keplr.vizor.vault.signing-round-e2e.background-drain-complete" as CFString),
      nil, nil, true)
  }

  static func recordSigningRoundHiddenAcknowledgement(
    status: UInt32, outcome: UInt32
  ) {
    IOSCanonicalPairedE2E.recordHiddenAcknowledgement(
      status: status, outcome: outcome)
    IOSSigningRoundE2E.recordHiddenAcknowledgement(
      status: status, outcome: outcome)
  }

  static func recordSigningRoundBackgroundDrain(
    ownerPresent: Bool, cleanupFault: Bool,
    passphraseContextStatus: UInt32, passphraseContextKind: UInt32
  ) {
    guard IOSSigningRoundE2E.lifecycleCase != nil else { return }
    IOSSigningRoundE2E.recordBackgroundDrain(
      ownerPresent: ownerPresent, cleanupFault: cleanupFault,
      protectedReads: signingProtectedReads,
      authenticationPresented: authenticationEvents.filter {
        $0["event"] as? String == "presented"
      }.count,
      authenticationResolved: authenticationEvents.filter {
        $0["event"] as? String == "resolved"
      }.count,
      passphraseContextStatus: passphraseContextStatus,
      passphraseContextKind: passphraseContextKind)
  }

  static func verifySigningRoundBackgroundDrainOnForeground() {
    IOSSigningRoundE2E.verifyBackgroundDrainOnForeground()
  }

  // The two-app lane is enabled only by the explicit simulator launch flag.
  // Its namespace directory accepts one fresh atomic request, publishes the
  // actual native response hash, and requires the companion receipt-bound
  // handoff file before the UI test acknowledges the response as scanned.
  private final class TwoAppContext {
    let namespace: String
    let directory: URL
    var readyAt: Date?
    var state = "awaiting_home"
    var failure: String?
    var nativeResponseBytes: Int?
    var nativeResponseSha256: String?
    var handoffPolling = false

    init?() {
      let arguments = ProcessInfo.processInfo.arguments
      guard let index = arguments.firstIndex(of: "--vault-two-app-e2e") else { return nil }
      guard index + 1 < arguments.count else { preconditionFailure("Missing two-app namespace") }
      let value = arguments[index + 1]
      guard value.count == 16,
            value.allSatisfy({ ("0"..."9").contains(String($0)) || ("a"..."f").contains(String($0)) }) else {
        preconditionFailure("Invalid two-app namespace")
      }
      namespace = value
      directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("vault-two-app", isDirectory: true)
        .appendingPathComponent(value, isDirectory: true)
    }

    func notification(_ action: String) -> CFString {
      "com.keplr.vizor.vault.two-app.\(namespace).\(action)" as CFString
    }
  }

  fileprivate struct IntakeFaultViewInput {
    let frames: [String]
    let retiredAdmission: IOSCameraAdmission?
    let retiredFrame: String?
  }

  private final class IntakeFaultContext {
    private struct FixtureSpec {
      let directory: String
      let frameCount: Int
      let framesJsonBytes: Int
      let framesSha256: String
      let payloadBytes: Int
      let payloadSha256: String
      let messageKind: Int?
      let productAdmission: String
      let wireType: String
    }

    private struct Counters {
      let protectedReads: Int
      let corruptFixtureReads: Int
      let authenticationEvents: Int
      let sharedSpendEvents: Int
      let cameraStops: Int
      let renderEvents: Int
    }

    private static let argument = "--vault-ios-intake-fault-e2e"
    private static let specs: [String: FixtureSpec] = [
      "valid-review-cancel": FixtureSpec(
        directory: "valid-current-request", frameCount: 5, framesJsonBytes: 8265,
        framesSha256: "0a5d8c85701879714ac77c122c5fff048827a8e896c50d8f800e853dbf4f0be8",
        payloadBytes: 3930, payloadSha256: "644f880578e405c6299207236939a4987a2c8642ab8ebe3869ce1572dcef20c3",
        messageKind: 2, productAdmission: "accepted-current-testnet-platform-e2e",
        wireType: "SigningRequest"),
      "wrong-account": FixtureSpec(
        directory: "wrong-account-request", frameCount: 5, framesJsonBytes: 8265,
        framesSha256: "44f0b39387b46a9fc12428d408105c2d872d51430915458786c78c2bc57a1fb0",
        payloadBytes: 3930, payloadSha256: "e272cb6812a403da09215e297df74aae49007597fbd400a9b8f3f5d801eb4eb8",
        messageKind: 2, productAdmission: "rejected", wireType: "SigningRequest"),
      "wrong-network": FixtureSpec(
        directory: "wrong-network-request", frameCount: 5, framesJsonBytes: 8265,
        framesSha256: "3debc0380e9781c31f0af275fd5efb2ae66597dddfac2c605fdb20a93d962a3c",
        payloadBytes: 3930, payloadSha256: "5c82e6d1c862f14e93e51b44ce052cb7e420012f9cf506aef5bd7712521e97db",
        messageKind: 2, productAdmission: "rejected", wireType: "SigningRequest"),
      "malformed": FixtureSpec(
        directory: "malformed-envelope", frameCount: 1, framesJsonBytes: 136,
        framesSha256: "ed9ec56564c0278c33d6b8b8ef947bea59d69ca1d2f737cbf15021598b6e57ff",
        payloadBytes: 4, payloadSha256: "944fd4763c9f554ffbfee4593f193d5e7c150c82a0ed88d66e0134d59c6bddb4",
        messageKind: nil, productAdmission: "rejected", wireType: "raw-envelope"),
    ]

    let selectedCase: String
    private let fixtureIdentity: [String: Any]
    private let primaryFrames: [String]
    private let validProbeFrame: String
    private let validProbeFrameSha256: String
    private var baseline: Counters?
    private var retiredAdmission: IOSCameraAdmission?
    private var retiredFrame: String?
    private var replacementHandle: String?
    private var staleAdmission: [String: Any]?
    private var replacementProbe: [String: Any]?
    private var viewCount = 0

    init?() {
      let arguments = ProcessInfo.processInfo.arguments
      let positions = arguments.indices.filter { arguments[$0] == Self.argument }
      guard !positions.isEmpty else { return nil }
      guard positions.count == 1, positions[0] + 1 < arguments.count,
            let spec = Self.specs[arguments[positions[0] + 1]] else {
        preconditionFailure("Invalid iOS intake-fault launch selection")
      }
      selectedCase = arguments[positions[0] + 1]

      let indexData = Self.readResource(
        name: "index", subdirectory: "vault-app-e2e/intake-faults", maximum: 64 * 1024)
      let index = try! JSONSerialization.jsonObject(with: indexData) as! [String: Any]
      precondition(Set(index.keys) == [
        "schema", "syntheticOnly", "sourceCommit", "manifestSha256", "validProbe", "cases",
      ])
      precondition(index["schema"] as? String == "vault.ios-intake-fault-fixtures.v1"
        && index["syntheticOnly"] as? Bool == true
        && index["sourceCommit"] as? String == "af2a2bd67c3a3190e5e8fd2e286904316e3749a6"
        && index["manifestSha256"] as? String == "b5aeb9c19dea810ce6625380d51f04fb9d6af62ff97608464473c8220eb80629")
      let records = index["cases"] as! [String: Any]
      precondition(Set(records.keys) == Set(Self.specs.keys))
      let record = records[selectedCase] as! [String: Any]
      precondition(Self.matches(record, spec: spec))
      let frameCount = record["frameCount"] as! Int
      let framesJsonBytes = record["framesJsonBytes"] as! Int
      precondition((1...128).contains(frameCount) && (1...(96 * 1024)).contains(framesJsonBytes))
      let primaryData = Self.readResource(
        name: "frames", subdirectory: "vault-app-e2e/intake-faults/\(spec.directory)", maximum: 96 * 1024)
      precondition(primaryData.count == framesJsonBytes
        && Self.digest(primaryData) == record["framesSha256"] as? String)
      primaryFrames = Self.decodeFrames(primaryData, expectedCount: frameCount, wireType: record["wireType"] as! String)

      let probe = index["validProbe"] as! [String: Any]
      precondition(Set(probe.keys) == ["case", "directory", "frameIndex", "frameSha256", "framesSha256"]
        && probe["case"] as? String == "valid-review-cancel"
        && probe["directory"] as? String == "valid-current-request"
        && probe["frameIndex"] as? Int == 0
        && Self.isDigest(probe["frameSha256"] as? String)
        && Self.isDigest(probe["framesSha256"] as? String))
      let validRecord = records["valid-review-cancel"] as! [String: Any]
      precondition(Self.matches(validRecord, spec: Self.specs["valid-review-cancel"]!))
      precondition(probe["framesSha256"] as? String == validRecord["framesSha256"] as? String)
      let validData = Self.readResource(
        name: "frames", subdirectory: "vault-app-e2e/intake-faults/valid-current-request", maximum: 96 * 1024)
      precondition(Self.digest(validData) == probe["framesSha256"] as? String)
      let validFrames = Self.decodeFrames(
        validData, expectedCount: validRecord["frameCount"] as! Int,
        wireType: validRecord["wireType"] as! String)
      validProbeFrame = validFrames[0]
      validProbeFrameSha256 = Self.digest(Data(validProbeFrame.utf8))
      precondition(validProbeFrameSha256 == probe["frameSha256"] as? String)
      fixtureIdentity = index
    }

    func reset() {
      baseline = nil
      retiredAdmission = nil
      retiredFrame = nil
      replacementHandle = nil
      staleAdmission = nil
      replacementProbe = nil
      viewCount = 0
    }

    func configure(admission: IOSCameraAdmission) -> IntakeFaultViewInput {
      precondition(Thread.isMainThread && admission.purpose == .requestReview)
      viewCount += 1
      switch viewCount {
      case 1:
        baseline = Counters(
          protectedReads: IOSAppE2E.keychain.reads,
          corruptFixtureReads: IOSAppE2E.keychain.corruptReads,
          authenticationEvents: IOSAppE2E.authenticationEvents.count,
          sharedSpendEvents: IOSAppE2E.sharedSpendEvents.count,
          cameraStops: IOSAppE2E.sharedSpendCameraStops.count,
          renderEvents: IOSAppE2E.sharedSpendRenderEvents.count)
        retiredAdmission = admission
        retiredFrame = primaryFrames.last!
        IOSAppE2E.writeEvidence()
        return IntakeFaultViewInput(frames: primaryFrames, retiredAdmission: nil, retiredFrame: nil)
      case 2:
        guard let retiredAdmission, let retiredFrame,
              retiredAdmission.handle != admission.handle else {
          preconditionFailure("Replacement scan did not receive a distinct owner")
        }
        replacementHandle = admission.handle
        IOSAppE2E.writeEvidence()
        return IntakeFaultViewInput(
          frames: [validProbeFrame], retiredAdmission: retiredAdmission, retiredFrame: retiredFrame)
      default:
        preconditionFailure("Unexpected extra intake-fault scan owner")
      }
    }

    func recordStale(_ data: Data, retired: IOSCameraAdmission, replacement: IOSCameraAdmission) {
      precondition(Thread.isMainThread && staleAdmission == nil && data.count <= IOSQrCameraResponse.maximumBytes)
      let response = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(Set(response.keys) == ["ok", "error"] && response["ok"] as? Bool == false
        && response["error"] as? String == "camera_inactive"
        && retired.handle != replacement.handle && replacement.handle == replacementHandle)
      staleAdmission = [
        "retiredHandle": retired.handle,
        "replacementHandle": replacement.handle,
        "response": response,
      ]
      IOSAppE2E.writeEvidence()
    }

    func recordCameraResponse(_ response: [String: Any], captureIndex: Int, handle: String) {
      precondition(Thread.isMainThread)
      if captureIndex == 1 {
        precondition(handle == replacementHandle && replacementProbe == nil)
        replacementProbe = [
          "handle": handle,
          "frameSha256": validProbeFrameSha256,
          "response": response,
        ]
      }
    }

    func evidenceObject() -> [String: Any]? {
      guard let baseline else { return nil }
      let current = Counters(
        protectedReads: IOSAppE2E.keychain.reads,
        corruptFixtureReads: IOSAppE2E.keychain.corruptReads,
        authenticationEvents: IOSAppE2E.authenticationEvents.count,
        sharedSpendEvents: IOSAppE2E.sharedSpendEvents.count,
        cameraStops: IOSAppE2E.sharedSpendCameraStops.count,
        renderEvents: IOSAppE2E.sharedSpendRenderEvents.count)
      precondition(current.protectedReads >= baseline.protectedReads
        && current.corruptFixtureReads >= baseline.corruptFixtureReads
        && current.authenticationEvents >= baseline.authenticationEvents
        && current.sharedSpendEvents >= baseline.sharedSpendEvents
        && current.cameraStops >= baseline.cameraStops
        && current.renderEvents >= baseline.renderEvents)
      return [
        "schema": "vault.ios-intake-fault.v1",
        "captureBoundary": "native-camera-completion",
        "case": selectedCase,
        "fixture": fixtureIdentity,
        "baseline": [
          "protectedReads": baseline.protectedReads,
          "corruptFixtureReads": baseline.corruptFixtureReads,
          "authenticationEvents": baseline.authenticationEvents,
          "sharedSpendEvents": baseline.sharedSpendEvents,
          "cameraStops": baseline.cameraStops,
          "renderEvents": baseline.renderEvents,
        ],
        "totals": [
          "nativeCreations": IOSAppE2E.keychain.creations,
          "protectedReads": current.protectedReads,
          "corruptFixtureReads": current.corruptFixtureReads,
          "authenticationEvents": current.authenticationEvents,
          "sharedSpendEvents": current.sharedSpendEvents,
          "cameraStops": current.cameraStops,
          "renderEvents": current.renderEvents,
        ],
        "deltas": [
          "protectedReads": current.protectedReads - baseline.protectedReads,
          "corruptFixtureReads": current.corruptFixtureReads - baseline.corruptFixtureReads,
          "authenticationEvents": current.authenticationEvents - baseline.authenticationEvents,
          "sharedSpendEvents": current.sharedSpendEvents - baseline.sharedSpendEvents,
          "cameraStops": current.cameraStops - baseline.cameraStops,
          "renderEvents": current.renderEvents - baseline.renderEvents,
        ],
        "captures": IOSAppE2E.captures,
        "sharedSpendEvents": Array(IOSAppE2E.sharedSpendEvents.dropFirst(baseline.sharedSpendEvents)),
        "sharedSpendCameraStops": Array(IOSAppE2E.sharedSpendCameraStops.dropFirst(baseline.cameraStops)),
        "sharedSpendRenderEvents": Array(IOSAppE2E.sharedSpendRenderEvents.dropFirst(baseline.renderEvents)),
        "authenticationEvents": Array(IOSAppE2E.authenticationEvents.dropFirst(baseline.authenticationEvents)),
        "staleAdmission": staleAdmission ?? NSNull(),
        "replacementProbe": replacementProbe ?? NSNull(),
        "cameraAuthorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
      ]
    }

    private static func readResource(name: String, subdirectory: String, maximum: Int) -> Data {
      let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: subdirectory)!
      var info = stat()
      precondition(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        && info.st_nlink == 1 && info.st_size > 0 && info.st_size <= maximum)
      let data = try! Data(contentsOf: url, options: [.mappedIfSafe])
      precondition(data.count == Int(info.st_size) && data.count <= maximum)
      return data
    }

    private static func decodeFrames(_ data: Data, expectedCount: Int, wireType: String) -> [String] {
      let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(Set(object.keys) == ["frames", "maxFragmentDataBytes", "message", "synthetic"]
        && object["maxFragmentDataBytes"] as? Int == 800
        && object["synthetic"] as? Bool == true)
      let expectedMessage = wireType == "raw-envelope" ? "raw-envelope" : "SigningRequest"
      precondition(object["message"] as? String == expectedMessage)
      let frames = object["frames"] as! [String]
      precondition(frames.count == expectedCount && frames.allSatisfy {
        IOSQrFrameValidator.isValidFragment($0) && $0.canBeConverted(to: .ascii)
      })
      return frames
    }

    private static func digest(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isDigest(_ value: String?) -> Bool {
      value?.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    private static func matches(_ record: [String: Any], spec: FixtureSpec) -> Bool {
      guard Set(record.keys) == [
        "directory", "frameCount", "framesJsonBytes", "framesSha256", "payloadBytes",
        "payloadSha256", "messageKind", "productAdmission", "wireType",
      ], record["directory"] as? String == spec.directory,
      record["frameCount"] as? Int == spec.frameCount,
      record["framesJsonBytes"] as? Int == spec.framesJsonBytes,
      record["framesSha256"] as? String == spec.framesSha256,
      record["payloadBytes"] as? Int == spec.payloadBytes,
      record["payloadSha256"] as? String == spec.payloadSha256,
      record["productAdmission"] as? String == spec.productAdmission,
      record["wireType"] as? String == spec.wireType else { return false }
      if let messageKind = spec.messageKind { return record["messageKind"] as? Int == messageKind }
      return record["messageKind"] is NSNull
    }
  }

  private final class SourcePartBoundaryContext {
    private struct FixtureSpec {
      let name: String
      let count: Int
      let fragmentBytes: Int
      let framesBytes: Int
      let framesSha256: String
      let admission: String
      let firstFrameRejects: Bool
    }

    private struct Counters {
      let protectedReads: Int
      let authenticationEvents: Int
      let cameraStops: Int
      let renderEvents: Int
      let runtimeEvents: Int
      let approveCalls: Int
      let finishCalls: Int
      let generatedResponses: Int
    }

    private struct OwnerEvents {
      let caseName: String
      var handle: String?
      var id: String?
      var count = 0
      var phases: [String: Int] = [:]
      var firstProgress: [String: Any]?
      var lastProgress: [String: Any]?
      var scanReady: [String: Any]?
      var review: [String: Any]?
      var error: [String: Any]?
      var terminalReply: [String: Any]?
      var terminal = false

      func object() -> [String: Any] {
        [
          "case": caseName, "handle": handle ?? NSNull(), "id": id ?? NSNull(),
          "eventCount": count, "phaseCounts": phases,
          "firstProgress": firstProgress ?? NSNull(), "lastProgress": lastProgress ?? NSNull(),
          "scanReady": scanReady ?? NSNull(), "review": review ?? NSNull(),
          "error": error ?? NSNull(), "terminalReply": terminalReply ?? NSNull(),
          "terminal": terminal,
        ]
      }
    }

    private static let argument = "--vault-ios-source-parts-e2e"
    private static let specs = [
      FixtureSpec(
        name: "at-source-limit", count: 256, fragmentBytes: 258, framesBytes: 153_113,
        framesSha256: "da3be7ba22ce1e0ff99471c5c2b200468a266c80c4bb7faee2ec304a824e0b08",
        admission: "review", firstFrameRejects: false),
      FixtureSpec(
        name: "over-source-limit", count: 257, fragmentBytes: 257, framesBytes: 153_199,
        framesSha256: "062d40548b92461fcd2ddb4044ed5991d2052645f8e1423948f5b31bdec3ee16",
        admission: "transport_limit", firstFrameRejects: true),
      FixtureSpec(
        name: "recovery-request", count: 83, fragmentBytes: 800, framesBytes: 138_731,
        framesSha256: "af58624fc4011dbeab446e9b84a525034e2d2e24365a709a2ca3a2fd2727d5c7",
        admission: "review", firstFrameRejects: false),
    ]

    private let manifest: [String: Any]
    private let expectedReview: [String: Any]
    private let carriers: [[String]]
    private var baseline: Counters?
    private var owners: [OwnerEvents] = []
    private var cameraStopProtectedReads: [[String: Any]] = []
    private var viewCount = 0
    private var intakes: [[String: Any]] = []
    // Worker-side observations never dispatch to main or hold this lock across
    // a native call. Snapshots only copy these three non-secret counters.
    private let nativeActionLock = NSLock()
    private var approveCalls = 0
    private var finishCalls = 0
    private var generatedResponses = 0

    func recordNativeAction(approval: Bool) {
      nativeActionLock.lock()
      defer { nativeActionLock.unlock() }
      if approval { approveCalls += 1 } else { finishCalls += 1 }
    }

    func recordNativeResponse(present: Bool) {
      nativeActionLock.lock()
      defer { nativeActionLock.unlock() }
      if present { generatedResponses += 1 }
    }

    private func nativeActionSnapshot() -> [String: Int] {
      nativeActionLock.lock()
      defer { nativeActionLock.unlock() }
      return ["approveCalls": approveCalls, "finishCalls": finishCalls,
              "generatedResponses": generatedResponses]
    }

    init?() {
      let arguments = ProcessInfo.processInfo.arguments
      let positions = arguments.indices.filter { arguments[$0] == Self.argument }
      guard !positions.isEmpty else { return nil }
      precondition(positions.count == 1)

      let manifestData = Self.readResource(
        name: "manifest", subdirectory: "vault-app-e2e/source-parts", maximum: 4 * 1024)
      precondition(manifestData.count == 2_086
        && Self.digest(manifestData) == "f84a71b82dcf7e15c494c26e06137027c1191c94defaa9a5301569d30ed8cd6c")
      manifest = try! JSONSerialization.jsonObject(with: manifestData) as! [String: Any]
      precondition(Set(manifest.keys) == Set([
        "accountCommitment", "cases", "memberCount", "notEstablished", "referenceWallet",
        "requestBytes", "requestSha256", "requiredSignatures", "reviewOracleSha256",
        "sameCanonicalRequestForEveryCarrier", "schema", "scope", "sourceBuilder",
        "sourceAccountExportSha256", "sourcePartLimit", "syntheticOnly", "urTypes",
      ]))
      precondition(manifest["schema"] as? String == "seal.source-part-boundary-fixtures.v2"
        && manifest["syntheticOnly"] as? Bool == true
        && manifest["sourcePartLimit"] as? Int == 256
        && manifest["requestBytes"] as? Int == 66_025
        && manifest["requestSha256"] as? String == "3d6fa7bb526c0d76a5315378ad6a19dad006836c47b9a4d2ca2dcbd89a689263"
        && manifest["memberCount"] as? Int == 39
        && manifest["requiredSignatures"] as? Int == 94
        && manifest["sameCanonicalRequestForEveryCarrier"] as? Bool == true
        && manifest["sourceBuilder"] as? String == "public-testnet-account-export-orchard-transparent-signing-round-v1"
        && manifest["referenceWallet"] as? String == "testnet-bip39-zero256-empty-passphrase-account-0"
        && manifest["sourceAccountExportSha256"] as? String == "847dab6b54bf145b236b10b435095878c09ed14508ab2af977909bb7368f8abf"
        && manifest["accountCommitment"] as? String == "f0e139367488a3f0bf8c5ba753634da6abfa01d028ae565834aada07c84510af"
        && manifest["reviewOracleSha256"] as? String == "662738cefd4689f7c52424e5b3d1cb1239fe12075cecb7cd859984d5e9b79d2d")
      let caseRecords = manifest["cases"] as! [[String: Any]]
      precondition(caseRecords.count == Self.specs.count)

      var loaded: [[String]] = []
      for (record, spec) in zip(caseRecords, Self.specs) {
        precondition(Set(record.keys) == Set([
          "appAdmission", "case", "firstFrameRejects", "fragmentDataBytes", "frames",
          "framesSha256", "primarySourceParts",
        ]))
        precondition(record["appAdmission"] as? String == spec.admission
          && record["case"] as? String == spec.name
          && record["firstFrameRejects"] as? Bool == spec.firstFrameRejects
          && record["fragmentDataBytes"] as? Int == spec.fragmentBytes
          && record["frames"] as? String == "\(spec.name)/frames.json"
          && record["framesSha256"] as? String == spec.framesSha256
          && record["primarySourceParts"] as? Int == spec.count)
        let data = Self.readResource(
          name: "frames", subdirectory: "vault-app-e2e/source-parts/\(spec.name)", maximum: 256 * 1024)
        precondition(data.count == spec.framesBytes && Self.digest(data) == spec.framesSha256)
        let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        precondition(Set(object.keys) == Set([
          "fragmentDataBytes", "frames", "primarySourceParts", "schema", "syntheticOnly", "urType",
        ]))
        let frames = object["frames"] as! [String]
        precondition(object["schema"] as? String == "seal.source-part-carrier.v1"
          && object["syntheticOnly"] as? Bool == true
          && object["fragmentDataBytes"] as? Int == spec.fragmentBytes
          && object["primarySourceParts"] as? Int == spec.count
          && frames.count == spec.count
          && object["urType"] as? String == (manifest["urTypes"] as? [String: String])?["roundRequest"]
          && frames.allSatisfy { frame in
            IOSQrFrameValidator.isValidFragment(frame) && frame.canBeConverted(to: .ascii)
              && Array(frame.utf8).withUnsafeBufferPointer {
                vault_ur_message_type($0.baseAddress, $0.count) == 4
              }
          })
        loaded.append(frames)
      }
      carriers = loaded

      let reviewData = Self.readResource(
        name: "expected-review-oracle", subdirectory: "vault-app-e2e/source-parts", maximum: 64 * 1024)
      precondition(reviewData.count == 33_455
        && Self.digest(reviewData) == manifest["reviewOracleSha256"] as? String)
      expectedReview = try! JSONSerialization.jsonObject(with: reviewData) as! [String: Any]
      precondition(expectedReview["schema"] as? String == "seal.signing-round-review-oracle.v1"
        && expectedReview["profile"] as? String == "signing_request"
        && expectedReview["purpose"] as? String == "payment"
        && (expectedReview["members"] as? [[String: Any]])?.count == 39
        && expectedReview["reviewBinding"] as? String == "c9bb4215d1a892b620a3dc8019df7cd2a067bc6eb3fcf8686bf25bb036c54c18")
    }

    func reset() {
      baseline = nil
      owners = []
      cameraStopProtectedReads = []
      viewCount = 0
      intakes = []
    }

    var expectedExitReads: Int { 0 }

    var neutralLimitRejected: Bool {
      (intakes.last?["nativeAdoption"] as? [String: Any])?["status"] as? Int == 13
    }

    func beginUnified(admission: IOSCameraAdmission) -> [String] {
      precondition(Thread.isMainThread && admission.purpose == .unified)
      precondition(viewCount < Self.specs.count && (owners.last?.terminal ?? true))
      if viewCount > 0 {
        precondition(IOSUnifiedScanE2E.records.last?["rootReleased"] as? Bool == true
          && intakes.last?["homeObserved"] as? Bool == true)
      }
      if baseline == nil { baseline = counters() }
      let index = viewCount
      viewCount += 1
      owners.append(OwnerEvents(caseName: Self.specs[index].name, handle: nil))
      intakes.append([
        "case": Self.specs[index].name, "neutralHandle": admission.handle,
        "neutralResponses": [[String: Any]](), "nativeAdoption": NSNull(),
        "candidateEvent": NSNull(), "errorEvent": NSNull(), "homeObserved": false,
        "selectedCaptureIndex": NSNull(), "protectedReadsAtStart": IOSAppE2E.keychain.reads,
        "authenticationEventsAtStart": IOSAppE2E.authenticationEvents.count,
        "nativeActionsAtStart": nativeActionSnapshot(),
      ])
      return carriers[index]
    }

    func recordNeutralCompletion(_ data: Data) {
      precondition(Thread.isMainThread && !intakes.isEmpty)
      let value = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      let index = intakes.count - 1
      var replies = intakes[index]["neutralResponses"] as! [[String: Any]]
      precondition(replies.isEmpty && Set(value.keys) == Set(["ok", "handle", "status"])
        && value["ok"] as? Bool == true && value["status"] as? String == "unifiedCandidate"
        && value["handle"] as? String == intakes[index]["neutralHandle"] as? String)
      replies.append(value)
      intakes[index]["neutralResponses"] = replies
    }

    func recordNativeAdoption(token: VaultNativeToken, result: VaultRoundScanResult?) {
      precondition(Thread.isMainThread && !intakes.isEmpty)
      let index = intakes.count - 1
      let neutral = withUnsafeBytes(of: token) {
        $0.map { String(format: "%02x", $0) }.joined()
      }
      precondition(neutral == intakes[index]["neutralHandle"] as? String
        && intakes[index]["nativeAdoption"] is NSNull)
      guard let result else { preconditionFailure("Missing source-part native adoption result") }
      let hasScan = withUnsafeBytes(of: result.scan) { $0.contains { $0 != 0 } }
      intakes[index]["nativeAdoption"] = [
        "status": Int(result.status), "frameState": Int(result.frame_state),
        "scanPresent": hasScan, "uniqueFragments": Int(result.unique_fragments),
        "expectedFragments": Int(result.expected_fragments),
        "protectedReads": IOSAppE2E.keychain.reads,
        "authenticationEvents": IOSAppE2E.authenticationEvents.count,
      ]
      precondition(IOSAppE2E.keychain.reads == intakes[index]["protectedReadsAtStart"] as? Int
        && IOSAppE2E.authenticationEvents.count == intakes[index]["authenticationEventsAtStart"] as? Int)
      if index == 1 {
        precondition(result.status == 13 && !hasScan)
      }
      else {
        precondition(result.status == 4 && result.frame_state == 1 && hasScan
          && result.unique_fragments == 1 && Int(result.expected_fragments) == Self.specs[index].count)
      }
      precondition((intakes[index]["neutralResponses"] as? [[String: Any]])?.count == 1
        && IOSUnifiedScanE2E.records.last?["sourceFenced"] as? Bool == true)
      IOSUnifiedScanE2E.sourcePartNativeAdoptionObserved(rejected: index == 1)
    }

    func recordUnifiedEvent(_ event: [String: Any]) {
      precondition(Thread.isMainThread && !intakes.isEmpty)
      let index = intakes.count - 1
      precondition(Set(event.keys) == Set(["version", "id", "handle", "generation", "phase", "result"])
        && event["version"] as? Int == 1
        && event["handle"] as? String == intakes[index]["neutralHandle"] as? String
        && Self.isDigest(event["id"] as? String ?? "")
        && (event["generation"] as? Int64 ?? 0) > 0)
      let id = event["id"] as! String
      if let current = owners[index].id { precondition(current == id) }
      else { owners[index].id = id }
      switch event["phase"] as? String {
      case "candidate":
        precondition(intakes[index]["candidateEvent"] is NSNull)
        precondition((event["result"] as? [String: Any]).map {
          $0.isEmpty
        } == true)
        intakes[index]["candidateEvent"] = event
      case "error":
        precondition(index == 1 && neutralLimitRejected && owners[index].handle == nil
          && intakes[index]["errorEvent"] is NSNull
          && (event["result"] as? [String: String]) == ["code": "resource_limit"])
        intakes[index]["errorEvent"] = event
        owners[index].error = ["code": "resource_limit"]
        owners[index].phases["unifiedError"] = 1
        owners[index].count = 1
        owners[index].terminal = true
      default: preconditionFailure("Unexpected source-part unified event")
      }
      IOSAppE2E.writeEvidence()
    }

    func recordHidden(_ reply: [String: Any]) {
      precondition(Thread.isMainThread && !intakes.isEmpty)
      let index = intakes.count - 1
      let session = reply["session"] as! [String: Any]
      let progress = reply["progress"] as! [String: Any]
      precondition(index != 1 && owners[index].handle == nil
        && reply["selection"] as? String == "request" && reply["requestState"] as? String == "scanning"
        && reply["handle"] as? String == intakes[index]["neutralHandle"] as? String
        && session["id"] as? String == owners[index].id
        && Self.isDigest(session["handle"] as? String ?? "")
        && progress["uniqueFragments"] as? UInt32 == 1
        && progress["expectedFragments"] as? UInt32 == UInt32(Self.specs[index].count))
      owners[index].handle = session["handle"] as? String
      intakes[index]["adoptionReply"] = reply
      IOSAppE2E.writeEvidence()
    }

    func bindSelected(admission: IOSCameraAdmission) -> Int {
      precondition(Thread.isMainThread && admission.purpose == .requestReview)
      let index = intakes.count - 1
      precondition(index != 1 && owners[index].handle == admission.handle
        && intakes[index]["selectedCaptureIndex"] is NSNull)
      let capture = IOSAppE2E.begin(admission.handle)
      intakes[index]["selectedCaptureIndex"] = capture
      return capture
    }

    func recordHomeExit() {
      precondition(Thread.isMainThread && owners.last?.terminal == true
        && IOSUnifiedScanE2E.records.last?["rootReleased"] as? Bool == true)
      let index = intakes.count - 1
      precondition(intakes[index]["homeObserved"] as? Bool == false
        && IOSAppE2E.keychain.reads == intakes[index]["protectedReadsAtStart"] as? Int
        && IOSAppE2E.authenticationEvents.count == intakes[index]["authenticationEventsAtStart"] as? Int)
      let actions = nativeActionSnapshot()
      precondition(actions.values.allSatisfy { $0 == 0 })
      intakes[index]["nativeActionsAtHome"] = actions
      intakes[index]["homeObserved"] = true
      intakes[index]["protectedReadsAtHome"] = IOSAppE2E.keychain.reads
      intakes[index]["authenticationEventsAtHome"] = IOSAppE2E.authenticationEvents.count
    }

    func recordEvent(_ event: [String: Any]) {
      precondition(Thread.isMainThread && !owners.isEmpty)
      guard Set(event.keys) == Set(["version", "kind", "id", "phase", "result"]),
            event["version"] as? Int == 1, event["kind"] as? String == "sharedSpend",
            let id = event["id"] as? String, Self.isDigest(id),
            let phase = event["phase"] as? String, let result = event["result"] as? [String: Any] else {
        preconditionFailure("Invalid source-part shared-spend event")
      }
      let index = owners.count - 1
      precondition(!owners[index].terminal)
      if let current = owners[index].id { precondition(current == id) } else { owners[index].id = id }
      owners[index].count += 1
      owners[index].phases[phase, default: 0] += 1
      switch phase {
      case "scanProgress":
        precondition(Set(result.keys) == Set(["uniqueFragments", "expectedFragments"]))
        if owners[index].firstProgress == nil { owners[index].firstProgress = result }
        owners[index].lastProgress = result
      case "scanReady":
        precondition(owners[index].scanReady == nil
          && Set(result.keys) == Set(["handle"]))
        owners[index].scanReady = result
      case "error":
        precondition(owners[index].caseName == "over-source-limit"
          && owners[index].error == nil && Set(result.keys) == Set(["code"])
          && result["code"] as? String == "resource_limit")
        owners[index].error = result
        owners[index].terminal = true
      default: preconditionFailure("Unexpected source-part shared-spend phase")
      }
    }

    func recordReview(_ response: [String: Any]) {
      precondition(Thread.isMainThread && !owners.isEmpty)
      precondition(Set(response.keys) == Set([
        "version", "outcome", "id", "ownerId", "phase", "reviewId", "binding", "review",
      ]))
      let index = owners.count - 1
      let id = response["id"] as? String
      let binding = response["binding"] as? String
      let review = response["review"] as? [String: Any]
      precondition(!owners[index].terminal && owners[index].review == nil
        && response["version"] as? Int == 1 && response["outcome"] as? String == "reviewed"
        && response["phase"] as? String == "reviewing" && id == owners[index].id
        && response["ownerId"] as? String == id && Self.isDigest(response["reviewId"] as? String ?? "")
        && Self.isDigest(binding ?? "") && review?["review_binding"] as? String == binding)
      let projected = Self.projectReview(review!)
      precondition(Self.canonicalJSON(projected) == Self.canonicalJSON(expectedReview))
      let content = review!["content"] as! [String: Any]
      owners[index].count += 1
      owners[index].phases["review", default: 0] += 1
      owners[index].review = [
        "matchedOracle": true,
        "operationId": review!["operation_id"]!,
        "reviewBinding": binding!,
        "memberCount": (content["members"] as! [[String: Any]]).count,
      ]
    }

    func recordTermination(_ response: [String: Any]) {
      precondition(Thread.isMainThread && !owners.isEmpty)
      let index = owners.count - 1
      precondition(index != 1 && !owners[index].terminal && owners[index].review != nil
        && Self.isDigest(owners[index].handle ?? "") && owners[index].terminalReply == nil
        && Set(response.keys) == Set(["version", "id", "status"])
        && response["version"] as? Int == 1 && response["id"] as? String == owners[index].id
        && response["status"] as? String == "closed")
      owners[index].count += 1
      owners[index].phases["closedReply", default: 0] += 1
      owners[index].terminalReply = response
      owners[index].terminal = true
    }

    func recordRootAcknowledgement(_ response: [String: Any]) {
      precondition(Thread.isMainThread && !owners.isEmpty)
      let index = owners.count - 1
      precondition(response["version"] as? Int == 1 && response["id"] as? String == owners[index].id
        && intakes[index]["rootReleaseReply"] == nil)
      if index == 1 {
        let candidate = intakes[index]["candidateEvent"] as! [String: Any]
        precondition(Set(response.keys) == Set(["version", "id", "handle", "generation", "status"])
          && response["handle"] as? String == intakes[index]["neutralHandle"] as? String
          && response["generation"] as? Int64 == candidate["generation"] as? Int64
          && response["status"] as? String == "closed" && owners[index].handle == nil)
      } else {
        precondition(Set(response.keys) == Set(["version", "id", "handle", "selection", "status"])
          && response["handle"] as? String == owners[index].handle
          && response["selection"] as? String == "request" && response["status"] as? String == "hidden")
      }
      intakes[index]["rootReleaseReply"] = response
    }

    func recordCameraStop(handle: String, confirmed: Bool) {
      precondition(Thread.isMainThread && confirmed && cameraStopProtectedReads.count < 2)
      cameraStopProtectedReads.append([
        "handle": handle, "protectedReads": IOSAppE2E.keychain.reads,
      ])
    }

    func evidenceObject() -> [String: Any]? {
      guard let baseline else { return nil }
      let current = counters()
      return [
        "schema": "vault.ios-source-part-boundary.v3",
        "captureBoundary": "native-unified-adoption-and-completion",
        "fixture": manifest,
        "reviewOracleSha256": manifest["reviewOracleSha256"]!,
        "baseline": Self.counterObject(baseline),
        "totals": Self.counterObject(current).merging(["nativeCreations": IOSAppE2E.keychain.creations]) { a, _ in a },
        "deltas": [
          "protectedReads": current.protectedReads - baseline.protectedReads,
          "authenticationEvents": current.authenticationEvents - baseline.authenticationEvents,
          "cameraStops": current.cameraStops - baseline.cameraStops,
          "renderEvents": current.renderEvents - baseline.renderEvents,
          "runtimeEvents": current.runtimeEvents - baseline.runtimeEvents,
          "approveCalls": current.approveCalls - baseline.approveCalls,
          "finishCalls": current.finishCalls - baseline.finishCalls,
          "generatedResponses": current.generatedResponses - baseline.generatedResponses,
        ],
        "captures": IOSAppE2E.captures,
        "intakes": intakes,
        "unifiedHandoffs": IOSUnifiedScanE2E.records,
        "homeExits": IOSUnifiedScanE2E.exits,
        "owners": owners.map { $0.object() },
        "cameraStopProtectedReads": cameraStopProtectedReads,
        "sharedSpendCameraStops": Array(IOSAppE2E.sharedSpendCameraStops.dropFirst(baseline.cameraStops)),
        "sharedSpendRenderEvents": Array(IOSAppE2E.sharedSpendRenderEvents.dropFirst(baseline.renderEvents)),
        "authenticationEvents": Array(IOSAppE2E.authenticationEvents.dropFirst(baseline.authenticationEvents)),
        "cameraAuthorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
      ]
    }

    private func counters() -> Counters {
      let actions = nativeActionSnapshot()
      return Counters(
        protectedReads: IOSAppE2E.keychain.reads,
        authenticationEvents: IOSAppE2E.authenticationEvents.count,
        cameraStops: IOSAppE2E.sharedSpendCameraStops.count,
        renderEvents: IOSAppE2E.sharedSpendRenderEvents.count,
        runtimeEvents: owners.reduce(0) { $0 + $1.count },
        approveCalls: actions["approveCalls"]!, finishCalls: actions["finishCalls"]!,
        generatedResponses: actions["generatedResponses"]!)
    }

    private static func counterObject(_ value: Counters) -> [String: Int] {
      [
        "protectedReads": value.protectedReads, "authenticationEvents": value.authenticationEvents,
        "cameraStops": value.cameraStops, "renderEvents": value.renderEvents,
        "runtimeEvents": value.runtimeEvents,
        "approveCalls": value.approveCalls, "finishCalls": value.finishCalls,
        "generatedResponses": value.generatedResponses,
      ]
    }



    private static func readResource(name: String, subdirectory: String, maximum: Int) -> Data {
      let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: subdirectory)!
      var info = stat()
      precondition(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        && info.st_nlink == 1 && info.st_size > 0 && info.st_size <= maximum)
      let data = try! Data(contentsOf: url, options: [.mappedIfSafe])
      precondition(data.count == Int(info.st_size) && data.count <= maximum)
      return data
    }

    private static func digest(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isDigest(_ value: String) -> Bool {
      value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    private static func projectReview(_ review: [String: Any]) -> [String: Any] {
      // This Testnet oracle uses the wire ID only at the root. Members keep their labels.
      precondition(review["network"] as? String == IOSVaultNetwork.testnet.label)
      let geometry = review["projected_response_geometry"] as! [String: Any]
      let content = review["content"] as! [String: Any]
      let pools = (content["pools"] as! [[String: Any]]).map { pool in [
        "pool": pool["pool"]!, "inputZat": pool["input_zat"]!,
        "ownedOutputZat": pool["owned_output_zat"]!,
        "externalOutputZat": pool["external_output_zat"]!, "netZat": pool["net_zat"]!,
      ] }
      let intermediates = (content["verified_intermediates"] as! [[String: Any]]).map { value in [
        "parentOrdinal": value["parent_ordinal"]!, "pool": value["pool"]!,
        "actionIndex": value["action_index"]!, "valueZat": value["value_zat"]!,
      ] }
      let members = (content["members"] as! [[String: Any]]).map { member -> [String: Any] in
        let value = member["review"] as! [String: Any]
        let signatures = (value["required_signatures"] as! [[String: Any]]).map { signature in [
          "pool": signature["pool"]!, "actionIndex": signature["action_index"]!,
        ] }
        return [
          "ordinal": member["ordinal"]!, "requestId": value["request_id"]!,
          "requestDigest": value["request_digest"]!, "reviewHash": value["review_hash"]!,
          "network": value["network"]!, "accountCommitment": value["account_commitment"]!,
          "effectHash": value["effect_hash"]!, "shieldedSighash": value["shielded_sighash"]!,
          "requiredSignatures": signatures,
        ]
      }
      return [
        "schema": "seal.signing-round-review-oracle.v1", "profile": review["profile"]!,
        "purpose": review["purpose"]!, "operationId": review["operation_id"]!,
        "requestDigest": review["request_digest"]!, "network": IOSVaultNetwork.testnet.rawValue,
        "accountCommitment": review["account_commitment"]!, "memberCount": review["member_count"]!,
        "reviewBinding": review["review_binding"]!,
        "projectedResponse": [
          "canonicalBytes": geometry["canonical_bytes"]!, "fragmentCount": geometry["fragment_count"]!,
        ],
        "feeZat": content["fee_zat"]!, "totalLeavingZat": content["total_leaving_zat"]!,
        "pools": pools, "verifiedIntermediates": intermediates, "members": members,
      ]
    }

    private static func canonicalJSON(_ value: Any?) -> Data? {
      guard let value, JSONSerialization.isValidJSONObject(value) else { return nil }
      return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
  }

  fileprivate struct IntakeBudgetViewInput {
    let frames: [String]
  }

  private final class IntakeBudgetContext {
    private struct FixtureCase {
      let id: String
      let expectedError: String
      let acceptedAttempts: Int
      let deliveredAttempts: Int
      let acceptedCumulativeBytes: Int
      let rejectedFrameBytes: Int
      let uniqueBeforeRejection: Int
      let framesSha256: String
      let frames: [String]
      let schedule: [Int]
    }

    private struct Counters {
      let protectedReads: Int
      let authenticationEvents: Int
      let cameraStops: Int
      let renderEvents: Int
      let runtimeEvents: Int
    }

    private struct OwnerEvents {
      let caseName: String
      let phase: String
      let handle: String
      var id: String?
      var eventCount = 0
      var phaseCounts: [String: Int] = [:]
      var firstProgress: [String: Any]?
      var lastProgress: [String: Any]?
      var scanReady: [String: Any]?
      var review: [String: Any]?
      var error: [String: Any]?
      var revoked: [String: Any]?
      var nativeCompletions = 0
      var cameraEmissions = 0
      var firstResponse: [String: Any]?
      var lastResponse: [String: Any]?
      var terminalResponse: [String: Any]?
      var terminal = false

      func object() -> [String: Any] {
        [
          "case": caseName, "phase": phase, "handle": handle, "id": id ?? NSNull(),
          "eventCount": eventCount, "phaseCounts": phaseCounts,
          "firstProgress": firstProgress ?? NSNull(), "lastProgress": lastProgress ?? NSNull(),
          "scanReady": scanReady ?? NSNull(), "review": review ?? NSNull(),
          "error": error ?? NSNull(), "revoked": revoked ?? NSNull(),
          "nativeCompletions": nativeCompletions, "cameraEmissions": cameraEmissions,
          "firstResponse": firstResponse ?? NSNull(), "lastResponse": lastResponse ?? NSNull(),
          "terminalResponse": terminalResponse ?? NSNull(), "terminal": terminal,
        ]
      }
    }

    private static let argument = "--vault-ios-intake-budget-e2e"
    private static let caseIds = [
      "ingest-attempt-limit", "cumulative-byte-limit", "unique-fragment-limit", "decoded-ascii-limit",
    ]
    private let manifest: [String: Any]
    private let expectedReview: [String: Any]
    private let cases: [FixtureCase]
    private let recoveryFrames: [String]
    private var baseline: Counters?
    private var owners: [OwnerEvents] = []
    private var cameraStopProtectedReads: [[String: Any]] = []
    private var viewCount = 0

    init?() {
      let positions = ProcessInfo.processInfo.arguments.indices.filter {
        ProcessInfo.processInfo.arguments[$0] == Self.argument
      }
      guard !positions.isEmpty else { return nil }
      precondition(positions.count == 1)

      let manifestData = Self.readResource(
        name: "manifest", subdirectory: "vault-app-e2e/intake-budgets", maximum: 8 * 1024)
      precondition(manifestData.count == 3_597
        && Self.digest(manifestData) == "66c14b6aab640e09048582ef9761f4f13453e0bf66726ac8a4b2fd36ed470864")
      manifest = try! JSONSerialization.jsonObject(with: manifestData) as! [String: Any]
      precondition(Set(manifest.keys) == Set([
        "canonicalRequestRoundTrip", "expectedReviewSha256", "failureCases", "limits",
        "notEstablished", "recovery", "requestBytes", "requestSha256", "requiredSignatures",
        "sameCanonicalRequestForEveryUrCarrier", "schema", "scope", "sourceCase",
        "sourceIndexSha256", "syntheticOnly",
        "upstreamUrPayloadMatchesProducerRequest", "urBytesPayloadSha256",
      ]))
      precondition(manifest["schema"] as? String == "seal.intake-budget-fixtures.v1"
        && manifest["syntheticOnly"] as? Bool == true
        && manifest["sourceCase"] as? String == "test-immediate-17"
        && manifest["sourceIndexSha256"] as? String == "cb6890fb5b94ca468583a31304a1ae645657401d2b0b6ebf437f812c7c09d166"
        && manifest["requestBytes"] as? Int == 20_826
        && manifest["requestSha256"] as? String == "5a341a0ef36812d2a0d330bf28b2560de067fbfed34fdc2aee956d82d903f0ee"
        && manifest["requiredSignatures"] as? Int == 17
        && manifest["canonicalRequestRoundTrip"] as? Bool == true
        && manifest["upstreamUrPayloadMatchesProducerRequest"] as? Bool == true
        && manifest["sameCanonicalRequestForEveryUrCarrier"] as? Bool == true)
      let limits = manifest["limits"] as! [String: Any]
      precondition(limits as NSDictionary == [
        "decodedAsciiBytes": 4096, "uniqueFragments": 512,
        "ingestAttempts": 1024, "cumulativeUrBytes": 1_572_864,
      ] as NSDictionary)

      let reviewData = Self.readResource(
        name: "expected-review", subdirectory: "vault-app-e2e/intake-budgets", maximum: 16 * 1024)
      precondition(reviewData.count == 8_393
        && Self.digest(reviewData) == "4dc5af47074c40de2382a38bcd794d1505b7d5bbb219a114dd1d9494084e91fa"
        && Self.digest(reviewData) == manifest["expectedReviewSha256"] as? String)
      expectedReview = try! JSONSerialization.jsonObject(with: reviewData) as! [String: Any]
      precondition(expectedReview["network"] as? String == "testnet"
        && expectedReview["schema_version"] as? Int == 1
        && (expectedReview["required_signatures"] as? [[String: Any]])?.count == 17
        && expectedReview["review_hash"] as? String
          == "1f3ef94e5f9830a70040232dc2b323eff97b4824fcf269d34aa722ed0c9efda8")

      let recovery = manifest["recovery"] as! [String: Any]
      precondition(Set(recovery.keys) == Set([
        "exactProducerRequest", "fragmentDataBytes", "frames", "framesSha256", "freshReassembler",
        "id", "producerDerived", "qrMRenderable", "sourceParts",
      ]) && recovery["id"] as? String == "recovery-request"
        && recovery["frames"] as? String == "recovery-request/frames.json"
        && recovery["freshReassembler"] as? Bool == true
        && recovery["sourceParts"] as? Int == 105
        && recovery["fragmentDataBytes"] as? Int == 200
        && recovery["producerDerived"] as? Bool == true
        && recovery["qrMRenderable"] as? Bool == true
        && recovery["exactProducerRequest"] as? Bool == true)
      let loadedRecovery = Self.loadCarrier(
        id: "recovery-request", expectedDigest: recovery["framesSha256"] as! String,
        maximum: 64 * 1024)
      precondition(loadedRecovery.frames.count == 105
        && loadedRecovery.schedule == Array(0..<105))
      recoveryFrames = loadedRecovery.schedule.map { loadedRecovery.frames[$0] }

      let records = manifest["failureCases"] as! [[String: Any]]
      precondition(records.count == Self.caseIds.count)
      var loadedCases: [FixtureCase] = []
      for (record, expectedId) in zip(records, Self.caseIds) {
        precondition(Set(record.keys) == Set([
          "acceptedAttempts", "acceptedCumulativeBytes", "deliveredAttempts", "expectedError",
          "fragmentDataBytes", "frames", "framesSha256", "id", "producerDerived",
          "qrMRenderable", "rejectedFrameBytes", "sourceParts", "uniqueBeforeRejection",
        ]) && record["id"] as? String == expectedId
          && record["frames"] as? String == "\(expectedId)/frames.json")
        let carrier = Self.loadCarrier(
          id: expectedId, expectedDigest: record["framesSha256"] as! String,
          maximum: expectedId == "decoded-ascii-limit" ? 8 * 1024 : 512 * 1024)
        let delivered = record["deliveredAttempts"] as! Int
        precondition(carrier.schedule.count == delivered
          && carrier.schedule.allSatisfy { carrier.frames.indices.contains($0) })
        loadedCases.append(FixtureCase(
          id: expectedId,
          expectedError: record["expectedError"] as! String,
          acceptedAttempts: record["acceptedAttempts"] as! Int,
          deliveredAttempts: delivered,
          acceptedCumulativeBytes: record["acceptedCumulativeBytes"] as! Int,
          rejectedFrameBytes: record["rejectedFrameBytes"] as! Int,
          uniqueBeforeRejection: record["uniqueBeforeRejection"] as! Int,
          framesSha256: record["framesSha256"] as! String,
          frames: carrier.frames,
          schedule: carrier.schedule))
      }
      precondition(loadedCases[0].expectedError == "IngestAttemptLimit"
        && loadedCases[0].acceptedAttempts == 1024 && loadedCases[0].deliveredAttempts == 1025
        && loadedCases[0].acceptedCumulativeBytes == 471_040
        && loadedCases[0].rejectedFrameBytes == 460
        && loadedCases[0].framesSha256 == "d88a9ed214a0ec13d99028fd137ec3c14b0c7ace59ae9de4ec3310fe394bc1df"
        && loadedCases[1].expectedError == "CumulativeByteLimit"
        && loadedCases[1].acceptedAttempts == 769 && loadedCases[1].deliveredAttempts == 770
        && loadedCases[1].acceptedCumulativeBytes == 1_572_605
        && loadedCases[1].rejectedFrameBytes == 2_045
        && loadedCases[1].framesSha256 == "a2a61c8162da1b47b634b11437432549d89df06a2ea5e916d39145520359dfda"
        && loadedCases[2].expectedError == "UniqueFragmentLimit"
        && loadedCases[2].acceptedAttempts == 512 && loadedCases[2].deliveredAttempts == 513
        && loadedCases[2].uniqueBeforeRejection == 512
        && loadedCases[2].acceptedCumulativeBytes == 238_000
        && loadedCases[2].rejectedFrameBytes == 466
        && loadedCases[2].framesSha256 == "408b20326520a9e221c92c52692ec0121a5029ac5c0bfcb4eb2d1f6c9bbcb216"
        && loadedCases[3].expectedError == "UrFragmentTooLarge(4097)"
        && loadedCases[3].acceptedAttempts == 0 && loadedCases[3].deliveredAttempts == 1
        && loadedCases[3].acceptedCumulativeBytes == 0
        && loadedCases[3].rejectedFrameBytes == 4097
        && loadedCases[3].framesSha256 == "a4b04816808b0e23ab6c0dd0baa1edca0a2488ce5d2d368112db1a84d02decee")
      cases = loadedCases
    }

    func reset() {
      baseline = nil
      owners = []
      cameraStopProtectedReads = []
      viewCount = 0
    }

    func configure(admission: IOSCameraAdmission) -> IntakeBudgetViewInput {
      precondition(Thread.isMainThread && admission.purpose == .requestReview)
      precondition(viewCount < Self.caseIds.count * 2 && (owners.last?.terminal ?? true))
      if baseline == nil { baseline = counters() }
      let index = viewCount
      let fixture = cases[index / 2]
      let phase = index.isMultiple(of: 2) ? "failure" : "recovery"
      viewCount += 1
      owners.append(OwnerEvents(caseName: fixture.id, phase: phase, handle: admission.handle))
      IOSAppE2E.writeEvidence()
      let frames = phase == "failure"
        ? fixture.schedule.map { fixture.frames[$0] }
        : recoveryFrames
      return IntakeBudgetViewInput(frames: frames)
    }

    func begin(handle: String) -> Int {
      precondition(Thread.isMainThread && owners.last?.handle == handle)
      return owners.count - 1
    }

    func recordNativeResponse(_ response: [String: Any], captureIndex: Int) {
      precondition(Thread.isMainThread && owners.indices.contains(captureIndex))
      var owner = owners[captureIndex]
      precondition(owner.handle == owners.last?.handle)
      owner.nativeCompletions += 1
      if owner.firstResponse == nil { owner.firstResponse = response }
      owner.lastResponse = response
      if response["ok"] as? Bool == false { owner.terminalResponse = response }
      owners[captureIndex] = owner
    }

    func recordCameraEmission(_ response: [String: Any], captureIndex: Int) {
      precondition(Thread.isMainThread && owners.indices.contains(captureIndex))
      var owner = owners[captureIndex]
      owner.cameraEmissions += 1
      if owner.firstResponse == nil { owner.firstResponse = response }
      owner.lastResponse = response
      if response["ok"] as? Bool == false { owner.terminalResponse = response }
      owners[captureIndex] = owner
      IOSAppE2E.writeEvidence()
    }

    func recordEvent(_ event: [String: Any]) {
      precondition(Thread.isMainThread && !owners.isEmpty)
      guard Set(event.keys) == Set(["version", "kind", "id", "phase", "result"]),
            event["version"] as? Int == 1, event["kind"] as? String == "sharedSpend",
            let id = event["id"] as? String, Self.isDigest(id),
            let phase = event["phase"] as? String,
            let result = event["result"] as? [String: Any] else {
        preconditionFailure("Invalid intake-budget shared-spend event")
      }
      let index = owners.count - 1
      precondition(!owners[index].terminal)
      if let current = owners[index].id { precondition(current == id) } else { owners[index].id = id }
      owners[index].eventCount += 1
      owners[index].phaseCounts[phase, default: 0] += 1
      switch phase {
      case "scanProgress":
        precondition(Set(result.keys) == Set(["uniqueFragments", "expectedFragments"]))
        if owners[index].firstProgress == nil { owners[index].firstProgress = result }
        owners[index].lastProgress = result
      case "scanReady":
        precondition(owners[index].phase == "recovery" && owners[index].scanReady == nil)
        owners[index].scanReady = result
      case "review":
        precondition(owners[index].phase == "recovery" && owners[index].review == nil
          && Self.canonicalJSON(result["review"]) == Self.canonicalJSON(expectedReview))
        owners[index].review = result
      case "error":
        precondition(owners[index].phase == "failure" && owners[index].error == nil
          && result as NSDictionary == ["code": "resource_limit"] as NSDictionary)
        owners[index].error = result
        owners[index].terminal = true
      case "revoked":
        precondition(owners[index].phase == "recovery" && owners[index].revoked == nil)
        owners[index].revoked = result
        owners[index].terminal = true
      default: preconditionFailure("Unexpected intake-budget shared-spend phase")
      }
    }

    func recordCameraStop(handle: String, confirmed: Bool) {
      precondition(Thread.isMainThread && confirmed && cameraStopProtectedReads.count < 8)
      cameraStopProtectedReads.append(["handle": handle, "protectedReads": IOSAppE2E.keychain.reads])
    }

    func evidenceObject() -> [String: Any]? {
      guard let baseline else { return nil }
      let current = counters()
      return [
        "schema": "vault.ios-intake-budgets.v1",
        "captureBoundary": "bounded-native-completion-aggregates",
        "fixture": manifest,
        "expectedReviewSha256": manifest["expectedReviewSha256"]!,
        "baseline": Self.counterObject(baseline),
        "totals": Self.counterObject(current).merging(["nativeCreations": IOSAppE2E.keychain.creations]) { a, _ in a },
        "deltas": [
          "protectedReads": current.protectedReads - baseline.protectedReads,
          "authenticationEvents": current.authenticationEvents - baseline.authenticationEvents,
          "cameraStops": current.cameraStops - baseline.cameraStops,
          "renderEvents": current.renderEvents - baseline.renderEvents,
          "runtimeEvents": current.runtimeEvents - baseline.runtimeEvents,
        ],
        "owners": owners.map { $0.object() },
        "cameraStopProtectedReads": cameraStopProtectedReads,
        "sharedSpendCameraStops": Array(IOSAppE2E.sharedSpendCameraStops.dropFirst(baseline.cameraStops)),
        "sharedSpendRenderEvents": Array(IOSAppE2E.sharedSpendRenderEvents.dropFirst(baseline.renderEvents)),
        "authenticationEvents": Array(IOSAppE2E.authenticationEvents.dropFirst(baseline.authenticationEvents)),
        "cameraAuthorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
      ]
    }

    private func counters() -> Counters {
      Counters(
        protectedReads: IOSAppE2E.keychain.reads,
        authenticationEvents: IOSAppE2E.authenticationEvents.count,
        cameraStops: IOSAppE2E.sharedSpendCameraStops.count,
        renderEvents: IOSAppE2E.sharedSpendRenderEvents.count,
        runtimeEvents: owners.reduce(0) { $0 + $1.eventCount })
    }

    private static func counterObject(_ value: Counters) -> [String: Int] {
      [
        "protectedReads": value.protectedReads, "authenticationEvents": value.authenticationEvents,
        "cameraStops": value.cameraStops, "renderEvents": value.renderEvents,
        "runtimeEvents": value.runtimeEvents,
      ]
    }

    private static func loadCarrier(
      id: String, expectedDigest: String, maximum: Int
    ) -> (frames: [String], schedule: [Int]) {
      precondition(isDigest(expectedDigest))
      let data = readResource(
        name: "frames", subdirectory: "vault-app-e2e/intake-budgets/\(id)", maximum: maximum)
      precondition(digest(data) == expectedDigest)
      let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(object["schema"] as? String == "seal.intake-budget-carrier.v1"
        && object["syntheticOnly"] as? Bool == true
        && object["id"] as? String == id
        && object["fragments"] is [String] && object["schedule"] is [Int])
      return (object["fragments"] as! [String], object["schedule"] as! [Int])
    }

    private static func readResource(name: String, subdirectory: String, maximum: Int) -> Data {
      let url = Bundle.main.url(forResource: name, withExtension: "json", subdirectory: subdirectory)!
      var info = stat()
      precondition(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        && info.st_nlink == 1 && info.st_size > 0 && info.st_size <= maximum)
      let data = try! Data(contentsOf: url, options: [.mappedIfSafe])
      precondition(data.count == Int(info.st_size) && data.count <= maximum)
      return data
    }

    private static func digest(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isDigest(_ value: String) -> Bool {
      value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    private static func canonicalJSON(_ value: Any?) -> Data? {
      guard let value, JSONSerialization.isValidJSONObject(value) else { return nil }
      return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
  }

  fileprivate struct ByteBoundaryViewInput {
    let frames: [String]
  }

  private final class ByteBoundaryContext {
    private struct FixtureSpec {
      let id: String
      let category: String
      let expectedTerminal: String
      let sourceParts: Int
      let acceptedAttempts: Int
      let deliveredAttempts: Int
      let frames: [String]
      let expectedReview: [String: Any]?
      let expectedReviewSha256: String?
    }

    private struct Counters {
      let protectedReads: Int
      let authenticationEvents: Int
      let cameraStops: Int
      let renderEvents: Int
      let runtimeEvents: Int
    }

    private struct OwnerEvents {
      let caseName: String
      let phase: String
      let category: String
      let handle: String
      var id: String?
      var eventCount = 0
      var phaseCounts: [String: Int] = [:]
      var firstProgress: [String: Any]?
      var lastProgress: [String: Any]?
      var scanReady: [String: Any]?
      var review: [String: Any]?
      var error: [String: Any]?
      var revoked: [String: Any]?
      var nativeCompletions = 0
      var cameraEmissions = 0
      var firstResponse: [String: Any]?
      var lastResponse: [String: Any]?
      var terminalResponse: [String: Any]?
      var terminal = false

      func object() -> [String: Any] {
        [
          "case": caseName, "phase": phase, "category": category,
          "handle": handle, "id": id ?? NSNull(),
          "eventCount": eventCount, "phaseCounts": phaseCounts,
          "firstProgress": firstProgress ?? NSNull(), "lastProgress": lastProgress ?? NSNull(),
          "scanReady": scanReady ?? NSNull(), "review": review ?? NSNull(),
          "error": error ?? NSNull(), "revoked": revoked ?? NSNull(),
          "nativeCompletions": nativeCompletions, "cameraEmissions": cameraEmissions,
          "firstResponse": firstResponse ?? NSNull(), "lastResponse": lastResponse ?? NSNull(),
          "terminalResponse": terminalResponse ?? NSNull(), "terminal": terminal,
        ]
      }
    }

    private static let argument = "--vault-ios-byte-boundaries-e2e"
    private static let caseIds = [
      "pczt-at-limit", "pczt-over-limit", "envelope-at-limit", "envelope-over-limit",
    ]
    private static let recordKeys = Set([
      "acceptedAttempts", "acceptedCumulativeBytes", "canonicalProtocolMessage",
      "canonicalUrBytesWrapper", "cumulativeFrameBytes", "deliveredAttempts",
      "expectedPacketCategory", "expectedReview", "expectedReviewSha256", "expectedTerminal",
      "fragmentDataBytes", "frames", "framesJsonBytes", "framesSha256", "id", "maxFrameBytes",
      "payload", "payloadBytes", "payloadSha256", "pcztBytes", "protocolTerminal",
      "sourceParts", "sourceRelation", "urPayloadBytes", "urPayloadSha256",
    ])

    private let manifest: [String: Any]
    private let cases: [FixtureSpec]
    private let recovery: FixtureSpec
    private var baseline: Counters?
    private var owners: [OwnerEvents] = []
    private var cameraStopProtectedReads: [[String: Any]] = []
    private var viewCount = 0

    init?() {
      let positions = ProcessInfo.processInfo.arguments.indices.filter {
        ProcessInfo.processInfo.arguments[$0] == Self.argument
      }
      guard !positions.isEmpty else { return nil }
      precondition(positions.count == 1)

      let manifestData = Self.readResource(relative: "manifest.json", maximum: 16 * 1024)
      precondition(manifestData.count == 6_931
        && Self.digest(manifestData) == "0709f802639578630bbd8e9831742f7c2a319894b66fb9a07cb83710391a3ffd")
      manifest = try! JSONSerialization.jsonObject(with: manifestData) as! [String: Any]
      precondition(Set(manifest.keys) == Set([
        "cases", "limits", "metadataMutation", "notEstablished", "recovery", "schema",
        "sourceCase", "sourceIndexSha256", "sourcePcztBytes", "sourcePcztSha256",
        "sourceRequestBytes", "sourceRequestSha256", "syntheticOnly",
      ]))
      precondition(manifest["schema"] as? String == "seal.byte-boundary-fixtures.v1"
        && manifest["syntheticOnly"] as? Bool == true
        && manifest["sourceCase"] as? String == "test-immediate-17"
        && manifest["sourceIndexSha256"] as? String == "cb6890fb5b94ca468583a31304a1ae645657401d2b0b6ebf437f812c7c09d166"
        && manifest["sourceRequestBytes"] as? Int == 20_826
        && manifest["sourceRequestSha256"] as? String == "5a341a0ef36812d2a0d330bf28b2560de067fbfed34fdc2aee956d82d903f0ee"
        && manifest["sourcePcztBytes"] as? Int == 20_674
        && manifest["sourcePcztSha256"] as? String == "382ec66b1e97706dbff095ae100fc6baf21275ea1b0d57b8990c98b7c5266bf3")
      let limits = manifest["limits"] as! [String: Any]
      precondition(limits as NSDictionary == [
        "pcztBytes": 65_536, "envelopeBytes": 131_072, "fragmentDataBytes": 1_024,
        "sourceParts": 256, "fragmentTextBytes": 4_096, "cumulativeUrBytes": 1_572_864,
      ] as NSDictionary)
      let mutation = manifest["metadataMutation"] as! [String: Any]
      precondition(mutation["scope"] as? String == "global proprietary"
        && mutation["exactPcztBytes"] as? Int == 65_536
        && mutation["maxKeyBytes"] as? Int == 1_024
        && mutation["maxValueBytes"] as? Int == 1_024
        && mutation["economicInvariant"] as? Bool == true
        && mutation["unchangedProducerRequest"] as? Bool == false
        && mutation["requestDigestChanges"] as? Bool == true
        && mutation["reviewHashChanges"] as? Bool == true)

      let records = manifest["cases"] as! [[String: Any]]
      precondition(records.count == Self.caseIds.count)
      var loaded: [FixtureSpec] = []
      for (record, expectedId) in zip(records, Self.caseIds) {
        precondition(Set(record.keys) == Self.recordKeys && record["id"] as? String == expectedId)
        loaded.append(Self.loadSpec(record))
      }
      precondition(loaded[0].category == "review" && loaded[0].expectedTerminal == "preflightComplete"
        && loaded[0].sourceParts == 65 && loaded[0].acceptedAttempts == 65
        && loaded[0].deliveredAttempts == 65
        && loaded[0].expectedReviewSha256 == "ec226db698319c75d2cbd36c5aa8999d7325cae0061d3e39259615c4b6e64448"
        && loaded[0].expectedReview?["review_hash"] as? String
          == "161330e7037ff3f75f29b9b7220a6cfaf2795a42c7f8799a5e6f0cb6c792e284"
        && loaded[1].category == "resource_limit" && loaded[1].expectedTerminal == "resource_limit"
        && loaded[1].sourceParts == 65 && loaded[1].acceptedAttempts == 64
        && loaded[1].deliveredAttempts == 65
        && loaded[2].category == "invalid_input" && loaded[2].expectedTerminal == "invalid_input"
        && loaded[2].sourceParts == 128 && loaded[2].acceptedAttempts == 127
        && loaded[2].deliveredAttempts == 128
        && loaded[3].category == "resource_limit" && loaded[3].expectedTerminal == "resource_limit"
        && loaded[3].sourceParts == 129 && loaded[3].acceptedAttempts == 128
        && loaded[3].deliveredAttempts == 129
        && loaded.dropFirst().allSatisfy {
          $0.expectedReview == nil && $0.acceptedAttempts + 1 == $0.deliveredAttempts
        })
      cases = loaded

      let recoveryRecord = manifest["recovery"] as! [String: Any]
      precondition(Set(recoveryRecord.keys) == Self.recordKeys
        && recoveryRecord["id"] as? String == "recovery-request")
      let loadedRecovery = Self.loadSpec(recoveryRecord)
      precondition(loadedRecovery.category == "review"
        && loadedRecovery.expectedTerminal == "preflightComplete"
        && loadedRecovery.sourceParts == 105
        && loadedRecovery.acceptedAttempts == 105
        && loadedRecovery.deliveredAttempts == 105
        && loadedRecovery.expectedReviewSha256
          == "4dc5af47074c40de2382a38bcd794d1505b7d5bbb219a114dd1d9494084e91fa"
        && loadedRecovery.expectedReview?["review_hash"] as? String
          == "1f3ef94e5f9830a70040232dc2b323eff97b4824fcf269d34aa722ed0c9efda8")
      recovery = loadedRecovery
    }

    func reset() {
      baseline = nil
      owners = []
      cameraStopProtectedReads = []
      viewCount = 0
    }

    func configure(admission: IOSCameraAdmission) -> ByteBoundaryViewInput {
      precondition(Thread.isMainThread && admission.purpose == .requestReview)
      precondition(viewCount < 7 && (owners.last?.terminal ?? true))
      if baseline == nil { baseline = counters() }
      let index = viewCount
      let recoveryPhase = index > 0 && index.isMultiple(of: 2)
      let caseIndex = index == 0 ? 0 : (index + 1) / 2
      let fixture = recoveryPhase ? recovery : cases[caseIndex]
      let caseName = cases[caseIndex].id
      let phase = recoveryPhase ? "recovery" : "boundary"
      viewCount += 1
      owners.append(OwnerEvents(
        caseName: caseName, phase: phase, category: fixture.category, handle: admission.handle))
      IOSAppE2E.writeEvidence()
      return ByteBoundaryViewInput(frames: fixture.frames)
    }

    func begin(handle: String) -> Int {
      precondition(Thread.isMainThread && owners.last?.handle == handle)
      return owners.count - 1
    }

    func recordNativeResponse(_ response: [String: Any], captureIndex: Int) {
      precondition(Thread.isMainThread && owners.indices.contains(captureIndex))
      var owner = owners[captureIndex]
      precondition(owner.handle == owners.last?.handle)
      owner.nativeCompletions += 1
      if owner.firstResponse == nil { owner.firstResponse = response }
      owner.lastResponse = response
      if response["ok"] as? Bool == false { owner.terminalResponse = response }
      owners[captureIndex] = owner
    }

    func recordCameraEmission(_ response: [String: Any], captureIndex: Int) {
      precondition(Thread.isMainThread && owners.indices.contains(captureIndex))
      var owner = owners[captureIndex]
      owner.cameraEmissions += 1
      if owner.firstResponse == nil { owner.firstResponse = response }
      owner.lastResponse = response
      if response["ok"] as? Bool == false { owner.terminalResponse = response }
      owners[captureIndex] = owner
      IOSAppE2E.writeEvidence()
    }

    func recordEvent(_ event: [String: Any]) {
      precondition(Thread.isMainThread && !owners.isEmpty)
      guard Set(event.keys) == Set(["version", "kind", "id", "phase", "result"]),
            event["version"] as? Int == 1, event["kind"] as? String == "sharedSpend",
            let id = event["id"] as? String, Self.isDigest(id),
            let phase = event["phase"] as? String,
            let result = event["result"] as? [String: Any] else {
        preconditionFailure("Invalid byte-boundary shared-spend event")
      }
      let index = owners.count - 1
      precondition(!owners[index].terminal)
      if let current = owners[index].id { precondition(current == id) } else { owners[index].id = id }
      owners[index].eventCount += 1
      owners[index].phaseCounts[phase, default: 0] += 1
      switch phase {
      case "scanProgress":
        precondition(Set(result.keys) == Set(["uniqueFragments", "expectedFragments"]))
        if owners[index].firstProgress == nil { owners[index].firstProgress = result }
        owners[index].lastProgress = result
      case "scanReady":
        precondition(owners[index].category == "review" && owners[index].scanReady == nil)
        owners[index].scanReady = result
      case "review":
        let expected = owners[index].phase == "recovery"
          ? recovery.expectedReview : cases[0].expectedReview
        precondition(owners[index].category == "review" && owners[index].review == nil
          && Self.canonicalJSON(result["review"]) == Self.canonicalJSON(expected))
        owners[index].review = result
      case "error":
        let expectedCode = owners[index].category == "invalid_input" ? "native" : "resource_limit"
        precondition(owners[index].category != "review" && owners[index].error == nil
          && result as NSDictionary == ["code": expectedCode] as NSDictionary)
        owners[index].error = result
        owners[index].terminal = true
      case "revoked":
        precondition(owners[index].category == "review" && owners[index].revoked == nil)
        owners[index].revoked = result
        owners[index].terminal = true
      default: preconditionFailure("Unexpected byte-boundary shared-spend phase")
      }
    }

    func recordCameraStop(handle: String, confirmed: Bool) {
      precondition(Thread.isMainThread && confirmed && cameraStopProtectedReads.count < 4)
      cameraStopProtectedReads.append(["handle": handle, "protectedReads": IOSAppE2E.keychain.reads])
    }

    func evidenceObject() -> [String: Any]? {
      guard let baseline else { return nil }
      let current = counters()
      return [
        "schema": "vault.ios-byte-boundaries.v1",
        "captureBoundary": "bounded-native-completion-aggregates",
        "fixture": manifest,
        "boundaryReviewSha256": cases[0].expectedReviewSha256!,
        "recoveryReviewSha256": recovery.expectedReviewSha256!,
        "baseline": Self.counterObject(baseline),
        "totals": Self.counterObject(current).merging(["nativeCreations": IOSAppE2E.keychain.creations]) { a, _ in a },
        "deltas": [
          "protectedReads": current.protectedReads - baseline.protectedReads,
          "authenticationEvents": current.authenticationEvents - baseline.authenticationEvents,
          "cameraStops": current.cameraStops - baseline.cameraStops,
          "renderEvents": current.renderEvents - baseline.renderEvents,
          "runtimeEvents": current.runtimeEvents - baseline.runtimeEvents,
        ],
        "owners": owners.map { $0.object() },
        "cameraStopProtectedReads": cameraStopProtectedReads,
        "sharedSpendCameraStops": Array(IOSAppE2E.sharedSpendCameraStops.dropFirst(baseline.cameraStops)),
        "sharedSpendRenderEvents": Array(IOSAppE2E.sharedSpendRenderEvents.dropFirst(baseline.renderEvents)),
        "authenticationEvents": Array(IOSAppE2E.authenticationEvents.dropFirst(baseline.authenticationEvents)),
        "cameraAuthorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
      ]
    }

    private func counters() -> Counters {
      Counters(
        protectedReads: IOSAppE2E.keychain.reads,
        authenticationEvents: IOSAppE2E.authenticationEvents.count,
        cameraStops: IOSAppE2E.sharedSpendCameraStops.count,
        renderEvents: IOSAppE2E.sharedSpendRenderEvents.count,
        runtimeEvents: owners.reduce(0) { $0 + $1.eventCount })
    }

    private static func counterObject(_ value: Counters) -> [String: Int] {
      [
        "protectedReads": value.protectedReads, "authenticationEvents": value.authenticationEvents,
        "cameraStops": value.cameraStops, "renderEvents": value.renderEvents,
        "runtimeEvents": value.runtimeEvents,
      ]
    }

    private static func loadSpec(_ record: [String: Any]) -> FixtureSpec {
      let id = record["id"] as! String
      let sourceParts = record["sourceParts"] as! Int
      let delivered = record["deliveredAttempts"] as! Int
      let accepted = record["acceptedAttempts"] as! Int
      let framesPath = record["frames"] as! String
      let framesData = readResource(relative: framesPath, maximum: 288 * 1024)
      precondition(framesData.count == record["framesJsonBytes"] as? Int
        && digest(framesData) == record["framesSha256"] as? String)
      let carrier = try! JSONSerialization.jsonObject(with: framesData) as! [String: Any]
      precondition(Set(carrier.keys) == Set([
        "fragmentDataBytes", "frames", "id", "schema", "sourceParts", "syntheticOnly",
      ]) && carrier["schema"] as? String == "seal.byte-boundary-carrier.v1"
        && carrier["syntheticOnly"] as? Bool == true
        && carrier["id"] as? String == id
        && carrier["sourceParts"] as? Int == sourceParts
        && carrier["fragmentDataBytes"] as? Int == record["fragmentDataBytes"] as? Int)
      let frames = carrier["frames"] as! [String]
      precondition(frames.count == sourceParts && delivered == sourceParts
        && frames.allSatisfy { IOSQrFrameValidator.isValidFragment($0) && $0.canBeConverted(to: .ascii) })
      let reviewPath = record["expectedReview"] as? String
      let reviewDigest = record["expectedReviewSha256"] as? String
      precondition((reviewPath == nil) == (reviewDigest == nil))
      let review: [String: Any]?
      if let reviewPath, let reviewDigest {
        precondition(isDigest(reviewDigest))
        let data = readResource(relative: reviewPath, maximum: 16 * 1024)
        precondition(digest(data) == reviewDigest)
        review = try! JSONSerialization.jsonObject(with: data) as? [String: Any]
        precondition(review?["network"] as? String == "testnet"
          && review?["schema_version"] as? Int == 1
          && (review?["required_signatures"] as? [[String: Any]])?.count == 17)
      } else {
        review = nil
      }
      return FixtureSpec(
        id: id, category: record["expectedPacketCategory"] as! String,
        expectedTerminal: record["expectedTerminal"] as! String,
        sourceParts: sourceParts, acceptedAttempts: accepted, deliveredAttempts: delivered,
        frames: frames, expectedReview: review, expectedReviewSha256: reviewDigest)
    }

    private static func readResource(relative: String, maximum: Int) -> Data {
      precondition(!relative.hasPrefix("/") && !relative.split(separator: "/").contains(".."))
      let root = Bundle.main.bundleURL.appendingPathComponent("vault-app-e2e/byte-boundaries", isDirectory: true)
      let url = root.appendingPathComponent(relative)
      var info = stat()
      precondition(lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG
        && info.st_nlink == 1 && info.st_size > 0 && info.st_size <= maximum)
      let data = try! Data(contentsOf: url, options: [.mappedIfSafe])
      precondition(data.count == Int(info.st_size) && data.count <= maximum)
      return data
    }

    private static func digest(_ data: Data) -> String {
      SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func isDigest(_ value: String) -> Bool {
      value.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil
    }

    private static func canonicalJSON(_ value: Any?) -> Data? {
      guard let value, JSONSerialization.isValidJSONObject(value) else { return nil }
      return try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }
  }

  static let keychain = IOSAppE2EKeychain()
  private static var captures: [[String: Any]] = []
  private static var addressCaptures: [[String: Any]] = []
  fileprivate static func basicProcessEvidence(endingAt step: String) -> [String: Any] {
    precondition(IOSBasicRecoveryGate.enabled && Thread.isMainThread)
    return ["step": step, "captures": captures.count, "sharedSpendEvents": sharedSpendEvents.count,
      "sharedSpendCameraStops": sharedSpendCameraStops.count,
      "sharedSpendRenderEvents": sharedSpendRenderEvents.count,
      "authenticationEvents": authenticationEvents.count, "nativeAdditions": keychain.processAdditions,
      "signedResponse": FileManager.default.fileExists(atPath: signedResponse.path)]
  }

  private static var sharedSpendEvents: [[String: Any]] = []
  private static var sharedSpendCameraStops: [[String: Any]] = []
  private static var sharedSpendRenderEvents: [[String: Any]] = []
  private static var authenticationEvents: [[String: Any]] = []
  private static var authenticationSequence = 0
  private static var passphraseEvidence: [[String: Any]] = []
  private static var passphraseSigningReadBaselines: [Int] = []
  private static var passphraseSigningReviews: [[String: Any]] = []
  private static var passphraseNativeReviews: [[String: Any]] = []
  private static var passphraseSigningAfterSign: [String: Any]?
  private static var passphraseObserversInstalled = false
  private static var sharedRouteViewingStatus: UInt32?
  private static var sharedRouteBeforeSlide: [String: Any]?
  private static var sharedRouteAfterSign: [String: Any]?
  private static var sharedRouteReviewCalls = 0
  private static var sharedRouteFinishCalls = 0
  private static var ordinaryViewingStatuses: [Int] = []
  private static var ordinaryViewingReadBaselines: [Int] = []
  private static var ordinaryViewingReviews: [[String: Any]] = []
  private static var ordinaryViewingAfterSign: [String: Any]?
  private static var ordinaryViewingScanResults: [[String: Any]] = []
  private static var postFaultObservations = 0
  private static var postFaultCustody: [String: Any] = [:]
  private struct RetirementSnapshot { let record: Data?; let marker: Data?; let reads: Int; let removals: Int }
  private static var retirementSnapshots: [String: RetirementSnapshot] = [:]
  private static var retirementTerminals: [String: IOSVaultRetirementStatus] = [:]
  private static var retirementReceipts: [[String: Any]] = []
  private static var retirementEmptyObservations: [[String: Any]] = []
  private static var activityObserver: NSObjectProtocol?
  private static let evidence = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("vault-app-e2e-evidence.json")
  private static let signedResponse = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-app-e2e-signed-response.cbor")
  private static let presentationEvidence = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-ios-presentation-preferences-evidence.json")
  private static var presentationEvents: [[String: Any]] = []
  private static var presentationObserversInstalled = false
  private static var presentationBackgroundPending = false
  private static let twoApp = TwoAppContext()
  private static let intakeFault = IntakeFaultContext()
  private static let sourcePartBoundary = SourcePartBoundaryContext()
  private static let intakeBudget = IntakeBudgetContext()
  private static let byteBoundary = ByteBoundaryContext()
  fileprivate static let sharedRouteCase: String? = {
    let arguments = ProcessInfo.processInfo.arguments
    guard let index = arguments.firstIndex(of: "--vault-shared-route-e2e") else { return nil }
    let allowed = [
      "linked-ordinary-shielded-parent-testnet",
      "linked-ordinary-transparent-parent-testnet",
      "ordinary-transparent-external-testnet",
      "shield-ephemeral-testnet",
    ]
    guard index + 1 < arguments.count, allowed.contains(arguments[index + 1]) else {
      preconditionFailure("Missing or invalid shared-route fixture")
    }
    return arguments[index + 1]
  }()
  private static let ordinaryViewingE2E = ProcessInfo.processInfo.arguments.contains(
    "--vault-ordinary-viewing-e2e")
  private static var viewingRouteE2E: Bool {
    sharedRouteCase != nil || ordinaryViewingE2E || passphraseE2E
  }
  private static var twoAppObserversInstalled = false
  private static let intakeFaultEvidence = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-ios-intake-fault-evidence.json")
  private static let sourcePartBoundaryEvidence = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-ios-source-parts-evidence.json")
  private static let intakeBudgetEvidence = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-ios-intake-budgets-evidence.json")
  private static let byteBoundaryEvidence = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-ios-byte-boundaries-evidence.json")
  private static let passphraseEvidenceFile = evidence.deletingLastPathComponent()
    .appendingPathComponent("vault-ios-passphrase-e2e.json")
  private static var passphraseE2E: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-passphrase-e2e")
  }
  static var usesPassphraseSigningFixture: Bool { passphraseE2E }

  // Bounded Welcome/create/restore UI tests use the same root/document store as
  // the current signing UI lane. This flag exists only in this excluded target.
  static var welcomeFlow: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-welcome-flow-e2e")
  }
  private static var welcomeKeyboardObservers: [NSObjectProtocol] = []
  private static var welcomeKeyboardEvents: [String: Int] = [:]
  private static func installWelcomeKeyboardActor() {
    for (name, event) in [(UIResponder.keyboardWillShowNotification, "willShow"),
                          (UIResponder.keyboardWillHideNotification, "willHide")] {
      welcomeKeyboardObservers.append(NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main) { _ in
          welcomeKeyboardEvents[event, default: 0] += 1
          let data = try! JSONSerialization.data(withJSONObject: welcomeKeyboardEvents, options: [.sortedKeys])
          try! data.write(to: URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("welcome-keyboard-motion.json"), options: .atomic)
        })
    }
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
      { _, _, name, _, _ in
        guard let name, IOSAppE2E.welcomeFlow else { return }
        DispatchQueue.main.async {
          guard let host = NativeBridge.shared.selectedAuthorizationPresentationSource()?.viewIfLoaded else {
            preconditionFailure("Public keyboard fixture host is absent")
          }
          func focusedInput(_ view: UIView) -> UITextInput? {
            if view.isFirstResponder, let input = view as? UITextInput { return input }
            return view.subviews.lazy.compactMap(focusedInput).first
          }
          guard let input = focusedInput(host), input.isSecureTextEntry == true, !input.hasText else {
            preconditionFailure("Public keyboard fixture requires an empty secure focused input")
          }
          input.insertText("aban")
          CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
            CFNotificationName("\(name.rawValue)-written" as CFString), nil, nil, true)
        }
      }, "com.keplr.vizor.vault.welcome-keyboard-e2e.public-prefix" as CFString,
      nil, .deliverImmediately)
  }
  static var usesWalletRoot: Bool {
    IOSSigningRoundE2E.enabled || IOSFlowMotionCaptureE2E.enabled || welcomeFlow ||
      IOSCanonicalPairedE2E.isEnabled || passphraseE2E
  }

  private static var fixtureNetworkActivation: ((Int, @escaping (Bool) -> Void) -> Void)?
  private static let fixtureNetworkSignal = "com.keplr.vizor.vault.fixture-network"

  private static func configureFixtureNetwork(_ bridge: NativeBridge) {
    fixtureNetworkActivation = { [weak bridge] target, completion in
      guard let bridge else { completion(false); return }
      bridge.activateFixtureNetwork(target, complete: completion)
    }
    for suffix in ["mainnet", "testnet"] {
      CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
        { _, _, name, _, _ in
          guard let name else { return }
          let request = name.rawValue as String
          let target = request.hasSuffix(".testnet") ? 2 : 1
          DispatchQueue.main.async {
            IOSAppE2E.fixtureNetworkActivation?(target) { success in
              let receipt = request + (success ? ".ready" : ".failed")
              CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                CFNotificationName(receipt as CFString), nil, nil, true)
            }
          }
        }, "\(fixtureNetworkSignal).\(suffix)" as CFString, nil, .deliverImmediately)
    }
  }

  static func makeBridge() -> NativeBridge {
    precondition(Bundle.main.bundleIdentifier == "com.keplr.vizor.vault.e2e")
    precondition(ProcessInfo.processInfo.arguments.contains("--vault-app-e2e"))
    let retiredFlatActors: Set<String> = [
      "--vault-native-producer-profile", "--vault-current-shared-pairing",
      "--vault-two-app-e2e", "--vault-shared-route-e2e",
      "--vault-independent-batch-e2e", "--vault-multiple-recipient-e2e",
    ]
    precondition(retiredFlatActors.isDisjoint(with: ProcessInfo.processInfo.arguments),
      "Retired flat actors are not current round acceptance evidence")
    precondition(IOSVaultNetwork.selected == .mainnet, "A cold process must start Mainnet")
    IOSPhraseLifecycleE2E.install()
    if IOSCreationModeE2E.enabled { IOSCreationModeE2E.validateLaunch() }
    if IOSSigningRoundE2E.enabled { IOSSigningRoundE2E.validateLaunch() }
    IOSSystemKeychainE2E.validateLaunch()
    precondition([IOSCanonicalPairedE2E.isEnabled,
                  IOSSigningRoundE2E.enabled]
      .filter { $0 }.count <= 1)
    if IOSCanonicalPairedE2E.isEnabled {
      IOSCanonicalPairedE2E.configure(
        protectedReads: { keychain.reads },
        authenticationEvents: { authenticationEvents.count })
    }
    precondition(!iosPresentationE2EEnabled || iosPresentationE2EFresh != iosPresentationE2EResuming)
    precondition([
      intakeFault != nil, sourcePartBoundary != nil, intakeBudget != nil, byteBoundary != nil,
    ].filter { $0 }.count <= 1)
    try! FileManager.default.createDirectory(at: evidence.deletingLastPathComponent(), withIntermediateDirectories: true)
    var staleEvidence = [evidence, signedResponse,
      evidence.deletingLastPathComponent().appendingPathComponent("vault-preview-fixture-evidence.json")]
    if passphraseE2E { staleEvidence.append(passphraseEvidenceFile) }
    if intakeFault != nil { staleEvidence.append(intakeFaultEvidence) }
    if sourcePartBoundary != nil { staleEvidence.append(sourcePartBoundaryEvidence) }
    if intakeBudget != nil { staleEvidence.append(intakeBudgetEvidence) }
    if byteBoundary != nil { staleEvidence.append(byteBoundaryEvidence) }
    for file in staleEvidence {
      if FileManager.default.fileExists(atPath: file.path) { try! FileManager.default.removeItem(at: file) }
    }
    // This excluded test package stores only a public fixture in memory. Reset
    // its matching installation marker together with that synthetic custody.
    let preservePresentationFixture = (iosPresentationE2EEnabled && iosPresentationE2EResuming)
      || (IOSCreationModeE2E.enabled && IOSCreationModeE2E.resuming)
    let directory = IOSFileVaultExpectations.forApp().directory
    if !preservePresentationFixture && FileManager.default.fileExists(atPath: directory.path) {
      try! FileManager.default.removeItem(at: directory)
    }
    let existing = preservePresentationFixture ? [directory, directory.appendingPathComponent("vault.expected")] : []
    let expectations = IOSFileVaultExpectations(testDirectory: directory,
      testProtection: IOSAppE2EFileProtection(existing: existing))
    func activeExpectations() -> IOSFileVaultExpectations { expectations }
    IOSSigningFaultE2E.prepare {
      let marker = IOSFileVaultExpectations.forApp().directory.appendingPathComponent("vault.expected")
      guard FileManager.default.fileExists(atPath: marker.path) else { return false }
      do { try FileManager.default.removeItem(at: marker); return true }
      catch { return false }
    }
    captures = []
    addressCaptures = []
    sharedSpendEvents = []
    sharedSpendCameraStops = []
    sharedSpendRenderEvents = []
    authenticationEvents = []
    authenticationSequence = 0
    passphraseEvidence = []
    passphraseSigningReadBaselines = []
    passphraseSigningReviews = []
    passphraseNativeReviews = []
    passphraseSigningAfterSign = nil
    sharedRouteViewingStatus = nil
    sharedRouteBeforeSlide = nil
    sharedRouteAfterSign = nil
    sharedRouteReviewCalls = 0
    sharedRouteFinishCalls = 0
    ordinaryViewingStatuses = []
    ordinaryViewingReadBaselines = []
    ordinaryViewingReviews = []
    ordinaryViewingAfterSign = nil
    ordinaryViewingScanResults = []
    postFaultObservations = 0
    postFaultCustody = [:]
    retirementSnapshots = [:]; retirementTerminals = [:]
    retirementReceipts = []; retirementEmptyObservations = []
    intakeFault?.reset()
    sourcePartBoundary?.reset()
    intakeBudget?.reset()
    byteBoundary?.reset()
    if IOSCanonicalPairedE2E.isEnabled {
      IOSCanonicalPairedE2E.prepare()
    }
    if iosPresentationE2EEnabled {
      preparePresentationEvidence()
      installPresentationObservers()
    }
    if passphraseE2E || IOSSigningRoundE2E.usesHiddenContext {
      installPassphraseObservers()
    }
    if welcomeFlow { installWelcomeKeyboardActor() }
    if let twoApp {
      precondition(!FileManager.default.fileExists(atPath: twoApp.directory.path))
      try! FileManager.default.createDirectory(at: twoApp.directory, withIntermediateDirectories: true)
      installTwoAppObservers(twoApp)
      writeTwoAppResult()
    }
    if let activityObserver { NotificationCenter.default.removeObserver(activityObserver) }
    activityObserver = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification,
      object: nil, queue: .main) { _ in
        guard keychain.corruptReads == 1, keychain.removals == 0 else { return }
        // Reinspect actual fixture storage after each post-fault app return.
        // The UI test returns once in guidance and again after Back to storage.
        let inventory = IOSVaultInventory.inspect(keychain: keychain, expectations: activeExpectations())
        postFaultObservations += 1
        postFaultCustody = ["inspections": postFaultObservations, "inventory": inventory.rawValue,
          "expectationPresent": (try? activeExpectations().read()) == true,
          "recordIsCorruptFixture": keychain.hasCorruptFixture]
        writeEvidence()
      }
    let admission = IOSRustAdmission()
    // This excluded signing catalog uses the production root/document/selected-slot
    // transaction. Only its OS Keychain/authentication adapter is synthetic.
    let multiWallet: IOSMultiWalletStore
    if IOSSystemKeychainE2E.enabled {
      let directory = IOSWalletFiles.forApp().directory
      let root = IOSWalletRootStore(keychain: IOSSystemKeychainE2E.keychain)
      if IOSSystemKeychainE2E.resumingAfterLastRemoval || IOSSystemKeychainE2E.resumingStoredWallet {
        // This is a new process over the same real Keychain and files. Never
        // reset or synthesize an empty store to make the cold-entry check pass.
        precondition(FileManager.default.fileExists(atPath: directory.path))
        precondition((try? root.present()) == true)
      } else {
        precondition(!FileManager.default.fileExists(atPath: directory.path),
          "The System Keychain lane requires a fresh app container")
        // Only this isolated public-fixture lane may remove its previous root,
        // and only after proving the test app has no wallet document to retain.
        IOSSystemKeychainE2E.keychain.prepareEmptyOwnedKeychain()
        precondition((try? root.present()) == false,
          "The System Keychain lane requires an empty owned Simulator Keychain")
      }
      // Simulator Foundation does not report NSFileProtectionKey even after
      // the real protection setter succeeds. This focused test adapter verifies
      // only that metadata assertion by inode, while production checks and the
      // actual files, permissions, backup exclusion and F_FULLFSYNC stay intact.
      let files = IOSWalletFiles(
        directory: directory,
        testProtectionVerification: { location in
          let attributes = try FileManager.default.attributesOfItem(
            atPath: location.path)
          var isDirectory: ObjCBool = false
          guard FileManager.default.fileExists(
                  atPath: location.path, isDirectory: &isDirectory),
                (attributes[.posixPermissions] as? NSNumber)?.intValue ==
                  (isDirectory.boolValue ? 0o700 : 0o600),
                try location.resourceValues(forKeys: [.isExcludedFromBackupKey])
                  .isExcludedFromBackup == true else {
            throw IOSVaultFailure.corrupt
          }
        })
      IOSWalletSecurityLog.testProtectionVerification = { location, isDirectory in
        let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
        guard (attributes[.posixPermissions] as? NSNumber)?.intValue == (isDirectory ? 0o700 : 0o600),
              try location.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
          throw IOSVaultFailure.storage
        }
      }
      if IOSSystemKeychainE2E.resumingAfterLastRemoval {
        precondition((try? files.startupHint()) == false,
          "The previous process must leave a real zero-slot document")
      } else if IOSSystemKeychainE2E.resumingStoredWallet {
        precondition((try? files.startupHint()) == true,
          "The previous process must leave a committed real wallet")
      }
      multiWallet = IOSMultiWalletStore(files: files, roots: root)
    } else if usesWalletRoot {
      let directory = IOSWalletFiles.forApp().directory
      if !preservePresentationFixture && FileManager.default.fileExists(atPath: directory.path) {
        try! FileManager.default.removeItem(at: directory)
      }
      let files = IOSWalletFiles(directory: directory, testProtectionVerification: { location in
        let attributes = try FileManager.default.attributesOfItem(atPath: location.path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: location.path, isDirectory: &isDirectory),
              (attributes[.posixPermissions] as? NSNumber)?.intValue ==
                (isDirectory.boolValue ? 0o700 : 0o600),
              try location.resourceValues(forKeys: [.isExcludedFromBackupKey])
                .isExcludedFromBackup == true else { throw IOSVaultFailure.corrupt }
      })
      multiWallet = IOSMultiWalletStore(files: files, roots: IOSWalletRootStore(keychain: keychain))
    } else {
      multiWallet = IOSMultiWalletStore()
    }
    let coordinator = IOSVaultCoordinator(testKeychain: keychain, testExpectations: activeExpectations(), admission: admission,
      sessions: IOSAppE2ESessions(), testMultiWallet: multiWallet)
    let bridge = NativeBridge(testVault: coordinator, admission: admission,
      testCapabilities: {
        if IOSSystemKeychainE2E.enabled {
          return ["platform": "ios", "status": "available", "physicalValidation": false,
                  "details": ["Actual Simulator Security.framework Keychain and product PIN custody."],
                  "profiles": [["id": "ios-keychain-device-passcode", "status": "available",
                                "reason": "Focused owned-Simulator System Keychain lane."]]]
        }
        return ["platform": "ios", "status": "available", "physicalValidation": false,
                "details": ["Synthetic test Keychain only. No OS custody evidence."],
                "profiles": [["id": "ios-keychain-device-passcode", "status": "available",
                              "reason": "Excluded Simulator test adapter."]]]
      }, testInventoryObservation: {
        if usesWalletRoot {
          let observation = multiWallet.observation()
          IOSSystemKeychainE2E.recordInventory(observation)
          return observation
        }
        let observation = IOSVaultInventory.observe(keychain: keychain, expectations: activeExpectations())
        let inventory = observation.state
        let removals = keychain.removals
        if inventory == .empty, removals > 0 {
          let receipt: [String: Any] = ["removals": removals, "protectedReads": keychain.reads,
            "creations": keychain.creations, "expectationAbsent": markerSnapshot() == nil,
            "custodyAbsent": keychain.fixtureSnapshot() == nil]
          DispatchQueue.main.async {
            if retirementEmptyObservations.count < removals {
              precondition(retirementEmptyObservations.count + 1 == removals)
              retirementEmptyObservations.append(receipt); writeEvidence()
            }
          }
        }
        return observation
      }, testMultiWallet: multiWallet)
    IOSSigningFaultE2E.configureRuntimeSnapshot { bridge.appE2ERuntimeSnapshot() }
    IOSSigningRoundE2E.configureFinalHomeSnapshot { bridge.appE2ERuntimeSnapshot() }
    configureFixtureNetwork(bridge)
    IOSFirstScanProbe.configure()
    IOSUnifiedScanE2E.configure { bridge.appE2ERuntimeSnapshot() }
    IOSBasicRecoveryGate.configure(keychain: keychain, runtime: { bridge.appE2ERuntimeSnapshot() },
      addresses: { addressCaptures }, authentication: { authenticationEvents })
    IOSR3RecoveryRelay.configure(snapshot: { bridge.appE2ERuntimeSnapshot() }, inventory: {
      IOSVaultInventory.observe(keychain: keychain, expectations: activeExpectations()).state
    })
    return bridge
  }

  static func recordUnifiedHiddenForE2E(_ value: [String: Any]) {
    IOSFirstScanProbe.record("hiddenAckAccepted")
    sourcePartBoundary?.recordHidden(value)
    if IOSSigningRoundE2E.enabled || IOSUnifiedScanE2E.supplement || IOSUnifiedScanE2E.basicRecovery || sourcePartBoundary != nil ||
        IOSCanonicalPairedE2E.isEnabled {
      IOSUnifiedScanE2E.hidden(value)
    }
  }
  static func recordUnifiedSelectionForE2E() {
    IOSFirstScanProbe.record("selectionAckAccepted")
    if IOSSigningRoundE2E.enabled || IOSUnifiedScanE2E.supplement || IOSUnifiedScanE2E.basicRecovery || sourcePartBoundary != nil ||
        IOSCanonicalPairedE2E.isEnabled {
      IOSUnifiedScanE2E.selected()
    }
  }
  static func recordUnifiedSigningScanStartForE2E() {
    guard IOSSigningRoundE2E.enabled else { return }
    IOSSigningRoundE2E.recordScanStart(
      protectedReads: signingProtectedReads,
      authenticationPresented: authenticationEvents.filter {
        $0["event"] as? String == "presented"
      }.count,
      authenticationResolved: authenticationEvents.filter {
        $0["event"] as? String == "resolved"
      }.count)
  }

  static func signingRoundAuthenticationCounts() -> (presented: Int, resolved: Int) {
    precondition(IOSSigningRoundE2E.enabled)
    return (
      authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
      authenticationEvents.filter { $0["event"] as? String == "resolved" }.count
    )
  }

  static var signingProtectedReads: Int {
    IOSSystemKeychainE2E.enabled
      ? IOSSystemKeychainE2E.keychain.protectedReads
      : keychain.reads
  }

  static func recoveryNative(_ direct: IOSDirectRecoveryNative) -> IOSRecoveryNative {
    if IOSR3RecoveryRelay.enabled { return IOSR3RecoveryNative(direct: direct) }
    if IOSCreationModeE2E.enabled || IOSCreationModeRecoveryNative.actualStore {
      return IOSCreationModeRecoveryNative(direct: direct)
    }
    if IOSFlowMotionCaptureE2E.enabled { return IOSFlowMotionRecoveryNative(direct: direct) }
    return direct
  }

  static func recoveryCommitter(_ original: IOSRecoveryCommitter) -> IOSRecoveryCommitter {
    IOSFlowMotionCaptureE2E.enabled
      ? IOSFlowMotionRecoveryCommitter(original: original)
      : original
  }

  static func begin(_ handle: String) -> Int {
    if IOSCanonicalPairedE2E.isEnabled { return -1 }


    if let intakeBudget { return intakeBudget.begin(handle: handle) }
    if let byteBoundary { return byteBoundary.begin(handle: handle) }
    precondition(Thread.isMainThread && captures.count < 4)
    if IOSSigningRoundE2E.enabled {
      IOSSigningRoundE2E.recordScanStart(
        protectedReads: signingProtectedReads,
        authenticationPresented: authenticationEvents.filter {
          $0["event"] as? String == "presented"
        }.count,
        authenticationResolved: authenticationEvents.filter {
          $0["event"] as? String == "resolved"
        }.count)
    }
    if viewingRouteE2E {
      let status = vault_viewing_status()
      precondition(status == 0)
      if ordinaryViewingE2E {
        precondition(ordinaryViewingStatuses.count < 3)
        let expected = ordinaryViewingStatuses.count
        let presented = authenticationEvents.filter { $0["event"] as? String == "presented" }.count
        let resolved = authenticationEvents.filter { $0["event"] as? String == "resolved" }.count
        precondition(keychain.reads == expected && presented == expected && resolved == expected)
        ordinaryViewingStatuses.append(Int(status))
        ordinaryViewingReadBaselines.append(keychain.reads)
      }
      if passphraseE2E {
        precondition(passphraseSigningReadBaselines.count < 2)
        let expectedReads = passphraseSigningReadBaselines.isEmpty ? 3 : 4
        let presented = authenticationEvents.filter { $0["event"] as? String == "presented" }.count
        let resolved = authenticationEvents.filter { $0["event"] as? String == "resolved" }.count
        precondition(keychain.reads == expectedReads && presented == expectedReads
          && resolved == expectedReads)
        passphraseSigningReadBaselines.append(keychain.reads)
      }
    }
    if sharedRouteCase != nil {
      precondition(sharedRouteViewingStatus == nil)
      sharedRouteViewingStatus = vault_viewing_status()
      precondition(sharedRouteViewingStatus == 0 && keychain.reads == 0 && authenticationEvents.isEmpty)
    }
    captures.append(["handle": handle, "responses": [[String: Any]]()])
    return captures.count - 1
  }

  fileprivate static func configureIntakeFault(
    admission: IOSCameraAdmission
  ) -> IntakeFaultViewInput? {
    intakeFault?.configure(admission: admission)
  }

  fileprivate static func beginUnifiedSourcePartBoundary(admission: IOSCameraAdmission) -> [String] {
    sourcePartBoundary!.beginUnified(admission: admission)
  }

  fileprivate static func bindSourcePartSelected(admission: IOSCameraAdmission) -> Int {
    sourcePartBoundary!.bindSelected(admission: admission)
  }

  fileprivate static var sourcePartExpectedExitReads: Int { sourcePartBoundary!.expectedExitReads }
  fileprivate static var sourcePartNeutralLimitRejected: Bool {
    sourcePartBoundary?.neutralLimitRejected == true
  }
  fileprivate static func recordSourcePartHomeExit() { sourcePartBoundary!.recordHomeExit() }

  static func recordSourcePartNativeAction(approval: Bool) {
    sourcePartBoundary?.recordNativeAction(approval: approval)
  }

  static func recordSourcePartNativeResponse(present: Bool) {
    sourcePartBoundary?.recordNativeResponse(present: present)
  }

  static func recordSourcePartRoundResponse(_ result: VaultRoundResponseResult) {
    guard let sourcePartBoundary else { return }
    let display = withUnsafeBytes(of: result.response.display) { $0.contains { $0 != 0 } }
    let acknowledgement = withUnsafeBytes(of: result.response.acknowledgement) { $0.contains { $0 != 0 } }
    sourcePartBoundary.recordNativeResponse(present: display || acknowledgement)
  }

  static func recordUnifiedNativeAdoptionForE2E(ticket: UInt64, result: VaultRoundScanResult?) {
    IOSFirstScanProbe.record("roundAdoptReturned", [
      "status": result.map { Int($0.status) } ?? -1,
      "frameState": result.map { Int($0.frame_state) } ?? -1,
    ])
    IOSCanonicalPairedE2E.recordAdoptionStatus(result?.status)
    guard let sourcePartBoundary else { return }
    var token = VaultNativeToken()
    withUnsafeMutableBytes(of: &token) { bytes in
      bytes.copyBytes(from: withUnsafeBytes(of: ticket) { Array($0) }.suffix(32))
    }
    sourcePartBoundary.recordNativeAdoption(token: token, result: result)
    writeEvidence()
  }

  static func recordUnifiedEventForE2E(_ value: [String: Any]) {
    if IOSFirstScanProbe.enabled, let phase = IOSFirstScanProbe.code(value["phase"]) {
      var fields = ["phase": phase]
      if let body = value["result"] as? [String: Any],
         let code = IOSFirstScanProbe.code(body["code"]) { fields["code"] = code }
      IOSFirstScanProbe.record("unifiedEvent", fields)
    }
    sourcePartBoundary?.recordUnifiedEvent(value)
  }

  fileprivate static func recordSourcePartNeutralCompletion(_ value: Data) {
    sourcePartBoundary!.recordNeutralCompletion(value)
    writeEvidence()
  }

  static var isSourcePartBoundaryEnabled: Bool { sourcePartBoundary != nil }

  /// Every E2E lane that owns shared-spend events. Each lane is named here and in
  /// `recordSharedSpendEvent`; the default lanes keep their empty event evidence.
  static var recordsSharedSpendEvents: Bool {
    sourcePartBoundary != nil || intakeBudget != nil || byteBoundary != nil
      || IOSSigningFaultE2E.isEnabled
  }

  static func recordSourcePartSigningRoundReview(_ response: [String: Any]) {
    guard let sourcePartBoundary else { return }
    sourcePartBoundary.recordReview(response)
    writeEvidence()
  }

  static func recordSourcePartSigningRoundTermination(_ response: [String: Any]) {
    guard let sourcePartBoundary else { return }
    sourcePartBoundary.recordTermination(response)
    IOSUnifiedScanE2E.sourcePartTerminalClosedObserved()
    writeEvidence()
  }

  static func recordSourcePartRootAcknowledgement(_ response: [String: Any]) {
    guard let sourcePartBoundary else { return }
    sourcePartBoundary.recordRootAcknowledgement(response)
    IOSUnifiedScanE2E.sourcePartRootAcknowledged()
    writeEvidence()
  }

  fileprivate static func configureIntakeBudget(
    admission: IOSCameraAdmission
  ) -> IntakeBudgetViewInput? {
    intakeBudget?.configure(admission: admission)
  }

  fileprivate static func configureByteBoundary(
    admission: IOSCameraAdmission
  ) -> ByteBoundaryViewInput? {
    byteBoundary?.configure(admission: admission)
  }

  fileprivate static var recordsIntakeFrameCompletions: Bool {
    intakeFault != nil || sourcePartBoundary != nil || intakeBudget != nil || byteBoundary != nil
  }

  fileprivate static func recordIntakeBudgetCameraEmission(_ data: Data, captureIndex: Int) {
    guard let intakeBudget else { return }
    precondition(Thread.isMainThread && data.count <= 128 * 1024)
    let response = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    intakeBudget.recordCameraEmission(response, captureIndex: captureIndex)
  }

  fileprivate static func recordByteBoundaryCameraEmission(_ data: Data, captureIndex: Int) {
    guard let byteBoundary else { return }
    precondition(Thread.isMainThread && data.count <= 128 * 1024)
    let response = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    byteBoundary.recordCameraEmission(response, captureIndex: captureIndex)
  }

  fileprivate static func recordIntakeFaultStale(
    _ data: Data, retired: IOSCameraAdmission, replacement: IOSCameraAdmission
  ) {
    guard let intakeFault else { preconditionFailure("Unexpected stale-admission observation") }
    intakeFault.recordStale(data, retired: retired, replacement: replacement)
  }

  private static func installTwoAppObservers(_ context: TwoAppContext) {
    precondition(!twoAppObserversInstalled)
    twoAppObserversInstalled = true
    let center = CFNotificationCenterGetDarwinNotifyCenter()
    CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
      context.notification("ready"), nil, .deliverImmediately)
    CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
      context.notification("response-visible"), nil, .deliverImmediately)
    CFNotificationCenterAddObserver(center, nil, iosAppE2ENotificationCallback,
      context.notification("complete"), nil, .deliverImmediately)
  }

  private static func preparePresentationEvidence() {
    precondition(Thread.isMainThread && iosPresentationE2EEnabled)
    if iosPresentationE2EFresh {
      presentationEvents = []
      try? FileManager.default.removeItem(at: presentationEvidence)
    } else {
      let data = try! Data(contentsOf: presentationEvidence)
      let object = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
      precondition(object["schema"] as? String == "vault.ios-presentation-preferences-e2e.v1")
      presentationEvents = object["events"] as! [[String: Any]]
    }
    presentationEvents.append([
      "kind": "process", "phase": iosPresentationE2EFresh ? "fresh" : "resume",
    ])
    writePresentationEvidence()
  }

  private static func installPresentationObservers() {
    guard !presentationObserversInstalled else { return }
    presentationObserversInstalled = true
    CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
      iosPresentationE2ENotificationCallback,
      "com.keplr.vizor.vault.presentation-e2e.manual-brightness" as CFString, nil, .deliverImmediately)
    for action in ["cold-pending", "cold-ready", "resume-ready"] {
      CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
        iosPresentationE2ENotificationCallback,
        "com.keplr.vizor.vault.presentation-e2e.custody-\(action)" as CFString, nil, .deliverImmediately)
    }
  }

  fileprivate static func handlePresentationNotification(_ name: CFNotificationName?) {
    guard iosPresentationE2EEnabled, let raw = name?.rawValue as String? else { return }
    let custodyPrefix = "com.keplr.vizor.vault.presentation-e2e.custody-"
    if raw.hasPrefix(custodyPrefix) {
      let action = String(raw.dropFirst(custodyPrefix.count))
      guard iosColdEntryE2E, ["cold-pending", "cold-ready", "resume-ready"].contains(action) else {
        preconditionFailure("Unexpected cold-entry snapshot")
      }
      DispatchQueue.main.async {
        presentationEvents.append([
          "kind": "custody", "action": action,
          "protectedReads": keychain.reads,
          "authenticationPresented": authenticationEvents.filter {
            $0["event"] as? String == "presented"
          }.count,
          "authenticationResolved": authenticationEvents.filter {
            $0["event"] as? String == "resolved"
          }.count,
          "viewingStatus": Int(vault_viewing_status()),
        ])
        writePresentationEvidence()
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
          CFNotificationName("\(raw)-written" as CFString), nil, nil, true)
      }
      return
    }
    guard raw == "com.keplr.vizor.vault.presentation-e2e.manual-brightness" else { return }
    DispatchQueue.main.async {
      guard let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
        .first(where: { $0.activationState == .foregroundActive }) else {
        preconditionFailure("Manual brightness requires the foreground E2E scene")
      }
      // This changes and then observes the Simulator's real UIScreen property.
      // The host report still excludes any claim about physical display behavior.
      scene.screen.brightness = 0.42
      recordPresentationSnapshot(action: "manualBrightness")
      CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("com.keplr.vizor.vault.presentation-e2e.manual-brightness-applied" as CFString),
        nil, nil, true)
    }
  }

  static func recordPresentationName(operation: String, name: String?) {
    guard iosPresentationE2EEnabled else { return }
    precondition(Thread.isMainThread && ["read", "write"].contains(operation))
    presentationEvents.append([
      "kind": "accountName", "operation": operation, "value": name ?? NSNull(),
    ])
    writePresentationEvidence()
  }

  static func recordColdViewingNative(action: String, status: UInt32) {
    guard iosColdEntryE2E else { return }
    let append = {
      presentationEvents.append([
        "kind": "viewing", "action": action, "status": Int(status),
      ])
      writePresentationEvidence()
    }
    if Thread.isMainThread { append() } else { DispatchQueue.main.async(execute: append) }
  }

  static func recordPresentationSnapshot(action: String, boostBrightnessRequested: Bool? = nil) {
    guard iosPresentationE2EEnabled else { return }
    precondition(Thread.isMainThread)
    let scenes = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
    guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first,
          let window = scene.windows.first(where: { $0.isKeyWindow }) ?? scene.windows.first else {
      preconditionFailure("Presentation evidence requires the app scene")
    }
    var event: [String: Any] = [
      "kind": "qr", "action": action,
      "brightness": Double(scene.screen.brightness),
      "idleTimerDisabled": UIApplication.shared.isIdleTimerDisabled,
      "activationState": scene.activationState.rawValue,
      "windowVisible": !window.isHidden,
    ]
    if let boostBrightnessRequested { event["boostBrightnessRequested"] = boostBrightnessRequested }
    presentationEvents.append(event)
    if action == "inactive" { presentationBackgroundPending = true }
    else if action == "background" { presentationBackgroundPending = false }
    writePresentationEvidence()
  }

  static func recordPresentationBackgroundIfPending() {
    guard iosPresentationE2EEnabled, presentationBackgroundPending else { return }
    recordPresentationSnapshot(action: "background")
  }

  private static func writePresentationEvidence() {
    precondition(Thread.isMainThread)
    writeAtomicJSON([
      "schema": "vault.ios-presentation-preferences-e2e.v1",
      "syntheticCustodyOnly": true,
      "events": presentationEvents,
    ], to: presentationEvidence)
  }

  fileprivate static func handleTwoAppNotification(_ name: CFNotificationName?) {
    guard let twoApp, let name else { return }
    let raw = name.rawValue as String
    DispatchQueue.main.async {
      if raw == twoApp.notification("ready") as String { publishTwoAppReady() }
      else if raw == twoApp.notification("response-visible") as String { markTwoAppResponseVisible() }
      else if raw == twoApp.notification("complete") as String { completeTwoAppFlow() }
    }
  }

  private static func postTwoApp(_ action: String) {
    guard let twoApp else { return }
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName(twoApp.notification(action)), nil, nil, true)
  }

  private static func publishTwoAppReady() {
    guard let twoApp, twoApp.state == "awaiting_home", keychain.fixtureSnapshot() != nil else {
      preconditionFailure("Two-app ready was requested before protected fixture storage")
    }
    twoApp.readyAt = Date()
    writeAtomicJSON(["schema": "vizor.offline-ordinary-signer-ready.v1", "syntheticOnly": true,
      "namespace": twoApp.namespace], to: twoApp.directory.appendingPathComponent("signer-ready.json"))
    twoApp.state = "ready"
    writeTwoAppResult()
    postTwoApp("ready-written")
  }

  fileprivate static func loadTwoAppRequest(completion: @escaping (Result<[String], TwoAppInputError>) -> Void) {
    guard let twoApp else { completion(.failure(.code("not_two_app"))); return }
    DispatchQueue.global(qos: .userInitiated).async {
      let request = twoApp.directory.appendingPathComponent("request.json")
      let deadline = Date().addingTimeInterval(45)
      while !FileManager.default.fileExists(atPath: request.path) && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      let outcome: Result<[String], TwoAppInputError>
      do {
        guard let readyAt = twoApp.readyAt else { throw TwoAppInputError.code("not_ready") }
        let data = try readBoundedRegularFile(request, maximum: 96 * 1024, newerThan: readyAt)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let object,
              Set(object.keys) == ["schema", "syntheticOnly", "namespace", "frames"],
              object["schema"] as? String == "vizor.offline-ordinary-request.v1",
              object["syntheticOnly"] as? Bool == true,
              object["namespace"] as? String == twoApp.namespace,
              let frames = object["frames"] as? [String],
              (1...128).contains(frames.count), frames.allSatisfy(IOSQrFrameValidator.isValidFragment) else {
          throw TwoAppInputError.code("invalid_request")
        }
        outcome = .success(frames)
      } catch let error as TwoAppInputError { outcome = .failure(error) }
      catch { outcome = .failure(.code("invalid_request")) }
      DispatchQueue.main.async {
        switch outcome {
        case .success:
          twoApp.state = "request_accepted"; twoApp.failure = nil; writeTwoAppResult()
        case .failure(let failure):
          twoApp.state = "request_rejected"; twoApp.failure = failure.value; writeTwoAppResult(); postTwoApp("request-rejected")
        }
        completion(outcome)
      }
    }
  }

  static func beginAddress(_ handle: String, name: String? = nil) -> (Int, String) {
    precondition(Thread.isMainThread)
    let sequence = ["rotated_external", "rotated_external", "internal_change", "other_account"]
    precondition(addressCaptures.count < sequence.count)
    let source = Bundle.main.url(forResource: "receive-qr-decoded", withExtension: "json", subdirectory: "vault-app-e2e")!
    let fixture = try! JSONSerialization.jsonObject(with: Data(contentsOf: source)) as! [String: Any]
    precondition(fixture["schema"] as? String == "vault.receive-qr-decoded.v1" && fixture["syntheticOnly"] as? Bool == true)
    let cases = fixture["cases"] as! [[String: String]]
    precondition(cases.count == 6)
    let item = cases.first { $0["name"] == (name ?? sequence[addressCaptures.count]) }!
    addressCaptures.append(["handle": handle, "name": item["name"]!, "address": item["address"]!, "stopped": false])
    return (addressCaptures.count - 1, item["address"]!)
  }

  static func addressStopped(_ index: Int) {
    precondition(Thread.isMainThread && addressCaptures[index]["stopped"] as? Bool == false)
    addressCaptures[index]["stopped"] = true
    writeEvidence()
  }

  static func recordSharedSpendEvent(_ event: [String: Any]) {
    if let sourcePartBoundary {
      sourcePartBoundary.recordEvent(event)
      writeEvidence()
      return
    }
    if let intakeBudget {
      intakeBudget.recordEvent(event)
      writeEvidence()
      return
    }
    if let byteBoundary {
      byteBoundary.recordEvent(event)
      writeEvidence()
      return
    }
    // Four bounded captures can each emit 128 frame updates plus lifecycle
    // events. Retain every update across a denied-signing retry as well.
    precondition(Thread.isMainThread && sharedSpendEvents.count < 4 * (128 + 8))
    guard event["kind"] as? String == "sharedSpend",
          let id = event["id"] as? String,
          let phase = event["phase"] as? String,
          let result = event["result"] as? [String: Any] else {
      preconditionFailure("Invalid shared-spend event")
    }
    // All values originate from the bundled public fixture. Keep the typed
    // review and binding for cross-layer verification, but never record the
    // protected phrase, canonical response CBOR, or signature bytes here.
    sharedSpendEvents.append(["id": id, "phase": phase, "result": result])
    if phase == "review" && sharedRouteCase != nil {
      precondition(sharedRouteBeforeSlide == nil)
      sharedRouteBeforeSlide = [
        "authenticationPresented": authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
        "authenticationResolved": authenticationEvents.filter { $0["event"] as? String == "resolved" }.count,
        "protectedReads": keychain.reads, "reviewNativeCalls": sharedRouteReviewCalls,
        "reviewPacketPresent": result["review"] != nil,
      ]
    }
    if phase == "review" && ordinaryViewingE2E {
      let expected = ordinaryViewingReviews.count
      let presented = authenticationEvents.filter { $0["event"] as? String == "presented" }.count
      let resolved = authenticationEvents.filter { $0["event"] as? String == "resolved" }.count
      precondition(expected < 3 && keychain.reads == expected
        && presented == expected && resolved == expected
        && sharedRouteReviewCalls == expected + 1)
      ordinaryViewingReviews.append([
        "authenticationPresented": presented, "authenticationResolved": resolved,
        "protectedReads": keychain.reads, "reviewNativeCalls": sharedRouteReviewCalls,
        "reviewProtectedReads": keychain.reads - ordinaryViewingReadBaselines[expected],
        "reviewPacketPresent": result["review"] != nil,
      ])
    }
    if phase == "review" && passphraseE2E {
      let expected = passphraseSigningReviews.count
      precondition(expected < 2 && passphraseSigningReadBaselines.count == expected + 1)
      let presented = authenticationEvents.filter { $0["event"] as? String == "presented" }.count
      let resolved = authenticationEvents.filter { $0["event"] as? String == "resolved" }.count
      precondition(keychain.reads == passphraseSigningReadBaselines[expected]
        && presented == keychain.reads && resolved == keychain.reads
        && sharedRouteReviewCalls == expected + 1)
      passphraseSigningReviews.append([
        "authenticationPresented": presented, "authenticationResolved": resolved,
        "protectedReads": keychain.reads, "reviewNativeCalls": sharedRouteReviewCalls,
        "reviewProtectedReads": keychain.reads - passphraseSigningReadBaselines[expected],
        "reviewPacketPresent": result["review"] != nil,
      ])
    }
    IOSSigningFaultE2E.observeSharedSpendEvent(event)
    writeEvidence()
  }


  static func recordSharedSpendCameraStop(handle: String, wasRunning: Bool, confirmed: Bool) {
    sourcePartBoundary?.recordCameraStop(handle: handle, confirmed: confirmed)
    intakeBudget?.recordCameraStop(handle: handle, confirmed: confirmed)
    byteBoundary?.recordCameraStop(handle: handle, confirmed: confirmed)
    precondition(Thread.isMainThread && sharedSpendCameraStops.count < 8)
    sharedSpendCameraStops.append([
      "handle": handle, "wasRunning": wasRunning, "confirmed": confirmed,
    ])
    writeEvidence()
  }

  static func beginAuthentication() -> Int {
    precondition(Thread.isMainThread)
    authenticationSequence += 1
    let sequence = authenticationSequence
    authenticationEvents.append(["sequence": sequence, "event": "presented"])
    IOSSigningFaultE2E.authenticationPresented(sequence: sequence)
    writeEvidence()
    return sequence
  }

  static func recordAuthentication(sequence: Int, source: String, accepted: Bool) {
    let append = {
      precondition(authenticationEvents.count < 24)
      authenticationEvents.append([
        "sequence": sequence, "event": accepted ? "resolved" : "lateIgnored",
        "source": source,
      ])
      IOSSigningFaultE2E.authenticationResolved(
        sequence: sequence, source: source, accepted: accepted)
      writeEvidence()
    }
    if Thread.isMainThread { append() } else { DispatchQueue.main.async(execute: append) }
  }

  static func flushEvidence() { writeEvidence() }

  private static let passphraseCapturePhases = [
    "restored", "mismatch", "denied", "opened", "account", "firstReview",
    "signingDenied", "secondReview", "signed", "closed",
  ]

  private static func installPassphraseObservers() {
    guard !passphraseObserversInstalled else { return }
    passphraseObserversInstalled = true
    for phase in passphraseCapturePhases {
      CFNotificationCenterAddObserver(
        CFNotificationCenterGetDarwinNotifyCenter(), nil,
        iosPassphraseE2ENotificationCallback,
        "com.keplr.vizor.vault.passphrase-e2e.capture-\(phase)" as CFString,
        nil, .deliverImmediately)
    }
    for name in [
      "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture-primary",
      "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture-confirmation",
      "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture-mismatch-confirmation",
      "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase-primary",
      "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase-confirmation",
      "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase-mismatch-confirmation",
    ] {
      CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil,
        iosPassphraseE2ENotificationCallback, name as CFString, nil, .deliverImmediately)
    }
  }

  // The UI actor focuses each public field separately. Literal newline is
  // text insertion, not a substitute for pressing the keyboard's Next key.
  private static func fillExtraWordPublicFixture(value: String, notification: String) {
    guard let root = NativeBridge.shared.selectedAuthorizationPresentationSource()?.viewIfLoaded?.window else {
      preconditionFailure("Public input host is absent")
    }
    func visit(_ view: UIView) -> UIKeyInput? {
      if view.isFirstResponder, let input = view as? UIKeyInput { return input }
      return view.subviews.lazy.compactMap { visit($0) }.first
    }
    guard let input = visit(root), !input.hasText else {
      preconditionFailure("Public input requires an empty focused field")
    }
    input.insertText(value)
    CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName("\(notification)-written" as CFString), nil, nil, true)
  }

  fileprivate static func handlePassphraseNotification(_ name: CFNotificationName?) {
    guard passphraseE2E || IOSSigningRoundE2E.usesHiddenContext,
          let raw = name?.rawValue as String? else { return }
    let prefix = "com.keplr.vizor.vault.passphrase-e2e.capture-"
    let publicInputs = [
      "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture-primary": " public café passphrase ",
      "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture-confirmation": " public café passphrase ",
      "com.keplr.vizor.vault.passphrase-e2e.fill-public-fixture-mismatch-confirmation": " public cafe passphrase ",
      "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase-primary": "Café",
      "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase-confirmation": "Café",
      "com.keplr.vizor.vault.signing-round-e2e.fill-nfkd-passphrase-mismatch-confirmation": "Cafe\u{301}",
    ]
    if let value = publicInputs[raw] {
      DispatchQueue.main.async { fillExtraWordPublicFixture(value: value, notification: raw) }
      return
    }
    guard passphraseE2E else { return }
    guard raw.hasPrefix(prefix) else { return }
    let phase = String(raw.dropFirst(prefix.count))
    let allowed = passphraseCapturePhases
    guard allowed.contains(phase) else { preconditionFailure("Unexpected passphrase E2E phase") }
    DispatchQueue.main.async {
      guard passphraseEvidence.count < allowed.count,
            !passphraseEvidence.contains(where: { $0["phase"] as? String == phase }) else {
        preconditionFailure("Duplicate passphrase E2E phase")
      }
      var state = vault_passphrase_context_status()
      passphraseEvidence.append([
        "phase": phase,
        "protectedReads": keychain.reads,
        "authenticationPresented": authenticationEvents.filter {
          $0["event"] as? String == "presented"
        }.count,
        "authenticationResolved": authenticationEvents.filter {
          $0["event"] as? String == "resolved"
        }.count,
        "authenticationSources": authenticationEvents.compactMap {
          $0["event"] as? String == "resolved" ? $0["source"] as? String : nil
        },
        "contextStatus": Int(state.status),
        "contextKind": Int(state.kind),
      ])
      writeAtomicJSON([
        "schema": "vault.ios-passphrase-app-e2e.v1",
        "syntheticCustodyOnly": true,
        "systemAuthenticationExercised": false,
        "phases": passphraseEvidence,
      ], to: passphraseEvidenceFile)
      CFNotificationCenterPostNotification(
        CFNotificationCenterGetDarwinNotifyCenter(),
        CFNotificationName("\(raw)-written" as CFString), nil, nil, true)
    }
  }

  static func authorizePublicFixture() -> (OSStatus, Bool) {
    IOSAppE2EAuthentication(denialStatus: errSecAuthFailed).authorize()
  }

  private static func markerSnapshot() -> Data? {
    let path = IOSFileVaultExpectations.forApp().directory.appendingPathComponent("vault.expected")
    var info = stat()
    if lstat(path.path, &info) == -1 { precondition(errno == ENOENT); return nil }
    precondition(info.st_mode & S_IFMT == S_IFREG && info.st_size == 16)
    return try! Data(contentsOf: path)
  }

  static func retirementPrepared(id: String) {
    precondition(!Thread.isMainThread)
    let snapshot = RetirementSnapshot(record: keychain.fixtureSnapshot(), marker: markerSnapshot(),
      reads: keychain.reads, removals: keychain.removals)
    DispatchQueue.main.async {
      precondition(retirementSnapshots[id] == nil && retirementTerminals[id] == nil && retirementReceipts.count < 4)
      retirementSnapshots[id] = snapshot
    }
  }

  static func retirementReceipt(id: String, status: IOSVaultRetirementStatus) {
    precondition(Thread.isMainThread)
    if status == .absent { return }
    if let terminal = retirementTerminals[id] { precondition(terminal == status); return }
    let before = retirementSnapshots.removeValue(forKey: id)!
    let record = keychain.fixtureSnapshot(), marker = markerSnapshot()
    retirementReceipts.append(["status": status.rawValue, "protectedReadsBefore": before.reads,
      "protectedReadsAfter": keychain.reads, "removalsBefore": before.removals, "removalsAfter": keychain.removals,
      "creations": keychain.creations, "preconfirmBytesUnchanged": before.record == record && before.marker == marker,
      "custodyAbsent": record == nil, "expectationAbsent": marker == nil])
    retirementTerminals[id] = status; writeEvidence()
  }

  static func record(_ data: Data, index: Int) {
    precondition(Thread.isMainThread && data.count <= 128 * 1024)
    let response = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
    if let intakeBudget {
      intakeBudget.recordNativeResponse(response, captureIndex: index)
      writeEvidence()
      return
    }
    if let byteBoundary {
      byteBoundary.recordNativeResponse(response, captureIndex: index)
      writeEvidence()
      return
    }
    let handle = captures[index]["handle"] as! String
    if intakeFault == nil {
      precondition(response["ok"] as? Bool == true && response["handle"] as? String == handle)
    } else if response["ok"] as? Bool == true {
      precondition(response["handle"] as? String == handle)
    } else {
      precondition(Set(response.keys) == ["ok", "error"]
        && response["ok"] as? Bool == false
        && ["camera_native", "camera_inactive"].contains(response["error"] as? String))
    }
    var responses = captures[index]["responses"] as! [[String: Any]]
    precondition(responses.count < (sourcePartBoundary == nil ? 128 : 256))
    responses.append(response)
    captures[index]["responses"] = responses
    intakeFault?.recordCameraResponse(response, captureIndex: index, handle: handle)
    if response["review"] != nil { captures[index]["final"] = response }
    writeEvidence()
    if let twoApp, response["review"] != nil {
      twoApp.state = "review_ready"
      writeTwoAppResult()
    }
  }

  static func recordViewingRouteNativeCall(signing: Bool) {
    guard viewingRouteE2E else { return }
    precondition(!Thread.isMainThread)
    DispatchQueue.main.sync {
      if signing { sharedRouteFinishCalls += 1 } else { sharedRouteReviewCalls += 1 }
    }
  }


  static func recordSigningResponse(_ response: UnsafeBufferPointer<UInt8>) {
    precondition(!Thread.isMainThread && (1...1536).contains(response.count))
    // This public-fixture response is evidence from the real C signer. The
    // production coordinator still exclusively owns and clears its raw buffer.
    try! Data(buffer: response).write(to: signedResponse, options: [.atomic])
    let responseCount = response.count
    let digest = SHA256.hash(data: Data(buffer: response)).map { String(format: "%02x", $0) }.joined()
    DispatchQueue.main.async {
      if sharedRouteCase != nil {
        precondition(sharedRouteAfterSign == nil)
        sharedRouteAfterSign = [
          "authenticationPresented": authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
          "authenticationResolved": authenticationEvents.filter { $0["event"] as? String == "resolved" }.count,
          "protectedReads": keychain.reads,
          "reviewProtectedReads": sharedRouteBeforeSlide?["protectedReads"] ?? -1,
          "signProtectedReads": keychain.reads - (sharedRouteBeforeSlide?["protectedReads"] as? Int ?? -1),
          "finishCalls": sharedRouteFinishCalls, "responsePresent": responseCount > 0,
        ]
      }
      if ordinaryViewingE2E {
        precondition(ordinaryViewingAfterSign == nil && ordinaryViewingReviews.count == 3)
        ordinaryViewingAfterSign = [
          "authenticationPresented": authenticationEvents.filter { $0["event"] as? String == "presented" }.count,
          "authenticationResolved": authenticationEvents.filter { $0["event"] as? String == "resolved" }.count,
          "protectedReads": keychain.reads,
          "priorAttemptProtectedReads": ordinaryViewingReviews.last?["protectedReads"] ?? -1,
          "reviewProtectedReads": ordinaryViewingReviews.last?["reviewProtectedReads"] ?? -1,
          "signProtectedReads": keychain.reads - (ordinaryViewingReviews.last?["protectedReads"] as? Int ?? -1),
          "reviewNativeCalls": sharedRouteReviewCalls, "finishCalls": sharedRouteFinishCalls,
          "responsePresent": responseCount > 0,
        ]
      }
      if passphraseE2E {
        precondition(passphraseSigningAfterSign == nil && passphraseSigningReviews.count == 2)
        passphraseSigningAfterSign = [
          "authenticationPresented": authenticationEvents.filter {
            $0["event"] as? String == "presented"
          }.count,
          "authenticationResolved": authenticationEvents.filter {
            $0["event"] as? String == "resolved"
          }.count,
          "protectedReads": keychain.reads,
          "priorAttemptProtectedReads": passphraseSigningReviews.last?["protectedReads"] ?? -1,
          "reviewProtectedReads": passphraseSigningReviews.last?["reviewProtectedReads"] ?? -1,
          "signProtectedReads": keychain.reads
            - (passphraseSigningReviews.last?["protectedReads"] as? Int ?? -1),
          "reviewNativeCalls": sharedRouteReviewCalls, "finishCalls": sharedRouteFinishCalls,
          "responsePresent": responseCount > 0,
        ]
      }
      writeEvidence()
      if let twoApp {
        twoApp.nativeResponseBytes = responseCount
        twoApp.nativeResponseSha256 = digest
        twoApp.state = "native_response"
        writeTwoAppResult()
        beginTwoAppHandoffPolling()
      }
    }
  }


  private static func markTwoAppResponseVisible() {
    guard let twoApp, twoApp.state == "native_response", twoApp.nativeResponseSha256 != nil else {
      preconditionFailure("Two-app response visibility was signalled before native output")
    }
    twoApp.state = "signed_response"
    writeTwoAppResult()
    postTwoApp("response-visible-written")
  }

  private static func beginTwoAppHandoffPolling() {
    guard let twoApp, !twoApp.handoffPolling, let expectedHash = twoApp.nativeResponseSha256 else { return }
    twoApp.handoffPolling = true
    let responseDate = Date()
    DispatchQueue.global(qos: .userInitiated).async {
      let handoff = twoApp.directory.appendingPathComponent("handoff-complete.json")
      let deadline = Date().addingTimeInterval(115)
      while !FileManager.default.fileExists(atPath: handoff.path) && Date() < deadline {
        Thread.sleep(forTimeInterval: 0.05)
      }
      var failure: String?
      do {
        let data = try readBoundedRegularFile(handoff, maximum: 4096, newerThan: responseDate)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let object,
              Set(object.keys) == ["schema", "syntheticOnly", "namespace", "responseSha256"],
              object["schema"] as? String == "vizor.offline-ordinary-handoff-complete.v1",
              object["syntheticOnly"] as? Bool == true,
              object["namespace"] as? String == twoApp.namespace,
              object["responseSha256"] as? String == expectedHash else {
          throw TwoAppInputError.code("invalid_handoff")
        }
      } catch let error as TwoAppInputError { failure = error.value }
      catch { failure = "invalid_handoff" }
      DispatchQueue.main.async {
        if let failure {
          twoApp.state = "handoff_rejected"; twoApp.failure = failure; writeTwoAppResult(); postTwoApp("handoff-rejected")
        } else {
          twoApp.state = "handoff_accepted"; twoApp.failure = nil; writeTwoAppResult(); postTwoApp("handoff-accepted")
        }
      }
    }
  }

  private static func completeTwoAppFlow() {
    guard let twoApp, twoApp.state == "handoff_accepted" else {
      preconditionFailure("Two-app completion was requested before bound handoff")
    }
    twoApp.state = "complete"
    writeTwoAppResult()
    postTwoApp("complete-written")
  }

  fileprivate enum TwoAppInputError: Error {
    case code(String)
    var value: String {
      switch self { case .code(let value): return value }
    }
  }

  private static func readBoundedRegularFile(_ url: URL, maximum: Int, newerThan minimumDate: Date) throws -> Data {
    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { throw TwoAppInputError.code("missing_or_unsafe_file") }
    defer { close(descriptor) }
    var before = stat(), after = stat()
    guard fstat(descriptor, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_nlink == 1,
          before.st_size > 0, before.st_size <= maximum else { throw TwoAppInputError.code("invalid_file") }
    let modified = Date(timeIntervalSince1970: TimeInterval(before.st_mtimespec.tv_sec)
      + TimeInterval(before.st_mtimespec.tv_nsec) / 1_000_000_000)
    guard modified >= minimumDate else { throw TwoAppInputError.code("stale_file") }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
    let data = try handle.readToEnd() ?? Data()
    guard data.count == Int(before.st_size), data.count <= maximum, fstat(descriptor, &after) == 0,
          before.st_dev == after.st_dev, before.st_ino == after.st_ino, before.st_size == after.st_size,
          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else {
      throw TwoAppInputError.code("changed_file")
    }
    return data
  }

  private static func writeTwoAppResult() {
    guard let twoApp else { return }
    var result: [String: Any] = ["schema": "vault.two-app.signer-result.v1", "syntheticOnly": true,
      "namespace": twoApp.namespace, "state": twoApp.state, "captures": captures,
      "protectedReads": keychain.reads, "nativeCreations": keychain.creations]
    if let failure = twoApp.failure { result["failure"] = failure }
    if let bytes = twoApp.nativeResponseBytes, let digest = twoApp.nativeResponseSha256 {
      result["nativeResponse"] = ["bytes": bytes, "sha256": digest]
    }
    writeAtomicJSON(result, to: twoApp.directory.appendingPathComponent("result.json"))
  }

  private static var previewFixtureEvents: [[String: Any]] = []
  static func recordPreviewFixture(_ phase: String, purpose: String) {
    IOSFirstScanProbe.record("preview", ["phase": phase, "purpose": purpose])
    guard previewFixtureEvents.count < 128 else { return }
    previewFixtureEvents.append(["phase": phase, "purpose": purpose])
    writeAtomicJSON([
      "schema": "vault.ios-preview-fixture.v1", "syntheticOnly": true,
      "events": previewFixtureEvents,
    ], to: evidence.deletingLastPathComponent().appendingPathComponent("vault-preview-fixture-evidence.json"))
  }

  private static func writeAtomicJSON(_ value: [String: Any], to url: URL) {
    let data = try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    precondition(data.count <= 512 * 1024)
    try! data.write(to: url, options: [.atomic])
  }

  private static func writeEvidence() {

    precondition(Thread.isMainThread)
    if IOSR3RecoveryRelay.enabled {
      writeAtomicJSON(IOSR3RecoveryRelay.evidence, to: evidence)
      return
    }
    if IOSCreationModeE2E.enabled {
      writeAtomicJSON([
        "schema": "vault.ios-create-mode-app.v1", "syntheticCustodyOnly": true,
        "runId": IOSCreationModeE2E.runId, "nonce": IOSCreationModeE2E.nonce,
        "phase": IOSCreationModeE2E.phase, "processId": ProcessInfo.processInfo.processIdentifier,
        "draftSource": IOSCreationModeE2E.resuming
          ? "native restored public BIP39 vector"
          : "native generated draft",
        "productionCreateExercised": true, "systemKeychainExercised": false,
        "createDraftCalls": IOSCreationModeE2E.createDraftCalls,
        "restoreDraftCalls": IOSCreationModeE2E.restoreDraftCalls,
        "storeCommits": keychain.creations, "protectedReads": keychain.reads,
        "removals": keychain.removals, "authenticationEvents": authenticationEvents,
        "addressCaptures": addressCaptures,
        "signingOperations": sharedSpendEvents.count + captures.count,
      ], to: IOSCreationModeE2E.evidence(IOSCreationModeE2E.phase))
      return
    }
    if let intakeFault {
      guard let object = intakeFault.evidenceObject() else { return }
      writeAtomicJSON(object, to: intakeFaultEvidence)
      return
    }
    if let sourcePartBoundary {
      guard let object = sourcePartBoundary.evidenceObject() else { return }
      writeAtomicJSON(object, to: sourcePartBoundaryEvidence)
      return
    }
    if let intakeBudget {
      guard let object = intakeBudget.evidenceObject() else { return }
      writeAtomicJSON(object, to: intakeBudgetEvidence)
      return
    }
    if let byteBoundary {
      guard let object = byteBoundary.evidenceObject() else { return }
      writeAtomicJSON(object, to: byteBoundaryEvidence)
      return
    }
    var object: [String: Any] = [
      "schema": IOSSigningRoundE2E.enabled ? "vault.ios-signing-round-app-e2e.v2"
        : ordinaryViewingE2E ? "vault.ios-shared-spend-app-e2e.v2"
        : passphraseE2E ? "vault.ios-passphrase-signing-app-e2e.v1"
        : IOSUnifiedScanE2E.supplement ? "vault.ios-unified-scan-supplement.v2"
        : sharedRouteCase == nil ? "vault.ios-app-review.v1" : "vault.ios-shared-route-app-e2e.v2",
      "captures": captures, "addressCaptures": addressCaptures,
      "sharedSpendEvents": sharedSpendEvents, "sharedSpendCameraStops": sharedSpendCameraStops,
      "sharedSpendRenderEvents": sharedSpendRenderEvents,
      "authenticationEvents": authenticationEvents,
      "nativeCreations": keychain.creations, "protectedReads": keychain.reads,
      "corruptFixtureReads": keychain.corruptReads,
      "postFaultCustody": postFaultCustody,
      "retirementReceipts": retirementReceipts, "retirementEmptyObservations": retirementEmptyObservations,
      "cameraAuthorization": AVCaptureDevice.authorizationStatus(for: .video).rawValue,
    ]
    if IOSSigningRoundE2E.enabled {
      object["signingRound"] = IOSSigningRoundE2E.evidence()
      if IOSSystemKeychainE2E.enabled {
        object["systemKeychainE2E"] = IOSSystemKeychainE2E.evidence
        object["nativeCreations"] = IOSSystemKeychainE2E.keychain.additions
        object["protectedReads"] = IOSSystemKeychainE2E.keychain.protectedReads
        object["syntheticOnly"] = [
          "decoded camera frames", "logical camera lifecycle events",
        ]
      } else {
        object["syntheticOnly"] = [
          "vault custody", "public fixture passcode", "decoded camera frames",
          "logical camera lifecycle events",
        ]
      }
      object["network"] = "testnet"
    }
    if IOSUnifiedScanE2E.supplement {
      object["syntheticOnly"] = ["decoded camera frames", "logical camera lifecycle events"]
      object["unifiedHandoffs"] = IOSUnifiedScanE2E.records
      object["unifiedExits"] = IOSUnifiedScanE2E.exits
    }
    if sharedRouteCase != nil {
      object["viewingStatusBeforeScan"] = sharedRouteViewingStatus.map { Int($0) as Any } ?? NSNull()
      object["beforeSlide"] = sharedRouteBeforeSlide.map { $0 as Any } ?? NSNull()
      object["afterSign"] = sharedRouteAfterSign.map { $0 as Any } ?? NSNull()
    }
    if ordinaryViewingE2E {
      object["viewingStatusBeforeScans"] = ordinaryViewingStatuses
      object["scanResults"] = ordinaryViewingScanResults
      object["reviewCheckpoints"] = ordinaryViewingReviews
      object["afterSign"] = ordinaryViewingAfterSign.map { $0 as Any } ?? NSNull()
    }
    if passphraseE2E {
      object["passphraseNativeReviews"] = passphraseNativeReviews
      object["passphraseReviewCheckpoints"] = passphraseSigningReviews
      object["passphraseAfterSign"] = passphraseSigningAfterSign.map { $0 as Any } ?? NSNull()
    }
    let bytes = try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    precondition(bytes.count <= 256 * 1024)
    try! bytes.write(to: evidence, options: [.atomic])
  }
}

private struct IOSAppE2ESessions: IOSVaultNativeSessions {
  func viewingInstallBegin() -> VaultViewingInstallResult {
    let result = vault_viewing_install_begin()
    IOSAppE2E.recordColdViewingNative(action: "begin", status: result.status)
    return result
  }
  func viewingInstallPrepare(
    _ install: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>
  ) -> UInt32 {
    let status = vault_custody_viewing_install_prepare(
      install, protected.baseAddress, protected.count)
    IOSAppE2E.recordColdViewingNative(action: "prepare", status: status)
    return status
  }
  func viewingInstallCommit(_ install: VaultNativeToken) -> UInt32 {
    let status = vault_viewing_install_commit(install)
    IOSAppE2E.recordColdViewingNative(action: "commit", status: status)
    return status
  }
  func viewingInstallCancel(_ install: VaultNativeToken) -> UInt32 {
    let status = vault_viewing_install_cancel(install)
    IOSAppE2E.recordColdViewingNative(action: "cancel", status: status)
    return status
  }


  func beginAccountExport(_ kind: IOSAccountExportKind, _ intent: UnsafeBufferPointer<UInt8>) -> VaultNativeLeaseResult {
    vault_custody_export_begin(kind.rawValue, intent.baseAddress, intent.count)
  }
  func finishAccountExport(_ lease: VaultNativeToken) -> VaultNativeFinishResult {
    let result = vault_custody_export_finish(lease)
    IOSCanonicalPairedE2E.recordPairingExport(result)
    return result
  }
  func cancelAccountExport(_ lease: VaultNativeToken) -> UInt32 {
    vault_custody_export_cancel(lease)
  }
  func renderAccount(_ pairing: UnsafeBufferPointer<UInt8>) -> VaultNativeDisplayResult {
    let result = vault_custody_render_account(pairing.baseAddress, pairing.count)
    IOSCanonicalPairedE2E.recordPairingRender(result)
    return result
  }


  func reviewRound(_ review: VaultNativeToken) -> VaultRoundReviewResult {
    let result = vault_custody_round_review(review)
    IOSCanonicalPairedE2E.recordReview(result)
    if IOSSigningRoundE2E.enabled {
      IOSSigningRoundE2E.recordReview(
        protectedReads: IOSAppE2E.signingProtectedReads, result: result)
    }
    return result
  }
  func preparedReviewRound(_ candidate: VaultNativeToken) -> VaultRoundReviewResult {
    let result = vault_round_prepared_review(candidate)
    IOSCanonicalPairedE2E.recordReview(result)
    if IOSSigningRoundE2E.enabled {
      IOSSigningRoundE2E.recordReview(
        protectedReads: IOSAppE2E.signingProtectedReads, result: result)
    }
    return result
  }
  func approveRound(
    _ review: VaultNativeToken, _ binding: UnsafeBufferPointer<UInt8>
  ) -> VaultRoundLeaseResult {
    IOSAppE2E.recordSourcePartNativeAction(approval: true)
    let result = vault_round_approve(review, binding.baseAddress, binding.count, IOSMonotonicClock.milliseconds())
    IOSCanonicalPairedE2E.recordApproval(result)
    if IOSSigningRoundE2E.enabled {
      IOSSigningRoundE2E.recordApproval(
        protectedReads: IOSAppE2E.signingProtectedReads, result: result)
    }
    return result
  }
  func finishRound(
    _ lease: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>
  ) -> VaultRoundResponseResult {
    IOSAppE2E.recordSourcePartNativeAction(approval: false)
    let result = vault_custody_round_finish(lease, protected.baseAddress, protected.count, IOSMonotonicClock.milliseconds())
    IOSAppE2E.recordSourcePartRoundResponse(result)
    IOSCanonicalPairedE2E.recordFinish(result)
    if IOSSigningRoundE2E.enabled {
      let authenticationCounts = IOSAppE2E.signingRoundAuthenticationCounts()
      IOSSigningRoundE2E.recordFinish(
        protectedReads: IOSAppE2E.signingProtectedReads,
        authenticationPresented: authenticationCounts.presented,
        authenticationResolved: authenticationCounts.resolved,
        result: result)
    }
    return result
  }
  func redisplayRound(_ response: VaultRoundResponseHandle) -> VaultRoundDisplayResult {
    let result = vault_round_redisplay(response, IOSMonotonicClock.milliseconds())
    IOSCanonicalPairedE2E.recordRedisplay(result, response: response)
    if IOSSigningRoundE2E.enabled {
      IOSSigningRoundE2E.recordRedisplay(
        protectedReads: IOSAppE2E.signingProtectedReads, result: result)
    }
    return result
  }
  func beginPhrase() -> VaultPhraseBeginResult { vault_phrase_reveal_begin() }

  func revealPhrase(_ handle: VaultNativeToken, _ protected: UnsafeBufferPointer<UInt8>, _ output: UnsafeMutableBufferPointer<UInt8>) -> UInt32 {
    let status = vault_custody_reveal_phrase(handle, protected.baseAddress, protected.count, output.baseAddress, output.count)
    IOSBasicRecoveryGate.recordPhraseDisclosure(status)
    return status
  }
  func abortDraft(_ token: VaultNativeToken) -> UInt32 { vault_custody_abort(token) }

  func cancelHandle(_ handle: VaultNativeToken) -> UInt32 { vault_native_cancel_handle(handle) }
  func reset() -> Bool { IOSNativeOwner.reset() }
}

final class IOSAppE2EKeychain: IOSVaultKeychain {
  private let lock = NSLock()
  private var records: [String: Data] = [:]
  private var attributesByAccount: [String: [String: Any]] = [:]
  private var usesWalletRoot: Bool { IOSAppE2E.usesWalletRoot }
  private var selectedAccount: String {
    usesWalletRoot
      ? IOSWalletRootIdentity.bound.account : IOSVaultIdentity.bound.account
  }
  private var queryIdentity: [String: Any] {
    usesWalletRoot
      ? IOSWalletRootQueries.identity() : IOSVaultQueries.identity()
  }
  private var payloadBytes: Int {
    usesWalletRoot
      ? IOSWalletRootQueries.recordBytes : IOSVaultQueries.payloadBytes
  }
  private var record: Data? {
    get { records[selectedAccount] }
    set { records[selectedAccount] = newValue }
  }
  private var metadata: [String: Any]? {
    get { attributesByAccount[selectedAccount] }
    set { attributesByAccount[selectedAccount] = newValue }
  }
  private var creationCount = 0
  private var resumedCreations = 0
  var processAdditions: Int { creations - resumedCreations }
  private var readCount = 0
  private var corruptReadCount = 0
  private var removalCount = 0
  private let persistedFixture: URL?

  init() {
    if IOSSigningRoundE2E.enabled { persistedFixture = nil; return }
    if IOSCreationModeE2E.enabled {
      let url = IOSCreationModeE2E.fixture
      persistedFixture = url
      guard IOSCreationModeE2E.resuming else { return }
      guard let bytes = try? Data(contentsOf: url), bytes.count == payloadBytes else {
        preconditionFailure("Missing durable public creation-mode fixture")
      }
      installPersistedPublicRecord(bytes)
      return
    }
    guard iosPresentationE2EEnabled else { persistedFixture = nil; return }
    let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("vault-presentation-public-vault.bin")
    persistedFixture = url
    if iosPresentationE2EFresh {
      try? FileManager.default.removeItem(at: url)
      return
    }
    guard iosPresentationE2EResuming,
          let bytes = try? Data(contentsOf: url), bytes.count == payloadBytes else {
      preconditionFailure("Missing durable public presentation fixture")
    }
    installPersistedPublicRecord(bytes)
    creationCount = 1
    resumedCreations = creationCount
  }

  private func installPersistedPublicRecord(_ bytes: Data) {
    // Only the canonical custody domain is recognized, regardless of the
    // selected transaction fixture. This is public synthetic custody only.
    precondition(bytes.count == payloadBytes)
    if !usesWalletRoot { precondition(bytes[10] == 1) }
    records[selectedAccount] = bytes
    attributesByAccount[selectedAccount] = fixtureMetadata()
  }

  private func fixtureMetadata() -> [String: Any] {
    if usesWalletRoot {
      var values = IOSWalletRootQueries.identity()
      values.removeValue(forKey: kSecUseAuthenticationContext as String)
      values[kSecAttrGeneric as String] = IOSWalletRootIdentity.bound.marker
      values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      return values
    }
    let identity = IOSVaultIdentity.bound
    var values = IOSVaultQueries.identity(identity)
    values[kSecAttrGeneric as String] = identity.marker
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    return values
  }

  private func persist(_ value: Data?) {
    guard let persistedFixture else { return }
    if let value { try! value.write(to: persistedFixture, options: [.atomic]) }
    else { try? FileManager.default.removeItem(at: persistedFixture) }
  }
  var removals: Int { lock.lock(); defer { lock.unlock() }; return removalCount }
  var creations: Int { lock.lock(); defer { lock.unlock() }; return creationCount }
  var reads: Int { lock.lock(); defer { lock.unlock() }; return readCount }
  var corruptReads: Int { lock.lock(); defer { lock.unlock() }; return corruptReadCount }
  func fixtureSnapshot() -> Data? { lock.lock(); defer { lock.unlock() }; return record }
  var hasCorruptFixture: Bool {
    lock.lock(); defer { lock.unlock() }
    return record?.count == 80 && record?.allSatisfy({ $0 == 255 }) == true
  }

  func add(_ query: CFDictionary) -> OSStatus {
    lock.lock(); defer { lock.unlock() }
    var values = query as! [String: Any]
    guard let account = values[kSecAttrAccount as String] as? String else { return errSecParam }
    guard records[account] == nil else { return errSecDuplicateItem }
    guard let value = values.removeValue(forKey: kSecValueData as String),
          CFGetTypeID(value as CFTypeRef) == CFDataGetTypeID() else { return errSecParam }
    let bytes = value as! CFData
    guard CFDataGetLength(bytes) == payloadBytes, let pointer = CFDataGetBytePtr(bytes) else { return errSecParam }
    records[account] = Data(bytes: pointer, count: payloadBytes)
    if usesWalletRoot {
      let context = values.removeValue(forKey: kSecUseAuthenticationContext as String)
      precondition((context as? LAContext)?.interactionNotAllowed == true)
    } else {
      precondition(values[kSecUseAuthenticationContext as String] == nil)
    }
    precondition(values[kSecAttrAccessControl as String] == nil)
    values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    attributesByAccount[account] = values
    creationCount += 1
    persist(record)
    return errSecSuccess
  }

  func copy(_ query: CFDictionary) -> (OSStatus, CFTypeRef?) {
    let values = query as! [String: Any]
    let attributesRequested = values[kSecReturnAttributes as String] as? Bool == true
    let dataRequested = values[kSecReturnData as String] as? Bool == true
    let inventory = attributesRequested && !dataRequested
    // Both fixture domains observe inventory through a noninteractive context.
    if usesWalletRoot || inventory {
      let context = values[kSecUseAuthenticationContext as String]
      precondition((context as? LAContext)?.interactionNotAllowed == true)
    } else {
      precondition(values[kSecUseAuthenticationContext as String] == nil)
    }
    precondition(values[kSecAttrAccessControl as String] == nil)
    lock.lock()
    let account = values[kSecAttrAccount as String] as? String ?? ""
    let data = records[account]
    let attributes = attributesByAccount[account]
    let identityKeys = queryIdentity.keys.filter {
      !usesWalletRoot || $0 != kSecUseAuthenticationContext as String
    }
    let matchesIdentity = attributes.map { attributes in
      identityKeys.allSatisfy { key in
        (values[key] as? NSObject)?.isEqual(attributes[key]) == true
      }
    } ?? false
    if matchesIdentity && !inventory { readCount += 1 }
    lock.unlock()
    guard matchesIdentity, let data, let attributes else { return (errSecItemNotFound, nil) }
    if inventory {
      return (errSecSuccess, attributes as CFDictionary)
    }
    precondition(attributesRequested && dataRequested)
    DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
    // Legacy protected-record reads required a worker; the current root
    // observation is explicitly noninteractive and can reconcile on the main queue.
    if !usesWalletRoot { precondition(!Thread.isMainThread) }
    IOSPhraseLifecycleE2E.protectedReadReturned()
    if IOSSigningFaultE2E.shouldCorruptProtectedRead() {
      let invalid = Data(repeating: 255, count: 80)
      lock.lock(); records[account] = invalid; corruptReadCount += 1; lock.unlock()
      DispatchQueue.main.async { IOSAppE2E.flushEvidence() }
      var result = attributes
      result[kSecValueData as String] = invalid as CFData
      return (errSecSuccess, result as CFDictionary)
    }
    IOSSigningFaultE2E.protectedReadSucceeded()
    var result = attributes
    result[kSecValueData as String] = data as CFData
    return (errSecSuccess, result as CFDictionary)
  }

  func delete(_ query: CFDictionary) -> OSStatus {
    let values = query as! [String: Any]
    let expectedKeys = Set(queryIdentity.keys)
    let actualKeys = Set(values.keys)
    if usesWalletRoot {
      precondition(actualKeys == expectedKeys ||
        actualKeys == expectedKeys.subtracting([kSecUseAuthenticationContext as String]))
    } else {
      precondition(actualKeys == expectedKeys)
    }
    precondition(queryIdentity.allSatisfy {
      (usesWalletRoot && $0.key == kSecUseAuthenticationContext as String) ||
        (values[$0.key] as? NSObject)?.isEqual($0.value) == true
    })
    lock.lock(); defer { lock.unlock() }
    removalCount += 1
    let account = values[kSecAttrAccount as String] as? String ?? ""
    guard records[account] != nil else { return errSecItemNotFound }
    records[account] = nil; attributesByAccount[account] = nil
    persist(nil)
    return errSecSuccess
  }
}

private enum IOSPhraseLifecycleE2E {
  private static let prefix = "com.keplr.vizor.vault.phrase-lifecycle-e2e."
  private static let condition = NSCondition()
  private static var releaseGeneration = 0
  private static var observers: [NSObjectProtocol] = []
  private static var events: [[String: Any]] = []
  private static weak var observedPhrase: UIViewController?
  private static var installed = false
  private static let trace = FileManager.default.urls(
    for: .documentDirectory, in: .userDomainMask
  )[0].appendingPathComponent("vault-phrase-lifecycle-e2e.json")
  static var enabled: Bool {
    ProcessInfo.processInfo.arguments.contains("--vault-phrase-lifecycle-e2e")
  }

  static func install() {
    guard enabled, !installed else { return }
    installed = true
    CFNotificationCenterAddObserver(
      CFNotificationCenterGetDarwinNotifyCenter(), nil,
      iosPhraseLifecycleE2ENotificationCallback,
      "\(prefix)release" as CFString, nil, .deliverImmediately)
    events = []
    writeTrace()
    for (name, event, signal) in [
      (UIScene.willDeactivateNotification, "sceneWillDeactivate", nil),
      (UIApplication.willResignActiveNotification, "applicationWillResignActive", "inactive"),
      (UIScene.didActivateNotification, "sceneDidActivate", nil),
      (UIApplication.didBecomeActiveNotification, "applicationDidBecomeActive", "active"),
      (UIApplication.didEnterBackgroundNotification, "applicationDidEnterBackground", "background"),
    ] {
      observers.append(NotificationCenter.default.addObserver(
        forName: name, object: nil, queue: .main
      ) { note in
        record(event, scene: note.object as? UIWindowScene)
        if let signal { post(signal) }
      })
    }
  }

  static func holdProtectedRead() {
    guard enabled else { return }
    condition.lock()
    let generation = releaseGeneration
    post("held")
    while generation == releaseGeneration { condition.wait() }
    condition.unlock()
  }

  static func release() {
    guard enabled else { return }
    condition.lock()
    releaseGeneration += 1
    condition.broadcast()
    condition.unlock()
  }

  static func protectedReadReturned() {
    guard enabled else { return }
    let recordReturn = {
      record("protectedReadReturned")
      post("returned")
    }
    if Thread.isMainThread { recordReturn() }
    else { DispatchQueue.main.sync(execute: recordReturn) }
  }

  @MainActor
  static func observeCaptureTrait(_ phrase: UIViewController) {
    guard enabled, observedPhrase !== phrase else { return }
    observedPhrase = phrase
    if #available(iOS 17.0, *) {
      phrase.registerForTraitChanges([UITraitSceneCaptureState.self]) {
        (_: UIViewController, _: UITraitCollection) in
        record("phraseSceneCaptureTraitChanged")
      }
    }
  }

  private static func post(_ phase: String) {
    CFNotificationCenterPostNotification(
      CFNotificationCenterGetDarwinNotifyCenter(),
      CFNotificationName("\(prefix)\(phase)" as CFString), nil, nil, true)
  }

  private static func record(_ event: String, scene: UIWindowScene? = nil) {
    precondition(Thread.isMainThread)
    guard events.count < 32 else { preconditionFailure("Phrase lifecycle trace overflow") }
    let phrase = phraseController()
    let targetScene = scene ?? phrase?.viewIfLoaded?.window?.windowScene
      ?? UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    var snapshot: [String: Any] = [
      "sequence": events.count + 1,
      "event": event,
      "applicationState": applicationState(UIApplication.shared.applicationState),
      "sceneState": sceneState(targetScene?.activationState),
      "phrasePresent": phrase != nil,
      "phraseAttached": phrase?.viewIfLoaded?.window != nil,
    ]
    if #available(iOS 17.0, *) {
      snapshot["phraseSceneCaptureState"] = captureState(
        phrase?.traitCollection.sceneCaptureState)
    } else {
      snapshot["phraseSceneCaptureState"] = "unavailable"
    }
    events.append(snapshot)
    writeTrace()
  }

  private static func phraseController() -> UIViewController? {
    NativeBridge.shared.hasPhrasePresentation ? NativeBridge.shared.selectedAuthorizationPresentationSource() : nil
  }

  private static func applicationState(_ state: UIApplication.State) -> String {
    switch state {
    case .active: return "active"
    case .inactive: return "inactive"
    case .background: return "background"
    @unknown default: return "unknown"
    }
  }

  private static func sceneState(_ state: UIScene.ActivationState?) -> String {
    switch state {
    case .foregroundActive: return "foregroundActive"
    case .foregroundInactive: return "foregroundInactive"
    case .background: return "background"
    case .unattached: return "unattached"
    case nil: return "absent"
    @unknown default: return "unknown"
    }
  }

  @available(iOS 17.0, *)
  private static func captureState(_ state: UISceneCaptureState?) -> String {
    switch state {
    case .active: return "active"
    case .inactive: return "inactive"
    case .unspecified: return "unspecified"
    case nil: return "absent"
    @unknown default: return "unknown"
    }
  }

  private static func writeTrace() {
    let payload: [String: Any] = [
      "schema": "vault.phrase-control-center-app-trace.v1",
      "publicSyntheticProtectedRead": true,
      "realOSAuthenticationEstablished": false,
      "events": events,
    ]
    let data = try! JSONSerialization.data(
      withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
    precondition(data.count <= 32 * 1024)
    try! data.write(to: trace, options: [.atomic])
  }
}

private func iosPhraseLifecycleE2ENotificationCallback(
  _: CFNotificationCenter?, _: UnsafeMutableRawPointer?, _: CFNotificationName?,
  _: UnsafeRawPointer?, _: CFDictionary?
) {
  IOSPhraseLifecycleE2E.release()
}

// SecItemCopyMatching normally blocks its worker. This synthetic replacement
// waits for a test UIAlert action and never presents or evaluates LAContext.
private final class IOSAppE2EAuthentication {
  private let denialStatus: OSStatus
  private let condition = NSCondition()
  private var status: OSStatus?
  private var corruptFixture = false
  private weak var alert: UIAlertController?
  private var fixtureWindow: UIWindow?
  private weak var previousWindow: UIWindow?
  private var observer: NSObjectProtocol?
  private var sequence = 0

  init(denialStatus: OSStatus = errSecUserCanceled) {
    self.denialStatus = denialStatus
  }

  private func resolvePresenter(from source: UIViewController) -> UIViewController? {
    source.presentedViewController == nil ? source : nil
  }

  func authorize() -> (OSStatus, Bool) {
    DispatchQueue.main.async {
      self.condition.lock(); let completed = self.status != nil; self.condition.unlock()
      guard !completed else { return }
      let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
      guard let source = NativeBridge.shared.selectedAuthorizationPresentationSource()
        ?? scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController else {
        self.finish(errSecNotAvailable); return
      }
      guard let presenter = self.resolvePresenter(from: source) else {
        self.finish(errSecNotAvailable); return
      }
      IOSPhraseLifecycleE2E.observeCaptureTrait(presenter)
      guard presenter.presentedViewController == nil, presenter.viewIfLoaded?.window != nil,
            !presenter.isBeingDismissed else { self.finish(errSecNotAvailable); return }
      guard let scene = source.viewIfLoaded?.window?.windowScene,
            scene.activationState == .foregroundActive else {
        self.finish(errSecNotAvailable); return
      }
      // A real OS prompt is above the application's native privacy cover. This
      // excluded fixture models that separate public surface without uncovering
      // Flutter or a suspended native word owner, and without another engine.
      let fixtureWindow = UIWindow(windowScene: scene)
      let fixturePresenter = UIViewController()
      fixtureWindow.rootViewController = fixturePresenter
      fixtureWindow.windowLevel = .alert + 1
      self.previousWindow = source.viewIfLoaded?.window
      self.fixtureWindow = fixtureWindow
      fixtureWindow.makeKeyAndVisible()
      let alert = UIAlertController(title: "Synthetic key access",
        message: "Public test fixture only. This is not OS authentication.", preferredStyle: .alert)
      alert.view.accessibilityIdentifier = "vault.test.auth.dialog"
      self.sequence = IOSAppE2E.beginAuthentication()
      alert.addAction(UIAlertAction(title: "Allow", style: .default) { _ in
        self.finish(errSecSuccess, source: "allow")
      })
      alert.addAction(UIAlertAction(title: "Allow after delay", style: .default) { _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
          self.finish(errSecSuccess, source: "delayedAllow")
        }
      })
      if IOSPhraseLifecycleE2E.enabled {
        alert.addAction(UIAlertAction(title: "Hold public read", style: .default) { _ in
          DispatchQueue.global(qos: .userInitiated).async {
            IOSPhraseLifecycleE2E.holdProtectedRead()
            self.finish(errSecSuccess, source: "heldPublicRead")
          }
        })
      }
      alert.addAction(UIAlertAction(title: "Return corrupt fixture", style: .destructive) { _ in
        self.finish(errSecSuccess, corruptFixture: true, source: "corruptFixture")
      })
      alert.addAction(UIAlertAction(title: "Deny", style: .cancel) { _ in
        self.finish(self.denialStatus, source: "deny")
      })
      self.alert = alert
      self.observer = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification,
        object: nil, queue: .main) { _ in
          self.finish(errSecUserCanceled, source: "background")
          alert.dismiss(animated: false)
        }
      fixturePresenter.present(alert, animated: false)
    }
    condition.lock()
    let deadline = Date().addingTimeInterval(40)
    while status == nil && condition.wait(until: deadline) {}
    let result = status ?? errSecUserCanceled
    let corrupted = corruptFixture
    condition.unlock()
    DispatchQueue.main.async {
      if let observer = self.observer { NotificationCenter.default.removeObserver(observer) }
      self.alert?.dismiss(animated: false)
      self.fixtureWindow?.isHidden = true
      self.fixtureWindow?.rootViewController = nil
      self.fixtureWindow = nil
      self.previousWindow?.makeKey()
      self.previousWindow = nil
    }
    return (result, corrupted)
  }

  func cancel() { finish(errSecUserCanceled, source: "retirementCancelled") }

  private func finish(_ value: OSStatus, corruptFixture: Bool = false, source: String = "unavailable") {
    condition.lock()
    let accepted = status == nil
    if accepted { status = value; self.corruptFixture = corruptFixture }
    condition.signal()
    condition.unlock()
    IOSAppE2E.recordAuthentication(sequence: sequence, source: source, accepted: accepted)
  }


}

/// A deterministic physical-session stand-in for the excluded simulator app.
/// It proves the shared-spend terminal waits for the platform stop callback.
private final class IOSAppE2ECameraFixture {
  private var running = false
  private(set) var lastStopWasRunning = false
  var isRunning: Bool { running }
  func start() {
    precondition(Thread.isMainThread && !running)
    running = true
  }
  func stop(_ completion: @escaping (Bool) -> Void) {
    precondition(Thread.isMainThread)
    let wasRunning = running
    lastStopWasRunning = wasRunning
    running = false
    DispatchQueue.main.async { completion(wasRunning) }
  }
}

final class IOSAppE2EQrFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger
  private let bridge: NativeBridge
  init(messenger: FlutterBinaryMessenger, bridge: NativeBridge) { self.messenger = messenger; self.bridge = bridge }
  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol { FlutterStandardMessageCodec.sharedInstance() }
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64, arguments: Any?) -> FlutterPlatformView {
    IOSAppE2EQrView(frame: frame, viewId: viewId, arguments: arguments, messenger: messenger, bridge: bridge)
  }
}

/// Excluded public raster input waits for actual UIKit attachment, never a sensor frame.
final class IOSAppE2EPreviewSurface: UILabel {
  private static let startupBudget: TimeInterval = 10
  private static let maximumSide = 1024
  private static let maximumPixels = 1024 * 1024
  private var ready: (() -> Void)?
  private var failed: (() -> Void)?
  private var allowed: (() -> Bool)?
  private var deadline: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []
  private var generation: UInt64 = 0
  private var scheduled = false

  private static func boundedSize(_ size: CGSize, scale: CGFloat) -> CGSize? {
    guard size.width.isFinite, size.height.isFinite, scale.isFinite,
          size.width > 0, size.height > 0, scale > 0 else { return nil }
    let requested = CGSize(width: ceil(size.width * scale), height: ceil(size.height * scale))
    guard requested.width.isFinite, requested.height.isFinite else { return nil }
    let factor = min(1, CGFloat(maximumSide) / max(requested.width, requested.height))
    let output = CGSize(width: max(1, floor(requested.width * factor)),
                        height: max(1, floor(requested.height * factor)))
    guard output.width * output.height <= CGFloat(maximumPixels) else { return nil }
    return output
  }

  func awaitReady(allowed: @escaping () -> Bool, ready: @escaping () -> Void,
                  failed: @escaping () -> Void) {
    cancelReady()
    self.allowed = allowed; self.ready = ready; self.failed = failed
    let ticket = generation
    let expiry = DispatchWorkItem { [weak self] in
      guard let self, self.generation == ticket else { return }
      let failure = self.failed
      self.cancelReady(); failure?()
    }
    deadline = expiry
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.startupBudget, execute: expiry)
    for name in [UIApplication.didBecomeActiveNotification, NativeBridge.custodyResumed] {
      observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
        [weak self] _ in self?.checkReady()
      })
    }
    setNeedsLayout(); checkReady()
  }

  override func didMoveToWindow() { super.didMoveToWindow(); checkReady() }
  override func layoutSubviews() { super.layoutSubviews(); checkReady() }

  private var attached: Bool {
    guard let window, window.windowScene?.activationState == .foregroundActive,
          UIApplication.shared.applicationState == .active,
          let root = window.rootViewController?.view, isDescendant(of: root),
          !isHidden, alpha == 1,
          Self.boundedSize(bounds.size, scale: 1) != nil else { return false }
    let rect = convert(bounds, to: window)
    return !rect.isEmpty && rect.width.isFinite && rect.height.isFinite && window.bounds.contains(rect)
  }

  private func checkReady() {
    guard ready != nil, !scheduled, attached, allowed?() == true else { return }
    scheduled = true
    let ticket = generation
    DispatchQueue.main.async { [weak self] in
      guard let self, self.generation == ticket else { return }
      self.scheduled = false
      guard self.attached, self.allowed?() == true else { return }
      let callback = self.ready
      self.cancelReady(); self.layer.displayIfNeeded(); callback?()
    }
  }

  func cancelReady() {
    generation &+= 1; scheduled = false
    deadline?.cancel(); deadline = nil
    observers.forEach(NotificationCenter.default.removeObserver); observers.removeAll()
    ready = nil; failed = nil; allowed = nil
  }

  deinit { cancelReady() }
}

final class IOSAppE2EQrView: NSObject, FlutterPlatformView {
  private let surface: IOSAppE2EPreviewSurface
  private let channel: FlutterMethodChannel
  private let bridge: NativeBridge
  private let unifiedCaptureOrigin: Bool
  private var admission: IOSCameraAdmission
  private var capture: Int
  private let addressCapture: Int?
  private let retiredAdmission: IOSCameraAdmission?
  private let retiredFrame: String?
  private var frames: [String] = []
  private var closed = false
  private var started = false
  private var sourceFenced = false
  private var unifiedStopConfirmed = false
  private var transferFaulted = false
  private var terminalCloseRequested = false
  private var unifiedContinuationFrames: [String] = []
  private var captureRecord: IOSCaptureCleanupRecord?
  private var releasedCaptureRootIdentity: IOSStableCaptureIdentity?
  private let cameraFixture = IOSAppE2ECameraFixture()
  private lazy var coordinator: IOSQrFrameCoordinator = IOSQrFrameCoordinator(submit: { [weak self] frame, completion in
    guard let self else { completion(IOSQrCameraResponse.error("camera_inactive")); return }
    let capture = self.capture
    let neutralSourcePart = IOSAppE2E.isSourcePartBoundaryEnabled && self.admission.purpose == .unified
    let record = self.captureRecord
    let ticket: IOSCaptureCleanupRecord.Ticket?
    if let record {
      guard let admitted = record.admit(.nativeWork, consumer: record.currentConsumer) else {
        completion(IOSQrCameraResponse.error("camera_inactive"))
        return
      }
      ticket = admitted
    } else {
      ticket = nil
    }
    self.bridge.submitScanFrame(admission: self.admission, fragment: frame) { response in
      if let record, let ticket { record.release(ticket) }
      if neutralSourcePart {
        IOSAppE2E.recordSourcePartNeutralCompletion(response)
      } else if IOSAppE2E.recordsIntakeFrameCompletions {
        IOSAppE2E.record(response, index: capture)
      }
      completion(response)
    }
  }, emit: { [weak self] response, delivered in
    guard let self else { delivered(); return }
    if self.unifiedCaptureOrigin,
       IOSQrCameraResponse.isUnifiedUnsupported(response) { IOSUnifiedScanE2E.unsupported() }
    IOSQrCameraResponse.routePlatformPublication(
      response, unifiedCaptureOrigin: self.unifiedCaptureOrigin, delivered: delivered
    ) { delivered in
      if !self.unifiedCaptureOrigin {
        IOSAppE2E.recordIntakeBudgetCameraEmission(response, captureIndex: self.capture)
        IOSAppE2E.recordByteBoundaryCameraEmission(response, captureIndex: self.capture)
        if self.addressCapture == nil && !IOSAppE2E.recordsIntakeFrameCompletions {
          IOSAppE2E.record(response, index: self.capture)
        }
      }
      self.channel.invokeMethod(
        "result", arguments: FlutterStandardTypedData(bytes: response),
        result: { _ in delivered() })
    }
  }, onResourceLimit: { [weak self] in
    guard let self else { return }
    _ = self.bridge.rejectSharedSpendCameraResource(self.admission)
  }, stop: { [weak self] in self?.closed = true }, stopAddress: { [weak self] completed in
    guard let self else { return }
    self.closed = true
    self.stopFixture { _ in
      // No sensor exists in this excluded view; only its exact stop gate is exercised.
      precondition(self.bridge.confirmAddressCameraStopped(self.admission))
      IOSAppE2E.addressStopped(self.addressCapture!)
      completed()
    }
  }, stopSharedSpend: { [weak self] stopped in
    guard let self else { return }
    if self.unifiedCaptureOrigin {
      guard let record = self.captureRecord else {
        preconditionFailure("Unified-origin selected capture lost its cleanup record")
      }
      self.terminalCloseRequested = true
      record.closeAndJoin(consumer: record.currentConsumer) { [weak self] result in
        DispatchQueue.main.async {
          guard let self, (try? result.get()) != nil,
                self.bridge.confirmSharedSpendCameraStopped(self.admission) else {
            self?.coordinator.invalidate()
            return
          }
          if IOSAppE2E.isSourcePartBoundaryEnabled {
            IOSAppE2E.recordSharedSpendCameraStop(
              handle: self.admission.handle,
              wasRunning: self.cameraFixture.lastStopWasRunning, confirmed: true)
          }
          stopped()
        }
      }
      return
    }
    IOSQrTerminalCameraStop.sharedSpend(
      stopPhysical: { completion in
        self.stopFixture { _ in completion() }
      },
      confirmStopped: { [weak self] in
        guard let self else { return false }
        return self.bridge.confirmSharedSpendCameraStopped(self.admission)
      },
      releaseOnFailure: { [weak self] in
        guard let self else { return }
        self.bridge.releaseCamera(self.admission)
      },
      completion: { [weak self] confirmed in
        guard let self else { return }
        self.closed = true
        IOSAppE2E.recordSharedSpendCameraStop(
          handle: self.admission.handle,
          wasRunning: self.cameraFixture.lastStopWasRunning,
          confirmed: confirmed)
        if confirmed { stopped() } else { self.coordinator.invalidate() }
      }
    )
  }, stopUnified: { [weak self] stopped in
    guard let self else { return }
    if !self.bridge.unifiedCandidateRequiresTerminalClose(self.admission) {
      self.fenceUnifiedCapture { [weak self] in
        guard let self,
              self.bridge.confirmUnifiedCameraFenced(self.admission) else {
          self?.previewUnavailable()
          return
        }
        stopped()
      }
      return
    }
    guard self.bridge.prepareUnifiedAddressCapture(self.admission), self.captureRecord != nil else {
      IOSAppE2E.recordPreviewFixture("capture-close-rejected", purpose: String(describing: self.admission.purpose))
      self.previewUnavailable(); return
    }
    IOSAppE2E.recordPreviewFixture("capture-close-retained", purpose: String(describing: self.admission.purpose))
    self.fenceUnifiedCapture { [weak self] in
      guard let self,
            self.bridge.closeUnifiedCamera(self.admission, completion: { [weak self] stop in
              guard let self else { return }
              let confirmed = self.cameraFixture.lastStopWasRunning && stop != nil &&
                self.bridge.confirmUnifiedCameraStopped(self.admission)
              self.unifiedStopConfirmed = confirmed
              self.closed = confirmed
              if confirmed, let index = self.addressCapture { IOSAppE2E.addressStopped(index) }
              if confirmed { stopped() } else { self.coordinator.invalidate() }
            }) else {
        self?.previewUnavailable()
        return
      }
    }
  }
  )

  init(frame: CGRect, viewId: Int64, arguments: Any?, messenger: FlutterBinaryMessenger, bridge: NativeBridge) {
    let values = arguments as! [String: Any]
    precondition(Set(values.keys) == ["handle"])
    let handle = values["handle"] as! String
    if IOSSigningRoundE2E.enabled && IOSUnifiedScanE2E.hasPendingCapture {
      preconditionFailure("A partial unified request must retain its original platform view")
    }
    admission = bridge.reserveCamera(viewId: viewId, handle: handle)!
    unifiedCaptureOrigin = admission.purpose == .unified
    self.bridge = bridge
    let signingInput = admission.purpose == .requestReview
      ? IOSSigningFaultE2E.cameraInput(owner: admission.handle)
      : nil
    let intakeBudgetInput = admission.purpose == .requestReview && signingInput == nil
      ? IOSAppE2E.configureIntakeBudget(admission: admission)
      : nil
    let byteBoundaryInput = admission.purpose == .requestReview && signingInput == nil
        && intakeBudgetInput == nil
      ? IOSAppE2E.configureByteBoundary(admission: admission)
      : nil
    let intakeInput = admission.purpose == .requestReview && signingInput == nil
        && intakeBudgetInput == nil && byteBoundaryInput == nil
      ? IOSAppE2E.configureIntakeFault(admission: admission)
      : nil
    retiredAdmission = intakeInput?.retiredAdmission
    retiredFrame = intakeInput?.retiredFrame
    if IOSAppE2E.isSourcePartBoundaryEnabled { precondition(admission.purpose == .unified) }
    if admission.purpose == .unified && IOSCanonicalPairedE2E.isEnabled {
      IOSUnifiedScanE2E.beginCanonicalPaired()
      addressCapture = nil
      capture = -1
    } else if admission.purpose == .unified {
      let input = IOSUnifiedScanE2E.begin(admission: admission)
      addressCapture = input.address; capture = -1
      frames = [input.frames.first!]
      unifiedContinuationFrames = input.frames
    } else if admission.purpose == .receiveAddress {
      let input = IOSAppE2E.beginAddress(handle)
      addressCapture = input.0
      capture = -1
      frames = [input.1]
    } else {
      addressCapture = nil
      capture = IOSAppE2E.begin(handle)
      if let signingInput {
        frames = signingInput
      } else if let intakeBudgetInput {
        frames = intakeBudgetInput.frames
      } else if let byteBoundaryInput {
        frames = byteBoundaryInput.frames
      } else if let intakeInput {
        frames = intakeInput.frames
      } else if !ProcessInfo.processInfo.arguments.contains("--vault-two-app-e2e")
          && !IOSCanonicalPairedE2E.isEnabled {
        let fixture: String
        let subdirectory: String
        if IOSAppE2E.usesPassphraseSigningFixture {
          fixture = "request-frames"
          subdirectory = "vault-app-e2e/passphrase-hidden"
        } else if IOSSigningRoundE2E.enabled {
          frames = IOSSigningRoundE2E.nextFrames()
          fixture = ""
          subdirectory = ""
        } else if let sharedRouteCase = IOSAppE2E.sharedRouteCase {
          fixture = "request-frames"
          subdirectory = "vault-app-e2e/transparent-operations/\(sharedRouteCase)"
        } else {
          fixture = "request-frames"
          subdirectory = "vault-app-e2e"
        }
        if !IOSSigningRoundE2E.enabled {
          let data = try! Data(contentsOf: Bundle.main.url(forResource: fixture, withExtension: "json", subdirectory: subdirectory)!)
          precondition(data.count <= 96 * 1024)
          let decoded = try! JSONSerialization.jsonObject(with: data)
          if let array = decoded as? [String] {
            frames = array
          } else {
            frames = (decoded as! [String: Any])["frames"] as! [String]
          }
          precondition((1...128).contains(frames.count) && frames.allSatisfy(IOSQrFrameValidator.isValidFragment))
        }
      }
    }
    if admission.purpose == .requestReview && IOSSigningRoundE2E.enabled {
      frames = IOSUnifiedScanE2E.selectedTail(frames)
    }
    channel = FlutterMethodChannel(name: "com.keplr.vizor.vault/qr-camera/\(viewId)", binaryMessenger: messenger)
    surface = IOSAppE2EPreviewSurface(frame: frame)
    surface.text = "Injected public UR frames. Camera sensor is not exercised."
    surface.numberOfLines = 0
    super.init()
    if admission.purpose == .unified {
      guard let source = bridge.unifiedCaptureSource(admission) else {
        bridge.releaseCamera(admission)
        preconditionFailure("E2E unified capture source unavailable")
      }
      let identity = IOSStableCaptureIdentity(
        root: ObjectIdentifier(self),
        session: ObjectIdentifier(cameraFixture),
        preview: ObjectIdentifier(surface),
        token: admission.token,
        viewId: admission.viewId,
        generation: admission.generation)
      let record = IOSCaptureCleanupRecord(
        identity: identity,
        source: source,
        stop: { [self] record in closeCaptureRecord(record) })
      guard bridge.installUnifiedCapture(record, admission: admission) else {
        bridge.releaseCamera(admission)
        preconditionFailure("E2E unified capture installation failed")
      }
      captureRecord = record
      IOSUnifiedScanE2E.captureInstalled(source: source, identity: identity)
    }
    guard bridge.attachCamera(
      admission,
      close: { [weak self] in self?.stop() },
      prepareTransfer: { [weak self] selected in
        guard let self, let record = self.captureRecord,
              self.sourceFenced && !self.closed && self.cameraFixture.isRunning &&
          self.coordinator.canResumeTransferred &&
          self.bridge.canAcceptTransferredCamera(self.admission, to: selected) &&
          record.currentConsumer.handle == selected.handle &&
          record.currentConsumer.purpose == .requestReview
        else { return nil }
        return { [self] in
          self.admission = selected
          guard self.coordinator.resumeTransferred() else {
            self.stopAfterTransferFailure()
            return false
          }
          self.sourceFenced = false
          if IOSAppE2E.isSourcePartBoundaryEnabled {
            self.capture = IOSAppE2E.bindSourcePartSelected(admission: selected)
          }
          IOSUnifiedScanE2E.transferred(
            record,
            admission: selected,
            session: ObjectIdentifier(self.cameraFixture)
          )
          let continuation = self.unifiedContinuationFrames
          self.unifiedContinuationFrames.removeAll()
          DispatchQueue.main.async { [weak self] in
            guard let self, !self.closed, self.admission == selected else { return }
            self.frames = IOSUnifiedScanE2E.selectedTail(continuation)
            if IOSUnifiedScanE2E.shouldHoldSelectedTail { return }
            if !self.frames.isEmpty { self.submit(0) }
          }
          return true
        }
      },
      terminalClose: { [weak self] completion in
        guard let self, let record = self.captureRecord else {
          completion(false)
          return
        }
        self.terminalCloseRequested = true
        record.closeAndJoin(consumer: record.currentConsumer) { result in
          let closed = self.cameraFixture.lastStopWasRunning &&
            (try? result.get()) != nil && record.captureClosedAppDrained
          IOSAppE2E.recordPreviewFixture(
            closed ? "capture-ready-stopped" : "capture-ready-stop-rejected",
            purpose: String(describing: self.admission.purpose))
          completion(closed)
        }
      },
      releaseCaptureRoot: { [weak self] identity in
        self?.releaseCaptureRoot(identity) == true
      }
    ) else {
      bridge.releaseCamera(admission)
      preconditionFailure("E2E camera attachment failed")
    }
    if admission.purpose != .unified {
      guard bridge.registerScanPreviewCameraWork(admission) else {
        bridge.releaseCamera(admission)
        preconditionFailure("E2E camera work registration failed")
      }
      IOSAppE2E.recordPreviewFixture(
        "camera-work-registered", purpose: String(describing: admission.purpose))
    } else {
      IOSAppE2E.recordPreviewFixture(
        "capture-authority-registered", purpose: String(describing: admission.purpose))
    }
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { result(nil); return }
      precondition(call.arguments == nil || call.arguments is NSNull)
      switch call.method {
      case "start":
        result(nil)
        if !self.started && !self.closed {
          self.started = true
          IOSAppE2E.recordPreviewFixture("readiness-wait", purpose: String(describing: self.admission.purpose))
          self.surface.awaitReady(allowed: { [weak self] in
            guard let self, !self.closed else { return false }
            return self.bridge.canStartCamera(self.admission)
          }, ready: { [weak self] in self?.startAttachedPublicFrames() },
             failed: { [weak self] in
               guard let self else { return }
               IOSAppE2E.recordPreviewFixture("readiness-expired", purpose: String(describing: self.admission.purpose))
               self.previewUnavailable()
             })
        }
      case "stop": self.stop(); result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }
  func view() -> UIView { surface }
  private func startAttachedPublicFrames() {
    guard !closed else { return }
    IOSAppE2E.recordPreviewFixture("readiness-confirmed", purpose: String(describing: admission.purpose))
    self.cameraFixture.start()
    if IOSCanonicalPairedE2E.isEnabled {
      IOSCanonicalPairedE2E.loadRequest { [weak self] outcome in
        guard let self, !self.closed else { return }
        switch outcome {
        case .success(let frames):
          precondition(self.admission.purpose == .unified)
          IOSUnifiedScanE2E.bindCanonicalPairedPrefix(frames[0])
          self.frames = [frames[0]]
          self.unifiedContinuationFrames = frames
          self.submit(0)
        case .failure: self.surface.text = "Canonical paired request rejected. No frame was submitted."
        }
      }
    } else if let retiredAdmission = self.retiredAdmission,
              let retiredFrame = self.retiredFrame {
      self.bridge.submitScanFrame(admission: retiredAdmission, fragment: retiredFrame) { [weak self] response in
        guard let self, !self.closed else { return }
        IOSAppE2E.recordIntakeFaultStale(
          response, retired: retiredAdmission, replacement: self.admission)
        self.submit(0)
      }
    } else if ProcessInfo.processInfo.arguments.contains("--vault-two-app-e2e") {
      IOSAppE2E.loadTwoAppRequest { [weak self] outcome in
        guard let self, !self.closed else { return }
        switch outcome {
        case .success(let frames): self.frames = frames; self.submit(0)
        case .failure: self.surface.text = "Dynamic request rejected. No frame was submitted."
        }
      }
    } else { self.submit(0) }
  }

  private func previewUnavailable() {
    guard !closed else { return }
    IOSFirstScanProbe.record("previewUnavailable")
    channel.invokeMethod("result", arguments: FlutterStandardTypedData(
      bytes: IOSQrCameraResponse.error("camera_unavailable")))
    stop()
  }

  private func submit(_ index: Int) {
    guard !closed else { return }
    let ordinal = index + (admission.purpose == .unified ? 1 : 2)
    let phase = admission.purpose == .unified ? "neutral" : "selected"
    IOSFirstScanProbe.record("frameSubmit", ["ordinal": ordinal, "phase": phase])
    coordinator.receive(frames[index]) { [weak self] in
      DispatchQueue.main.async {
        IOSFirstScanProbe.record("frameCallback", ["ordinal": ordinal, "phase": phase])
        guard let self, !self.closed else { return }
        // Releasing the final source frame precedes asynchronous capture-stop
        // completion. The fixture has no further frame to submit while that
        // native acknowledgement is pending.
        guard index + 1 < self.frames.count else { return }
        self.submit(index + 1)
      }
    }
  }
  private func stop() {
    guard !closed else { return }
    surface.cancelReady()
    closed = true
    coordinator.invalidate()
    if !unifiedStopConfirmed {
      if unifiedCaptureOrigin {
        guard let record = captureRecord else {
          preconditionFailure("Unified-origin capture lost its cleanup record")
        }
        switch admission.purpose {
        case .unified:
          precondition(bridge.cancelUnifiedCapture(admission))
        case .requestReview:
          if !record.isClosing {
            precondition(bridge.cancelUnifiedSelectedCapture(admission))
          }
          record.closeAndJoin(consumer: record.currentConsumer) { _ in }
        case .receiveAddress:
          preconditionFailure("Unified capture cannot become receive-address camera ingress")
        }
        return
      }
      bridge.scanPreviewCameraClosing(admission)
      bridge.releaseCamera(admission)
      cameraFixture.stop { [bridge, admission] _ in
        bridge.scanPreviewCameraDrained(admission)
      }
    }
  }
  private func stopAfterTransferFailure() {
    guard !closed else { return }
    surface.cancelReady()
    closed = true
    transferFaulted = true
    coordinator.invalidate()
    guard unifiedCaptureOrigin, let record = captureRecord else {
      preconditionFailure("Unified-origin transfer lost its cleanup record")
    }
    if !record.isClosing {
      precondition(bridge.cancelUnifiedSelectedCapture(admission))
    }
    record.closeAndJoin(consumer: record.currentConsumer) { _ in }
  }
  private func stopFixture(_ completion: @escaping (Bool) -> Void) {
    bridge.scanPreviewCameraClosing(admission)
    cameraFixture.stop { [bridge, admission] wasRunning in
      bridge.scanPreviewCameraDrained(admission)
      completion(wasRunning)
    }
  }

  private func fenceUnifiedCapture(_ completion: @escaping () -> Void) {
    precondition(Thread.isMainThread)
    guard let record = captureRecord,
          record.fenceSource(record.source) else {
      previewUnavailable()
      return
    }
    sourceFenced = true
    DispatchQueue.main.async { [weak self] in
      guard let self, self.captureRecord === record,
            record.sourceQueueDrained(record.source), record.sourceQuiescent else {
        self?.previewUnavailable()
        return
      }
      IOSUnifiedScanE2E.sourceFenced(record)
      completion()
    }
  }

  private func closeCaptureRecord(_ record: IOSCaptureCleanupRecord) {
    let close = { [self] in
      precondition(Thread.isMainThread)
      guard captureRecord === record,
            record.identity.root == ObjectIdentifier(self),
            record.identity.session == ObjectIdentifier(cameraFixture),
            record.identity.preview == ObjectIdentifier(surface) else {
        record.failCleanup()
        return
      }
      surface.cancelReady()
      surface.isHidden = true
      coordinator.invalidate()
      guard record.mark(.mainConcealed, capture: record.identity),
            record.mark(.configurationSealed, capture: record.identity) else {
        record.failCleanup()
        return
      }
      cameraFixture.stop { [self] wasRunning in
        guard !cameraFixture.isRunning,
              record.mark(.sessionStopped, capture: record.identity),
              record.mark(.metadataSentinel, capture: record.identity),
              record.mark(.previewDetachedOnMain, capture: record.identity) else {
          record.failCleanup()
          return
        }
        channel.setMethodCallHandler(nil)
        guard record.mark(.channelRetired, capture: record.identity),
              record.mark(.captureUseClosed, capture: record.identity) else {
          record.failCleanup()
          return
        }
        IOSUnifiedScanE2E.captureFactsClosed(record, wasRunning: wasRunning)
        if wasRunning && (terminalCloseRequested || IOSAppE2E.isSourcePartBoundaryEnabled) {
          IOSUnifiedScanE2E.stopped(confirmed: true)
        }
        if terminalCloseRequested && wasRunning {
          unifiedStopConfirmed = true
          closed = true
        }
      }
    }
    if Thread.isMainThread { close() } else { DispatchQueue.main.async(execute: close) }
  }

  private func releaseCaptureRoot(_ identity: IOSStableCaptureIdentity) -> Bool {
    precondition(Thread.isMainThread)
    guard releasedCaptureRootIdentity == nil,
          let record = captureRecord, record.identity == identity,
          record.captureClosedAppDrained, record.renderedHiddenAcknowledged,
          identity.root == ObjectIdentifier(self),
          identity.session == ObjectIdentifier(cameraFixture),
          identity.preview == ObjectIdentifier(surface),
          surface.isHidden else { return false }
    IOSUnifiedScanE2E.captureRootReleased(record)
    releasedCaptureRootIdentity = identity
    captureRecord = nil
    return true
  }

  deinit {
    channel.setMethodCallHandler(nil)
    let owner = bridge, token = admission, record = captureRecord
    let releasedRoot = releasedCaptureRootIdentity
    let unifiedOrigin = unifiedCaptureOrigin
    let confirmed = unifiedStopConfirmed, faulted = transferFaulted
    DispatchQueue.main.async {
      guard !confirmed && !faulted else { return }
      guard unifiedOrigin else { owner.releaseCamera(token); return }
      if let releasedRoot {
        guard record == nil,
              releasedRoot.token == token.token,
              releasedRoot.viewId == token.viewId,
              releasedRoot.generation == token.generation else {
          preconditionFailure("Released unified capture has inconsistent finalizer identity")
        }
        return
      }
      guard let record else {
        preconditionFailure("Unified-origin capture lost its cleanup record")
      }
      switch token.purpose {
      case .unified:
        _ = owner.cancelUnifiedCapture(token)
      case .requestReview:
        if !record.isClosing { _ = owner.cancelUnifiedSelectedCapture(token) }
        record.closeAndJoin(consumer: record.currentConsumer) { _ in }
      case .receiveAddress:
        preconditionFailure("Unified capture cannot become receive-address camera ingress")
      }
    }
  }
}
#endif
