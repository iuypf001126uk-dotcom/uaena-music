#if os(iOS)
import Combine
import UIKit

/// Settings ▸ 音源 ▸ a custom source (#82): its script's metadata, status,
/// last error and update notice, the switch, 测试, the diagnostics log and
/// 删除.
final class CustomSourceDetailController: SettingsListController {
    private let sourceID: String
    private let store = CustomSourceStore.shared
    private var verifying = false
    private var item: CustomSourceItem?

    init(sourceID: String) {
        self.sourceID = sourceID
        super.init(nibName: nil, bundle: nil)
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        item = store.item(id: sourceID)
        title = item?.metadata.name
        super.viewDidLoad()
        store.$items
            .sinkOnMain { [weak self] items in
                guard let self else { return }
                let item = items.first { $0.id == self.sourceID }
                guard let item else {
                    // Deleted (here or elsewhere): leave the page.
                    if self.item != nil { self.navigationController?.popViewController(animated: true) }
                    self.item = nil
                    return
                }
                self.item = item
                self.title = item.metadata.name
                self.setNeedsRowsUpdate()
            }
            .store(in: &bag)
    }

    override func makeSections() -> [SettingsSection] {
        guard let item else { return [] }
        let metadata = item.metadata
        var info: [SettingsRow] = [
            SettingsRow(id: "name", title: String(localized: "名称"), kind: .value(metadata.name)),
        ]
        if !metadata.version.isEmpty {
            info.append(SettingsRow(id: "version", title: String(localized: "版本"), kind: .value(metadata.version)))
        }
        if !metadata.author.isEmpty {
            info.append(SettingsRow(id: "author", title: String(localized: "作者"), kind: .value(metadata.author)))
        }
        if !metadata.description.isEmpty {
            info.append(textRow("description", String(localized: "简介"), metadata.description))
        }
        if let homepage = item.homepageURL {
            var row = SettingsRow(id: "homepage", title: String(localized: "主页"), kind: .navigation(value: nil) {
                UIApplication.shared.open(homepage)
            })
            row.subtitle = homepage.absoluteString
            info.append(row)
        }
        if let origin = item.originURL {
            info.append(textRow("origin", String(localized: "来源链接"), origin.absoluteString))
        }
        info.append(SettingsRow(id: "imported", title: String(localized: "导入时间"),
                                kind: .value(item.importedAt.formatted(date: .abbreviated, time: .shortened))))

        var status: [SettingsRow] = [
            {
                var row = SettingsRow(id: "enabled", title: String(localized: "启用"),
                                      kind: .toggle(isOn: item.isEnabled) { [weak self] isOn in
                                          guard let self else { return }
                                          store.setEnabled(isOn, id: sourceID)
                                      })
                row.accessibilityIdentifier = "customSourceEnabled"
                return row
            }(),
            textRow("status", String(localized: "状态"), item.status.summary,
                    color: item.status.isFailure ? .systemRed : (item.status.isReady ? .systemGreen : .secondaryLabel)),
        ]
        if let platformQuality = item.platformQualitySummary {
            status.append(textRow("platformQuality", String(localized: "支持平台 · 最高音质"), platformQuality))
        }
        if item.isVerifying {
            status.append(textRow("latency", String(localized: "延迟"), String(localized: "正在测速…")))
        } else if let ms = item.displayLatencyMS {
            status.append(textRow("latency", String(localized: "延迟"),
                                  String(localized: "\(ms) ms"), color: item.latencyTier.uiColor))
        }
        if let error = item.lastError, error != failureMessage(item.status) {
            // 中文友好提示在前，英文原文单独一行供排查（列表只显示中文）。
            let friendly = CustomSourceFriendlyError.message(for: error)
            status.append(textRow("lastError", String(localized: "最近错误"), friendly, color: .systemRed))
            if friendly != error {
                status.append(textRow("lastErrorRaw", String(localized: "原始错误"), error))
            }
        }
        var test = SettingsRow(id: "verify", title: String(localized: "测试"),
                               kind: .button(destructive: false, busy: verifying) { [weak self] in self?.verify() })
        test.image = "checkmark.seal"
        status.append(test)
        var log = SettingsRow(id: "log", title: String(localized: "诊断日志"), kind: .navigation(value: nil) { [weak self] in
            guard let self else { return }
            navigationController?.pushViewController(CustomSourceLogController(sourceID: sourceID), animated: true)
        })
        log.image = "doc.text.magnifyingglass"
        status.append(log)

        var sections = [
            SettingsSection(id: "status", footer: String(localized: "「测试」会重新启动脚本并检查它能提供哪些音源。"), rows: status),
        ]
        if let alert = item.updateAlert {
            var rows = [textRow("updateLog", String(localized: "更新说明"), alert.log.isEmpty ? "—" : alert.log)]
            if let url = alert.updateURL {
                var open = SettingsRow(id: "updateOpen", title: String(localized: "前往更新"),
                                       kind: .button(destructive: false, busy: false) { UIApplication.shared.open(url) })
                open.image = "arrow.down.circle"
                rows.append(open)
            }
            sections.append(SettingsSection(id: "update", header: String(localized: "有可用更新"), rows: rows))
        }
        sections.append(SettingsSection(id: "info", header: String(localized: "信息"), rows: info))
        sections.append(SettingsSection(id: "delete", rows: [
            SettingsRow(id: "delete", title: String(localized: "删除音源"), kind: .button(destructive: true, busy: false) {
                [weak self] in
                guard let self, let item = self.item else { return }
                Self.confirmDelete(item, from: self) {}
            }),
        ]))
        return sections
    }

    private func failureMessage(_ status: CustomSourceItem.Status) -> String? {
        if case .failed(let message) = status { return message }
        return nil
    }

    /// A title over wrapping text (descriptions, links, errors).
    private func textRow(_ id: String, _ title: String, _ text: String, color: UIColor = .secondaryLabel) -> SettingsRow {
        var row = SettingsRow(id: id, title: title, subtitle: text, kind: .custom(reuseKey: "text", make: { DetailTextRowView() }, update: { view in
            (view as? DetailTextRowView)?.show(title: title, text: text, color: color)
        }))
        row.subtitleColor = color
        return row
    }

    private func verify() {
        guard !verifying else { return }
        verifying = true
        setNeedsRowsUpdate()
        Task {
            let status = await store.verify(id: sourceID)
            verifying = false
            setNeedsRowsUpdate()
            switch status {
            case .ready: ToastCenter.shared.show(String(localized: "测试通过：\(status.summary)"))
            case .failed: ToastCenter.shared.show(status.summary)
            case .unknown: break
            }
        }
    }

    /// 删除 with a destructive confirmation; `completion` runs after removal.
    static func confirmDelete(_ item: CustomSourceItem, from presenter: UIViewController, completion: @escaping () -> Void) {
        let alert = UIAlertController(title: String(localized: "删除「\(item.metadata.name)」？"),
                                      message: String(localized: "脚本会从本机删除，需要时可重新导入。"),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "取消"), style: .cancel))
        alert.addAction(UIAlertAction(title: String(localized: "删除"), style: .destructive) { _ in
            CustomSourceStore.shared.remove(id: item.id)
            completion()
        })
        presenter.present(alert, animated: true)
    }
}

/// Title above a wrapping, selectable-looking text.
private final class DetailTextRowView: UIView {
    private let titleLabel = UILabel()
    private let textLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        titleLabel.font = .preferredFont(forTextStyle: .body)
        titleLabel.adjustsFontForContentSizeCategory = true
        textLabel.font = .preferredFont(forTextStyle: .subheadline)
        textLabel.adjustsFontForContentSizeCategory = true
        textLabel.numberOfLines = 0
        let stack = UIStackView(arrangedSubviews: [titleLabel, textLabel])
        stack.axis = .vertical
        stack.spacing = 3
        addPinnedSubview(stack, insets: UIEdgeInsets(top: 2, left: 0, bottom: 2, right: 0))
        isAccessibilityElement = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(title: String, text: String, color: UIColor) {
        titleLabel.text = title
        textLabel.text = text
        textLabel.textColor = color
        accessibilityLabel = title
        accessibilityValue = text
    }

    override func copy(_ sender: Any?) { UIPasteboard.general.string = textLabel.text }
}

/// The script's console and error output this launch (诊断日志).
final class CustomSourceLogController: UIViewController {
    private let sourceID: String
    private let textView = UITextView()
    private let emptyLabel = UILabel()
    private var loadTask: Task<Void, Never>?

    init(sourceID: String) {
        self.sourceID = sourceID
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "诊断日志")
        navigationItem.largeTitleDisplayMode = .never
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidLoad() {
        super.viewDidLoad()
        installGlassBackdrop(inNavigationBar: true) // 高透明丁香渐变底（深色不纯黑）
        textView.isEditable = false
        textView.backgroundColor = .clear
        textView.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
        textView.adjustsFontForContentSizeCategory = true
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 24, right: 12)
        textView.alwaysBounceVertical = true
        view.addPinnedSubview(textView)
        emptyLabel.text = String(localized: "本次启动后还没有日志")
        emptyLabel.textColor = .secondaryLabel
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerYAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(equalTo: view.layoutMarginsGuide.leadingAnchor),
            emptyLabel.trailingAnchor.constraint(equalTo: view.layoutMarginsGuide.trailingAnchor),
        ])
        let copy = UIBarButtonItem(image: UIImage(systemName: "doc.on.doc"), primaryAction: UIAction { [weak self] _ in
            guard let text = self?.textView.text, !text.isEmpty else { return }
            UIPasteboard.general.string = text
            ToastCenter.shared.show(String(localized: "已复制"))
        })
        copy.accessibilityLabel = String(localized: "复制")
        let refresh = UIBarButtonItem(barButtonSystemItem: .refresh, target: self, action: #selector(load))
        navigationItem.rightBarButtonItems = [refresh, copy]
        load()
    }

    @objc private func load() {
        loadTask?.cancel()
        let id = sourceID
        loadTask = Task { [weak self] in
            let entries = await CustomSourceStore.shared.diagnostics(for: id)
            guard let self, !Task.isCancelled else { return }
            let text = NSMutableAttributedString()
            let font = textView.font ?? .monospacedSystemFont(ofSize: 13, weight: .regular)
            for (index, entry) in entries.enumerated() {
                let color: UIColor = entry.level == .error ? .systemRed : (entry.level == .warn ? .systemOrange : .label)
                text.append(NSAttributedString(string: (index > 0 ? "\n" : "") + entry.formattedLine,
                                               attributes: [.font: font, .foregroundColor: color]))
            }
            textView.attributedText = text
            emptyLabel.isHidden = !entries.isEmpty
            if !entries.isEmpty {
                textView.layoutIfNeeded()
                let bottom = max(0, textView.contentSize.height - textView.bounds.height + textView.adjustedContentInset.bottom)
                textView.setContentOffset(CGPoint(x: 0, y: bottom), animated: false)
            }
        }
    }

    deinit { loadTask?.cancel() }
}

/// 粘贴脚本导入: a plain monospaced editor for script text, 导入 in the bar.
final class CustomSourceScriptEditorController: UIViewController, UITextViewDelegate {
    private let textView = UITextView()
    private let placeholder = UILabel()
    private var importButton: UIBarButtonItem!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = String(localized: "粘贴脚本")
        navigationItem.largeTitleDisplayMode = .never
        installGlassBackdrop(inNavigationBar: true) // 高透明丁香渐变底（深色不纯黑）
        textView.font = .monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
        textView.adjustsFontForContentSizeCategory = true
        textView.autocapitalizationType = .none
        textView.autocorrectionType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.spellCheckingType = .no
        textView.keyboardDismissMode = .interactive
        textView.textContainerInset = UIEdgeInsets(top: 12, left: 12, bottom: 12, right: 12)
        textView.delegate = self
        textView.accessibilityLabel = String(localized: "脚本内容")
        view.addPinnedSubview(textView, to: view.safeAreaLayoutGuide)
        placeholder.text = String(localized: "在此粘贴洛雪音乐自定义源脚本（以 /** @name … */ 开头）")
        placeholder.textColor = .placeholderText
        placeholder.font = textView.font
        placeholder.numberOfLines = 0
        placeholder.translatesAutoresizingMaskIntoConstraints = false
        textView.addSubview(placeholder)
        NSLayoutConstraint.activate([
            placeholder.topAnchor.constraint(equalTo: textView.topAnchor, constant: 12),
            placeholder.leadingAnchor.constraint(equalTo: textView.frameLayoutGuide.leadingAnchor, constant: 17),
            placeholder.trailingAnchor.constraint(equalTo: textView.frameLayoutGuide.trailingAnchor, constant: -17),
        ])
        importButton = UIBarButtonItem(title: String(localized: "导入"), style: .done, target: self, action: #selector(importScript))
        navigationItem.rightBarButtonItem = importButton
        textViewDidChange(textView)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        textView.becomeFirstResponder()
    }

    func textViewDidChange(_ textView: UITextView) {
        let empty = textView.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        placeholder.isHidden = !textView.text.isEmpty
        importButton.isEnabled = !empty
    }

    @objc private func importScript() {
        let text = textView.text ?? ""
        do {
            let item = try CustomSourceStore.shared.importScript(text)
            ToastCenter.shared.show(String(localized: "已导入「\(item.metadata.name)」"))
            Task { await CustomSourceStore.shared.verify(id: item.id) }
            navigationController?.popViewController(animated: true)
        } catch {
            ToastCenter.shared.show(error.localizedDescription)
        }
    }
}

extension CustomSourceLatencyTier {
    /// 延迟颜色分级：快绿 / 中橙 / 慢红 / 失败·未测·测速中灰。
    var uiColor: UIColor {
        switch self {
        case .fast: return .systemGreen
        case .medium: return .systemOrange
        case .slow: return .systemRed
        case .failed, .untested, .verifying: return .secondaryLabel
        }
    }
}

/// 音源管理列表的一行（照参考形态）：状态点 + 名称 + 延迟 ms（测速后
/// 显示、颜色分级）/ 版本·作者 / 支持平台·最高音质·可用状态·成功率，
/// 右侧开关。设置页音源区接线时以 .custom 行嵌入即可；底部本地导入/
/// 在线导入入口保留在设置页原有导入行。
final class CustomSourceListRowView: UIView {
    private let dotView = UIView()
    private let nameLabel = UILabel()
    private let latencyLabel = UILabel()
    private let detailLabel = UILabel()
    private let toggle = UISwitch()
    private var onToggle: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        dotView.layer.cornerRadius = 4
        dotView.translatesAutoresizingMaskIntoConstraints = false
        nameLabel.font = .preferredFont(forTextStyle: .body)
        nameLabel.adjustsFontForContentSizeCategory = true
        latencyLabel.font = .preferredFont(forTextStyle: .subheadline)
        latencyLabel.adjustsFontForContentSizeCategory = true
        detailLabel.font = .preferredFont(forTextStyle: .footnote)
        detailLabel.textColor = .secondaryLabel
        detailLabel.adjustsFontForContentSizeCategory = true
        detailLabel.numberOfLines = 0
        let titleRow = UIStackView(arrangedSubviews: [nameLabel, latencyLabel])
        titleRow.axis = .horizontal
        titleRow.spacing = 8
        let textStack = UIStackView(arrangedSubviews: [titleRow, detailLabel])
        textStack.axis = .vertical
        textStack.spacing = 2
        let row = UIStackView(arrangedSubviews: [dotView, textStack, toggle])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        addPinnedSubview(row, insets: UIEdgeInsets(top: 4, left: 0, bottom: 4, right: 0))
        NSLayoutConstraint.activate([
            dotView.widthAnchor.constraint(equalToConstant: 8),
            dotView.heightAnchor.constraint(equalToConstant: 8),
        ])
        toggle.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            self.onToggle?(self.toggle.isOn)
        }, for: .valueChanged)
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func show(item: CustomSourceItem, onToggle: @escaping (Bool) -> Void) {
        self.onToggle = onToggle
        nameLabel.text = item.metadata.name
        nameLabel.textColor = item.isEnabled ? .label : .secondaryLabel
        toggle.isOn = item.isEnabled
        toggle.accessibilityLabel = item.metadata.name
        dotView.backgroundColor = !item.isEnabled ? .tertiaryLabel
            : item.isVerifying ? .systemOrange
            : item.status.isFailure ? .systemRed
            : item.status.isReady ? .systemGreen : .tertiaryLabel
        if item.isVerifying {
            latencyLabel.text = String(localized: "正在测速…")
            latencyLabel.textColor = .secondaryLabel
        } else if let ms = item.displayLatencyMS {
            latencyLabel.text = "\(ms) ms"
            latencyLabel.textColor = item.latencyTier.uiColor
        } else if item.latencyTier == .failed {
            latencyLabel.text = String(localized: "测速失败")
            latencyLabel.textColor = CustomSourceLatencyTier.failed.uiColor
        } else {
            latencyLabel.text = nil
        }
        // 版本·作者 / 平台·最高音质·可用状态·成功率（与 listSubtitle 同源，
        // 去掉行首状态点符号，点已单独绘制）。
        detailLabel.text = item.listSubtitle
            .replacingOccurrences(of: item.statusDotSymbol + " · ", with: "")
        accessibilityLabel = "\(item.metadata.name)，\(detailLabel.text ?? "")"
    }
}
#endif
