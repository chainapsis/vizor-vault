import CoreGraphics
import Foundation
import MetalKit
import XCTest
#if canImport(UIKit)
import UIKit
#endif
@testable import Runner

final class VaultLiquidMetalMarkTests: XCTestCase {
  func testPosterWaitsForAnActualPresentation() {
    var state = IOSVaultLiquidMetalPresentation()
    XCTAssertTrue(state.awaitingFirstFrame)
    XCTAssertTrue(state.didPresent(generation: state.generation))
    XCTAssertFalse(state.awaitingFirstFrame)
  }

  func testMaterialChangeRestoresPosterUntilItsOwnFrameIsPresented() {
    var state = IOSVaultLiquidMetalPresentation()
    let oldGeneration = state.generation
    state.didPresent(generation: oldGeneration)
    state.invalidate()
    XCTAssertTrue(state.awaitingFirstFrame)
    XCTAssertFalse(state.didPresent(generation: oldGeneration))
    XCTAssertTrue(state.awaitingFirstFrame)
    XCTAssertTrue(state.didPresent(generation: state.generation))
    XCTAssertFalse(state.awaitingFirstFrame)
  }

  func testStalePresentationCannotRetireAnotherPendingMaterial() {
    var state = IOSVaultLiquidMetalPresentation()
    state.invalidate()
    let firstPending = state.generation
    state.invalidate()
    XCTAssertFalse(state.didPresent(generation: firstPending))
    XCTAssertTrue(state.awaitingFirstFrame)
  }

  #if canImport(UIKit)
  @MainActor
  func testVaultPosterExistsBeforeWindowOrMetalReadiness() throws {
    let mark = IOSVaultLiquidMetalMarkView()
    let poster = try XCTUnwrap(mark.subviews.compactMap { $0 as? UIImageView }.first)
    XCTAssertNil(mark.window)
    XCTAssertFalse(poster.isHidden)
    XCTAssertEqual(poster.image?.size, CGSize(width: 56, height: 56))
    XCTAssertEqual(poster.image?.cgImage?.width, 168)
    mark.frame = CGRect(x: 0, y: 0, width: 56, height: 56)
    if #available(iOS 17.0, *) {
      mark.traitOverrides.userInterfaceStyle = .light
      mark.updateTraitsIfNeeded()
    }
    else { mark.overrideUserInterfaceStyle = .light }
    mark.setNeedsLayout()
    mark.layoutIfNeeded()
    let light = try XCTUnwrap(poster.image)
    if #available(iOS 17.0, *) {
      mark.traitOverrides.userInterfaceStyle = .dark
      mark.updateTraitsIfNeeded()
    }
    else { mark.overrideUserInterfaceStyle = .dark }
    mark.setNeedsLayout()
    mark.layoutIfNeeded()
    XCTAssertEqual(mark.traitCollection.userInterfaceStyle, .dark)
    XCTAssertFalse(poster.isHidden)
    XCTAssertFalse(try XCTUnwrap(poster.image) === light)
  }
  #endif

  func testMotionPolicyKeepsHealthyCallbacksAtFullRate() {
    var policy = IOSVaultLiquidMetalMotionPolicy()
    policy.setRunning(true)
    for tick in 0..<240 {
      policy.observeFrame(at: Double(tick) / 60)
      XCTAssertTrue(policy.shouldEncodeFrame())
    }
    XCTAssertEqual(policy.tier, 0)
  }

  func testMotionPolicyKeepsHalfEncodingWithHealthyCallbacksAndRepeatedRefresh() {
    var policy = IOSVaultLiquidMetalMotionPolicy()
    policy.setRunning(true)
    for tick in 0...60 { policy.observeFrame(at: Double(tick) / 40) }
    XCTAssertEqual(policy.tier, 1)
    var encoded = 0
    for tick in 1...240 {
      policy.setRunning(true) // Layout/trait refresh must not reset cadence.
      policy.observeFrame(at: 1.5 + Double(tick) / 60)
      if policy.shouldEncodeFrame() { encoded += 1 }
    }
    XCTAssertEqual(encoded, 120)
    XCTAssertEqual(policy.tier, 1)
  }

  func testMotionPolicyStopsOnlyAfterAnotherSlowCallbackWindow() {
    var policy = IOSVaultLiquidMetalMotionPolicy()
    policy.setRunning(true)
    for tick in 0...130 {
      policy.setRunning(true) // Repeated refresh must not erase the probe.
      policy.observeFrame(at: Double(tick) / 40)
    }
    XCTAssertEqual(policy.tier, 2)
    XCTAssertFalse(policy.shouldEncodeFrame())
  }

  func testMotionPolicyResetsProbeAndCadenceOnlyAfterResume() {
    var policy = IOSVaultLiquidMetalMotionPolicy()
    policy.setRunning(true)
    for tick in 0...60 { policy.observeFrame(at: Double(tick) / 40) }
    XCTAssertTrue(policy.shouldEncodeFrame())
    policy.setRunning(true)
    XCTAssertFalse(policy.shouldEncodeFrame())
    for tick in 1...40 { policy.observeFrame(at: 1.5 + Double(tick) / 40) }
    policy.setRunning(false)
    XCTAssertFalse(policy.shouldEncodeFrame())
    policy.setRunning(true)
    for tick in 0...40 { policy.observeFrame(at: 100 + Double(tick) / 40) }
    XCTAssertEqual(policy.tier, 1) // The paused interval is not a slow window.
    XCTAssertTrue(policy.shouldEncodeFrame())
  }

  func testDetachedAndPausedClockDoesNotAdvance() {
    var clock = IOSVaultLiquidMetalClock()
    XCTAssertEqual(clock.time(at: 20), 0)
    clock.setRunning(true, at: 20)
    XCTAssertEqual(clock.time(at: 21.25), 1.25)
    clock.setRunning(false, at: 21.25)
    XCTAssertEqual(clock.time(at: 90), 1.25)
    clock.setRunning(false, at: 100)
    clock.setRunning(true, at: 110)
    XCTAssertEqual(clock.time(at: 111), 2.25)
  }

  func testReplicaStartsAtThePublicPhaseWithoutSharingAnOwner() {
    var original = IOSVaultLiquidMetalClock(elapsed: 1)
    original.setRunning(true, at: 10)
    var replica = IOSVaultLiquidMetalClock(elapsed: original.time(at: 10.5))
    original.setRunning(false, at: 10.5)
    replica.setRunning(true, at: 10.5)
    XCTAssertEqual(original.time(at: 12), 1.5)
    XCTAssertEqual(replica.time(at: 12), 3)
  }

  func testReducedMotionAlwaysUsesFrameZero() {
    var clock = IOSVaultLiquidMetalClock(elapsed: 8)
    clock.setRunning(true, at: 10)
    XCTAssertEqual(clock.time(at: 20, reducedMotion: true), 0)
    clock.setRunning(false, at: 20)
    XCTAssertEqual(clock.time(at: 80, reducedMotion: true), 0)
    XCTAssertEqual(clock.time(at: 80), 18)
  }

  func testUniformsKeepFlutterLogicalAndPhysicalPixelContracts() {
    let value = IOSVaultLiquidMetalRenderer.Uniforms(size: CGSize(width: 56, height: 56),
      pixelRatio: 3, time: 1.25, dark: false)
    XCTAssertEqual(value.size, SIMD2(56, 56))
    XCTAssertEqual(value.imageBox, SIMD2(56, 56))
    XCTAssertEqual(value.texel.x, 1 / 4096, accuracy: 0.0000001)
    XCTAssertEqual(value.pixel.x, 1 / 168, accuracy: 0.0000001)
    XCTAssertEqual(value.minResolution, 168)
    XCTAssertEqual(value.time, 1.25)
    XCTAssertEqual(value.tone, 0)
    XCTAssertEqual(value.softness, 1)
  }

  func testUniformsKeepContainFitAndMinimumTwoTimesResolution() {
    let value = IOSVaultLiquidMetalRenderer.Uniforms(size: CGSize(width: 112, height: 56),
      pixelRatio: 1, time: 0, dark: true)
    XCTAssertEqual(value.imageBox, SIMD2(56, 56))
    XCTAssertEqual(value.minResolution, 112)
    XCTAssertEqual(value.tone, 1)
  }

  func testUniformLayoutMatchesMetalBufferABI() {
    typealias Uniforms = IOSVaultLiquidMetalRenderer.Uniforms
    XCTAssertEqual(MemoryLayout<Uniforms>.stride, 112)
    XCTAssertEqual(MemoryLayout<Uniforms>.offset(of: \Uniforms.colorBack), 32)
    XCTAssertEqual(MemoryLayout<Uniforms>.offset(of: \Uniforms.time), 68)
    XCTAssertEqual(MemoryLayout<Uniforms>.offset(of: \Uniforms.pixelRatio), 104)
  }

  func testActualMetalMaterialHasTransparentMarginsAndMovesAtDifferentTimes() throws {
    let renderer = try makeRenderer()
    for symbol in IOSVaultLiquidMetalSymbol.allCases {
      let first = try pixels(renderer, symbol: symbol, time: 0, dark: false)
      let later = try pixels(renderer, symbol: symbol, time: 1.25, dark: false)
      XCTAssertEqual(Array(first.prefix(4)), [0, 0, 0, 0], symbol.rawValue)
      XCTAssertNotEqual(first, later, symbol.rawValue)
      XCTAssertTrue(stride(from: 3, to: first.count, by: 4).contains { first[$0] > 0 }, symbol.rawValue)
    }
  }

  func testThemeTonePreservesAlphaAndRaisesDarkReflections() throws {
    let renderer = try makeRenderer()
    let light = try pixels(renderer, symbol: .vault, time: 0, dark: false)
    let dark = try pixels(renderer, symbol: .vault, time: 0, dark: true)
    var lifted = 0
    for offset in stride(from: 0, to: light.count, by: 4) {
      XCTAssertEqual(light[offset + 3], dark[offset + 3])
      if light[offset + 3] == 255 {
        for channel in 0..<3 {
          XCTAssertLessThanOrEqual(abs(Int(dark[offset + channel]) - Int(light[offset + channel]) - 31), 1)
        }
        lifted += 1
      }
    }
    XCTAssertGreaterThan(lifted, 0)
  }

  private func makeRenderer() throws -> IOSVaultLiquidMetalRenderer {
    let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
    var urls: [IOSVaultLiquidMetalSymbol: URL] = [:]
    let sourceURL: URL
    if let root = ProcessInfo.processInfo.environment["VAULT_METAL_TEST_ROOT"] {
      let base = URL(fileURLWithPath: root)
      sourceURL = base.appendingPathComponent("app/ios/Runner/LiquidMetal/VaultLiquidMetalMark.metal")
      for symbol in IOSVaultLiquidMetalSymbol.allCases {
        urls[symbol] = base.appendingPathComponent("app/ios/Runner/LiquidMetal/\(symbol.textureName).png")
      }
    } else {
      sourceURL = try XCTUnwrap(Bundle.main.url(forResource: "VaultLiquidMetalMark", withExtension: "metal", subdirectory: "LiquidMetal"))
      for symbol in IOSVaultLiquidMetalSymbol.allCases {
        urls[symbol] = try XCTUnwrap(Bundle.main.url(forResource: symbol.textureName,
          withExtension: "png", subdirectory: "LiquidMetal"))
      }
    }
    let library = try IOSVaultLiquidMetalRenderer.makeLibrary(device: device, sourceURL: sourceURL)
    return try IOSVaultLiquidMetalRenderer(device: device, library: library, textureURLs: urls)
  }

  private func pixels(_ renderer: IOSVaultLiquidMetalRenderer, symbol: IOSVaultLiquidMetalSymbol,
                      time: Float, dark: Bool) throws -> [UInt8] {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
      width: 168, height: 168, mipmapped: false)
    descriptor.usage = [.renderTarget]
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(renderer.device.makeTexture(descriptor: descriptor))
    let command = try XCTUnwrap(renderer.queue.makeCommandBuffer())
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    try renderer.encode(command: command, pass: pass, size: CGSize(width: 56, height: 56),
      drawableSize: CGSize(width: 168, height: 168), symbol: symbol, time: time, dark: dark)
    command.commit()
    command.waitUntilCompleted()
    XCTAssertEqual(command.status, .completed)
    var result = [UInt8](repeating: 0, count: 168 * 168 * 4)
    texture.getBytes(&result, bytesPerRow: 168 * 4, from: MTLRegionMake2D(0, 0, 168, 168), mipmapLevel: 0)
    return result
  }
}
