import Foundation

enum IOSAppVersionMetadata {
  static func supportedUpgrade(
    read: () -> VaultMobileBuffer = vault_supported_network_upgrade_name,
    free: (VaultMobileBuffer) -> Void = vault_mobile_free
  ) -> String? {
    let buffer = read()
    defer { free(buffer) }
    guard let data = buffer.data, buffer.len > 0, buffer.len <= 80 else { return nil }
    let bytes = UnsafeBufferPointer(start: data, count: buffer.len)
    guard bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
    return String(bytes: bytes, encoding: .utf8)
  }

  static func payload(name: String?, build: String?, supportedNetworkUpgrade: String?) -> [String: Any] {
    func valid(_ value: String?) -> Bool {
      guard let value, !value.isEmpty, value.utf8.count <= 80 else { return false }
      return value.utf8.allSatisfy { (32...126).contains($0) }
    }
    guard let name, let build, let supportedNetworkUpgrade,
          valid(name), valid(build), valid(supportedNetworkUpgrade) else {
      return ["version": 1, "name": NSNull(), "build": NSNull(), "supportedNetworkUpgrade": NSNull()]
    }
    return ["version": 1, "name": name, "build": build, "supportedNetworkUpgrade": supportedNetworkUpgrade]
  }
}
