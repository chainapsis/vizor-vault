import CoreLocation
import Foundation
import Network

struct IOSConnectionPathRequest: Equatable {
  let generation: Int64

  static func parse(_ value: Any?) -> IOSConnectionPathRequest? {
    guard let map = value as? [String: Any],
          Set(map.keys) == ["version", "generation"],
          let version = map["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(version), version.int64Value == 2,
          let generation = map["generation"] as? NSNumber,
          CFGetTypeID(generation) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(generation), generation.int64Value > 0 else {
      return nil
    }
    return IOSConnectionPathRequest(generation: generation.int64Value)
  }
}

enum IOSConnectionPathStatus: Equatable {
  case satisfied
  case requiresConnection
  case unsatisfied
  case unknown
}

enum IOSConnectionInterface: String, CaseIterable, Hashable {
  case wifi
  case cellular
  case wired
  case other
}

enum IOSLocationServicesState: String, Equatable {
  case on
  case off
  case unknown
}

struct IOSConnectionPathSample: Equatable {
  let status: IOSConnectionPathStatus
  let interfaces: Set<IOSConnectionInterface>
}

struct IOSConnectionPathSnapshot: Equatable {
  enum Status: String {
    case detected
    case notDetected
    case unknown
  }

  let generation: Int64
  let status: Status
  let interfaces: Set<IOSConnectionInterface>
  let locationServices: IOSLocationServicesState

  static func observe(
    _ sample: IOSConnectionPathSample?,
    locationServices: IOSLocationServicesState = .unknown,
    generation: Int64
  )
    -> IOSConnectionPathSnapshot {
    let status: Status
    if sample?.status == .satisfied || sample?.status == .requiresConnection ||
        sample?.interfaces.isEmpty == false {
      status = .detected
    } else if sample?.status == .unsatisfied {
      status = .notDetected
    } else {
      status = .unknown
    }
    return IOSConnectionPathSnapshot(
      generation: generation,
      status: status,
      interfaces: sample?.interfaces ?? [],
      locationServices: locationServices)
  }

  static func unknown(generation: Int64) -> IOSConnectionPathSnapshot {
    IOSConnectionPathSnapshot(
      generation: generation, status: .unknown, interfaces: [], locationServices: .unknown)
  }

  var payload: [String: Any] {
    let ordered = IOSConnectionInterface.allCases
      .filter(interfaces.contains)
      .map(\.rawValue)
    return [
      "version": 2,
      "generation": generation,
      "status": status.rawValue,
      "interfaces": ordered,
      "locationServices": locationServices.rawValue,
    ]
  }
}

/// `locationServicesEnabled()` is class-only and permission-free. Its query
/// runs away from the main queue because Core Location documents that it may
/// block while the daemon starts. Only the bounded state returns to main.
final class IOSLocationServicesReader {
  typealias Query = () -> Bool?
  static let shared = IOSLocationServicesReader()

  private let queue: DispatchQueue
  private let query: Query

  init(
    queue: DispatchQueue = DispatchQueue(label: "com.keplr.vizor.vault.location-services"),
    query: @escaping Query = { CLLocationManager.locationServicesEnabled() }
  ) {
    self.queue = queue
    self.query = query
  }

  func read(_ completion: @escaping (IOSLocationServicesState) -> Void) {
    precondition(Thread.isMainThread)
    queue.async { [query] in
      let state: IOSLocationServicesState
      switch query() {
      case true?: state = .on
      case false?: state = .off
      case nil: state = .unknown
      }
      DispatchQueue.main.async { completion(state) }
    }
  }
}

protocol IOSConnectionPathSource: AnyObject {
  var updateHandler: ((IOSConnectionPathSample) -> Void)? { get set }
  func start(queue: DispatchQueue)
  func cancel()
}

final class IOSNWConnectionPathSource: IOSConnectionPathSource {
  var updateHandler: ((IOSConnectionPathSample) -> Void)?
  private let monitor = NWPathMonitor()

  static func sample(
    status nativeStatus: NWPath.Status,
    interfaceTypes: [NWInterface.InterfaceType]
  ) -> IOSConnectionPathSample {
    let status: IOSConnectionPathStatus
    switch nativeStatus {
    case .satisfied: status = .satisfied
    case .requiresConnection: status = .requiresConnection
    case .unsatisfied: status = .unsatisfied
    @unknown default: status = .unknown
    }
    var interfaces: Set<IOSConnectionInterface> = []
    for type in interfaceTypes {
      switch type {
      case .wifi: interfaces.insert(.wifi)
      case .cellular: interfaces.insert(.cellular)
      case .wiredEthernet: interfaces.insert(.wired)
      case .other: interfaces.insert(.other)
      case .loopback: break
      @unknown default: interfaces.insert(.other)
      }
    }
    return IOSConnectionPathSample(status: status, interfaces: interfaces)
  }

  func start(queue: DispatchQueue) {
    monitor.pathUpdateHandler = { [weak self] path in
      self?.updateHandler?(Self.sample(
        status: path.status,
        interfaceTypes: path.availableInterfaces.map(\.type)))
    }
    monitor.start(queue: queue)
  }

  func cancel() {
    monitor.pathUpdateHandler = nil
    monitor.cancel()
  }
}

/// Foreground-only advisory observation. It never opens traffic, infers radio
/// settings or participates in custody/signing state.
final class IOSConnectionPathMonitor {
  typealias Reply = ([String: Any]) -> Void
  typealias Schedule = (TimeInterval, @escaping () -> Void) -> () -> Void
  typealias LocationRead = (@escaping (IOSLocationServicesState) -> Void) -> Void

  private struct Session {
    let generation: Int64
    let epoch: UInt64
    let source: IOSConnectionPathSource
    var waiting: [Reply]
    var last: IOSConnectionPathSnapshot?
    var path: IOSConnectionPathSample?
    var locationServices: IOSLocationServicesState
    var cancelTimeout: (() -> Void)?
  }

  private let makeSource: () -> IOSConnectionPathSource
  private let readLocation: LocationRead
  private let schedule: Schedule
  private let publish: ([String: Any]) -> Void
  private var active = false
  private var epoch: UInt64 = 0
  private var session: Session?

  init(
    makeSource: @escaping () -> IOSConnectionPathSource = { IOSNWConnectionPathSource() },
    readLocation: @escaping LocationRead = { IOSLocationServicesReader.shared.read($0) },
    schedule: @escaping Schedule = { delay, callback in
      let work = DispatchWorkItem(block: callback)
      DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
      return { work.cancel() }
    },
    publish: @escaping ([String: Any]) -> Void
  ) {
    self.makeSource = makeSource
    self.readLocation = readLocation
    self.schedule = schedule
    self.publish = publish
  }

  func rebind(active: Bool) {
    precondition(Thread.isMainThread)
    retireCurrent()
    self.active = active
  }

  func didBecomeActive() {
    precondition(Thread.isMainThread)
    active = true
  }

  func didBecomeInactive() {
    precondition(Thread.isMainThread)
    active = false
    retireCurrent()
  }

  func start(_ request: IOSConnectionPathRequest, reply: @escaping Reply) {
    precondition(Thread.isMainThread)
    guard active else {
      reply(IOSConnectionPathSnapshot.unknown(generation: request.generation).payload)
      return
    }
    if var current = session {
      if request.generation < current.generation {
        reply(IOSConnectionPathSnapshot.unknown(generation: request.generation).payload)
        return
      }
      if request.generation == current.generation {
        if let last = current.last { reply(last.payload) }
        else {
          current.waiting.append(reply)
          session = current
        }
        return
      }
      retireCurrent()
    }

    epoch &+= 1
    let ownedEpoch = epoch
    let source = makeSource()
    session = Session(
      generation: request.generation, epoch: ownedEpoch, source: source,
      waiting: [reply], last: nil, path: nil, locationServices: .unknown,
      cancelTimeout: nil)
    source.updateHandler = { [weak self] sample in
      if Thread.isMainThread { self?.receive(sample, epoch: ownedEpoch) }
      else { DispatchQueue.main.async { self?.receive(sample, epoch: ownedEpoch) } }
    }
    let cancel = schedule(1.0) { [weak self] in self?.firstUpdateTimedOut(epoch: ownedEpoch) }
    guard var current = session, current.epoch == ownedEpoch else {
      cancel()
      return
    }
    current.cancelTimeout = cancel
    session = current
    source.start(queue: .main)
    readLocation { [weak self] state in
      if Thread.isMainThread { self?.receiveLocation(state, epoch: ownedEpoch) }
      else { DispatchQueue.main.async { self?.receiveLocation(state, epoch: ownedEpoch) } }
    }
  }

  func stop(_ request: IOSConnectionPathRequest) {
    precondition(Thread.isMainThread)
    guard session?.generation == request.generation else { return }
    retireCurrent()
  }

  private func receive(_ sample: IOSConnectionPathSample, epoch ownedEpoch: UInt64) {
    precondition(Thread.isMainThread)
    guard active, var current = session, current.epoch == ownedEpoch else { return }
    current.path = sample
    deliver(&current)
  }

  private func receiveLocation(
    _ state: IOSLocationServicesState, epoch ownedEpoch: UInt64
  ) {
    precondition(Thread.isMainThread)
    guard active, var current = session, current.epoch == ownedEpoch else { return }
    current.locationServices = state
    deliver(&current)
  }

  private func deliver(_ current: inout Session) {
    let snapshot = IOSConnectionPathSnapshot.observe(
      current.path,
      locationServices: current.locationServices,
      generation: current.generation)
    let waiting = current.waiting
    current.waiting.removeAll()
    current.cancelTimeout?()
    current.cancelTimeout = nil
    let changed = current.last != snapshot
    current.last = snapshot
    session = current
    if waiting.isEmpty {
      if changed { publish(snapshot.payload) }
    } else {
      waiting.forEach { $0(snapshot.payload) }
    }
  }

  private func firstUpdateTimedOut(epoch ownedEpoch: UInt64) {
    precondition(Thread.isMainThread)
    guard active, var current = session, current.epoch == ownedEpoch,
          !current.waiting.isEmpty else { return }
    let snapshot = IOSConnectionPathSnapshot.unknown(generation: current.generation)
    let waiting = current.waiting
    current.waiting.removeAll()
    current.cancelTimeout = nil
    current.last = snapshot
    session = current
    waiting.forEach { $0(snapshot.payload) }
  }

  private func retireCurrent() {
    precondition(Thread.isMainThread)
    guard let current = session else { return }
    session = nil
    epoch &+= 1
    current.cancelTimeout?()
    current.source.updateHandler = nil
    current.source.cancel()
    let unknown = IOSConnectionPathSnapshot.unknown(generation: current.generation).payload
    current.waiting.forEach { $0(unknown) }
  }
}
