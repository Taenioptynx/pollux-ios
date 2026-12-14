import UIKit

/// Lightweight UIKit Keyboard Extension for Pollux iOS ("模型参谋 · 零剪贴板直填").
///
/// - Displays live advice synced from Back Tap / Action Button screenshots via App Group + Darwin notifications.
/// - Also supports one-tap on-keyboard advice from current input draft + clipboard.
/// - Tapping a suggestion calls `textDocumentProxy.insertText(...)` directly — NEVER auto-sends.
final class KeyboardViewController: UIInputViewController {
    private let statusLabel = UILabel()
    private let metaLabel = UILabel()
    private let fullAccessBanner = UILabel()
    private let cardsStack = UIStackView()
    private let cardsScroll = UIScrollView()
    private let adviseButton = UIButton(type: .system)

    private var suggestionActions: [Int: CopilotSuggestion] = [:]
    private var isObservingDarwin = false

    override func viewDidLoad() {
        super.viewDidLoad()
        setupUI()
        registerDarwinObserver()
        refreshFromStore()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        updateFullAccessBanner()
        refreshFromStore()
    }

    deinit {
        if isObservingDarwin {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterRemoveObserver(center, observer, nil, nil)
        }
    }

    private func setupUI() {
        guard let root = self.view else { return }
        root.backgroundColor = UIColor(red: 0.082, green: 0.094, blue: 0.129, alpha: 1.0) // #151821

        // Pin a comfortable height (~255pt) so chat messages above stay clearly visible.
        let heightConstraint = root.heightAnchor.constraint(equalToConstant: 255)
        heightConstraint.priority = .defaultHigh
        heightConstraint.isActive = true

        let mainStack = UIStackView()
        mainStack.axis = .vertical
        mainStack.spacing = 6
        mainStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(mainStack)

        NSLayoutConstraint.activate([
            mainStack.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            mainStack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            mainStack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            mainStack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -8),
        ])

        // 1. Top Toolbar: [🌐 切键盘] [Status] [读剪贴板/草稿] [清空] [刷新]
        let topBar = UIStackView()
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 6

        let globeBtn = makeToolbarButton(title: "🌐 切键盘", bg: UIColor(white: 0.22, alpha: 1))
        globeBtn.addTarget(self, action: #selector(handleSwitchKeyboard), for: .touchUpInside)

        statusLabel.text = "Pollux 参谋直填"
        statusLabel.font = .boldSystemFont(ofSize: 12)
        statusLabel.textColor = .white
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        adviseButton.setTitle("帮我回", for: .normal)
        adviseButton.titleLabel?.font = .boldSystemFont(ofSize: 11.5)
        adviseButton.setTitleColor(.white, for: .normal)
        adviseButton.backgroundColor = UIColor(red: 0.31, green: 0.275, blue: 0.898, alpha: 1.0) // #4F46E5
        adviseButton.layer.cornerRadius = 7
        adviseButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 9, bottom: 5, right: 9)
        adviseButton.addTarget(self, action: #selector(handleQuickAdvise), for: .touchUpInside)

        let clearBtn = makeToolbarButton(title: "清空", bg: UIColor(red: 0.18, green: 0.20, blue: 0.27, alpha: 1))
        clearBtn.addTarget(self, action: #selector(handleClearDraft), for: .touchUpInside)

        let refreshBtn = makeToolbarButton(title: "刷新", bg: UIColor(red: 0.18, green: 0.20, blue: 0.27, alpha: 1))
        refreshBtn.addTarget(self, action: #selector(handleManualRefresh), for: .touchUpInside)

        topBar.addArrangedSubview(globeBtn)
        topBar.addArrangedSubview(statusLabel)
        topBar.addArrangedSubview(adviseButton)
        topBar.addArrangedSubview(clearBtn)
        topBar.addArrangedSubview(refreshBtn)
        mainStack.addArrangedSubview(topBar)

        // 2. Full Access warning banner (hidden when granted)
        fullAccessBanner.text = "请到 设置→键盘→Pollux 开启「允许完全访问」，以接收背面截屏参谋并联网生成回复"
        fullAccessBanner.font = .systemFont(ofSize: 11)
        fullAccessBanner.textColor = UIColor(red: 0.99, green: 0.90, blue: 0.54, alpha: 1)
        fullAccessBanner.backgroundColor = UIColor(red: 0.28, green: 0.21, blue: 0.08, alpha: 1)
        fullAccessBanner.layer.cornerRadius = 6
        fullAccessBanner.clipsToBounds = true
        fullAccessBanner.numberOfLines = 2
        fullAccessBanner.textAlignment = .center
        fullAccessBanner.isHidden = true
        mainStack.addArrangedSubview(fullAccessBanner)

        // 3. Quick-intent chips row
        let chipsScroll = UIScrollView()
        chipsScroll.showsHorizontalScrollIndicator = false
        chipsScroll.heightAnchor.constraint(equalToConstant: 26).isActive = true

        let chipsStack = UIStackView()
        chipsStack.axis = .horizontal
        chipsStack.spacing = 6
        chipsStack.translatesAutoresizingMaskIntoConstraints = false
        chipsScroll.addSubview(chipsStack)
        NSLayoutConstraint.activate([
            chipsStack.topAnchor.constraint(equalTo: chipsScroll.topAnchor),
            chipsStack.leadingAnchor.constraint(equalTo: chipsScroll.leadingAnchor),
            chipsStack.trailingAnchor.constraint(equalTo: chipsScroll.trailingAnchor),
            chipsStack.bottomAnchor.constraint(equalTo: chipsScroll.bottomAnchor),
            chipsStack.heightAnchor.constraint(equalTo: chipsScroll.heightAnchor),
        ])

        let quickChips: [(String, String)] = [
            ("自然稳妥", "给出自然稳妥、像真人聊天的回复"),
            ("简短直接", "回复尽量简短直接，不超过一句话"),
            ("高情商", "用高情商、幽默缓和的方式回复"),
            ("礼貌婉拒", "帮我礼貌委婉地拒绝，不伤和气"),
            ("润色草稿", "请润色我输入框里的草稿，使其更自然得体"),
            ("操作指导", "结合内容告诉我下一步应该怎么操作"),
        ]
        for (idx, chip) in quickChips.enumerated() {
            let btn = UIButton(type: .system)
            btn.setTitle(chip.0, for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 11)
            btn.setTitleColor(UIColor(white: 0.9, alpha: 1), for: .normal)
            btn.backgroundColor = UIColor(red: 0.15, green: 0.17, blue: 0.23, alpha: 1)
            btn.layer.cornerRadius = 11
            btn.contentEdgeInsets = UIEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
            btn.accessibilityHint = chip.1
            btn.tag = idx
            btn.addTarget(self, action: #selector(handleChipTapped(_:)), for: .touchUpInside)
            chipsStack.addArrangedSubview(btn)
        }
        mainStack.addArrangedSubview(chipsScroll)

        // 4. Meta analysis / next_step / error label
        metaLabel.font = .systemFont(ofSize: 11)
        metaLabel.textColor = UIColor(red: 0.65, green: 0.95, blue: 0.82, alpha: 1)
        metaLabel.numberOfLines = 2
        metaLabel.isHidden = true
        mainStack.addArrangedSubview(metaLabel)

        // 5. Scrollable Suggestion Cards
        cardsScroll.showsVerticalScrollIndicator = true
        cardsStack.axis = .vertical
        cardsStack.spacing = 6
        cardsStack.translatesAutoresizingMaskIntoConstraints = false
        cardsScroll.addSubview(cardsStack)
        NSLayoutConstraint.activate([
            cardsStack.topAnchor.constraint(equalTo: cardsScroll.topAnchor),
            cardsStack.leadingAnchor.constraint(equalTo: cardsScroll.leadingAnchor),
            cardsStack.trailingAnchor.constraint(equalTo: cardsScroll.trailingAnchor),
            cardsStack.bottomAnchor.constraint(equalTo: cardsScroll.bottomAnchor),
            cardsStack.widthAnchor.constraint(equalTo: cardsScroll.widthAnchor),
        ])
        mainStack.addArrangedSubview(cardsScroll)
    }

    private func updateFullAccessBanner() {
        fullAccessBanner.isHidden = self.hasFullAccess
    }

    private func registerDarwinObserver() {
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        let name = PolluxSharedStore.darwinAdviceUpdatedNotification as CFString
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, observerPtr, _, _, _ in
                guard let ptr = observerPtr else { return }
                let vc = Unmanaged<KeyboardViewController>.fromOpaque(ptr).takeUnretainedValue()
                DispatchQueue.main.async {
                    vc.refreshFromStore()
                }
            },
            name,
            nil,
            .deliverImmediately
        )
        isObservingDarwin = true
    }

    @objc private func handleSwitchKeyboard() {
        advanceToNextInputMode()
    }

    @objc private func handleManualRefresh() {
        refreshFromStore()
    }

    @objc private func handleClearDraft() {
        let beforeCount = (textDocumentProxy.documentContextBeforeInput ?? "").count
        let deleteCount = max(beforeCount, 0)
        for _ in 0..<min(deleteCount, 400) {
            textDocumentProxy.deleteBackward()
        }
    }

    @objc private func handleQuickAdvise() {
        runKeyboardAdvise(userHint: "")
    }

    @objc private func handleChipTapped(_ sender: UIButton) {
        let hint = sender.accessibilityHint ?? ""
        runKeyboardAdvise(userHint: hint)
    }

    private func runKeyboardAdvise(userHint: String) {
        guard self.hasFullAccess else {
            updateFullAccessBanner()
            statusLabel.text = "需要「允许完全访问」"
            return
        }
        let draft = textDocumentProxy.documentContextBeforeInput ?? ""
        let clip = UIPasteboard.general.string ?? ""

        adviseButton.isEnabled = false
        statusLabel.text = "参谋思考中..."

        Task {
            await CopilotAdvisorEngine.shared.requestAdvice(
                imageData: nil,
                clipboardText: clip,
                draftText: draft,
                userHint: userHint,
                sourceDesc: "键盘草稿/剪贴板"
            )
            await MainActor.run {
                self.adviseButton.isEnabled = true
                self.refreshFromStore()
            }
        }
    }

    func refreshFromStore() {
        let snapshot = PolluxSharedStore.shared.loadSnapshot()
        adviseButton.isEnabled = !snapshot.loading
        adviseButton.setTitle(snapshot.loading ? "分析中" : "帮我回", for: .normal)

        if snapshot.loading {
            statusLabel.text = snapshot.statusText
        } else if let advice = snapshot.advice {
            statusLabel.text = "参谋 · \(advice.backendUsed)"
        } else {
            statusLabel.text = "Pollux 参谋直填"
        }

        if !snapshot.errorText.isEmpty {
            metaLabel.isHidden = false
            metaLabel.textColor = UIColor(red: 0.99, green: 0.65, blue: 0.65, alpha: 1)
            metaLabel.text = snapshot.errorText
        } else if let advice = snapshot.advice {
            var parts: [String] = []
            if !advice.analysis.isEmpty { parts.append("局势：\(advice.analysis)") }
            if !advice.nextStep.isEmpty { parts.append("操作：\(advice.nextStep)") }
            if !parts.isEmpty {
                metaLabel.isHidden = false
                metaLabel.textColor = UIColor(red: 0.65, green: 0.95, blue: 0.82, alpha: 1)
                metaLabel.text = parts.joined(separator: " | ")
            } else {
                metaLabel.isHidden = true
            }
        } else {
            metaLabel.isHidden = false
            metaLabel.textColor = UIColor(white: 0.68, alpha: 1)
            metaLabel.text = "敲两下背面截屏看屏，或复制对方消息后点「帮我回」"
        }

        // Rebuild suggestion cards
        cardsStack.arrangedSubviews.forEach { view in
            cardsStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        suggestionActions.removeAll()

        guard let suggestions = snapshot.advice?.suggestions, !suggestions.isEmpty else {
            return
        }

        for (idx, item) in suggestions.enumerated() {
            suggestionActions[idx] = item
            cardsStack.addArrangedSubview(buildSuggestionCard(index: idx, item: item))
        }
    }

    private func buildSuggestionCard(index: Int, item: CopilotSuggestion) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.133, green: 0.153, blue: 0.22, alpha: 1) // #222738
        container.layer.cornerRadius = 9

        let row = UIStackView()
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(row)

        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: container.topAnchor, constant: 7),
            row.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -8),
            row.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -7),
        ])

        let textStack = UIStackView()
        textStack.axis = .vertical
        textStack.spacing = 2
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let labelTv = UILabel()
        labelTv.text = item.label
        labelTv.font = .boldSystemFont(ofSize: 10.5)
        labelTv.textColor = UIColor(red: 0.65, green: 0.71, blue: 0.99, alpha: 1)

        let bodyTv = UILabel()
        bodyTv.text = item.text
        bodyTv.font = .systemFont(ofSize: 13)
        bodyTv.textColor = .white
        bodyTv.numberOfLines = 3

        textStack.addArrangedSubview(labelTv)
        textStack.addArrangedSubview(bodyTv)

        let replaceBtn = makeToolbarButton(title: "替换", bg: UIColor(white: 0.24, alpha: 1))
        replaceBtn.tag = index
        replaceBtn.addTarget(self, action: #selector(handleReplaceSuggestion(_:)), for: .touchUpInside)

        let insertBtn = makeToolbarButton(title: "直填", bg: UIColor(red: 0.31, green: 0.275, blue: 0.898, alpha: 1))
        insertBtn.tag = index
        insertBtn.addTarget(self, action: #selector(handleInsertSuggestion(_:)), for: .touchUpInside)

        row.addArrangedSubview(textStack)
        row.addArrangedSubview(replaceBtn)
        row.addArrangedSubview(insertBtn)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCardTapped(_:)))
        container.tag = index
        container.addGestureRecognizer(tap)
        return container
    }

    @objc private func handleCardTapped(_ recognizer: UITapGestureRecognizer) {
        guard let idx = recognizer.view?.tag, let item = suggestionActions[idx] else { return }
        textDocumentProxy.insertText(item.text)
    }

    @objc private func handleInsertSuggestion(_ sender: UIButton) {
        guard let item = suggestionActions[sender.tag] else { return }
        textDocumentProxy.insertText(item.text)
    }

    @objc private func handleReplaceSuggestion(_ sender: UIButton) {
        guard let item = suggestionActions[sender.tag] else { return }
        handleClearDraft()
        textDocumentProxy.insertText(item.text)
    }

    private func makeToolbarButton(title: String, bg: UIColor) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = bg
        btn.layer.cornerRadius = 7
        btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        return btn
    }
}
