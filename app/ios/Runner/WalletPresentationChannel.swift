import Flutter
import Foundation

protocol IOSWalletPresentationSource {
  func selectedPresentation() throws -> IOSWalletPresentation
  func selectedDisplayIdentity(session: IOSWalletSelectionSession, generation: UInt64) throws
    -> (shortId: String, avatar: Int, name: String)
  func selectedWalletSummary(session: IOSWalletSelectionSession) throws -> (number: Int, count: Int)
  func selectionSession() throws -> IOSWalletSelectionSession
}

extension IOSMultiWalletStore: IOSWalletPresentationSource {}

/// Decode and reply without retaining the bridge or acquiring a storage owner.
enum IOSWalletPresentationMethod: String {
  case vaultPresentationRead, vaultPresentationWrite, vaultAvatarRead, vaultAvatarWrite
  case selectedWalletDisplayIdentity, selectedWalletSummary, walletSelectionSession

  typealias Update = (
    String?, UInt8?, IOSWalletSelectionSession,
    @escaping (Result<IOSWalletPresentation, IOSVaultFailure>) -> Void
  ) -> Void

  func handle(
    _ arguments: Any?, store: IOSWalletPresentationSource, active: () -> Bool,
    context: () -> IOSAvatarContext?, update: Update, result: @escaping FlutterResult
  ) {
    switch self {
    case .vaultAvatarRead, .vaultAvatarWrite:
      handleAvatar(arguments, store: store, context: context, update: update, result: result)
    case .vaultPresentationRead:
      guard IOSPresentationRequest.selectedRead(arguments) else {
        result(NativeBridge.flutterError(code: "invalid_argument", message: "Invalid presentation read.")); return
      }
      do {
        guard let context = context() else { throw IOSVaultFailure.unavailable }
        let presentation = try IOSSelectedWalletPresentationRead.resolve(context: context) {
          try store.selectedPresentation()
        }
        let name = IOSAccountNameChannelValue.encode(presentation?.name)
        let session: Any = presentation.map { $0.session.wire as Any } ?? NSNull()
        #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
        IOSAppE2E.recordPresentationName(operation: "read", name: presentation?.name)
        #endif
        result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                "accountName": name,
                "session": session])
      }
      catch IOSVaultFailure.unavailable {
        result(NativeBridge.flutterError(code: "vault_unavailable", message: "Account name is unavailable now."))
      }
      catch { result(NativeBridge.flutterError(code: "vault_storage", message: "Account name could not be read.")) }
    case .vaultPresentationWrite:
      guard let request = IOSPresentationRequest.selectedWrite(arguments) else {
        result(NativeBridge.flutterError(code: "invalid_argument", message: "Invalid account name.")); return
      }
      update(request.0, request.2.flatMap { UInt8($0.rawValue) }, request.1) { outcome in
        switch outcome {
        case .success(let saved):
          #if DEBUG && VAULT_APP_E2E && targetEnvironment(simulator)
          IOSAppE2E.recordPresentationName(operation: "write", name: saved.name)
          #endif
          var reply: [String: Any] = ["version": 2, "network": IOSVaultNetwork.selected == .mainnet ? 0 : 1,
                  "accountName": IOSAccountNameChannelValue.encode(saved.name),
                  "session": saved.session.wire]
          if request.2 != nil { reply["avatar"] = String(format: "%02d", saved.avatar) }
          result(reply)
        case .failure(let failure):
          result(NativeBridge.flutterError(failure: failure, message: "Account name could not be saved."))
        }
      }
    case .selectedWalletDisplayIdentity:
      guard active(),
            let request = IOSPresentationRequest.selectedDisplayIdentity(arguments) else {
        result(NativeBridge.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now.")); return
      }
      do {
        let display = try store.selectedDisplayIdentity(session: request.0, generation: request.1)
        result(["version": 2, "shortId": display.shortId, "avatar": display.avatar, "name": display.name])
      } catch {
        result(NativeBridge.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now."))
      }
    case .selectedWalletSummary:
      guard active(),
            let session = IOSPresentationRequest.selectedSummary(arguments) else {
        result(NativeBridge.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now.")); return
      }
      do {
        let facts = try store.selectedWalletSummary(session: session)
        result(["version": 2, "number": facts.number, "count": facts.count])
      } catch {
        result(NativeBridge.flutterError(code: "vault_inactive", message: "Wallet presentation is unavailable now."))
      }
    case .walletSelectionSession:
      guard IOSPresentationRequest.read(arguments) else {
        result(NativeBridge.flutterError(code: "invalid_argument", message: "Invalid wallet selection session request.")); return
      }
      do {
        result(["version": 1, "session": try store.selectionSession().wire])
      } catch {
        result(NativeBridge.flutterError(code: "vault_inactive", message: "Wallet selection is unavailable now."))
      }
    }
  }

  private func handleAvatar(
    _ arguments: Any?, store: IOSWalletPresentationSource, context: () -> IOSAvatarContext?,
    update: Update, result: @escaping FlutterResult
  ) {
    let requested = self == .vaultAvatarWrite
      ? IOSPresentationRequest.selectedAvatarWrite(arguments) : nil
    guard self == .vaultAvatarWrite
      ? requested != nil : IOSPresentationRequest.selectedRead(arguments) else {
      result(NativeBridge.flutterError(code: "invalid_argument", message: "Profile image is unavailable now."))
      return
    }
    guard let context = context() else {
      result(NativeBridge.flutterError(code: "vault_unavailable", message: "Profile image is unavailable now."))
      return
    }
    guard context.kind == .base else {
      if self == .vaultAvatarRead {
        result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                "avatar": NSNull(), "session": NSNull()])
      } else {
        result(NativeBridge.flutterError(code: "vault_unavailable", message: "Profile image is unavailable now."))
      }
      return
    }
    if let requested {
      guard let avatar = UInt8(requested.0.rawValue) else {
        result(NativeBridge.flutterError(code: "invalid_argument", message: "Profile image is unavailable now."))
        return
      }
      update(nil, avatar, requested.1) { outcome in
        switch outcome {
        case .success(let presentation):
          let avatarValue: Any = presentation.avatar == 0
            ? NSNull() : String(format: "%02d", presentation.avatar)
          result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
                  "avatar": avatarValue, "session": presentation.session.wire])
        case .failure(let failure):
          result(NativeBridge.flutterError(failure: failure, message: "Profile image is unavailable now."))
        }
      }
      return
    }
    do {
      let presentation = try store.selectedPresentation()
      let avatarValue: Any = presentation.avatar == 0
        ? NSNull() : String(format: "%02d", presentation.avatar)
      result(["version": 2, "network": context.network == .mainnet ? 0 : 1,
              "avatar": avatarValue, "session": presentation.session.wire])
    } catch {
      result(NativeBridge.flutterError(code: "vault_storage", message: "Profile image is unavailable now."))
    }
  }
}
