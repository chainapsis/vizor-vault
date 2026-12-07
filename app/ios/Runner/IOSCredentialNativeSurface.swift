import UIKit

/// Native word owners remain alive while the root Flutter credential surface
/// owns visibility. Suspending presentation grants no custody authority.
protocol IOSCredentialNativeParent: AnyObject {
  var credentialSuccessorIsCurrent: Bool { get }
  func suspendForCredential() throws
  func prepareCredentialSuccessor() -> Bool
  func resumeAfterCredential()
}

/// Uses only the exact over-full-screen modal container. It never reparents
/// Flutter, climbs arbitrary ancestors, or dismisses/recreates a private owner.
final class IOSCredentialNativeSurface {
  private weak var root: UIViewController?
  private weak var parent: UIViewController?
  private weak var window: UIWindow?
  private weak var scene: UIWindowScene?
  private weak var container: UIView?
  private weak var parentView: UIView?
  private let rootIsCurrent: () -> Bool
  private let cover: () -> Void
  private var suspended = false
  private var restored = false
  private var parentInteraction = false
  private var containerInteraction = false
  private var containerAccessibility = false

  init(root: UIViewController, parent: UIViewController,
       rootIsCurrent: @escaping () -> Bool, cover: @escaping () -> Void) throws {
    precondition(Thread.isMainThread)
    guard parent is IOSCredentialNativeParent,
          let rootView = root.viewIfLoaded, let parentView = parent.viewIfLoaded,
          let window = rootView.window, parentView.window === window,
          let scene = window.windowScene,
          parent.presentingViewController === root,
          root.presentedViewController === parent,
          parent.presentedViewController == nil,
          parent.modalPresentationStyle == .overFullScreen,
          let container = parent.presentationController?.containerView,
          container.window === window, parentView.isDescendant(of: container),
          !rootView.isDescendant(of: container), rootIsCurrent() else {
      throw IOSVaultFailure.inactive
    }
    self.root = root; self.parent = parent; self.window = window; self.scene = scene
    self.container = container; self.parentView = parentView
    self.rootIsCurrent = rootIsCurrent; self.cover = cover
  }

  private var sameHierarchy: Bool {
    guard rootIsCurrent(), let root, let parent, let window, let scene,
          let container, let parentView,
          root.viewIfLoaded?.window === window, window.windowScene === scene,
          parent.viewIfLoaded === parentView, parentView.window === window,
          parent.presentingViewController === root, root.presentedViewController === parent,
          !parent.isBeingDismissed, !parent.isBeingPresented,
          parent.presentationController?.containerView === container,
          container.window === window, parentView.isDescendant(of: container),
          let rootView = root.viewIfLoaded, !rootView.isDescendant(of: container)
    else { return false }
    return true
  }

  func suspend() throws {
    precondition(Thread.isMainThread)
    cover()
    guard !suspended, sameHierarchy, let parent = parent as? IOSCredentialNativeParent,
          parent.credentialSuccessorIsCurrent, let parentView, let container else {
      throw IOSVaultFailure.inactive
    }
    parentInteraction = parentView.isUserInteractionEnabled
    containerInteraction = container.isUserInteractionEnabled
    containerAccessibility = container.accessibilityElementsHidden
    try parent.suspendForCredential()
    parentView.endEditing(true)
    parentView.isUserInteractionEnabled = false
    parentView.isHidden = true
    container.accessibilityElementsHidden = true
    container.isUserInteractionEnabled = false
    // A transparent but live UIKit presentation container can still win hits.
    // Its exact exclusion from the Flutter root was checked above.
    container.isHidden = true
    suspended = true
  }

  /// The native shield is the opaque successor; private content stays fenced
  /// until the inert Flutter barrier has acknowledged release.
  func restoreOpaqueSuccessor() -> Bool {
    precondition(Thread.isMainThread)
    cover()
    // A release NACK retries the same handoff. Revalidate its exact opaque
    // successor while input and accessibility remain fenced until release.
    guard suspended, sameHierarchy,
          let parent = parent as? IOSCredentialNativeParent,
          parent.credentialSuccessorIsCurrent,
          let parentView, let container, let window,
          !parentView.isUserInteractionEnabled, !container.isUserInteractionEnabled,
          container.accessibilityElementsHidden,
          parent.prepareCredentialSuccessor() else { return false }
    container.isHidden = false
    parentView.isHidden = false
    parentView.layoutIfNeeded()
    guard sameHierarchy, parentView.convert(parentView.bounds, to: window).contains(window.bounds),
          !parentView.bounds.isEmpty, parent.prepareCredentialSuccessor() else { return false }
    restored = true
    return true
  }

  func completeRelease() {
    precondition(Thread.isMainThread)
    guard suspended, restored, sameHierarchy,
          let parent = parent as? IOSCredentialNativeParent,
          parent.credentialSuccessorIsCurrent, let parentView, let container else { return }
    container.accessibilityElementsHidden = containerAccessibility
    container.isUserInteractionEnabled = containerInteraction
    parentView.isUserInteractionEnabled = parentInteraction
    suspended = false
    parent.resumeAfterCredential()
  }

  /// Recovery can intentionally dismiss its still-owned controller for an
  /// existing public setup phase. Restore only its opaque shield first, so the
  /// same controller is not left hidden/disabled on its next presentation.
  func retireForPublicSuccessor() -> Bool {
    precondition(Thread.isMainThread)
    cover()
    guard suspended, sameHierarchy, let parentView, let container,
          let parent = parent as? IOSCredentialNativeParent,
          parent.prepareCredentialSuccessor() else { return false }
    container.isHidden = false; parentView.isHidden = false
    container.accessibilityElementsHidden = containerAccessibility
    container.isUserInteractionEnabled = containerInteraction
    parentView.isUserInteractionEnabled = parentInteraction
    suspended = false
    return true
  }

  /// Engine retirement permanently excludes this exact native private view.
  /// It may be detached, so absence from a window is not used as destruction
  /// proof and no container belonging to a successor is modified.
  func concealRetiredEngine() -> Bool {
    precondition(Thread.isMainThread)
    cover()
    guard let parentView, parent?.viewIfLoaded === parentView else { return false }
    parentView.endEditing(true)
    parentView.isHidden = true
    parentView.isUserInteractionEnabled = false
    parentView.accessibilityElementsHidden = true
    return parentView.isHidden && !parentView.isUserInteractionEnabled && parentView.accessibilityElementsHidden
  }
}
