import Foundation
import Flutter

/// A bounded codec reader keeps typed input as a synchronous borrow of one
/// erased native allocation. It never materializes credential Strings or an
/// arbitrary Flutter error envelope.
final class IOSCredentialWirePacket {
  indirect enum Value {
    case null
    case boolean(Bool)
    case integer(Int64)
    case utf8(Range<Int>)
    case bytes(Range<Int>)
    case list([Value])
    case map([String: Value])
  }

  static let maximumBytes = 4096
  private let storage: IOSWalletBytes
  private var cursor = 0
  private let length: Int
  private var finished = false
  private var inputMaximum = IOSWalletPIN.passwordMaximum

  init?(_ data: Data?) {
    guard let data, !data.isEmpty, data.count <= Self.maximumBytes else { return nil }
    length = data.count
    storage = IOSWalletBytes(count: data.count)
    data.withUnsafeBytes { source in
      if let base = source.bindMemory(to: UInt8.self).baseAddress {
        storage.pointer.update(from: base, count: data.count)
      }
    }
  }

  deinit { finish() }

  /// The handler's synchronous borrow ends even if a caller retains this object.
  func finish() {
    guard !finished else { return }
    finished = true
    storage.erase()
  }

  func methodCall() -> (String, [String: Value])? {
    guard let methodValue = read(), let method = string(methodValue, maximum: 32) else { return nil }
    inputMaximum = method == "extraWord.submit" ? 256 : IOSWalletPIN.passwordMaximum
    guard case .map(let arguments)? = read(), cursor == length else { return nil }
    return (method, arguments)
  }

  func successMap() -> [String: Value]? {
    guard take() == 0, case .map(let map)? = read(), cursor == length else { return nil }
    return map
  }

  func string(_ value: Value?, maximum: Int) -> String? {
    guard !finished, case .utf8(let range)? = value, range.count <= maximum else { return nil }
    return String(bytes: UnsafeBufferPointer(
      start: storage.pointer.advanced(by: range.lowerBound), count: range.count), encoding: .utf8)
  }

  func withInput<T>(_ value: Value?, _ body: (UnsafeBufferPointer<UInt8>) -> T?) -> T? {
    guard !finished, case .bytes(let range)? = value else { return nil }
    return body(UnsafeBufferPointer(
      start: storage.pointer.advanced(by: range.lowerBound), count: range.count))
  }

  private func take() -> UInt8? {
    guard !finished, cursor < length else { return nil }
    defer { cursor += 1 }
    return storage.pointer[cursor]
  }

  private func unsigned(_ count: Int) -> UInt64? {
    guard count <= length - cursor else { return nil }
    var value: UInt64 = 0
    for index in 0..<count { value |= UInt64(storage.pointer[cursor + index]) << (index * 8) }
    cursor += count
    return value
  }

  private func size() -> Int? {
    guard let first = take() else { return nil }
    if first < 254 { return Int(first) }
    guard let value = unsigned(first == 254 ? 2 : 4), value <= UInt64(Self.maximumBytes) else { return nil }
    return Int(value)
  }

  private func read(depth: Int = 0) -> Value? {
    guard depth <= 3, let tag = take() else { return nil }
    switch tag {
    case 0: return .null
    case 1: return .boolean(true)
    case 2: return .boolean(false)
    case 3:
      guard let value = unsigned(4) else { return nil }
      return .integer(Int64(Int32(bitPattern: UInt32(value))))
    case 4:
      guard let value = unsigned(8) else { return nil }
      return .integer(Int64(bitPattern: value))
    case 7, 8:
      guard let count = size(), count <= length - cursor,
            tag != 8 || count <= inputMaximum else { return nil }
      let range = cursor..<(cursor + count)
      cursor += count
      return tag == 7 ? .utf8(range) : .bytes(range)
    case 12:
      guard let count = size(), count <= 3 else { return nil }
      var values: [Value] = []
      for _ in 0..<count {
        guard let value = read(depth: depth + 1) else { return nil }
        values.append(value)
      }
      return .list(values)
    case 13:
      guard let count = size(), count <= 16 else { return nil }
      var map: [String: Value] = [:]
      for _ in 0..<count {
        guard let keyValue = read(depth: depth + 1),
              let key = string(keyValue, maximum: 32), !key.isEmpty,
              map[key] == nil, let value = read(depth: depth + 1) else { return nil }
        map[key] = value
      }
      return .map(map)
    default: return nil
    }
  }
}

/// Raw binary registration applies the envelope cap before any codec parsing.
/// The caller adopts input synchronously; no packet/view escapes the callback.
final class IOSCredentialChannel {
  static let name = "com.keplr.vizor.vault/secret"
  typealias Handler = (String, [String: IOSCredentialWirePacket.Value], IOSCredentialWirePacket, @escaping (Any?) -> Void) -> Void
  private let messenger: FlutterBinaryMessenger
  private let handler: Handler
  private let didDetach: () -> Void
  private var connection: FlutterBinaryMessengerConnection = 0
  private var detached = false

  init(messenger: FlutterBinaryMessenger, handler: @escaping Handler,
       didDetach: @escaping () -> Void) {
    self.messenger = messenger; self.handler = handler; self.didDetach = didDetach
    connection = messenger.setMessageHandlerOnChannel(Self.name, binaryMessageHandler: { [weak self] data, reply in
      let invalid = IOSCredentialOperationOwner.failure(String(repeating: "0", count: 64), "invalidRequest")
      let codec = FlutterStandardMethodCodec.sharedInstance()
      guard let self else { reply(codec.encodeSuccessEnvelope(invalid)); return }
      precondition(Thread.isMainThread)
      guard let packet = IOSCredentialWirePacket(data) else {
        reply(codec.encodeSuccessEnvelope(invalid)); return
      }
      defer { packet.finish() }
      guard let (method, fields) = packet.methodCall() else {
        reply(codec.encodeSuccessEnvelope(invalid)); return
      }
      var replied = false
      self.handler(method, fields, packet) { value in
        precondition(Thread.isMainThread)
        guard !replied else { return }
        replied = true
        if let packet = value as? IOSWordDisplayPacket {
          guard !self.detached else { packet.close(); reply(nil); return }
          // The engine retains NSData rather than copying it. Establish an
          // independent transport allocation before erasing the owned packet.
          let transport = packet.transportCopy()
          packet.close()
          reply(transport)
          return
        }
        let encoded = codec.encodeSuccessEnvelope(value)
        guard encoded.count <= IOSCredentialWirePacket.maximumBytes else {
          reply(codec.encodeSuccessEnvelope(IOSCredentialOperationOwner.failure(
            String(repeating: "0", count: 64), "unavailable"))); return
        }
        reply(encoded)
      }

    })
  }

  deinit {
    guard !detached else { return }
    let messenger = messenger, connection = connection, didDetach = didDetach
    if Thread.isMainThread {
      messenger.cleanUpConnection(connection); didDetach()
    } else {
      DispatchQueue.main.async { messenger.cleanUpConnection(connection); didDetach() }
    }
  }

  func invoke(_ method: String, fields: [String: Any], completion: @escaping (Data?) -> Void) {
    precondition(Thread.isMainThread)
    guard !detached else { completion(nil); return }
    let bytes = FlutterStandardMethodCodec.sharedInstance().encode(
      FlutterMethodCall(methodName: method, arguments: fields))
    guard bytes.count <= IOSCredentialWirePacket.maximumBytes else { completion(nil); return }
    messenger.send(onChannel: Self.name, message: bytes, binaryReply: { [weak self] data in
      guard let self, !self.detached else { completion(nil); return }
      guard data.map({ $0.count <= IOSCredentialWirePacket.maximumBytes }) == true else {
        completion(nil); return
      }
      completion(data)
    })
  }

  func detach() {
    precondition(Thread.isMainThread)
    guard !detached else { return }
    detached = true
    messenger.cleanUpConnection(connection)
    didDetach()
  }
}
