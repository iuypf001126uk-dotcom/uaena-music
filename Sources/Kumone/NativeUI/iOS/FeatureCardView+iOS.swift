#if os(iOS)
// Home's 230×132 feature cards (the SwiftUI `FeatureCard`) and the category
// chips (`ChipButtonStyle`) for the native iOS pages.
//
// - `FeatureCardView` / `FeatureCardCell`: cover darkened to the bottom or a
//   diagonal gradient with a top-leading glow, white symbol, title and
//   subtitle, 12pt continuous corners with a white hairline. Configure with a
//   `FeatureCardModel`.
// - `ChipCell`: a capsule chip (12pt; semibold white on the accent when
//   selected, medium on `.primary.opacity(0.06)` otherwise), 0.95 press.
//   `ChipCell.size(for:)` measures one.
import UIKit

final class FeatureCardView: UIView {
    private let cover = ArtworkImageView()
    private let coverShade = CAGradientLayer()
    private let gradient = CAGradientLayer()
    private let glow = CAGradientLayer()
    private let icon = UIImageView()
    private let dateLabel = UILabel()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let border = CAShapeLayer()
    private let platformLabel = UILabel()
    private let bigLabel = UILabel()
    private let artistsLabel = UILabel()
    private(set) var model: FeatureCardModel?

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 20 // 大圆角卡片
        layer.cornerCurve = .continuous
        clipsToBounds = true
        layer.addSublayer(gradient)
        layer.addSublayer(glow)
        cover.shape = .rect
        addSubview(cover)
        cover.layer.addSublayer(coverShade)
        gradient.startPoint = .zero
        gradient.endPoint = CGPoint(x: 1, y: 1)
        glow.type = .radial
        glow.colors = [UIColor.white.withAlphaComponent(0.18).cgColor, UIColor.white.withAlphaComponent(0).cgColor]
        glow.startPoint = .zero
        coverShade.colors = [UIColor.black.withAlphaComponent(0.1).cgColor, UIColor.black.withAlphaComponent(0.68).cgColor]
        icon.tintColor = .white
        icon.contentMode = .topLeft
        dateLabel.font = .systemFont(ofSize: 11, weight: .bold)
        dateLabel.textColor = .white
        dateLabel.textAlignment = .center
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textColor = .white
        subtitleLabel.font = .systemFont(ofSize: 12.5)
        subtitleLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        platformLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        platformLabel.textColor = .white
        bigLabel.font = .systemFont(ofSize: 34, weight: .heavy)
        bigLabel.textColor = .white
        artistsLabel.font = .systemFont(ofSize: 12)
        artistsLabel.textColor = UIColor.white.withAlphaComponent(0.88)
        artistsLabel.numberOfLines = 2
        for view in [icon, dateLabel, titleLabel, subtitleLabel, platformLabel, bigLabel, artistsLabel] {
            view.layer.shadowColor = UIColor.black.cgColor
            view.layer.shadowOpacity = 0.4
            view.layer.shadowRadius = 2
            view.layer.shadowOffset = CGSize(width: 0, height: 1)
            addSubview(view)
        }
        border.fillColor = nil
        border.lineWidth = 0.7
        border.strokeColor = UIColor.white.withAlphaComponent(0.38).cgColor // 细亮边框
        layer.addSublayer(border)
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(with model: FeatureCardModel) {
        self.model = model
        let hasCover = model.coverURL != nil
        cover.isHidden = !hasCover
        cover.setURL(model.coverURL)
        gradient.isHidden = hasCover
        glow.isHidden = hasCover
        gradient.colors = model.gradient.map { UIColor(red: $0.r, green: $0.g, blue: $0.b, alpha: 1).cgColor }
        icon.image = UIImage(systemName: model.symbol, withConfiguration:
            UIImage.SymbolConfiguration(pointSize: 22, weight: .medium))
        dateLabel.isHidden = !model.showsDate
        dateLabel.text = String(Calendar.current.component(.day, from: Date()))
        titleLabel.text = model.title
        subtitleLabel.text = model.subtitle
        let isPlatformCard = model.platform != nil
        platformLabel.isHidden = !isPlatformCard
        bigLabel.isHidden = !isPlatformCard
        artistsLabel.isHidden = !isPlatformCard
        icon.isHidden = isPlatformCard
        dateLabel.isHidden = isPlatformCard || !model.showsDate
        titleLabel.isHidden = isPlatformCard
        platformLabel.text = model.platform?.displayName
        bigLabel.text = model.bigTitle ?? model.title
        artistsLabel.text = model.artistsLine
        subtitleLabel.text = isPlatformCard ? String(localized: "专属推荐") : model.subtitle
        subtitleLabel.font = isPlatformCard ? .systemFont(ofSize: 13, weight: .semibold)
                                            : .systemFont(ofSize: 12.5)
        accessibilityLabel = model.title + ", " + model.subtitle
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        glow.frame = bounds
        glow.endPoint = CGPoint(x: 220 / max(bounds.width, 1), y: 220 / max(bounds.height, 1))
        cover.frame = bounds
        coverShade.frame = bounds
        border.frame = bounds
        border.path = UIBezierPath(roundedRect: bounds.insetBy(dx: 0.35, dy: 0.35), cornerRadius: 16).cgPath
        CATransaction.commit()
        let padding: CGFloat = 16
        if model?.platform != nil {
            platformLabel.frame = CGRect(x: padding, y: padding, width: bounds.width - 2 * padding, height: 18)
            let bigHeight = ceil(bigLabel.font.lineHeight)
            bigLabel.frame = CGRect(x: padding, y: bounds.height / 2 - bigHeight / 2 - 8,
                                    width: bounds.width - 2 * padding, height: bigHeight)
            let artistsHeight: CGFloat = (artistsLabel.text?.isEmpty ?? true) ? 0 : 32
            artistsLabel.frame = CGRect(x: padding, y: bounds.height - padding - artistsHeight,
                                        width: bounds.width - 2 * padding, height: artistsHeight)
            let subHeight = ceil(subtitleLabel.font.lineHeight)
            subtitleLabel.frame = CGRect(x: padding, y: artistsLabel.frame.minY - 4 - subHeight,
                                         width: bounds.width - 2 * padding, height: subHeight)
            return
        }
        let iconSize = icon.image?.size ?? .zero
        icon.frame = CGRect(x: padding, y: padding, width: iconSize.width, height: iconSize.height)
        dateLabel.frame = CGRect(x: icon.frame.minX, y: icon.frame.midY - 7 + 3, width: icon.frame.width, height: 14)
        let subtitleHeight = ceil(subtitleLabel.font.lineHeight)
        let titleHeight = ceil(titleLabel.font.lineHeight)
        subtitleLabel.frame = CGRect(x: padding, y: bounds.height - padding - subtitleHeight,
                                     width: bounds.width - 2 * padding, height: subtitleHeight)
        titleLabel.frame = CGRect(x: padding, y: subtitleLabel.frame.minY - 3 - titleHeight,
                                  width: bounds.width - 2 * padding, height: titleHeight)
    }
}

final class FeatureCardCell: UICollectionViewCell {
    static let reuseIdentifier = "FeatureCardCell"
    let card = FeatureCardView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        contentView.addSubview(card)
        card.frame = contentView.bounds
        card.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// `.interactiveCard` on iOS: 80% opacity while pressed.
    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.15, delay: 0, options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.contentView.alpha = self.isHighlighted ? 0.8 : 1
            }
        }
    }
}

// MARK: - Chips

final class ChipCell: UICollectionViewCell {
    static let reuseIdentifier = "ChipCell"
    private let label = UILabel()
    private var isChosen = false

    static func size(for title: String) -> CGSize {
        let font = UIFont.systemFont(ofSize: 13.5, weight: .semibold)
        let width = ceil((title as NSString).size(withAttributes: [.font: font]).width)
        return CGSize(width: width + 30, height: ceil(font.lineHeight) + 16)
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        label.textAlignment = .center
        contentView.addSubview(label)
        contentView.layer.cornerCurve = .continuous
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(title: String, selected: Bool) {
        isChosen = selected
        label.text = title
        label.font = .systemFont(ofSize: 13.5, weight: selected ? .semibold : .medium)
        label.textColor = selected ? .white : .label
        // 选中半透明品牌色玻璃 + 细亮边框，未选中半透明白。
        contentView.backgroundColor = selected
            ? NativeTheme.accent.withAlphaComponent(0.82) : GlassStyle.cardFill()
        contentView.layer.borderWidth = 0.7
        contentView.layer.borderColor = GlassStyle.cardStroke().cgColor
        accessibilityLabel = title
        accessibilityTraits = selected ? [.button, .selected] : .button
    }

    override func preferredLayoutAttributesFitting(_ layoutAttributes: UICollectionViewLayoutAttributes)
        -> UICollectionViewLayoutAttributes {
        let attributes = super.preferredLayoutAttributesFitting(layoutAttributes)
        attributes.size = Self.size(for: label.text ?? "")
        return attributes
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentView.layer.cornerRadius = contentView.bounds.height / 2
        label.frame = contentView.bounds
    }

    override var isHighlighted: Bool {
        didSet {
            UIView.animate(withDuration: 0.25, delay: 0, usingSpringWithDamping: 0.8, initialSpringVelocity: 0,
                           options: [.beginFromCurrentState, .allowUserInteraction]) {
                self.contentView.transform = self.isHighlighted ? CGAffineTransform(scaleX: 0.95, y: 0.95) : .identity
            }
        }
    }
}
#endif
