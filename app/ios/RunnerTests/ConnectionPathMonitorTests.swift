import Network
import XCTest
@testable import Runner

private final class ConnectionPathTestSource: IOSConnectionPathSource {
  var updateHandler: ((IOSConnectionPathSample) -> Void)?
  private(set) var started = false
  private(set) var cancelled = false

  func start(queue: DispatchQueue) { started = true }
  func cancel() { cancelled = true }
  func emit(_ sample: IOSConnectionPathSample) { updateHandler?(sample) }
}

private final class ConnectionPathTestScheduler {
  private(set) var delays: [TimeInterval] = []
  private var callbacks: [() -> Void] = []
  private var cancelled: [Bool] = []

  func schedule(_ delay: TimeInterval, _ callback: @escaping () -> Void) -> () -> Void {
    delays.append(delay)
    callbacks.append(callback)
    cancelled.append(false)
    let index = callbacks.count - 1
    return { [weak self] in self?.cancelled[index] = true }
  }

  func fire(_ index: Int) {
    guard !cancelled[index] else { return }
    callbacks[index]()
  }
}

final class ConnectionPathMonitorTests: XCTestCase {
  private func payload(
    _ status: String, generation: Int64, _ interfaces: [String],
    locationServices: String = "unknown"
  ) -> [String: Any] {
    [
      "version": 2, "generation": generation, "status": status,
      "interfaces": interfaces, "locationServices": locationServices,
    ]
  }

  private func assertPayload(
    _ actual: [String: Any], _ expected: [String: Any],
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(actual["version"] as? Int, expected["version"] as? Int, file: file, line: line)
    XCTAssertEqual(actual["generation"] as? Int64, expected["generation"] as? Int64, file: file, line: line)
    XCTAssertEqual(actual["status"] as? String, expected["status"] as? String, file: file, line: line)
    XCTAssertEqual(actual["interfaces"] as? [String], expected["interfaces"] as? [String], file: file, line: line)
    XCTAssertEqual(actual["locationServices"] as? String,
                   expected["locationServices"] as? String, file: file, line: line)
  }

  func testRequestRequiresExactVersionKeysAndPositiveIntegerGeneration() {
    XCTAssertEqual(IOSConnectionPathRequest.parse(["version": 2, "generation": 7])?.generation, 7)
    XCTAssertNil(IOSConnectionPathRequest.parse(["version": 1, "generation": 7]))
    XCTAssertNil(IOSConnectionPathRequest.parse(["version": true, "generation": 7]))
    XCTAssertNil(IOSConnectionPathRequest.parse(["version": 2, "generation": 0]))
    XCTAssertNil(IOSConnectionPathRequest.parse(["version": 2, "generation": 1.5]))
    XCTAssertNil(IOSConnectionPathRequest.parse(["version": 2, "generation": 7, "extra": 1]))
  }

  func testClassifiesEveryInterfaceAndRequiresConnection() {
    let cases: [(IOSConnectionPathSample, String, [String])] = [
      (.init(status: .satisfied, interfaces: [.wifi]), "detected", ["wifi"]),
      (.init(status: .satisfied, interfaces: [.cellular]), "detected", ["cellular"]),
      (.init(status: .satisfied, interfaces: [.wired]), "detected", ["wired"]),
      (.init(status: .satisfied, interfaces: [.other]), "detected", ["other"]),
      (.init(status: .requiresConnection, interfaces: []), "detected", []),
      (.init(status: .unsatisfied, interfaces: [.wifi]), "detected", ["wifi"]),
      (.init(status: .unsatisfied, interfaces: []), "notDetected", []),
      (.init(status: .unknown, interfaces: []), "unknown", []),
      (.init(status: .unknown, interfaces: [.other]), "detected", ["other"]),
    ]
    for (sample, status, interfaces) in cases {
      assertPayload(
        IOSConnectionPathSnapshot.observe(sample, generation: 3).payload,
        payload(status, generation: 3, interfaces))
    }
  }

  func testProductionProjectionDropsLoopbackAndDeduplicatesKnownInterfaces() {
    let loopbackOnly = IOSNWConnectionPathSource.sample(
      status: .unsatisfied, interfaceTypes: [.loopback])
    assertPayload(
      IOSConnectionPathSnapshot.observe(loopbackOnly, generation: 4).payload,
      payload("notDetected", generation: 4, []))

    let mixed = IOSNWConnectionPathSource.sample(
      status: .unsatisfied,
      interfaceTypes: [.loopback, .wifi, .wifi])
    assertPayload(
      IOSConnectionPathSnapshot.observe(mixed, generation: 5).payload,
      payload("detected", generation: 5, ["wifi"]))
  }

  func testNoFirstUpdateReturnsUnknownAfterOneSecondThenPublishesLateUpdate() {
    let source = ConnectionPathTestSource()
    let scheduler = ConnectionPathTestScheduler()
    var replies: [[String: Any]] = []
    var events: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { source }, readLocation: { _ in },
      schedule: scheduler.schedule, publish: { events.append($0) })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 9)) { replies.append($0) }
    XCTAssertEqual(scheduler.delays, [1.0])
    XCTAssertTrue(source.started)
    XCTAssertTrue(replies.isEmpty)

    scheduler.fire(0)
    assertPayload(replies[0], payload("unknown", generation: 9, []))
    source.emit(.init(status: .satisfied, interfaces: [.wifi]))
    assertPayload(events[0], payload("detected", generation: 9, ["wifi"]))
  }

  func testInactiveRetiresMonitorAndForegroundStartsFreshSource() {
    let first = ConnectionPathTestSource()
    let second = ConnectionPathTestSource()
    var sources = [first, second]
    var replies: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { sources.removeFirst() }, readLocation: { _ in }, publish: { _ in })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 1)) { replies.append($0) }
    first.emit(.init(status: .satisfied, interfaces: [.cellular]))
    monitor.didBecomeInactive()
    XCTAssertTrue(first.cancelled)

    monitor.didBecomeActive()
    monitor.start(.init(generation: 2)) { replies.append($0) }
    second.emit(.init(status: .unsatisfied, interfaces: []))
    XCTAssertTrue(second.started)
    assertPayload(replies[0], payload("detected", generation: 1, ["cellular"]))
    assertPayload(replies[1], payload("notDetected", generation: 2, []))
  }

  func testBackgroundAndReplacementIgnoreStaleCallbacksAndStops() {
    let first = ConnectionPathTestSource()
    let second = ConnectionPathTestSource()
    var sources = [first, second]
    var replies: [[String: Any]] = []
    var events: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { sources.removeFirst() }, readLocation: { _ in },
      publish: { events.append($0) })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 4)) { replies.append($0) }
    let staleCallback = first.updateHandler
    monitor.didBecomeInactive()
    monitor.didBecomeActive()
    monitor.start(.init(generation: 5)) { replies.append($0) }

    monitor.stop(.init(generation: 4))
    XCTAssertFalse(second.cancelled)
    staleCallback?(.init(status: .satisfied, interfaces: [.wifi]))
    XCTAssertTrue(events.isEmpty)
    second.emit(.init(status: .satisfied, interfaces: [.wired]))
    assertPayload(replies.last!, payload("detected", generation: 5, ["wired"]))
  }

  func testOlderStartCannotReplaceCurrentGeneration() {
    let source = ConnectionPathTestSource()
    var staleReply: [String: Any]?
    let monitor = IOSConnectionPathMonitor(
      makeSource: { source }, readLocation: { _ in }, publish: { _ in })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 8)) { _ in }
    monitor.start(.init(generation: 7)) { staleReply = $0 }
    XCTAssertFalse(source.cancelled)
    assertPayload(staleReply!, payload("unknown", generation: 7, []))
  }

  func testEngineRebindRetiresOldSessionAndAllowsGenerationRestart() {
    let first = ConnectionPathTestSource()
    let second = ConnectionPathTestSource()
    var sources = [first, second]
    var reply: [String: Any]?
    let monitor = IOSConnectionPathMonitor(
      makeSource: { sources.removeFirst() }, readLocation: { _ in }, publish: { _ in })
    monitor.rebind(active: true)
    monitor.start(.init(generation: 20)) { _ in }
    monitor.rebind(active: true)
    XCTAssertTrue(first.cancelled)
    monitor.start(.init(generation: 1)) { reply = $0 }
    second.emit(.init(status: .satisfied, interfaces: [.wifi]))
    assertPayload(reply!, payload("detected", generation: 1, ["wifi"]))
  }

  func testProductionNWPathSourceReturnsBoundedAdvisorySnapshotWithoutTraffic() {
    let received = expectation(description: "NWPathMonitor first update or bounded unknown")
    var snapshot: [String: Any]?
    let monitor = IOSConnectionPathMonitor(publish: { _ in })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 1)) {
      snapshot = $0
      received.fulfill()
    }
    wait(for: [received], timeout: 2.0)
    monitor.stop(.init(generation: 1))

    XCTAssertEqual(snapshot?["version"] as? Int, 2)
    XCTAssertEqual(snapshot?["generation"] as? Int64, 1)
    XCTAssertTrue(["detected", "notDetected", "unknown"].contains(snapshot?["status"] as? String))
    let interfaces = snapshot?["interfaces"] as? [String]
    XCTAssertNotNil(interfaces)
    XCTAssertTrue(Set(interfaces ?? []).isSubset(of: ["wifi", "cellular", "wired", "other"]))
    XCTAssertTrue(["on", "off", "unknown"].contains(snapshot?["locationServices"] as? String))
    let evidence = XCTAttachment(
      string: "status=\(snapshot?["status"] as? String ?? "missing") " +
        "interfaces=\((interfaces ?? []).joined(separator: ",")) " +
        "locationServices=\(snapshot?["locationServices"] as? String ?? "missing")")
    evidence.name = "Simulator NWPath advisory snapshot"
    evidence.lifetime = .keepAlways
    add(evidence)
  }

  func testLocationOnCanReplyBeforePathAndPathUpdateRetainsIt() {
    let source = ConnectionPathTestSource()
    var location: ((IOSLocationServicesState) -> Void)?
    var replies: [[String: Any]] = []
    var events: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { source }, readLocation: { location = $0 },
      publish: { events.append($0) })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 30)) { replies.append($0) }

    location?(.on)
    assertPayload(
      replies[0], payload("unknown", generation: 30, [], locationServices: "on"))
    source.emit(.init(status: .satisfied, interfaces: [.cellular]))
    assertPayload(
      events[0], payload("detected", generation: 30, ["cellular"], locationServices: "on"))
  }

  func testLocationOffArrivesIndependentlyAfterPath() {
    let source = ConnectionPathTestSource()
    var location: ((IOSLocationServicesState) -> Void)?
    var replies: [[String: Any]] = []
    var events: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { source }, readLocation: { location = $0 },
      publish: { events.append($0) })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 31)) { replies.append($0) }
    source.emit(.init(status: .unsatisfied, interfaces: []))
    assertPayload(replies[0], payload("notDetected", generation: 31, []))

    location?(.off)
    assertPayload(
      events[0], payload("notDetected", generation: 31, [], locationServices: "off"))
  }

  func testExplicitUnknownLocationCanReplyBeforePath() {
    let source = ConnectionPathTestSource()
    var location: ((IOSLocationServicesState) -> Void)?
    var replies: [[String: Any]] = []
    var events: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { source }, readLocation: { location = $0 },
      publish: { events.append($0) })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 32)) { replies.append($0) }
    location?(.unknown)
    assertPayload(replies[0], payload("unknown", generation: 32, []))

    source.emit(.init(status: .unsatisfied, interfaces: []))
    assertPayload(events[0], payload("notDetected", generation: 32, []))
  }

  func testStaleLocationResultCannotCrossLifecycleOrGeneration() {
    let first = ConnectionPathTestSource()
    let second = ConnectionPathTestSource()
    var sources = [first, second]
    var locationCallbacks: [(IOSLocationServicesState) -> Void] = []
    var replies: [[String: Any]] = []
    var events: [[String: Any]] = []
    let monitor = IOSConnectionPathMonitor(
      makeSource: { sources.removeFirst() },
      readLocation: { locationCallbacks.append($0) },
      publish: { events.append($0) })
    monitor.didBecomeActive()
    monitor.start(.init(generation: 40)) { replies.append($0) }
    monitor.didBecomeInactive()
    monitor.didBecomeActive()
    monitor.start(.init(generation: 41)) { replies.append($0) }

    locationCallbacks[0](.on)
    XCTAssertTrue(events.isEmpty)
    locationCallbacks[1](.off)
    assertPayload(
      replies.last!, payload("unknown", generation: 41, [], locationServices: "off"))
  }

  func testLocationReaderQueriesOffMainAndReturnsOnlyStateOnMain() {
    let completed = expectation(description: "location state returned on main")
    let reader = IOSLocationServicesReader(
      queue: DispatchQueue(label: "connection-path-location-test"),
      query: {
        XCTAssertFalse(Thread.isMainThread)
        return true
      })
    reader.read { state in
      XCTAssertTrue(Thread.isMainThread)
      XCTAssertEqual(state, .on)
      completed.fulfill()
    }
    wait(for: [completed], timeout: 2)
  }
}
