import Foundation

/// Channel parsing for the canonical signing-round product path. Native
/// capabilities never cross this boundary; `handle`, `reviewId`, and
/// `displayId` are presentation aliases minted by the app.
enum IOSSigningRoundRequest {
  static func id(_ arguments: Any?) -> String? { IOSAccountReveal.parse(arguments) }

  static func acknowledgeHidden(_ arguments: Any?) -> (id: String, handle: String)? {
    cancelScan(arguments)
  }

  static func cancelScan(_ arguments: Any?) -> (id: String, handle: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "handle"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let handle = source["handle"] as? String, IOSSharedSpendBytes.isDigest(handle)
    else { return nil }
    return (id, handle)
  }

  static func cancelReview(_ arguments: Any?) -> (id: String, reviewId: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "reviewId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let reviewId = source["reviewId"] as? String,
          IOSSharedSpendBytes.isDigest(reviewId)
    else { return nil }
    return (id, reviewId)
  }

  static func finish(_ arguments: Any?) -> (id: String, reviewId: String, binding: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "reviewId", "binding"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let reviewId = source["reviewId"] as? String,
          let binding = source["binding"] as? String,
          IOSSharedSpendBytes.isDigest(reviewId), IOSSharedSpendBytes.isDigest(binding)
    else { return nil }
    return (id, reviewId, binding)
  }

  static func frame(_ arguments: Any?) -> (id: String, displayId: String, index: Int)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId", "index"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let displayId = source["displayId"] as? String,
          IOSSharedSpendBytes.isDigest(displayId),
          let index = source["index"] as? NSNumber,
          CFGetTypeID(index) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: index.objCType)),
          // The response's slot schedule bounds the index where the display is known; here
          // it only has to be a slot index that Rust receives.
          index.int64Value >= 0, index.int64Value <= Int64(UInt32.max)
    else { return nil }
    return (id, displayId, index.intValue)
  }

  static func conceal(_ arguments: Any?) -> (id: String, displayId: String)? {
    guard let source = arguments as? [String: Any],
          Set(source.keys) == ["version", "id", "displayId"],
          let version = source["version"], let candidate = source["id"],
          let id = IOSAccountReveal.parse(["version": version, "id": candidate]),
          let displayId = source["displayId"] as? String,
          IOSSharedSpendBytes.isDigest(displayId)
    else { return nil }
    return (id, displayId)
  }
}

enum IOSSharedSpendResponseFrameRouter {
  typealias Reply = Result<[String: Any], IOSVaultFailure>
  typealias Completion = (String, Reply) -> Void

  @discardableResult
  static func route(
    _ arguments: Any?,
    signingRoundFrame: (
      String, String, Int, @escaping (Reply) -> Void
    ) -> Void,
    completion: @escaping Completion
  ) -> Bool {
    guard let candidate = IOSSigningRoundRequest.frame(arguments) else { return false }
    signingRoundFrame(candidate.id, candidate.displayId, candidate.index) {
      completion(candidate.id, $0)
    }
    return true
  }
}
