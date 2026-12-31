import Foundation
import LocalAuthentication
import Security

enum IOSSigningAuthorizationPolicy: UInt8, CaseIterable {
  case credential = 0
  case credentialThenBiometrics = 1

  var wireValue: String {
    switch self {
    case .credential: return "credential"
    case .credentialThenBiometrics: return "credentialThenBiometrics"
    }
  }

  init?(wireValue: String) {
    switch wireValue {
    case "credential": self = .credential
    case "credentialThenBiometrics": self = .credentialThenBiometrics
    default: return nil
    }
  }

  static func request(_ arguments: Any?) -> Self? {
    guard let value = arguments as? [String: Any],
          Set(value.keys) == ["version", "policy"],
          let version = value["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1,
          !["f", "d"].contains(String(cString: version.objCType)),
          let policy = value["policy"] as? String else { return nil }
    return Self(wireValue: policy)
  }
}

/// Optional per-vault second factor. Its Keychain items are independent of the
/// custody root, so enrollment changes can retire biometrics without touching
/// a credential or the encrypted vault document.
final class IOSVaultBiometrics {
  static let shared = IOSVaultBiometrics()

  static func policyChangedFailure() -> IOSVaultFailure {
    switch displayName() {
    case "Face ID": return .biometricPolicyChangedFaceID
    case "Touch ID": return .biometricPolicyChangedTouchID
    case "Optic ID": return .biometricPolicyChangedOpticID
    default: return .biometricPolicyChangedBiometrics
    }
  }

  struct Presentation: Equatable {
    let displayName: String
    let systemImageName: String
    var availability: SetupAvailability = .available
  }

  /// Presentation only. This snapshot never authenticates or changes enrollment.
  enum SetupAvailability: Equatable {
    case available, noHardware, notEnrolled, lockedOut, unavailable
  }

  struct SetupCapability: Equatable {
    let presentation: Presentation
    let availability: SetupAvailability
  }

  static func setupCapability() -> SetupCapability {
    let context = LAContext()
    var error: NSError?
    let available = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    return SetupCapability(
      presentation: presentation(for: context.biometryType),
      availability: setupAvailability(
        type: context.biometryType, canEvaluate: available, error: error))
  }

  static func setupAvailability(
    type: LABiometryType, canEvaluate: Bool, error: NSError?
  ) -> SetupAvailability {
    if canEvaluate { return .available }
    guard let error, error.domain == LAError.errorDomain,
          let code = LAError.Code(rawValue: error.code) else { return .unavailable }
    switch code {
    case .biometryNotEnrolled: return .notEnrolled
    case .biometryLockout: return .lockedOut
    case .biometryNotAvailable where type == .none: return .noHardware
    default: return .unavailable
    }
  }

  enum PolicyAvailabilityDisposition: Equatable {
    case retireEnrollment, cancelled, unavailable, storage
  }

  enum EnrollmentPolicyDisposition: Equatable {
    case cancelled, unavailable, storage
  }

  enum RemovalAuthorization: Equatable {
    case authorized, credentialRequired
  }

  static func removalAvailability(_ error: NSError?, current: Bool) throws -> RemovalAuthorization {
    guard current else { throw IOSVaultFailure.cancelled }
    guard let error, error.domain == LAError.errorDomain,
          let code = LAError.Code(rawValue: error.code) else { throw IOSVaultFailure.storage }
    switch code {
    case .biometryNotAvailable, .biometryNotEnrolled, .biometryLockout, .passcodeNotSet:
      return .credentialRequired
    case .appCancel, .systemCancel, .userCancel, .userFallback, .authenticationFailed, .notInteractive:
      throw IOSVaultFailure.cancelled
    default: throw IOSVaultFailure.storage
    }
  }

  static func removalStatus(_ status: OSStatus, policyError: NSError?, current: Bool) throws -> RemovalAuthorization {
    guard current else { throw IOSVaultFailure.cancelled }
    switch status {
    case errSecSuccess: return .authorized
    case errSecItemNotFound: return .credentialRequired
    case errSecAuthFailed:
      if policyError?.domain == LAError.errorDomain,
         policyError?.code == LAError.biometryLockout.rawValue { return .credentialRequired }
      throw IOSVaultFailure.cancelled
    case errSecUserCanceled, errSecInteractionNotAllowed: throw IOSVaultFailure.cancelled
    default: throw IOSVaultFailure.storage
    }
  }

  private let addItem: (CFDictionary) -> OSStatus
  private let deleteItem: (CFDictionary) -> OSStatus
  private let copyItem: (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
  private let updateItem: (CFDictionary, CFDictionary) -> OSStatus
  private let authenticationContext: () -> LAContext

  struct BindingRecord: Equatable {
    let domainState: Data
    let signingPolicy: IOSSigningAuthorizationPolicy

    func encoded() throws -> Data {
      guard !domainState.isEmpty, let count = UInt32(exactly: domainState.count) else {
        throw IOSVaultFailure.storage
      }
      var bytes = Data([0x56, 0x56, 0x42, 0x4d, 1, signingPolicy.rawValue])
      withUnsafeBytes(of: count.bigEndian) { bytes.append(contentsOf: $0) }
      bytes.append(domainState)
      return bytes
    }

    static func decode(_ data: Data) throws -> BindingRecord {
      try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
        guard bytes.count > 10, Array(bytes.prefix(5)) == [0x56, 0x56, 0x42, 0x4d, 1],
              let policy = IOSSigningAuthorizationPolicy(rawValue: bytes[5]) else {
          throw IOSVaultFailure.storage
        }
        let count = bytes[6..<10].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard UInt64(count) == UInt64(bytes.count - 10) else {
          throw IOSVaultFailure.storage
        }
        return BindingRecord(domainState: Data(bytes.dropFirst(10)), signingPolicy: policy)
      }
    }
  }

  final class PendingEnrollment {
    fileprivate let domainState: Data
    private let lock = NSLock()
    private var consumed = false

    init(domainState: Data) { self.domainState = domainState }

    fileprivate func consume() throws {
      lock.lock(); defer { lock.unlock() }
      guard !consumed else { throw IOSVaultFailure.cancelled }
      consumed = true
    }
  }

  #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
  func resetCoverageEnrollment() {
    precondition(CoverageDevice.fresh)
    for service in [protectedService, markerService] {
      let status = deleteItem([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary)
      precondition(status == errSecSuccess || status == errSecItemNotFound)
    }
  }
  private let protectedService = CoverageDevice.enabled ?
    "com.keplr.vizor.vault.coverage.protected" : "com.keplr.vizor.vault.biometric.v1"
  private let markerService = CoverageDevice.enabled ?
    "com.keplr.vizor.vault.coverage.marker" : "com.keplr.vizor.vault.biometric.marker.v1"
  #else
  private let protectedService = "com.keplr.vizor.vault.biometric.v1"
  private let markerService = "com.keplr.vizor.vault.biometric.marker.v1"
  #endif

  init(
    addItem: @escaping (CFDictionary) -> OSStatus = { SecItemAdd($0, nil) },
    copyItem: @escaping (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus = {
      SecItemCopyMatching($0, $1)
    },
    updateItem: @escaping (CFDictionary, CFDictionary) -> OSStatus = SecItemUpdate,
    deleteItem: @escaping (CFDictionary) -> OSStatus = SecItemDelete,
    authenticationContext: @escaping () -> LAContext = LAContext.init
  ) {
    self.addItem = addItem
    self.deleteItem = deleteItem
    self.copyItem = copyItem
    self.updateItem = updateItem
    self.authenticationContext = authenticationContext
  }

  private final class ContextWatch {
    private let lock = NSLock()
    private var finished = false

    func start(
      _ context: LAContext,
      deadline: TimeInterval? = nil,
      current: @escaping () -> Bool
    ) {
      guard let limit = deadline ?? IOSProtectedAction.deadline(now: IOSMonotonicClock.now()) else {
        context.invalidate(); return
      }
      DispatchQueue.global(qos: .utility).async { [weak self, weak context] in
        while let self, let context {
          self.lock.lock(); let done = self.finished; self.lock.unlock()
          if done { return }
          if IOSMonotonicClock.now() >= limit || !current() {
            context.invalidate(); return
          }
          Thread.sleep(forTimeInterval: 0.05)
        }
      }
    }

    func finish() { lock.lock(); finished = true; lock.unlock() }
  }

  private func account(_ walletID: Data) throws -> String {
    guard walletID.count == 16 else { throw IOSVaultFailure.storage }
    return walletID.map { String(format: "%02x", $0) }.joined()
  }

  private func query(service: String, account: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecAttrSynchronizable as String: kCFBooleanFalse as Any,
    ]
  }

  static func policyAvailabilityDisposition(
    _ error: NSError?, current: Bool
  ) -> PolicyAvailabilityDisposition {
    guard current else { return .cancelled }
    guard let error, error.domain == LAError.errorDomain,
          let code = LAError.Code(rawValue: error.code) else { return .storage }
    switch code {
    case .biometryNotEnrolled, .passcodeNotSet:
      return .retireEnrollment
    case .appCancel, .systemCancel, .userCancel, .authenticationFailed:
      return .cancelled
    case .biometryNotAvailable, .biometryLockout, .notInteractive:
      return .unavailable
    default:
      return .storage
    }
  }

  /// The protected item is a non-secret presence proof. Check its length on
  /// the OS-returned immutable CFData without copying it into an app-owned
  /// buffer; ARC releases that object.
  private static func protectedItemLength(_ result: CFTypeRef?) -> Int? {
    guard let result, CFGetTypeID(result) == CFDataGetTypeID() else { return nil }
    return CFDataGetLength(unsafeBitCast(result, to: CFData.self))
  }

  static func validatedPolicyDomainState(_ state: Data?) throws -> Data {
    guard let state, !state.isEmpty else { throw IOSVaultFailure.storage }
    return state
  }

  static func enrollmentPolicyDisposition(
    _ error: NSError?, current: Bool
  ) -> EnrollmentPolicyDisposition {
    guard current else { return .cancelled }
    guard let error, error.domain == LAError.errorDomain,
          let code = LAError.Code(rawValue: error.code) else { return .storage }
    switch code {
    case .appCancel, .systemCancel, .userCancel, .authenticationFailed:
      return .cancelled
    case .biometryNotEnrolled, .biometryNotAvailable, .passcodeNotSet,
         .biometryLockout, .notInteractive:
      return .unavailable
    default:
      return .storage
    }
  }

  private static func enrollmentFailure(
    _ error: NSError?, current: Bool
  ) -> IOSVaultFailure {
    switch enrollmentPolicyDisposition(error, current: current) {
    case .cancelled: return .cancelled
    case .unavailable: return .unavailable
    case .storage: return .storage
    }
  }

  func isEnabled(_ identity: IOSWalletCredentialIdentity) throws -> Bool {
    try marker(identity) != nil
  }

  func signingPolicy(_ identity: IOSWalletCredentialIdentity) throws -> IOSSigningAuthorizationPolicy {
    try signingSettings(identity).policy
  }

  func signingSettings(_ identity: IOSWalletCredentialIdentity) throws
    -> (policy: IOSSigningAuthorizationPolicy, biometricEnabled: Bool) {
    guard let record = try marker(identity) else { return (.credential, false) }
    return (record.signingPolicy, true)
  }

  func setSigningPolicy(
    _ policy: IOSSigningAuthorizationPolicy,
    identity: IOSWalletCredentialIdentity,
    current: () -> Bool
  ) throws {
    guard current() else { throw IOSVaultFailure.cancelled }
    guard let previous = try marker(identity) else {
      guard policy == .credential else { throw IOSVaultFailure.unavailable }
      guard current() else { throw IOSVaultFailure.cancelled }
      return
    }
    let next = BindingRecord(domainState: previous.domainState, signingPolicy: policy)
    guard current() else { throw IOSVaultFailure.cancelled }
    let status = updateItem(
      query(service: markerService, account: try account(identity.walletID)) as CFDictionary,
      [kSecValueData as String: try next.encoded()] as CFDictionary)
    guard status == errSecSuccess, try marker(identity) == next else {
      throw IOSVaultFailure.storage
    }
    // The verified Keychain update is the result even if authority has since ended.
  }

  private func marker(_ identity: IOSWalletCredentialIdentity) throws -> BindingRecord? {
    var attributes = query(service: markerService, account: try account(identity.walletID))
    let context = LAContext()
    context.interactionNotAllowed = true
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne
    attributes[kSecReturnData as String] = true
    attributes[kSecUseAuthenticationContext as String] = context
    var result: CFTypeRef?
    let status = copyItem(attributes as CFDictionary, &result)
    switch status {
    case errSecSuccess:
      guard let data = result as? Data else { throw IOSVaultFailure.storage }
      return try BindingRecord.decode(data)
    case errSecItemNotFound: return nil
    default: throw IOSVaultFailure.storage
    }
  }

  func authenticateIfEnabled(
    _ identity: IOSWalletCredentialIdentity,
    current: @escaping () -> Bool,
    willPrompt: ((Presentation) throws -> Void)? = nil
  ) throws -> Bool {
    guard let enrollment = try marker(identity), current() else {
      if !current() { throw IOSVaultFailure.cancelled }
      return false
    }
    let context = authenticationContext()
    let watch = ContextWatch()
    watch.start(context, current: current)
    defer { watch.finish() }
    context.localizedFallbackTitle = ""
    context.localizedReason = "Confirm this Vizor Vault action"
    context.touchIDAuthenticationAllowableReuseDuration = 0
    var policyError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) else {
      switch Self.policyAvailabilityDisposition(policyError, current: current()) {
      case .retireEnrollment:
        try retire(identity)
        return true
      case .cancelled:
        throw IOSVaultFailure.cancelled
      case .unavailable:
        var presentation = Self.presentation(for: context.biometryType)
        presentation.availability = policyError?.code == LAError.biometryLockout.rawValue ? .lockedOut : .unavailable
        try willPrompt?(presentation)
        throw IOSVaultFailure.unavailable
      case .storage:
        throw IOSVaultFailure.storage
      }
    }
    let currentState = try Self.validatedPolicyDomainState(context.evaluatedPolicyDomainState)
    if currentState != enrollment.domainState {
      try retire(identity)
      return true
    }
    var attributes = query(service: protectedService, account: try account(identity.walletID))
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne
    attributes[kSecReturnData as String] = true
    attributes[kSecUseAuthenticationContext as String] = context
    // The same admitted operation owns this presentation notification. It
    // carries no identity or result and adds no enrollment/capability probe.
    try willPrompt?(Self.presentation(for: context.biometryType))
    guard current() else { throw IOSVaultFailure.cancelled }
    var result: CFTypeRef?
    let status = copyItem(attributes as CFDictionary, &result)
    guard current() else { throw IOSVaultFailure.cancelled }
    switch status {
    case errSecSuccess:
      guard Self.protectedItemLength(result) == 32 else { throw IOSVaultFailure.storage }
      return false
    case errSecItemNotFound:
      try retire(identity)
      return true
    case errSecUserCanceled, errSecAuthFailed, errSecInteractionNotAllowed:
      throw IOSVaultFailure.cancelled
    default:
      throw IOSVaultFailure.storage
    }
  }

  static func authenticationFailure(_ error: NSError?) -> UInt32 {
    guard error?.domain == LAError.errorDomain,
          error?.code == LAError.biometryLockout.rawValue else {
      return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
    }
    return VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT
  }

  /// Rust S6a biometric evaluation: never retires an invalidated record inside
  /// the prompt callback. Rust decides whether to issue `RETIRE_BIOMETRIC`.
  func evaluateForRust(
    _ identity: IOSWalletCredentialIdentity,
    current: @escaping () -> Bool
  ) -> UInt32 {
    let enrollment: BindingRecord
    do {
      guard let record = try marker(identity) else {
        return VAULT_CREDENTIAL_BIOMETRIC_NOT_CONFIGURED
      }
      enrollment = record
    } catch {
      return VAULT_CREDENTIAL_BIOMETRIC_STORAGE
    }
    guard current() else { return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED }
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if CoverageDevice.enabled {
      guard enrollment.domainState == CoverageDevice.domain else { return VAULT_CREDENTIAL_BIOMETRIC_STORAGE }
      CoverageDevice.post("factor")
      return VAULT_CREDENTIAL_BIOMETRIC_SUCCESS
    }
    #endif
    let context = authenticationContext()
    let watch = ContextWatch()
    watch.start(context, current: current)
    defer { watch.finish() }
    context.localizedFallbackTitle = ""
    context.localizedReason = "Confirm this Vizor Vault action"
    context.touchIDAuthenticationAllowableReuseDuration = 0
    var policyError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) else {
      switch Self.policyAvailabilityDisposition(policyError, current: current()) {
      case .retireEnrollment:
        return VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED
      case .cancelled:
        return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
      case .unavailable:
        return policyError?.code == LAError.biometryLockout.rawValue
          ? VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT
          : VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE
      case .storage:
        return VAULT_CREDENTIAL_BIOMETRIC_STORAGE
      }
    }
    guard let currentState = try? Self.validatedPolicyDomainState(context.evaluatedPolicyDomainState) else {
      return VAULT_CREDENTIAL_BIOMETRIC_STORAGE
    }
    if currentState != enrollment.domainState {
      return VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED
    }
    guard let account = try? account(identity.walletID) else {
      return VAULT_CREDENTIAL_BIOMETRIC_STORAGE
    }
    var attributes = query(service: protectedService, account: account)
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne
    attributes[kSecReturnData as String] = true
    attributes[kSecUseAuthenticationContext as String] = context
    guard current() else { return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED }
    var result: CFTypeRef?
    let status = copyItem(attributes as CFDictionary, &result)
    if status == errSecAuthFailed { context.invalidate() }
    guard current() else { return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED }
    switch status {
    case errSecSuccess:
      return Self.protectedItemLength(result) == 32
        ? VAULT_CREDENTIAL_BIOMETRIC_SUCCESS : VAULT_CREDENTIAL_BIOMETRIC_STORAGE
    case errSecItemNotFound:
      return VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED
    case errSecAuthFailed:
      // A final failed attempt can lock the sensor after the initial policy check.
      var failure: NSError?
      _ = authenticationContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &failure)
      guard current() else { return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED }
      return Self.authenticationFailure(failure)
    case errSecUserCanceled, errSecInteractionNotAllowed:
      return VAULT_CREDENTIAL_BIOMETRIC_CANCELLED
    default:
      return VAULT_CREDENTIAL_BIOMETRIC_STORAGE
    }
  }

  /// Proves the enrolled factor before its explicit removal. Unlike ordinary
  /// second-factor checks, invalidation does not retire it before a credential
  /// fallback has been verified for the same open vault.
  func authorizeRemoval(_ identity: IOSWalletCredentialIdentity,
                        current: @escaping () -> Bool) throws -> RemovalAuthorization {
    guard current() else { throw IOSVaultFailure.cancelled }
    guard let enrollment = try marker(identity) else { throw IOSVaultFailure.storage }
    let context = authenticationContext()
    let watch = ContextWatch()
    watch.start(context, current: current)
    defer { watch.finish() }
    context.localizedFallbackTitle = ""
    context.localizedReason = "Turn off biometric confirmation for this vault"
    context.touchIDAuthenticationAllowableReuseDuration = 0
    var policyError: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError) else {
      return try Self.removalAvailability(policyError, current: current())
    }
    let state = try Self.validatedPolicyDomainState(context.evaluatedPolicyDomainState)
    guard current() else { throw IOSVaultFailure.cancelled }
    guard state == enrollment.domainState else { return .credentialRequired }
    var attributes = query(service: protectedService, account: try account(identity.walletID))
    attributes[kSecMatchLimit as String] = kSecMatchLimitOne
    attributes[kSecReturnData as String] = true
    attributes[kSecUseAuthenticationContext as String] = context
    var result: CFTypeRef?
    let status = copyItem(attributes as CFDictionary, &result)
    if status == errSecAuthFailed { context.invalidate() }
    guard current() else { throw IOSVaultFailure.cancelled }
    if status == errSecSuccess {
      guard Self.protectedItemLength(result) == 32 else { throw IOSVaultFailure.storage }
    } else if status == errSecAuthFailed {
      // A failed match is not fallback authority. Only a confirmed OS lockout
      // may convert this failure into the explicit vault-credential path.
      policyError = nil
      _ = authenticationContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &policyError)
    }
    return try Self.removalStatus(status, policyError: policyError, current: current())
  }

  func prepareEnrollment(
    current: @escaping () -> Bool,
    completion: @escaping (Result<PendingEnrollment, IOSVaultFailure>) -> Void
  ) {
    let context = LAContext()
    let watch = ContextWatch()
    watch.start(context, current: current)
    context.localizedFallbackTitle = ""
    context.touchIDAuthenticationAllowableReuseDuration = 0
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
      watch.finish()
      completion(.failure(Self.enrollmentFailure(error, current: current()))); return
    }
    context.evaluatePolicy(
      .deviceOwnerAuthenticationWithBiometrics,
      localizedReason: "Turn on biometric confirmation for this vault"
    ) { success, error in
      watch.finish()
      guard current() else { completion(.failure(.cancelled)); return }
      guard success else {
        completion(.failure(Self.enrollmentFailure(error as NSError?, current: true))); return
      }
      do {
        let state = try Self.validatedPolicyDomainState(context.evaluatedPolicyDomainState)
        completion(.success(PendingEnrollment(domainState: state)))
      } catch {
        completion(.failure(.storage))
      }
    }
  }

  func bind(
    _ pending: PendingEnrollment,
    to identity: IOSWalletCredentialIdentity,
    current: () -> Bool
  ) throws {
    guard current() else { throw IOSVaultFailure.cancelled }
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
      throw Self.enrollmentFailure(error, current: current())
    }
    let state = try Self.validatedPolicyDomainState(context.evaluatedPolicyDomainState)
    guard state == pending.domainState else {
      throw IOSVaultFailure.cancelled
    }
    try pending.consume()
    try storeEnrollment(identity, domainState: pending.domainState)
  }

  func retire(_ identity: IOSWalletCredentialIdentity) throws {
    let account = try account(identity.walletID)
    for service in [protectedService, markerService] {
      let status = deleteItem(query(service: service, account: account) as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else {
        throw IOSVaultFailure.storage
      }
    }
    guard try marker(identity) == nil else { throw IOSVaultFailure.storage }
  }

  /// Evaluates OS biometrics for `vault_settings_biometric_done`, returning the
  /// raw OS outcome and optional domain state for `BIOMETRIC_BIND`.
  func evaluateForSettings(
    _ identity: IOSWalletCredentialIdentity,
    operation: UInt32,
    current: @escaping () -> Bool
  ) -> (outcome: UInt32, domainState: Data?) {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if CoverageDevice.enabled {
      guard current() else { return (VAULT_SETTINGS_BIOMETRIC_CANCELLED, nil) }
      if operation == VAULT_SETTINGS_OPERATION_ENABLE {
        return (VAULT_SETTINGS_BIOMETRIC_SUCCESS, CoverageDevice.domain)
      }
      guard (try? marker(identity)?.domainState) == CoverageDevice.domain else {
        return (VAULT_SETTINGS_BIOMETRIC_STORAGE, nil)
      }
      return (VAULT_SETTINGS_BIOMETRIC_SUCCESS, nil)
    }
    #endif
    if operation == VAULT_SETTINGS_OPERATION_ENABLE {
      let context = LAContext()
      context.localizedFallbackTitle = ""
      var error: NSError?
      guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) else {
        return (Self.settingsBiometricOutcome(error), nil)
      }
      let semaphore = DispatchSemaphore(value: 0)
      var succeeded = false
      var evalError: NSError?
      let watcher = ContextWatch()
      watcher.start(context, current: current)
      context.evaluatePolicy(
        .deviceOwnerAuthenticationWithBiometrics,
        localizedReason: "Enable \(Self.displayName()) for this wallet"
      ) { ok, err in
        watcher.finish()
        succeeded = ok
        evalError = err as NSError?
        semaphore.signal()
      }
      guard semaphore.wait(timeout: .now() + 60) == .success else {
        watcher.finish()
        context.invalidate()
        return (VAULT_SETTINGS_BIOMETRIC_CANCELLED, nil)
      }
      guard current() else { return (VAULT_SETTINGS_BIOMETRIC_CANCELLED, nil) }
      guard succeeded else { return (Self.settingsBiometricOutcome(evalError), nil) }
      guard let state = try? Self.validatedPolicyDomainState(context.evaluatedPolicyDomainState) else {
        return (VAULT_SETTINGS_BIOMETRIC_STORAGE, nil)
      }
      return (VAULT_SETTINGS_BIOMETRIC_SUCCESS, state)
    }
    if operation == VAULT_SETTINGS_OPERATION_POLICY {
      // A policy write follows credential proof and must preserve lockout.
      switch evaluateForRust(identity, current: current) {
      case VAULT_CREDENTIAL_BIOMETRIC_SUCCESS: return (VAULT_SETTINGS_BIOMETRIC_SUCCESS, nil)
      case VAULT_CREDENTIAL_BIOMETRIC_CANCELLED: return (VAULT_SETTINGS_BIOMETRIC_CANCELLED, nil)
      case VAULT_CREDENTIAL_BIOMETRIC_LOCKED_OUT: return (VAULT_SETTINGS_BIOMETRIC_LOCKOUT, nil)
      case VAULT_CREDENTIAL_BIOMETRIC_UNAVAILABLE: return (VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE, nil)
      case VAULT_CREDENTIAL_BIOMETRIC_INVALIDATED: return (VAULT_SETTINGS_BIOMETRIC_INVALIDATED, nil)
      default: return (VAULT_SETTINGS_BIOMETRIC_STORAGE, nil)
      }
    }
    do {
      switch try authorizeRemoval(identity, current: current) {
      case .authorized: return (VAULT_SETTINGS_BIOMETRIC_SUCCESS, nil)
      case .credentialRequired: return (VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE, nil)
      }
    } catch IOSVaultFailure.cancelled {
      return (VAULT_SETTINGS_BIOMETRIC_CANCELLED, nil)
    } catch IOSVaultFailure.unavailable {
      return (VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE, nil)
    } catch {
      return (VAULT_SETTINGS_BIOMETRIC_STORAGE, nil)
    }
  }

  private static func settingsBiometricOutcome(_ error: NSError?) -> UInt32 {
    guard let error, error.domain == LAError.errorDomain,
          let code = LAError.Code(rawValue: error.code) else {
      return VAULT_SETTINGS_BIOMETRIC_ERROR
    }
    switch code {
    case .userCancel, .appCancel, .systemCancel: return VAULT_SETTINGS_BIOMETRIC_CANCELLED
    case .authenticationFailed: return VAULT_SETTINGS_BIOMETRIC_MISMATCH
    case .notInteractive: return VAULT_SETTINGS_BIOMETRIC_NONINTERACTIVE
    case .biometryNotAvailable, .biometryNotEnrolled, .passcodeNotSet:
      return VAULT_SETTINGS_BIOMETRIC_UNAVAILABLE
    case .biometryLockout: return VAULT_SETTINGS_BIOMETRIC_LOCKOUT
    default: return VAULT_SETTINGS_BIOMETRIC_ERROR
    }
  }

  func storeEnrollment(
    _ identity: IOSWalletCredentialIdentity,
    domainState: Data
  ) throws {
    let account = try account(identity.walletID)
    try retire(identity)
    var controlError: Unmanaged<CFError>?
    guard let access = SecAccessControlCreateWithFlags(
      nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .biometryCurrentSet, &controlError
    ) else { throw IOSVaultFailure.storage }
    var secret = Data(count: 32)
    defer { secret.resetBytes(in: 0..<secret.count) }
    let randomStatus = secret.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }
    guard randomStatus == errSecSuccess else { throw IOSVaultFailure.storage }
    var protected = query(service: protectedService, account: account)
    protected[kSecAttrAccessControl as String] = access
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if CoverageDevice.enabled {
      protected.removeValue(forKey: kSecAttrAccessControl as String)
      protected[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }
    #endif
    protected[kSecValueData as String] = secret
    guard addItem(protected as CFDictionary) == errSecSuccess else {
      throw IOSVaultFailure.storage
    }
    var marker = query(service: markerService, account: account)
    marker[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    let record = BindingRecord(domainState: domainState, signingPolicy: .credential)
    marker[kSecValueData as String] = try record.encoded()
    guard addItem(marker as CFDictionary) == errSecSuccess else {
      try retire(identity)
      throw IOSVaultFailure.storage
    }
    guard try self.marker(identity) == record else { throw IOSVaultFailure.storage }
  }

  static func isAvailable() -> Bool {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if CoverageDevice.enabled { return true }
    #endif
    var error: NSError?
    return LAContext().canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
  }

  static func displayName() -> String {
    presentation().displayName
  }

  static func presentation() -> Presentation {
    #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
    if CoverageDevice.enabled { return presentation(for: .faceID) }
    #endif
    let context = LAContext()
    var error: NSError?
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    return presentation(for: context.biometryType)
  }

  static func presentation(for biometryType: LABiometryType) -> Presentation {
    switch biometryType {
    case .faceID: return Presentation(displayName: "Face ID", systemImageName: "faceid")
    case .touchID: return Presentation(displayName: "Touch ID", systemImageName: "touchid")
    #if compiler(>=5.9)
    case .opticID: return Presentation(displayName: "Optic ID", systemImageName: "opticid")
    #endif
    default: return Presentation(
      displayName: "Biometrics", systemImageName: "person.badge.key.fill")
    }
  }
}
