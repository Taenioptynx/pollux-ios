import UIKit

/// Lightweight UIKit Keyboard Extension for Pollux iOS ("模型参谋 · 零剪贴板直填 · Host 目标留档").
///
/// - Displays live advice synced from Back Tap / Action Button screenshots via App Group + Darwin notifications.
/// - One-tap target switcher right in the keyboard toolbar (`🎯 王经理` / `🎯 不留档`) synced with Main App & Host.
/// - Tapping a suggestion calls `textDocumentProxy.insertText(...)` directly — NEVER auto-sends.
/// - Optionally auto-archives the adopted reply + screen context back to Pollux Host `TargetProfileStore`.
final class KeyboardViewController: UIInputViewController {
    private let targetButton = UIButton(type: .system)
    private let targetPickerScroll = UIScrollView()
    private let targetPickerStack = UIStackView()
    private let statusLabel = UILabel()
    private let metaLabel = UILabel()
    private let fullAccessBanner = UILabel()
    private let importConfigButton = UIButton(type: .system)
    private let cardsStack = UIStackView()
    private let cardsScroll = UIScrollView()
    private let adviseButton = UIButton(type: .system)
    private let archiveButton = UIButton(type: .system)
    private let thinkModeButton = UIButton(type: .system)

    private var suggestionActions: [Int: CopilotSuggestion] = [:]
    private var targetPickerOptions: [String] = []
    private var isTargetPickerExpanded = false
    private var isObservingDarwin = false
    private var hostPollTask: Task<Void, Never>? = nil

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
        pullFromHostIfPossible()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopHostPolling()
    }

    deinit {
        hostPollTask?.cancel()
        if isObservingDarwin {
            let center = CFNotificationCenterGetDarwinNotifyCenter()
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterRemoveObserver(center, observer, nil, nil)
        }
    }

    private func setupUI() {
        guard let root = self.view else { return }
        root.backgroundColor = UIColor(red: 0.082, green: 0.094, blue: 0.129, alpha: 1.0) // #151821

        // Pin a comfortable height (~260pt) so chat messages above stay clearly visible.
        let heightConstraint = root.heightAnchor.constraint(equalToConstant: 260)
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

        // 1. Top Toolbar: [🌐] [🎯 目标切换] [Status] [帮我回] [留档] [清空]
        let topBar = UIStackView()
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 5

        let globeBtn = makeToolbarButton(title: "🌐", bg: UIColor(white: 0.22, alpha: 1))
        globeBtn.addTarget(self, action: #selector(handleSwitchKeyboard), for: .touchUpInside)

        targetButton.setTitle("🎯未设目标", for: .normal)
        targetButton.titleLabel?.font = .boldSystemFont(ofSize: 11)
        targetButton.setTitleColor(UIColor(red: 0.78, green: 0.82, blue: 1.0, alpha: 1), for: .normal)
        targetButton.backgroundColor = UIColor(red: 0.17, green: 0.20, blue: 0.34, alpha: 1)
        targetButton.layer.cornerRadius = 7
        targetButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        targetButton.setContentHuggingPriority(.required, for: .horizontal)
        targetButton.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        targetButton.addTarget(self, action: #selector(handleToggleTargetPicker), for: .touchUpInside)

        statusLabel.text = "参谋直填"
        statusLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        statusLabel.textColor = UIColor(white: 0.85, alpha: 1)
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        adviseButton.setTitle("帮我回", for: .normal)
        adviseButton.titleLabel?.font = .boldSystemFont(ofSize: 11)
        adviseButton.setTitleColor(.white, for: .normal)
        adviseButton.backgroundColor = UIColor(red: 0.31, green: 0.275, blue: 0.898, alpha: 1.0) // #4F46E5
        adviseButton.layer.cornerRadius = 7
        adviseButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 8, bottom: 5, right: 8)
        adviseButton.setContentHuggingPriority(.required, for: .horizontal)
        adviseButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        adviseButton.addTarget(self, action: #selector(handleQuickAdvise), for: .touchUpInside)

        archiveButton.setTitle("留档", for: .normal)
        archiveButton.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
        archiveButton.setTitleColor(UIColor(red: 0.65, green: 0.95, blue: 0.82, alpha: 1), for: .normal)
        archiveButton.backgroundColor = UIColor(red: 0.12, green: 0.24, blue: 0.20, alpha: 1)
        archiveButton.layer.cornerRadius = 7
        archiveButton.contentEdgeInsets = UIEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        archiveButton.setContentHuggingPriority(.required, for: .horizontal)
        archiveButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        archiveButton.addTarget(self, action: #selector(handleManualArchiveDraft), for: .touchUpInside)

        let syncBtn = makeToolbarButton(title: "同步", bg: UIColor(red: 0.18, green: 0.20, blue: 0.27, alpha: 1))
        syncBtn.addTarget(self, action: #selector(handleManualSyncFromHost), for: .touchUpInside)

        topBar.addArrangedSubview(globeBtn)
        topBar.addArrangedSubview(targetButton)
        topBar.addArrangedSubview(statusLabel)
        topBar.addArrangedSubview(adviseButton)
        topBar.addArrangedSubview(archiveButton)
        topBar.addArrangedSubview(syncBtn)
        mainStack.addArrangedSubview(topBar)

        // 1b. Expandable direct Target Picker Bar (toggled by tapping 🎯; shows curated whitelist from Main App)
        targetPickerScroll.showsHorizontalScrollIndicator = false
        targetPickerScroll.isHidden = true
        targetPickerScroll.heightAnchor.constraint(equalToConstant: 30).isActive = true
        targetPickerStack.axis = .horizontal
        targetPickerStack.alignment = .center
        targetPickerStack.spacing = 6
        targetPickerStack.translatesAutoresizingMaskIntoConstraints = false
        targetPickerScroll.addSubview(targetPickerStack)
        NSLayoutConstraint.activate([
            targetPickerStack.topAnchor.constraint(equalTo: targetPickerScroll.topAnchor),
            targetPickerStack.leadingAnchor.constraint(equalTo: targetPickerScroll.leadingAnchor),
            targetPickerStack.trailingAnchor.constraint(equalTo: targetPickerScroll.trailingAnchor),
            targetPickerStack.bottomAnchor.constraint(equalTo: targetPickerScroll.bottomAnchor),
            targetPickerStack.heightAnchor.constraint(equalTo: targetPickerScroll.heightAnchor),
        ])
        mainStack.addArrangedSubview(targetPickerScroll)

        // 2. Full Access warning banner (hidden when granted)
        fullAccessBanner.text = "请到 设置→键盘→Pollux 开启「允许完全访问」，以同步背面截屏参谋并联网留档"
        fullAccessBanner.font = .systemFont(ofSize: 11)
        fullAccessBanner.textColor = UIColor(red: 0.99, green: 0.90, blue: 0.54, alpha: 1)
        fullAccessBanner.backgroundColor = UIColor(red: 0.28, green: 0.21, blue: 0.08, alpha: 1)
        fullAccessBanner.layer.cornerRadius = 6
        fullAccessBanner.clipsToBounds = true
        fullAccessBanner.numberOfLines = 2
        fullAccessBanner.textAlignment = .center
        fullAccessBanner.isHidden = true
        mainStack.addArrangedSubview(fullAccessBanner)

        // 2b. One-tap config import button (for free Apple ID without App Group container)
        importConfigButton.setTitle("📥 点此从剪贴板导入 Pollux 配置（主 App 点「复制配置码」后点此一次）", for: .normal)
        importConfigButton.titleLabel?.font = .boldSystemFont(ofSize: 11)
        importConfigButton.titleLabel?.numberOfLines = 2
        importConfigButton.titleLabel?.textAlignment = .center
        importConfigButton.setTitleColor(.white, for: .normal)
        importConfigButton.backgroundColor = UIColor(red: 0.31, green: 0.275, blue: 0.898, alpha: 1.0)
        importConfigButton.layer.cornerRadius = 7
        importConfigButton.contentEdgeInsets = UIEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        importConfigButton.isHidden = true
        importConfigButton.addTarget(self, action: #selector(handleImportConfigFromClipboard), for: .touchUpInside)
        mainStack.addArrangedSubview(importConfigButton)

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

        thinkModeButton.setTitle("🧠深思", for: .normal)
        thinkModeButton.titleLabel?.font = .boldSystemFont(ofSize: 11)
        thinkModeButton.layer.cornerRadius = 11
        thinkModeButton.contentEdgeInsets = UIEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
        thinkModeButton.addTarget(self, action: #selector(handleToggleThinkMode), for: .touchUpInside)
        chipsStack.addArrangedSubview(thinkModeButton)

        let quickChips: [(String, String)] = [
            ("礼貌婉拒", "请帮我礼貌委婉地拒绝，不伤和气，3 条给出不同松紧程度的婉拒说法"),
            ("体面收尾", "想体面结束这轮聊天或对方略显敷衍，请给 3 条自然不内耗的收尾句"),
            ("推进一步", "请帮我自然推进话题、抛一个好接的新话头或温和拉近距离"),
            ("润色草稿", "请结合当前语境润色我输入框里的草稿，使其更自然得体、像真人随手打的"),
            ("操作指导", "当前是非聊天或复杂页面，请重点在 next_step 告诉我下一步应该怎么操作"),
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

        let resetMemBtn = UIButton(type: .system)
        resetMemBtn.setTitle("新话题", for: .normal)
        resetMemBtn.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
        resetMemBtn.setTitleColor(UIColor(red: 0.99, green: 0.78, blue: 0.70, alpha: 1), for: .normal)
        resetMemBtn.backgroundColor = UIColor(red: 0.27, green: 0.16, blue: 0.16, alpha: 1)
        resetMemBtn.layer.cornerRadius = 11
        resetMemBtn.contentEdgeInsets = UIEdgeInsets(top: 3, left: 10, bottom: 3, right: 10)
        resetMemBtn.addTarget(self, action: #selector(handleResetShortMemory), for: .touchUpInside)
        chipsStack.addArrangedSubview(resetMemBtn)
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

    /// Toggles the direct target picker bar showing `不留档` + curated targets allowed by Main App.
    @objc private func handleToggleTargetPicker() {
        isTargetPickerExpanded.toggle()
        targetPickerScroll.isHidden = !isTargetPickerExpanded
        if isTargetPickerExpanded {
            let cfg = PolluxSharedStore.shared.loadConfig()
            rebuildTargetPickerBar(cfg)
            if cfg.activeKeyboardTargets.isEmpty {
                statusLabel.text = "请在主 App 同步并勾选键盘目标"
            }
        }
    }

    private func rebuildTargetPickerBar(_ cfg: CopilotConfig) {
        targetPickerStack.arrangedSubviews.forEach { v in
            targetPickerStack.removeArrangedSubview(v)
            v.removeFromSuperview()
        }
        let allowed = cfg.activeKeyboardTargets
        targetPickerOptions = [""] + allowed
        let current = cfg.trimmedCurrentTarget

        for (idx, option) in targetPickerOptions.enumerated() {
            let isSelected = option.caseInsensitiveCompare(current) == .orderedSame
            let title = option.isEmpty ? "不留档" : option
            let btn = UIButton(type: .system)
            btn.setTitle(isSelected ? "✓ \(title)" : title, for: .normal)
            btn.titleLabel?.font = isSelected ? .boldSystemFont(ofSize: 11.5) : .systemFont(ofSize: 11.5)
            btn.setTitleColor(isSelected ? .white : UIColor(white: 0.86, alpha: 1), for: .normal)
            btn.backgroundColor = isSelected
                ? UIColor(red: 0.31, green: 0.275, blue: 0.898, alpha: 1.0)
                : UIColor(red: 0.17, green: 0.20, blue: 0.29, alpha: 1.0)
            btn.layer.cornerRadius = 12
            btn.contentEdgeInsets = UIEdgeInsets(top: 4, left: 10, bottom: 4, right: 10)
            btn.tag = idx
            btn.addTarget(self, action: #selector(handleTargetPillTapped(_:)), for: .touchUpInside)
            targetPickerStack.addArrangedSubview(btn)
        }
    }

    @objc private func handleTargetPillTapped(_ sender: UIButton) {
        guard sender.tag >= 0 && sender.tag < targetPickerOptions.count else { return }
        let chosen = targetPickerOptions[sender.tag]
        var cfg = PolluxSharedStore.shared.loadConfig()
        cfg.currentTarget = chosen
        PolluxSharedStore.shared.saveConfig(cfg)
        isTargetPickerExpanded = false
        targetPickerScroll.isHidden = true
        refreshTargetButton(cfg)
        statusLabel.text = chosen.isEmpty ? "已切为不留档" : "已切目标：\(chosen)"
        if self.hasFullAccess && cfg.hasValidHost {
            Task {
                await CopilotAdvisorEngine.shared.pushTargetSelectionToHost()
            }
        }
    }

    @objc private func handleImportConfigFromClipboard() {
        guard self.hasFullAccess else {
            updateFullAccessBanner()
            statusLabel.text = "请先开启「允许完全访问」"
            return
        }
        let raw = UIPasteboard.general.string ?? ""
        guard let imported = CopilotConfig.importSyncCode(raw) else {
            statusLabel.text = "剪贴板无配置码，请先在主 App 点「复制配置码」"
            return
        }
        PolluxSharedStore.shared.saveConfig(imported)
        refreshFromStore()
        statusLabel.text = "配置导入成功！正在同步 Host..."
        pullFromHostIfPossible()
    }

    @objc private func handleManualSyncFromHost() {
        guard self.hasFullAccess else {
            updateFullAccessBanner()
            return
        }
        // Also allow one-tap import via Sync button if user just copied a new config code!
        let clip = UIPasteboard.general.string ?? ""
        if let imported = CopilotConfig.importSyncCode(clip) {
            PolluxSharedStore.shared.saveConfig(imported)
            refreshFromStore()
        }
        statusLabel.text = "正在从 Host 同步..."
        pullFromHostIfPossible(showFeedbackOnFail: true)
    }

    private func pullFromHostIfPossible(showFeedbackOnFail: Bool = false) {
        guard self.hasFullAccess else { return }
        let cfg = PolluxSharedStore.shared.loadConfig()
        guard cfg.hasValidHost else { return }
        Task {
            let ok = await CopilotAdvisorEngine.shared.pullLatestStateFromHost()
            await MainActor.run {
                self.refreshFromStore()
                if !ok && showFeedbackOnFail {
                    self.statusLabel.text = "暂未连上 Host（请检查 Wi-Fi）"
                } else if PolluxSharedStore.shared.loadSnapshot().loading {
                    self.startHostPollingIfNeeded()
                }
            }
        }
    }

    private func startHostPollingIfNeeded() {
        guard hostPollTask == nil, self.hasFullAccess else { return }
        let cfg = PolluxSharedStore.shared.loadConfig()
        guard cfg.hasValidHost else { return }
        hostPollTask = Task { [weak self] in
            for _ in 0..<35 {
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if Task.isCancelled { break }
                let ok = await CopilotAdvisorEngine.shared.pullLatestStateFromHost()
                let done = await MainActor.run { () -> Bool in
                    guard let self = self else { return true }
                    self.refreshFromStore()
                    return ok && !PolluxSharedStore.shared.loadSnapshot().loading
                }
                if done { break }
            }
            await MainActor.run {
                self?.hostPollTask = nil
            }
        }
    }

    private func stopHostPolling() {
        hostPollTask?.cancel()
        hostPollTask = nil
    }

    @objc private func handleManualArchiveDraft() {
        guard self.hasFullAccess else {
            updateFullAccessBanner()
            statusLabel.text = "需要「允许完全访问」"
            return
        }
        let cfg = PolluxSharedStore.shared.loadConfig()
        guard !cfg.trimmedCurrentTarget.isEmpty else {
            statusLabel.text = "请先点🎯设置目标"
            return
        }
        let draft = (textDocumentProxy.documentContextBeforeInput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let textToSave = draft.isEmpty ? clip : draft
        guard !textToSave.isEmpty else {
            statusLabel.text = "输入框与剪贴板为空"
            return
        }
        archiveButton.isEnabled = false
        statusLabel.text = "正在留档到 Host..."
        Task {
            let (ok, msg) = await CopilotAdvisorEngine.shared.archiveAdoptedReply(
                selectedText: textToSave,
                extraContext: draft.isEmpty ? "" : clip
            )
            await MainActor.run {
                self.archiveButton.isEnabled = true
                self.statusLabel.text = ok ? msg : "留档失败：\(msg)"
            }
        }
    }

    @objc private func handleClearDraft() {
        let beforeCount = (textDocumentProxy.documentContextBeforeInput ?? "").count
        let deleteCount = max(beforeCount, 0)
        for _ in 0..<min(deleteCount, 400) {
            textDocumentProxy.deleteBackward()
        }
    }

    @objc private func handleToggleThinkMode() {
        var cfg = PolluxSharedStore.shared.loadConfig()
        cfg.deepThinkingEnabled.toggle()
        PolluxSharedStore.shared.saveConfig(cfg)
        refreshThinkModeButton(cfg)
        statusLabel.text = cfg.deepThinkingEnabled ? "已切：🧠深思（满血）" : "已切：⚡快思（极速）"
    }

    private func refreshThinkModeButton(_ cfg: CopilotConfig) {
        if cfg.deepThinkingEnabled {
            thinkModeButton.setTitle("🧠深思", for: .normal)
            thinkModeButton.setTitleColor(UIColor(red: 0.88, green: 0.82, blue: 1.0, alpha: 1), for: .normal)
            thinkModeButton.backgroundColor = UIColor(red: 0.28, green: 0.20, blue: 0.45, alpha: 1)
        } else {
            thinkModeButton.setTitle("⚡快思", for: .normal)
            thinkModeButton.setTitleColor(UIColor(red: 1.0, green: 0.92, blue: 0.62, alpha: 1), for: .normal)
            thinkModeButton.backgroundColor = UIColor(red: 0.30, green: 0.24, blue: 0.10, alpha: 1)
        }
    }

    @objc private func handleResetShortMemory() {
        guard self.hasFullAccess else {
            updateFullAccessBanner()
            statusLabel.text = "需要「允许完全访问」"
            return
        }
        statusLabel.text = "正在开启新话题..."
        Task {
            let (ok, msg) = await CopilotAdvisorEngine.shared.resetSessionOnHost()
            await MainActor.run {
                self.refreshFromStore()
                self.statusLabel.text = ok ? msg : "重置失败：\(msg)"
            }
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
        let draft = (textDocumentProxy.documentContextBeforeInput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawClip = (UIPasteboard.general.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let clip = rawClip.hasPrefix(CopilotConfig.syncPrefix) ? "" : rawClip
        // If user just Back-Tapped and now taps a directional rewrite chip (e.g. 礼貌婉拒 / 体面收尾),
        // seamlessly reuse the latest Back-Tap screen context so they don't have to Back-Tap again!
        let lastScreenContext = PolluxSharedStore.shared.loadSnapshot().advice?.contextSummary ?? ""
        let effectiveContext = !clip.isEmpty ? clip : (draft.isEmpty ? lastScreenContext : "")

        adviseButton.isEnabled = false
        statusLabel.text = userHint.isEmpty ? "参谋思考中..." : "定向重写中..."

        Task {
            await CopilotAdvisorEngine.shared.requestAdvice(
                imageData: nil,
                clipboardText: effectiveContext,
                draftText: draft,
                userHint: userHint,
                sourceDesc: !clip.isEmpty || !draft.isEmpty ? "键盘草稿/剪贴板" : "复用上屏定向重写"
            )
            await MainActor.run {
                self.adviseButton.isEnabled = true
                self.refreshFromStore()
            }
        }
    }

    private func refreshTargetButton(_ cfg: CopilotConfig) {
        let target = cfg.trimmedCurrentTarget
        if target.isEmpty {
            targetButton.setTitle("🎯不留档", for: .normal)
            targetButton.setTitleColor(UIColor(white: 0.72, alpha: 1), for: .normal)
            targetButton.backgroundColor = UIColor(white: 0.20, alpha: 1)
        } else {
            let short = target.count > 5 ? String(target.prefix(5)) + "…" : target
            targetButton.setTitle("🎯\(short)", for: .normal)
            targetButton.setTitleColor(UIColor(red: 0.80, green: 0.85, blue: 1.0, alpha: 1), for: .normal)
            targetButton.backgroundColor = UIColor(red: 0.20, green: 0.24, blue: 0.45, alpha: 1)
        }
    }

    func refreshFromStore() {
        let cfg = PolluxSharedStore.shared.loadConfig()
        refreshTargetButton(cfg)
        if isTargetPickerExpanded {
            rebuildTargetPickerBar(cfg)
        }
        refreshThinkModeButton(cfg)
        let needsConfigImport = !cfg.hasValidHost && !cfg.hasValidDirectApi
        importConfigButton.isHidden = !needsConfigImport

        let snapshot = PolluxSharedStore.shared.loadSnapshot()
        adviseButton.isEnabled = !snapshot.loading
        adviseButton.setTitle(snapshot.loading ? "分析中" : "帮我回", for: .normal)

        if snapshot.loading {
            statusLabel.text = snapshot.statusText
        } else if let advice = snapshot.advice {
            statusLabel.text = advice.archivedToHost ? "✓已留档 · \(advice.backendUsed)" : advice.backendUsed
        } else {
            statusLabel.text = "参谋待命"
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
            metaLabel.text = "点🎯切目标；敲背面截屏或复制消息后点「帮我回」"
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
        adoptSuggestion(item, clearFirst: false)
    }

    @objc private func handleInsertSuggestion(_ sender: UIButton) {
        guard let item = suggestionActions[sender.tag] else { return }
        adoptSuggestion(item, clearFirst: false)
    }

    @objc private func handleReplaceSuggestion(_ sender: UIButton) {
        guard let item = suggestionActions[sender.tag] else { return }
        adoptSuggestion(item, clearFirst: true)
    }

    /// Inserts draft directly into the target input box (NEVER auto-sends), and if auto-archive is on
    /// with an active target + Host, archives the turn back to Host in the background.
    private func adoptSuggestion(_ item: CopilotSuggestion, clearFirst: Bool) {
        if clearFirst {
            handleClearDraft()
        }
        textDocumentProxy.insertText(item.text)

        let cfg = PolluxSharedStore.shared.loadConfig()
        if self.hasFullAccess && cfg.autoArchiveToHost && cfg.hasValidHost && !cfg.trimmedCurrentTarget.isEmpty {
            Task {
                let (ok, msg) = await CopilotAdvisorEngine.shared.archiveAdoptedReply(selectedText: item.text)
                if ok {
                    await MainActor.run {
                        self.statusLabel.text = msg
                    }
                }
            }
        }
    }

    private func makeToolbarButton(title: String, bg: UIColor) -> UIButton {
        let btn = UIButton(type: .system)
        btn.setTitle(title, for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 11, weight: .medium)
        btn.setTitleColor(.white, for: .normal)
        btn.backgroundColor = bg
        btn.layer.cornerRadius = 7
        btn.contentEdgeInsets = UIEdgeInsets(top: 5, left: 7, bottom: 5, right: 7)
        btn.setContentHuggingPriority(.required, for: .horizontal)
        btn.setContentCompressionResistancePriority(.required, for: .horizontal)
        return btn
    }
}
