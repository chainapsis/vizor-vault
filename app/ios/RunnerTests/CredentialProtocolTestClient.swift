import Flutter
import XCTest
@testable import Runner

/// A bounded operation peer for native flow tests; no route/paint ACK protocol.
final class CredentialProtocolTestClient {
  enum Submission: Equatable { case accepted, invalidRequest, staleRoute, denied, unavailable, cleanupUncertain, busy, inactive, expired }
  enum Action: Equatable { case back, cancel, switchToPin, switchToPassword }
  var safe = true
  var clock: TimeInterval?
  var onChallenge: (([String: Any]) -> Void)?
  private(set) var lastChallenge: [String: Any]?
  private(set) weak var prompt: IOSCredentialPrompt?
  private var token: FlutterStandardTypedData?
  private var method: IOSWalletCredentialMethod = .pin
  private var offeredAt: TimeInterval = 0
  private let operation = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() +
    UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
  private static let clients = NSMapTable<AnyObject, CredentialProtocolTestClient>(
    keyOptions: .weakMemory, valueOptions: .strongMemory)
  lazy var owner = IOSCredentialOperationOwner(workEffects: IOSPrivateWorkEffects { _ in IOSTestPrivateWork() }, safe: { [weak self] in self?.safe == true },
    selectedSession: { nil }, now: { [weak self] in self?.clock ?? IOSMonotonicClock.now() },
    sendRevoked: { _, _ in })

  static func forPrompt(_ prompt: IOSCredentialPrompt) throws -> CredentialProtocolTestClient {
    precondition(Thread.isMainThread)
    if let client = clients.object(forKey: prompt) { return client }
    let client = CredentialProtocolTestClient()
    try client.present(prompt)
    clients.setObject(client, forKey: prompt)
    return client
  }

  func present(_ prompt: IOSCredentialPrompt) throws {
    precondition(Thread.isMainThread)
    self.prompt = prompt
    Self.clients.setObject(self, forKey: prompt)
    guard owner.begin(id: operation, current: { true }, cancel: { _, _ in false }, reply: { [weak self] in self?.received($0) }) else {
      throw IOSVaultFailure.busy
    }
    try owner.bind(prompt, current: { true }) { [weak self] in
      guard let self else { return }
      self.owner.complete(id: self.operation, value: nil)
    }
  }

  private func received(_ value: Any?) {
    guard let value = value as? [String: Any] else { return }
    if value["next"] as? String == "needCredential" {
      lastChallenge = value
      token = value["token"] as? FlutterStandardTypedData
      method = value["method"] as? String == "password" ? .password : .pin
      offeredAt = clock ?? IOSMonotonicClock.now()
      onChallenge?(value)
    } else { token = nil }
  }

  var hasInputOffer: Bool { safe && token != nil && prompt?.isCurrent == true }

  var active: Bool {
    let delay = (lastChallenge?["remainingDelayMs"] as? Int ?? 0)
    let elapsed = ((clock ?? IOSMonotonicClock.now()) - offeredAt) * 1000
    return safe && token != nil && prompt?.isCurrent == true && (delay == 0 || elapsed >= Double(delay))
  }

  @discardableResult
  func submit(_ bytes: [UInt8], confirmation: [UInt8]? = nil) -> Submission {
    guard active, let token else { return .busy }
    self.token = nil
    return call(method: prompt?.testPurpose == .set || prompt?.testPurpose == .confirm ? "commit" : "verify",
      fields: ["version": 1, "operation": operation, "token": token,
        "method": method == .pin ? "pin" : "password",
        "primary": FlutterStandardTypedData(bytes: Data(bytes)),
        "confirmation": confirmation.map { FlutterStandardTypedData(bytes: Data($0)) } ?? NSNull()])
  }

  @discardableResult
  func action(_ action: Action) -> Submission {
    switch action {
    case .switchToPin, .switchToPassword:
      let candidate: IOSWalletCredentialMethod = action == .switchToPin ? .pin : .password
      guard prompt?.testPurpose == .unlock, prompt?.accepts(candidate) == true else { return .denied }
      method = candidate
      return .accepted
    case .back, .cancel:
      guard action != .back || (token != nil && prompt?.testPurpose != .unlock) else { return .denied }
      return call(method: "revoke", fields: ["version": 1, "operation": operation])
    }
  }

  func resignActive() { safe = false }
  func resume() { safe = true; owner.resume() }
  func revoke(_ failure: IOSVaultFailure, reason: String) { owner.revoke(reason: reason) }
  func close() {
    owner.revoke(reason: nil)
    if let prompt { Self.clients.removeObject(forKey: prompt) }
    prompt = nil
  }

  private func call(method: String, fields: [String: Any]) -> Submission {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    guard let packet = IOSCredentialWirePacket(codec.encode(FlutterMethodCall(methodName: method, arguments: fields))),
          let (_, parsed) = packet.methodCall() else { return .invalidRequest }
    defer { packet.finish() }
    var immediate: [String: Any]?
    owner.handle(method, fields: parsed, packet: packet) { [weak self] value in
      immediate = value as? [String: Any]
      self?.received(value)
    }
    guard let code = immediate?["code"] as? String else { return .accepted }
    switch code {
    case "busy": return .busy
    case "inactive": return .inactive
    case "expired": return .expired
    case "staleOperation": return .staleRoute
    default: return .invalidRequest
    }
  }
}
