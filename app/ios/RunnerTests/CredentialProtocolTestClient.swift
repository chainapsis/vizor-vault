import Flutter
import XCTest
@testable import Runner

/// Model/codec peer only. Live Flutter controls and OS input are exercised by
/// RunnerAppUITests; this fake peer makes no native screen/IME acceptance claim.
final class CredentialProtocolTestClient {
  var safe = true
  var clock: TimeInterval?
  var holdConceal = false
  var concealedReply: (() -> Void)?
  var onFrame: (([String: Any]) -> Void)?
  private(set) var lastFrame: [String: Any]?
  private(set) var covers = 0
  private(set) var faults = 0
  private(set) weak var prompt: IOSCredentialPrompt?
  private static let clients = NSMapTable<AnyObject, CredentialProtocolTestClient>(
    keyOptions: .weakMemory, valueOptions: .strongMemory)

  static func forPrompt(_ prompt: IOSCredentialPrompt) throws -> CredentialProtocolTestClient {
    precondition(Thread.isMainThread)
    if let client = clients.object(forKey: prompt) { return client }
    let client = CredentialProtocolTestClient()
    let flow: IOSCredentialFlow
    switch prompt.testPurpose {
    case .unlock: flow = .unlock
    case .current: flow = .change
    case .set, .confirm: flow = .setupCreate
    case .delete: flow = .removal
    case .authorize: flow = .signingPolicy
    }
    try client.present(prompt, flow: flow)
    clients.setObject(client, forKey: prompt)
    return client
  }
  private var identity: [String: Any] = [:]
  private let messenger = CredentialTestMessenger()
  private lazy var channel: IOSCredentialChannel = IOSCredentialChannel(messenger: messenger,
    handler: { [weak self] method, fields, packet in
      self?.registry.handle(method, fields: fields, packet: packet) ?? .unavailable
    }, didDetach: {})
  lazy var registry: IOSCredentialPresentationCoordinator = IOSCredentialPresentationCoordinator(
    generation: 1, safe: { [weak self] in self?.safe == true },
    cover: { [weak self] in self?.covers += 1 }, coverChanged: {},
    fault: { [weak self] in self?.faults += 1 },
    now: { [weak self] in self?.clock ?? IOSMonotonicClock.now() },
    send: { [weak self] method, fields, reply in
      guard let self else { reply(nil); return }
      self.channel.invoke(method, fields: fields, completion: reply)
    })

  init() {
    precondition(Thread.isMainThread)
    messenger.outbound = { [weak self] method, fields, reply in
      guard let self else { reply(nil); return }
      self.identity = fields.filter { ["version", "id", "generation", "revision"].contains($0.key) }
      var response = self.identity
      if method == "activateCredential" { response["accepted"] = true }
      else {
        response["surface"] = method == "presentCredential" ? fields["method"] :
          method == "concealCredential" ? "hidden" : "released"
        response["rendered"] = true
      }
      if method == "presentCredential" {
        self.lastFrame = fields; self.onFrame?(fields)
      }
      let bytes = FlutterStandardMethodCodec.sharedInstance().encodeSuccessEnvelope(response)
      if method == "concealCredential", self.holdConceal {
        self.concealedReply = { reply(bytes) }
      } else { reply(bytes) }
    }
    _ = channel
    XCTAssertEqual(call("attach", fields: ["version": 1]), .accepted)
  }

  func present(_ prompt: IOSCredentialPrompt, flow: IOSCredentialFlow,
               vault: IOSCredentialVaultContext? = nil) throws {
    precondition(Thread.isMainThread)
    self.prompt = prompt
    Self.clients.setObject(self, forKey: prompt)
    try prompt.bind(registry: registry, flow: flow, vault: vault, current: { true },
      handoff: { $0(true) }, notice: { $0() })
  }

  var active: Bool { registry.hasPresentation && !registry.requiresCover }

  @discardableResult
  func submit(_ bytes: [UInt8], confirmation: [UInt8]? = nil) -> IOSCredentialControlStatus {
    var fields = identity
    fields["primary"] = FlutterStandardTypedData(bytes: Data(bytes))
    fields["confirmation"] = confirmation.map { FlutterStandardTypedData(bytes: Data($0)) } ?? NSNull()
    return call("submitCredential", fields: fields)
  }

  @discardableResult
  func action(_ action: IOSCredentialAction) -> IOSCredentialControlStatus {
    var fields = identity; fields["action"] = action.rawValue
    return call("credentialAction", fields: fields)
  }

  func resignActive() {
    safe = false; registry.willResignActive()
  }

  func resume() {
    safe = true
    registry.didBecomeActive()
    XCTAssertEqual(call("attach", fields: ["version": 1]), .accepted)
  }

  func revoke(_ failure: IOSVaultFailure, reason: String) {
    registry.revoke(failure, reason: reason)
  }

  func close() {
    registry.revoke(.cancelled, reason: "cancelled")
    if let prompt { Self.clients.removeObject(forKey: prompt) }
    prompt = nil
  }

  private func call(_ method: String, fields: [String: Any]) -> IOSCredentialControlStatus {
    let data = FlutterStandardMethodCodec.sharedInstance().encode(
      FlutterMethodCall(methodName: method, arguments: fields))
    var raw: Data?
    messenger.inbound?(data) { raw = $0 }
    guard let raw, raw.count == 5, Array(raw.prefix(4)) == [0, 8, 2, 1],
          let status = IOSCredentialControlStatus(rawValue: raw[4]) else {
      XCTFail("The real native handler must return its fixed control envelope")
      return .invalidRequest
    }
    return status
  }
}

private final class CredentialTestMessenger: NSObject, FlutterBinaryMessenger {
  var inbound: FlutterBinaryMessageHandler?
  var outbound: ((String, [String: Any], @escaping (Data?) -> Void) -> Void)?
  func send(onChannel channel: String, message: Data?) {
    send(onChannel: channel, message: message, binaryReply: nil)
  }
  func send(onChannel channel: String, message: Data?, binaryReply: FlutterBinaryReply?) {
    guard channel == IOSCredentialChannel.name, let message,
          message.count <= IOSCredentialWirePacket.maximumBytes else { binaryReply?(nil); return }
    let call = FlutterStandardMethodCodec.sharedInstance().decodeMethodCall(message)
    guard let fields = call.arguments as? [String: Any] else { binaryReply?(nil); return }
    outbound?(call.method, fields, { binaryReply?($0) })
  }
  func setMessageHandlerOnChannel(_ channel: String,
    binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> Int64 {
    XCTAssertEqual(channel, IOSCredentialChannel.name)
    inbound = handler; return 1
  }
  func cleanUpConnection(_ connection: Int64) {
    XCTAssertEqual(connection, 1); inbound = nil
  }
}
