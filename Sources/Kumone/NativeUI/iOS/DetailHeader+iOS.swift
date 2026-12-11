#if os(iOS)
// `DetailHeaderView` — the playlist / album page header (iOS), both layouts
// of the SwiftUI pages:
//
// - compact (phone): 120pt cover beside a 3-line 16pt bold title, byline and
//   meta; the description as a 2-line button with a chevron; a full-width
//   播放全部 (N) capsule, the download circle and one more circle (心动模式 /
//   收藏).
// - regular (iPad): 200pt cover, kicker, title, byline, meta, description,
//   then the 播放全部 capsule, a quiet capsule (心动模式 / 收藏 / 已收藏) and
//   the download circle; 210pt tall.
//
// `DetailHeaderSkeletonView` is the loading placeholder of both, and
// `DescriptionSheetController` the 歌单简介 / 专辑简介 sheet with 完成.
import UIKit

struct DetailHeaderContent: Hashable {
    enum Byline: Hashable {
        case none
        case creator(name: String, avatarURL: String?)
        case artist(name: String, id: Int)
    }

    enum Secondary: Hashable {
        case none
        case heartbeat
        case subscribe(isSubscribed: Bool)
    }

    var coverURL: String?
    var kicker: String
    var title: String
    var compactTitle: String
    var byline: Byline
    var compactByline: Byline
    var meta: String
    var compactMeta: String
    var description: String?
    var descriptionTitle: String
    var playTitle: String
    var compactPlayTitle: String
    var playEnabled: Bool
    var secondary: Secondary
}

final class DetailHeaderView: UIView {
    var onPlay: (() -> Void)?
    var onShuffle: (() -> Void)?
    var onSecondary: (() -> Void)?

    private let content: DetailHeaderContent

    init(content: DetailHeaderContent, compact: Bool, download: UIView) {
        self.content = content
        super.init(frame: .zero)
        download.removeFromSuperview()
        let root = compact ? makeCompact(download: download) : makeRegular(download: download)
        addPinnedSubview(root)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Compact

    private func makeCompact(download: UIView) -> UIView {
        // 参考视频效果：封面全幅头图 + 底部渐隐 + 居中标题 + 白色播放胶囊，
        // 两侧圆形玻璃按钮（下载 / 收藏·心动）。高透明适配：头图圆角卡片，
        // 渐隐到透明与页面玻璃底融合，不做整页深色。
        let hero = UIView()
        hero.layer.cornerRadius = 24
        hero.layer.cornerCurve = .continuous
        hero.clipsToBounds = true
        hero.heightAnchor.constraint(equalToConstant: 320).isActive = true
        let artwork = ArtworkImageView()
        artwork.shape = .rect
        artwork.setURL(content.coverURL?.resizedImageURL(768))
        hero.addPinnedSubview(artwork)
        let shade = HeroShadeView()
        hero.addPinnedSubview(shade)

        let title = UILabel()
        title.text = content.compactTitle
        title.font = .systemFont(ofSize: 22, weight: .bold)
        title.textColor = .white
        title.textAlignment = .center
        title.numberOfLines = 2
        let meta = UILabel()
        meta.text = content.compactMeta
        meta.font = .systemFont(ofSize: 12.5)
        meta.textColor = UIColor.white.withAlphaComponent(0.78)
        meta.textAlignment = .center
        meta.numberOfLines = 2
        let info = UIStackView(arrangedSubviews: [title])
        info.axis = .vertical
        info.alignment = .center
        info.spacing = 5
        switch content.compactByline {
        case .none: break
        case .creator(let name, _), .artist(let name, _):
            let byline = UILabel()
            byline.text = name
            byline.font = .systemFont(ofSize: 13, weight: .medium)
            byline.textColor = UIColor.white.withAlphaComponent(0.88)
            byline.textAlignment = .center
            info.addArrangedSubview(byline)
        }
        info.addArrangedSubview(meta)

        // 参考视频播放按钮组：左圆形随机钮、中间大白色胶囊「播放」、
        // 右圆形收藏/心动钮（无次要动作时右钮为下载）。
        let shuffle = CircleIconButton(symbol: "shuffle", pointSize: 15, tint: .white, side: 44)
        shuffle.backgroundColor = UIColor.white.withAlphaComponent(0.16)
        shuffle.accessibilityLabel = String(localized: "随机播放")
        shuffle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            if let onShuffle { onShuffle() }
            else {
                if !PlayerService.shared.shuffleEnabled { PlayerService.shared.toggleShuffle() }
                onPlay?()
            }
        }, for: .touchUpInside)
        let play = CapsuleButton(title: String(localized: "播放"), symbol: "play.fill", kind: .white,
                                 fontSize: 16, horizontalPadding: 44, verticalPadding: 12)
        play.isEnabled = content.playEnabled
        play.addAction(UIAction { [weak self] _ in self?.onPlay?() }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [shuffle, play])
        actions.spacing = 16
        actions.alignment = .center
        switch content.secondary {
        case .none:
            actions.addArrangedSubview(download)
        case .heartbeat:
            let heart = CircleIconButton(symbol: "heart.circle.fill", pointSize: 18, weight: .regular, tint: .white, side: 44)
            heart.backgroundColor = UIColor.white.withAlphaComponent(0.16)
            heart.accessibilityLabel = String(localized: "心动模式")
            heart.addAction(UIAction { [weak self] _ in self?.onSecondary?() }, for: .touchUpInside)
            actions.addArrangedSubview(heart)
        case .subscribe(let subscribed):
            let button = CircleIconButton(symbol: subscribed ? "star.fill" : "star", pointSize: 16,
                                          tint: subscribed ? NativeTheme.accent : .white, side: 44)
            button.backgroundColor = UIColor.white.withAlphaComponent(0.16)
            button.accessibilityLabel = subscribed ? String(localized: "已收藏") : String(localized: "收藏")
            button.addAction(UIAction { [weak self] _ in self?.onSecondary?() }, for: .touchUpInside)
            actions.addArrangedSubview(button)
        }
        let bottom = UIStackView(arrangedSubviews: [info, actions])
        bottom.axis = .vertical
        bottom.alignment = .center
        bottom.spacing = 14
        bottom.translatesAutoresizingMaskIntoConstraints = false
        hero.addSubview(bottom)
        NSLayoutConstraint.activate([
            bottom.leadingAnchor.constraint(equalTo: hero.leadingAnchor, constant: 20),
            bottom.trailingAnchor.constraint(equalTo: hero.trailingAnchor, constant: -20),
            bottom.bottomAnchor.constraint(equalTo: hero.bottomAnchor, constant: -18),
        ])
        for label in [title, meta] {
            label.layer.shadowColor = UIColor.black.cgColor
            label.layer.shadowOpacity = 0.45
            label.layer.shadowRadius = 3
            label.layer.shadowOffset = CGSize(width: 0, height: 1)
        }
        let stack = UIStackView(arrangedSubviews: [hero])
        stack.axis = .vertical
        stack.spacing = 12
        if let description = content.description, !description.isEmpty {
            stack.addArrangedSubview(descriptionButton(description, compact: true))
        }
        return stack
    }

    // MARK: Regular

    private func makeRegular(download: UIView) -> UIView {
        let cover = Self.cover(url: content.coverURL?.resizedImageURL(512), side: 200, radius: Theme.Radius.large,
                               shadowOpacity: 0.25, shadowRadius: 16, shadowY: 8)
        let kicker = UILabel()
        kicker.text = content.kicker.uppercased()
        kicker.font = .preferredFont(forTextStyle: .subheadline)
        kicker.textColor = .secondaryLabel
        let title = UILabel()
        title.text = content.title
        title.font = UIFontMetrics(forTextStyle: .title1).scaledFont(for: .systemFont(ofSize: 28, weight: .bold))
        title.numberOfLines = 2
        let meta = UILabel()
        meta.text = content.meta
        meta.font = .systemFont(ofSize: 11.5)
        meta.textColor = .tertiaryLabel
        let info = UIStackView(arrangedSubviews: [kicker, title])
        info.axis = .vertical
        info.alignment = .leading
        info.spacing = 8
        if let byline = bylineView(content.byline, compact: false) { info.addArrangedSubview(byline) }
        info.addArrangedSubview(meta)
        if let description = content.description, !description.isEmpty {
            info.addArrangedSubview(descriptionButton(description, compact: false))
        }
        let spacer = UIView()
        spacer.setContentHuggingPriority(.defaultLow, for: .vertical)
        spacer.heightAnchor.constraint(greaterThanOrEqualToConstant: 4).isActive = true
        info.addArrangedSubview(spacer)

        let play = CapsuleButton(title: content.playTitle, symbol: "play.fill", kind: .accent)
        play.isEnabled = content.playEnabled
        play.addAction(UIAction { [weak self] _ in self?.onPlay?() }, for: .touchUpInside)
        let actions = UIStackView(arrangedSubviews: [play])
        actions.spacing = 10
        actions.alignment = .center
        switch content.secondary {
        case .none: break
        case .heartbeat:
            let button = CapsuleButton(title: String(localized: "心动模式"), symbol: "heart.circle", kind: .secondary,
                                       horizontalPadding: 14)
            button.addAction(UIAction { [weak self] _ in self?.onSecondary?() }, for: .touchUpInside)
            actions.addArrangedSubview(button)
        case .subscribe(let subscribed):
            let button = CapsuleButton(title: subscribed ? String(localized: "已收藏") : String(localized: "收藏"),
                                       symbol: subscribed ? "checkmark" : "plus", kind: .secondary, horizontalPadding: 14)
            button.addAction(UIAction { [weak self] _ in self?.onSecondary?() }, for: .touchUpInside)
            actions.addArrangedSubview(button)
        }
        actions.addArrangedSubview(download)
        info.addArrangedSubview(actions)
        info.setCustomSpacing(0, after: spacer)

        let row = UIStackView(arrangedSubviews: [cover, info])
        row.alignment = .bottom
        row.spacing = 24
        row.heightAnchor.constraint(equalToConstant: 210).isActive = true
        return row
    }

    // MARK: Pieces

    private func bylineView(_ byline: DetailHeaderContent.Byline, compact: Bool) -> UIView? {
        switch byline {
        case .none:
            return nil
        case .creator(let name, let avatarURL):
            let avatar = ArtworkImageView()
            avatar.shape = .circle
            avatar.placeholderSymbolPointSize = 8
            avatar.animatesReveal = false
            avatar.setURL(avatarURL?.resizedImageURL(48))
            avatar.widthAnchor.constraint(equalToConstant: 18).isActive = true
            avatar.heightAnchor.constraint(equalToConstant: 18).isActive = true
            let label = UILabel()
            label.text = name
            label.font = .systemFont(ofSize: compact ? 12 : 12.5, weight: .medium)
            label.textColor = .secondaryLabel
            let row = UIStackView(arrangedSubviews: [avatar, label])
            row.spacing = 6
            row.alignment = .center
            return row
        case .artist(let name, let id):
            let button = UIButton(type: .system)
            button.setTitle(name, for: .normal)
            button.titleLabel?.font = .systemFont(ofSize: compact ? 13 : 14, weight: .medium)
            button.titleLabel?.lineBreakMode = .byTruncatingTail
            button.tintColor = NativeTheme.accent
            button.contentHorizontalAlignment = .leading
            button.accessibilityLabel = String(localized: "打开歌手：\(name)")
            button.addAction(UIAction { _ in AppRouter.shared.open(.artist(id)) }, for: .touchUpInside)
            return button
        }
    }

    private func descriptionButton(_ description: String, compact: Bool) -> UIView {
        let label = UILabel()
        label.text = description.replacingOccurrences(of: "\n", with: " ")
        label.font = .systemFont(ofSize: compact ? 11.5 : 12)
        label.textColor = .secondaryLabel
        label.numberOfLines = 2
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let row = UIStackView(arrangedSubviews: [label])
        row.spacing = 4
        row.alignment = .center
        row.isUserInteractionEnabled = false
        if compact {
            let chevron = UIImageView(image: UIImage(systemName: "chevron.right",
                                                     withConfiguration: UIImage.SymbolConfiguration(pointSize: 9)))
            chevron.tintColor = .tertiaryLabel
            chevron.setContentHuggingPriority(.required, for: .horizontal)
            chevron.setContentCompressionResistancePriority(.required, for: .horizontal)
            row.addArrangedSubview(chevron)
        }
        let button = UIControl()
        button.addPinnedSubview(row)
        button.isAccessibilityElement = true
        button.accessibilityTraits = .button
        button.accessibilityLabel = description
        let title = content.descriptionTitle
        button.addAction(UIAction { [weak button] _ in
            guard let presenter = button?.owningViewController else { return }
            DescriptionSheetController.present(title: title, text: description, from: presenter, anchor: button)
        }, for: .touchUpInside)
        return button
    }

    static func cover(url: URL?, side: CGFloat, radius: CGFloat, shadowOpacity: Float, shadowRadius: CGFloat,
                      shadowY: CGFloat) -> UIView {
        let artwork = ArtworkImageView()
        artwork.shape = .rounded(radius)
        artwork.setURL(url)
        let container = UIView()
        container.layer.shadowColor = UIColor.black.cgColor
        container.layer.shadowOpacity = shadowOpacity
        container.layer.shadowRadius = shadowRadius / 2
        container.layer.shadowOffset = CGSize(width: 0, height: shadowY)
        container.addPinnedSubview(artwork)
        container.widthAnchor.constraint(equalToConstant: side).isActive = true
        container.heightAnchor.constraint(equalToConstant: side).isActive = true
        return container
    }
}

/// 头图底部渐隐：透明 → 深色罩，标题压在渐隐区上。
private final class HeroShadeView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let gradient = layer as! CAGradientLayer
        gradient.colors = [UIColor.black.withAlphaComponent(0).cgColor,
                           UIColor.black.withAlphaComponent(0.18).cgColor,
                           UIColor.black.withAlphaComponent(0.62).cgColor]
        gradient.locations = [0.32, 0.62, 1]
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// Loading placeholder: the cover block and three text bars.
final class DetailHeaderSkeletonView: UIView {
    init(compact: Bool) {
        super.init(frame: .zero)
        let side: CGFloat = compact ? 120 : 200
        let cover = SkeletonBlockView(cornerRadius: compact ? Theme.Radius.standard : Theme.Radius.large)
        cover.widthAnchor.constraint(equalToConstant: side).isActive = true
        cover.heightAnchor.constraint(equalToConstant: side).isActive = true
        let bars = [(80.0, true), (compact ? 160.0 : 220.0, false), (120.0, true)].map { width, fixed -> UIView in
            let bar = SkeletonBlockView(cornerRadius: 4)
            bar.heightAnchor.constraint(equalToConstant: 14).isActive = true
            let constraint = bar.widthAnchor.constraint(equalToConstant: width)
            if !fixed { constraint.priority = .defaultHigh }
            constraint.isActive = true
            return bar
        }
        let info = UIStackView(arrangedSubviews: bars)
        info.axis = .vertical
        info.alignment = .leading
        info.spacing = 10
        let row = UIStackView(arrangedSubviews: [cover, info])
        row.alignment = .top
        row.spacing = compact ? 14 : 24
        addPinnedSubview(row)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
}

/// The full description in a sheet with 完成 (inline title).
final class DescriptionSheetController: UIViewController {
    private let text: String

    static func present(title: String, text: String, from presenter: UIViewController, anchor: UIView?) {
        let controller = DescriptionSheetController(text: text)
        controller.title = title
        let navigation = UINavigationController(rootViewController: controller)
        navigation.navigationBar.prefersLargeTitles = false
        presenter.topmostPresented.present(navigation, animated: true)
    }

    init(text: String) {
        self.text = text
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        installGlassBackdrop() // 高透明丁香渐变底（深色不纯黑）
        navigationItem.largeTitleDisplayMode = .never
        navigationItem.rightBarButtonItem = UIBarButtonItem(title: String(localized: "完成"), primaryAction: UIAction { [weak self] _ in
            self?.dismiss(animated: true)
        })
        let textView = UITextView()
        textView.text = text
        textView.font = .systemFont(ofSize: 14)
        textView.isEditable = false
        textView.textContainerInset = UIEdgeInsets(top: 20, left: 16, bottom: 20, right: 16)
        textView.backgroundColor = .clear
        view.addPinnedSubview(textView)
    }
}
#endif
