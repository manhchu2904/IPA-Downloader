import SwiftUI
import UIKit

enum AppTab: Hashable {
    case search
    case purchased
    case downloads
    case accounts
}

@main
struct IPADownloaderApp: App {
    @StateObject private var service = IPAToolService()

    init() {
        Self.configureBarAppearances()
        DebugLogger.start()
        JITHelper.prepareStartupJITPoolIfNeeded()
    }

    private static func configureBarAppearances() {
        if #available(iOS 26.0, *) {
            return
        }
        let tabBarAppearance = UITabBarAppearance()
        tabBarAppearance.configureWithDefaultBackground()
        UITabBar.appearance().standardAppearance = tabBarAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabBarAppearance
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(service)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject private var service: IPAToolService
    @State private var selectedTab: AppTab = .search

    private var activeDownloadCount: Int {
        service.activeDownloads.filter { $0.isRunning }.count
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                SearchView(
                    onOpenAccounts: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            selectedTab = .accounts
                        }
                    },
                    onOpenDownloads: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            selectedTab = .downloads
                        }
                    }
                )
                .background(TabBarTransitionInstaller())
                .tabItem {
                    Label("Tìm kiếm", systemImage: "magnifyingglass")
                }
                .tag(AppTab.search)

                PurchasedView(
                    onOpenAccounts: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            selectedTab = .accounts
                        }
                    },
                    onOpenDownloads: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            selectedTab = .downloads
                        }
                    }
                )
                .tabItem {
                    Label("Đã mua", systemImage: "bag.fill")
                }
                .tag(AppTab.purchased)

                DownloadsView(
                    onOpenSearch: {
                        withAnimation(.easeInOut(duration: 0.24)) {
                            selectedTab = .search
                        }
                    }
                )
                .tabItem {
                    Label("Tải xuống", systemImage: "arrow.down.circle.fill")
                }
                .badge(activeDownloadCount)
                .tag(AppTab.downloads)

                AccountsView()
                    .tabItem {
                        Label("Tài khoản", systemImage: "person.crop.circle.fill")
                    }
                    .tag(AppTab.accounts)
            }
            .animation(.easeInOut(duration: 0.24), value: selectedTab)

            if let toast = service.activeToast {
                ModernFloatingToast(
                    icon: toast.icon,
                    title: toast.title,
                    subtitle: toast.subtitle,
                    iconGradient: toastGradient(for: toast.kind),
                    actionTitle: toast.actionTitle,
                    action: toastAction(for: toast),
                    onDismiss: { service.dismissToast() }
                )
                .id(toast.id)
                .zIndex(10)
                .padding(.bottom, service.isBottomSelectionBarVisible ? 116 : 54)
                .transition(
                    .asymmetric(
                        insertion: .move(edge: .bottom).combined(with: .opacity),
                        removal: .move(edge: .bottom).combined(with: .opacity)
                    )
                )
            }
        }
        .animation(.spring(response: 0.34, dampingFraction: 0.84), value: service.activeToast?.id)
        .animation(.spring(response: 0.3, dampingFraction: 0.86), value: service.isBottomSelectionBarVisible)
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "ipadlbackup" {
                withAnimation(.easeInOut(duration: 0.24)) {
                    selectedTab = .accounts
                }
                service.stageIncomingAccountBackup(url: url)
            } else {
                withAnimation(.easeInOut(duration: 0.24)) {
                    selectedTab = .downloads
                }
                service.importIPAFiles(from: [url], autoInstallSingle: true)
            }
        }
    }

    private func toastGradient(for kind: AppToastKind) -> LinearGradient {
        switch kind {
        case .download:
            return AppTheme.primaryGradient
        case .deleteUndo:
            return AppTheme.coralGradient
        case .info:
            return AppTheme.emeraldGradient
        }
    }

    private func toastAction(for toast: AppToastBanner) -> (() -> Void)? {
        guard toast.actionTitle != nil else { return nil }
        return {
            switch toast.kind {
            case .download:
                service.dismissToast()
                withAnimation(.easeInOut(duration: 0.24)) {
                    selectedTab = .downloads
                }
            case .deleteUndo:
                service.undoLastDeletion()
            case .info:
                service.dismissToast()
            }
        }
    }
}

private struct TabBarTransitionInstaller: UIViewControllerRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIViewController(context: Context) -> InstallerViewController {
        let vc = InstallerViewController()
        vc.view.isUserInteractionEnabled = false
        vc.view.backgroundColor = .clear
        vc.onInstall = { tabBarController in
            context.coordinator.attach(to: tabBarController)
        }
        return vc
    }

    func updateUIViewController(_ uiViewController: InstallerViewController, context: Context) {
        uiViewController.installIfNeeded()
    }

    final class InstallerViewController: UIViewController {
        var onInstall: ((UITabBarController) -> Void)?

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            installIfNeeded()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            installIfNeeded()
        }

        func installIfNeeded() {
            if let tab = self.tabBarController ?? Self.findTabBarController(from: self.view.window?.rootViewController) {
                onInstall?(tab)
            }
        }

        private static func findTabBarController(from root: UIViewController?) -> UITabBarController? {
            guard let root else { return nil }
            if let tab = root as? UITabBarController {
                return tab
            }
            for child in root.children {
                if let found = findTabBarController(from: child) {
                    return found
                }
            }
            if let presented = root.presentedViewController {
                return findTabBarController(from: presented)
            }
            return nil
        }
    }

    final class Coordinator: NSObject, UITabBarControllerDelegate {
        private weak var attachedTabBarController: UITabBarController?
        private weak var forwardingDelegate: UITabBarControllerDelegate?

        func attach(to tabBarController: UITabBarController) {
            if tabBarController.delegate !== self {
                forwardingDelegate = tabBarController.delegate
                tabBarController.delegate = self
            }
            attachedTabBarController = tabBarController
        }

        func tabBarController(_ tabBarController: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            if let forwardingDelegate,
               forwardingDelegate !== self,
               let result = forwardingDelegate.tabBarController?(tabBarController, shouldSelect: viewController) {
                return result
            }
            return true
        }

        func tabBarController(_ tabBarController: UITabBarController, didSelect viewController: UIViewController) {
            if let forwardingDelegate, forwardingDelegate !== self {
                forwardingDelegate.tabBarController?(tabBarController, didSelect: viewController)
            }
        }

        func tabBarController(
            _ tabBarController: UITabBarController,
            animationControllerForTransitionFrom fromVC: UIViewController,
            to toVC: UIViewController
        ) -> UIViewControllerAnimatedTransitioning? {
            guard fromVC !== toVC,
                  let vcs = tabBarController.viewControllers,
                  let fromIdx = vcs.firstIndex(of: fromVC),
                  let toIdx = vcs.firstIndex(of: toVC) else {
                return nil
            }
            let direction: CGFloat = toIdx > fromIdx ? 1.0 : -1.0
            return TabSwitchAnimator(direction: direction)
        }
    }
}

private final class TabSwitchAnimator: NSObject, UIViewControllerAnimatedTransitioning {
    private let direction: CGFloat

    init(direction: CGFloat) {
        self.direction = direction
        super.init()
    }

    func transitionDuration(using transitionContext: UIViewControllerContextTransitioning?) -> TimeInterval {
        0.22
    }

    func animateTransition(using transitionContext: UIViewControllerContextTransitioning) {
        guard let toVC = transitionContext.viewController(forKey: .to),
              let fromView = transitionContext.view(forKey: .from),
              let toView = transitionContext.view(forKey: .to) else {
            transitionContext.completeTransition(true)
            return
        }

        let container = transitionContext.containerView
        let finalFrame = transitionContext.finalFrame(for: toVC)

        fromView.layer.removeAllAnimations()
        toView.layer.removeAllAnimations()
        fromView.transform = .identity
        toView.transform = .identity

        toView.frame = finalFrame.isEmpty ? container.bounds : finalFrame
        toView.alpha = 0
        container.addSubview(toView)
        toView.layoutIfNeeded()

        let fromSnapshot = fromView.snapshotView(afterScreenUpdates: false)
        if let fromSnapshot {
            fromSnapshot.frame = fromView.frame
            container.addSubview(fromSnapshot)
            fromView.isHidden = true
        }

        let slideOffset: CGFloat = -14 * direction

        UIView.animate(
            withDuration: transitionDuration(using: transitionContext),
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction]
        ) {
            toView.alpha = 1
            if let fromSnapshot {
                fromSnapshot.alpha = 0
                fromSnapshot.transform = CGAffineTransform(translationX: slideOffset, y: 0)
            } else {
                fromView.alpha = 0
            }
        } completion: { _ in
            fromSnapshot?.removeFromSuperview()
            fromView.isHidden = false
            fromView.transform = .identity
            fromView.alpha = 1
            toView.transform = .identity
            toView.alpha = 1
            if !transitionContext.transitionWasCancelled {
                fromView.removeFromSuperview()
            }
            transitionContext.completeTransition(!transitionContext.transitionWasCancelled)
        }
    }
}
