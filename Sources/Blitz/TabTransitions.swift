import ObjectiveC.runtime
import SwiftUI
import UIKit

extension View {
    /// Installs a subtle, directional, interruptible crossfade-slide transition
    /// on the enclosing `UITabBarController` while preserving the native iOS 26 tab bar.
    func smoothTabTransitions() -> some View {
        background {
            TabTransitionHook()
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

private struct TabTransitionHook: UIViewRepresentable {
    func makeUIView(context: Context) -> HookView {
        HookView()
    }

    func updateUIView(_ uiView: HookView, context: Context) {
        uiView.attachIfPossible()
    }

    final class HookView: UIView {
        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            backgroundColor = .clear
        }

        required init?(coder: NSCoder) {
            fatalError("init(coder:) has not been implemented")
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachIfPossible()
            // Re-check once on the next turn in case SwiftUI finishes assigning its delegate after mount.
            DispatchQueue.main.async { [weak self] in
                self?.attachIfPossible()
            }
        }

        func attachIfPossible() {
            guard let tabBarController = findTabBarController() else { return }
            if tabBarController.delegate is TabTransitionProxy { return }

            let proxy = TabTransitionProxy(wrapping: tabBarController.delegate)
            objc_setAssociatedObject(
                tabBarController,
                &proxyKey,
                proxy,
                .OBJC_ASSOCIATION_RETAIN_NONATOMIC
            )
            tabBarController.delegate = proxy
        }

        private func findTabBarController() -> UITabBarController? {
            var responder: UIResponder? = self
            while let current = responder {
                if let tabBarController = current as? UITabBarController {
                    return tabBarController
                }
                responder = current.next
            }
            return nil
        }
    }
}

private var proxyKey: UInt8 = 0

private final class TabTransitionProxy: NSObject, UITabBarControllerDelegate {
    private weak var originalDelegate: (any UITabBarControllerDelegate)?

    init(wrapping originalDelegate: (any UITabBarControllerDelegate)?) {
        self.originalDelegate = originalDelegate
        super.init()
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if super.responds(to: aSelector) { return true }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if let originalDelegate, originalDelegate.responds(to: aSelector) {
            return originalDelegate
        }
        return super.forwardingTarget(for: aSelector)
    }

    func tabBarController(
        _ tabBarController: UITabBarController,
        animationControllerForTransitionFrom fromVC: UIViewController,
        to toVC: UIViewController
    ) -> (any UIViewControllerAnimatedTransitioning)? {
        guard let viewControllers = tabBarController.viewControllers,
              let fromIndex = viewControllers.firstIndex(of: fromVC),
              let toIndex = viewControllers.firstIndex(of: toVC),
              fromIndex != toIndex
        else { return nil }

        let forward = toIndex > fromIndex
        return TabPageAnimator(forward: forward)
    }
}

private final class TabPageAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let forward: Bool
    private var animator: UIViewPropertyAnimator?

    private var reduceMotion: Bool { UIAccessibility.isReduceMotionEnabled }

    init(forward: Bool) {
        self.forward = forward
        super.init()
    }

    func transitionDuration(using transitionContext: (any UIViewControllerContextTransitioning)?) -> TimeInterval {
        reduceMotion ? 0.16 : 0.24
    }

    func animateTransition(using transitionContext: any UIViewControllerContextTransitioning) {
        let propertyAnimator = makeAnimator(using: transitionContext)
        propertyAnimator.startAnimation()
    }

    func interruptibleAnimator(
        using transitionContext: any UIViewControllerContextTransitioning
    ) -> any UIViewImplicitlyAnimating {
        if let animator { return animator }
        return makeAnimator(using: transitionContext)
    }

    private func makeAnimator(
        using transitionContext: any UIViewControllerContextTransitioning
    ) -> UIViewPropertyAnimator {
        let containerView = transitionContext.containerView
        let duration = transitionDuration(using: transitionContext)

        guard let fromVC = transitionContext.viewController(forKey: .from),
              let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from) ?? fromVC.view,
              let toView = transitionContext.view(forKey: .to) ?? toVC.view
        else {
            let noop = UIViewPropertyAnimator(duration: 0, curve: .linear)
            noop.addCompletion { _ in transitionContext.completeTransition(true) }
            return noop
        }

        let finalFrame = transitionContext.finalFrame(for: toVC)
        toView.frame = finalFrame == .zero ? containerView.bounds : finalFrame

        let shift: CGFloat = reduceMotion ? 0 : (forward ? 18 : -18)
        toView.alpha = 0
        toView.transform = CGAffineTransform(translationX: shift, y: 0)
        containerView.addSubview(toView)

        let propertyAnimator = UIViewPropertyAnimator(
            duration: duration,
            controlPoint1: CGPoint(x: 0.23, y: 1),
            controlPoint2: CGPoint(x: 0.32, y: 1)
        )
        propertyAnimator.isUserInteractionEnabled = true
        propertyAnimator.isInterruptible = true

        propertyAnimator.addAnimations {
            toView.alpha = 1
            toView.transform = .identity
            fromView.alpha = 0
            fromView.transform = CGAffineTransform(translationX: -shift, y: 0)
        }

        propertyAnimator.addCompletion { [weak self] position in
            let completed = position == .end && !transitionContext.transitionWasCancelled
            fromView.transform = .identity
            fromView.alpha = 1
            toView.transform = .identity
            toView.alpha = 1
            if !completed {
                toView.removeFromSuperview()
            }
            self?.animator = nil
            transitionContext.completeTransition(completed)
        }

        self.animator = propertyAnimator
        return propertyAnimator
    }
}
