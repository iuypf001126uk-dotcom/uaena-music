#if os(iOS)
// CoverFlowViewController+iOS.swift — 横屏封面流（Coda CoverFlow 思路
// 独立实现，不抄几何/动画代码）：中心封面正对、两侧转向中心重叠、
// 倒影、拖动惯性吸附、点中心打开。窗口化复用 Cell，长列表不全量建卡；
// 背景沿用高透明玻璃，不引入不透明黑底；减少动态效果时降级平面横滑。
import UIKit

struct CoverFlowItem {
    let title: String
    let subtitle: String?
    let coverURL: URL?
    let action: () -> Void
}

final class CoverFlowViewController: UIViewController, UICollectionViewDataSource,
                                     UICollectionViewDelegateFlowLayout {
    private let items: [CoverFlowItem]
    private var collectionView: UICollectionView!
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private var focusedIndex = 0

    init(items: [CoverFlowItem]) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "封面流")
        installGlassBackdrop()
        let layout = CoverFlowLayout()
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        collectionView.backgroundColor = .clear
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.decelerationRate = .fast
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.register(CoverFlowCell.self, forCellWithReuseIdentifier: "cover")
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)
        titleLabel.font = .systemFont(ofSize: 20, weight: .bold)
        titleLabel.textAlignment = .center
        titleLabel.numberOfLines = 1
        subtitleLabel.font = .systemFont(ofSize: 14)
        subtitleLabel.textColor = .secondaryLabel
        subtitleLabel.textAlignment = .center
        for label in [titleLabel, subtitleLabel] {
            label.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(label)
        }
        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: titleLabel.topAnchor, constant: -12),
            titleLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            titleLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 4),
            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            subtitleLabel.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -20),
        ])
        updateLabels()
        if items.isEmpty {
            titleLabel.text = String(localized: "暂无歌单封面")
        }
    }

    private func updateLabels() {
        guard items.indices.contains(focusedIndex) else { return }
        titleLabel.text = items[focusedIndex].title
        subtitleLabel.text = items[focusedIndex].subtitle
    }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        items.count
    }

    func collectionView(_ collectionView: UICollectionView,
                        cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: "cover", for: indexPath) as! CoverFlowCell
        cell.configure(coverURL: items[indexPath.item].coverURL)
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        if indexPath.item == focusedIndex {
            items[indexPath.item].action()
        } else {
            scrollTo(indexPath.item, animated: true)
        }
    }

    private func scrollTo(_ index: Int, animated: Bool) {
        guard items.indices.contains(index) else { return }
        focusedIndex = index
        updateLabels()
        collectionView.scrollToItem(at: IndexPath(item: index, section: 0),
                                    at: .centeredHorizontally, animated: animated)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let layout = collectionView.collectionViewLayout as? CoverFlowLayout,
              layout.itemStep > 0 else { return }
        let index = Int((scrollView.contentOffset.x / layout.itemStep).rounded())
        let clamped = min(max(index, 0), max(items.count - 1, 0))
        if clamped != focusedIndex {
            focusedIndex = clamped
            updateLabels()
        }
    }

    func scrollViewWillEndDragging(_ scrollView: UIScrollView, withVelocity velocity: CGPoint,
                                   targetContentOffset: UnsafeMutablePointer<CGPoint>) {
        guard let layout = collectionView.collectionViewLayout as? CoverFlowLayout,
              layout.itemStep > 0 else { return }
        let target = (targetContentOffset.pointee.x / layout.itemStep).rounded()
        targetContentOffset.pointee.x = target * layout.itemStep
    }
}

/// 经典封面流几何（自研参数）：中心正对、两侧绕 Y 轴转向并重叠。
private final class CoverFlowLayout: UICollectionViewFlowLayout {
    var itemStep: CGFloat { itemSize.width * 0.52 }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        scrollDirection = .horizontal
        let side = min(collectionView.bounds.height * 0.72, collectionView.bounds.width * 0.62)
        itemSize = CGSize(width: side, height: side)
        minimumLineSpacing = -(side * 0.48)
        let inset = (collectionView.bounds.width - side) / 2
        sectionInset = UIEdgeInsets(top: 0, left: inset, bottom: 0, right: inset)
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard let attributes = super.layoutAttributesForElements(in: rect),
              let collectionView else { return nil }
        let centerX = collectionView.contentOffset.x + collectionView.bounds.width / 2
        let reduceMotion = UIAccessibility.isReduceMotionEnabled
        return attributes.map { attribute in
            guard let copy = attribute.copy() as? UICollectionViewLayoutAttributes else { return attribute }
            let distance = (copy.center.x - centerX) / max(itemStep, 1)
            let clamped = min(max(distance, -2.2), 2.2)
            if !reduceMotion {
                var transform = CATransform3DIdentity
                transform.m34 = -1.0 / 900
                transform = CATransform3DRotate(transform, -clamped * 0.62, 0, 1, 0)
                let scale = 1 - min(abs(clamped), 1) * 0.12
                transform = CATransform3DScale(transform, scale, scale, 1)
                copy.transform3D = transform
            }
            copy.alpha = 1 - min(abs(clamped), 2.2) * 0.18
            copy.zIndex = 100 - Int(abs(clamped) * 10)
            return copy
        }
    }
}

private final class CoverFlowCell: UICollectionViewCell {
    private let cover = ArtworkImageView()
    private let reflection = UIImageView()

    override init(frame: CGRect) {
        super.init(frame: frame)
        cover.contentMode = .scaleAspectFill
        cover.clipsToBounds = true
        cover.layer.cornerRadius = 14
        cover.layer.cornerCurve = .continuous
        cover.translatesAutoresizingMaskIntoConstraints = false
        reflection.contentMode = .scaleAspectFill
        reflection.clipsToBounds = true
        reflection.alpha = 0.28
        reflection.transform = CGAffineTransform(scaleX: 1, y: -1)
        reflection.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cover)
        contentView.addSubview(reflection)
        NSLayoutConstraint.activate([
            cover.topAnchor.constraint(equalTo: contentView.topAnchor),
            cover.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cover.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            cover.heightAnchor.constraint(equalTo: cover.widthAnchor),
            reflection.topAnchor.constraint(equalTo: cover.bottomAnchor, constant: 6),
            reflection.leadingAnchor.constraint(equalTo: cover.leadingAnchor),
            reflection.trailingAnchor.constraint(equalTo: cover.trailingAnchor),
            reflection.heightAnchor.constraint(equalTo: cover.heightAnchor, multiplier: 0.32),
        ])
        let fade = CAGradientLayer()
        fade.colors = [UIColor.black.cgColor, UIColor.clear.cgColor]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 1)
        reflection.layer.mask = fade
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        reflection.layer.mask?.frame = reflection.bounds
    }

    func configure(coverURL: URL?) {
        cover.setURL(coverURL?.absoluteString.resizedImageURL(512))
        reflection.image = cover.image
        // 封面异步到达后同步倒影。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            self?.reflection.image = self?.cover.image
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        reflection.image = nil
    }
}
#endif
