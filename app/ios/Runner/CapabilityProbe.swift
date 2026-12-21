import Foundation
import Security

struct IOSCapabilityReport: Equatable {
  enum Status: String {
    case available
    case unsupported
    case unverified
  }

  let status: Status
  let details: [String]
  let profileStatus: Status
  let profileReason: String

  var asDictionary: [String: Any] {
    [
      "platform": "ios",
      "status": status.rawValue,
      "physicalValidation": false,
      "details": details,
      "profiles": [[
        "id": "ios-keychain-device-passcode",
        "status": profileStatus.rawValue,
        "reason": profileReason,
      ]],
    ]
  }
}

enum IOSCapabilityClassifier {
  static func classify(
    isSimulator: Bool,
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> IOSCapabilityReport {
    let probeSucceeded = randomStatus == errSecSuccess
      && preflightCleanupStatus == errSecSuccess
      && addStatus == errSecSuccess
      && cleanupStatus == errSecSuccess

    let probeDetail: String
    if preflightCleanupStatus != errSecSuccess {
      probeDetail = "The runtime could not remove app-private state left by an earlier disposable probe."
    } else if randomStatus != errSecSuccess {
      probeDetail = "The synthetic-random-byte stage failed before a Keychain item was added."
    } else if addStatus == errSecSuccess && cleanupStatus != errSecSuccess {
      probeDetail = "The disposable probe used synthetic random bytes, but removal of its app-private Keychain item was not confirmed."
    } else if addStatus == errSecSuccess {
      probeDetail = "The disposable probe used synthetic random bytes and removed its app-private Keychain item."
    } else {
      probeDetail = "The disposable probe did not successfully add an app-private Keychain item."
    }

    if isSimulator {
      return IOSCapabilityReport(
        status: .unverified,
        details: [probeDetail],
        profileStatus: .unverified,
        profileReason: probeSucceeded
          ? "The simulator exposed the required APIs, but only a physical-device run can validate this profile."
          : "The simulator did not complete the disposable probe and cannot establish physical-device support."
      )
    }

    guard probeSucceeded else {
      let knownUnavailableKeychain = addStatus == errSecAuthFailed
        || addStatus == errSecNotAvailable
      let failureStatus: IOSCapabilityReport.Status = knownUnavailableKeychain
        ? .unsupported
        : .unverified
      return IOSCapabilityReport(
        status: failureStatus,
        details: [
          probeDetail,
          "Capability checks do not read or retain a seed, vault, or signing request.",
        ],
        profileStatus: failureStatus,
        profileReason: failureReason(
          randomStatus: randomStatus,
          preflightCleanupStatus: preflightCleanupStatus,
          addStatus: addStatus,
          cleanupStatus: cleanupStatus
        )
      )
    }

    return IOSCapabilityReport(
      status: .available,
      details: [
        "API availability and item creation do not validate custody, prompt behavior, migration, backup, or update preservation.",
        "Physical G2 validation remains deferred.",
      ],
      profileStatus: .available,
      profileReason: "Required primitives are available at runtime; the custody and authentication profile remains physically unvalidated."
    )
  }

  private static func failureReason(
    randomStatus: OSStatus,
    preflightCleanupStatus: OSStatus,
    addStatus: OSStatus,
    cleanupStatus: OSStatus
  ) -> String {
    if randomStatus != errSecSuccess {
      return "The runtime could not generate synthetic probe bytes (OSStatus \(randomStatus))."
    }
    if preflightCleanupStatus != errSecSuccess {
      return "The runtime could not remove an item left by an earlier probe (OSStatus \(preflightCleanupStatus))."
    }
    if addStatus != errSecSuccess {
      return "The runtime rejected the disposable protected Keychain item (OSStatus \(addStatus))."
    }
    return "The runtime could not remove the disposable Keychain item (OSStatus \(cleanupStatus))."
  }
}

enum IOSCapabilityProbe {
  private static let service = "com.keplr.vizor.vault.capability-probe"
  private static let account = "synthetic-v1"
  private static let probeQueue = DispatchQueue(
    label: "com.keplr.vizor.vault.capability-probe"
  )

  static func run() -> IOSCapabilityReport {
    probeQueue.sync { runSerially() }
  }

  private static func runSerially() -> IOSCapabilityReport {
    let identity: [CFString: Any] = [
      kSecClass: kSecClassGenericPassword,
      kSecAttrService: service,
      kSecAttrAccount: account,
    ]
    let preflightDeleteStatus = SecItemDelete(identity as CFDictionary)
    let preflightCleanupStatus = preflightDeleteStatus == errSecItemNotFound
      ? errSecSuccess
      : preflightDeleteStatus
    guard preflightCleanupStatus == errSecSuccess else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        randomStatus: errSecSuccess,
        preflightCleanupStatus: preflightCleanupStatus,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    let synthetic = NSMutableData(length: 32)!
    defer {
      synthetic.mutableBytes.initializeMemory(
        as: UInt8.self,
        repeating: 0,
        count: synthetic.length
      )
    }
    let randomStatus = SecRandomCopyBytes(
      kSecRandomDefault,
      synthetic.length,
      synthetic.mutableBytes
    )
    guard randomStatus == errSecSuccess else {
      return IOSCapabilityClassifier.classify(
        isSimulator: isSimulator,
        randomStatus: randomStatus,
        preflightCleanupStatus: errSecSuccess,
        addStatus: errSecSuccess,
        cleanupStatus: errSecSuccess
      )
    }

    var addQuery = identity
    addQuery[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    addQuery[kSecAttrSynchronizable] = false
    addQuery[kSecUseDataProtectionKeychain] = true
    addQuery[kSecValueData] = synthetic
    let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
    let cleanupStatus = addStatus == errSecSuccess
      ? SecItemDelete(identity as CFDictionary)
      : errSecSuccess

    return IOSCapabilityClassifier.classify(
      isSimulator: isSimulator,
      randomStatus: errSecSuccess,
      preflightCleanupStatus: errSecSuccess,
      addStatus: addStatus,
      cleanupStatus: cleanupStatus
    )
  }

  private static var isSimulator: Bool {
    #if targetEnvironment(simulator)
      return true
    #else
      return false
    #endif
  }
}
