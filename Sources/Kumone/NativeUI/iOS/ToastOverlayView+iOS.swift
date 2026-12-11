#if os(iOS)
import Combine
import UIKit

/// A view that only takes touches landing on its subviews; empty areas pass
/// through to whatever is underneath (overlays above a whole screen).
class PassthroughView: UIView {
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self ? nil : hit
    }
}

/// The glass capsule that shows one `ToastCenter` message (SwiftUI `ToastView`).
final class ToastBubbleView: UIView {
    // 足够实的底：regular material + 高不透明填充，背景再花
    // 文字也看得清（ultraThin 曾与背景图混成一片）。
    private let surface = GlassSurfaceView(shape: .rounded(14),
                                           material: .blur(.systemMaterial))
    private let label = UILabel()

    init(message: String) {
        super.init(frame: .zero)
        surface.shadow = .init(color: UIColor.black.withAlphaComponent(0.15), radius: 8, offset: CGSize(width: 0, height: 4))
        label.text = message
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        surface.backgroundColor = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.16, green: 0.15, blue: 0.22, alpha: 0.92)
                : UIColor.white.withAlphaComponent(0.92)
        }
        surface.layer.cornerRadius = 14
        surface.clipsToBounds = true
        surface.layer.borderWidth = 0.5
        surface.layer.borderColor = UIColor.separator.cgColor
        label.textColor = .label
        label.numberOfLines = 0
        label.textAlignment = .center
        surface.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        surface.contentView.addSubview(label)
        NSLayoutConstraint.activate([
            surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
            surface.leadingAnchor.constraint(equalTo: leadingAnchor),
            surface.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.topAnchor.constraint(equalTo: surface.topAnchor, constant: 9),
            label.bottomAnchor.constraint(equalTo: surface.bottomAnchor, constant: -9),
            label.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: 16),
            label.trailingAnchor.constraint(equalTo: surface.trailingAnchor, constant: -16),
        ])
        isAccessibilityElement = true
        accessibilityLabel = message
        accessibilityTraits = .staticText
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// Full-screen, touch-transparent overlay that shows `ToastCenter.shared`
/// messages at the top safe-area edge, sliding in from the top.
/// `accessoryStack` sits under the toast for other top banners.
final class ToastOverlayView: PassthroughView {
    /// 只有最高层窗口里的那份订阅 ToastCenter；页面内嵌的旧
    /// overlay 不再重复显示（曾与根 overlay 叠出多条）。
    var isPrimary = false {
        didSet { if isPrimary { subscribe() } }
    }
    /// Stack under the toast (8pt apart) for banners that share the top edge.
    let stack = UIStackView()
    private var current: (toast: Toast, view: ToastBubbleView)?
    private var bag = CancellableBag()

    override init(frame: CGRect) {
        super.init(frame: frame)
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            // 落在迷你条上方：最高层显示但不压搜索框/分类标签
            // （顶部位置曾压住搜索页标签行，2026-12-12 截图）。
            stack.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -168),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
        ])
    }

    private func subscribe() {
        ToastCenter.shared.$current
            .removeDuplicates()
            .sinkOnMain { [weak self] toast in self?.show(toast) }
            .store(in: &bag)
        show(ToastCenter.shared.current)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func show(_ toast: Toast?) {
        if let old = current {
            current = nil
            let view = old.view
            // Let the old bubble leave from where it is, outside the stack,
            // so the banners below don't jump while it animates away.
            let frame = view.convert(view.bounds, to: self)
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
            view.translatesAutoresizingMaskIntoConstraints = true
            view.frame = frame
            addSubview(view)
            animate {
                view.alpha = 0
                view.transform = CGAffineTransform(translationX: 0, y: -(view.bounds.height + 16))
            } completion: {
                view.removeFromSuperview()
            }
        }
        guard let toast else { return }
        let bubble = ToastBubbleView(message: toast.message)
        current = (toast, bubble)
        stack.insertArrangedSubview(bubble, at: 0)
        stack.layoutIfNeeded()
        bubble.alpha = 0
        // 玻璃形变出现：压扁 + 上移，弹簧弹回原形。
        bubble.transform = CGAffineTransform(translationX: 0, y: -(bubble.bounds.height + 16))
            .scaledBy(x: 0.92, y: 0.80)
        animate {
            bubble.alpha = 1
            bubble.transform = .identity
        }
        UIAccessibility.post(notification: .announcement, argument: toast.message)
    }

    /// SwiftUI `.spring(duration: 0.3)`.
    private func animate(_ changes: @escaping () -> Void, completion: (() -> Void)? = nil) {
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
            changes()
            completion?()
            return
        }
        let animator = UIViewPropertyAnimator(duration: 0.3, dampingRatio: 1, animations: changes)
        animator.isUserInteractionEnabled = true
        animator.addCompletion { _ in completion?() }
        animator.startAnimation()
    }
}
#endif

/// 提示专用最高层窗口：z-order 高于所有页面、sheet 与 alert，
/// 无论什么弹窗提示都在最上面；触摸穿透不挡操作。
@MainActor
final class ToastWindowManager {
    static let shared = ToastWindowManager()
    private var window: UIWindow?

    func start() {
        guard window == nil,
              let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive })
                ?? UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene }).first
        else { return }
        let window = UIWindow(windowScene: scene)
        window.windowLevel = .alert + 1
        window.backgroundColor = .clear
        window.isUserInteractionEnabled = false
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        let overlay = ToastOverlayView()
        overlay.isPrimary = true
        controller.view.addPinnedSubview(overlay)
        window.rootViewController = controller
        window.isHidden = false
        self.window = window
    }
}
