import Foundation

/// Human-in-the-loop Copilot Advisor Engine for iOS ("模型参谋，我来操作").
///
/// Features:
/// 1. Screenshot via Back Tap / Action Button Shortcut (`AppIntents`) -> Apple Vision OCR + compact JPEG
/// 2. Text via Pollux Keyboard -> current input draft + clipboard
/// 3. Target-aware Host memory integration:
///    - Pre-reads `TargetProfileStore` from Pollux Host when `currentTarget` is set
///    - Archives adopted replies & screen context back to Host (`memory.consolidate`)
/// 4. Dual-backend routing: Pollux Host (TCP 8766) first -> Direct OpenAI-compatible API fallback.
final class CopilotAdvisorEngine {
    static let shared = CopilotAdvisorEngine()

    private let store = PolluxSharedStore.shared
    private let hostClient = HostTcpCopilotClient()
    private let directClient = DirectLlmClient()

    private init() {}

    /// Fast fire-and-forget submission for iOS Back Tap / Shortcuts (`openAppWhenRun = false`).
    /// Finishes in <0.5s once Host ACKs the job so iOS Shortcuts never hits its ~30s background timeout.
    func submitAsyncAdvice(
        imageData: Data?,
        clipboardText: String?,
        draftText: String?,
        userHint: String = "",
        sourceDesc: String = "快捷指令截屏"
    ) async -> (Bool, String) {
        let cfg = store.loadConfig()
        guard cfg.hasValidHost else {
            return (false, "未配置 Pollux Host")
        }
        let activeTarget = cfg.trimmedCurrentTarget
        let cleanHint = userHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanClip = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanDraft = draftText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let priorAdvice = store.loadSnapshot().advice

        var ocrText = ""
        var visionDataUrl: String? = nil
        if let img = imageData, !img.isEmpty {
            ocrText = await VisionOcrHelper.recognizeText(from: img)
            if cfg.hostSupportsVision {
                visionDataUrl = VisionOcrHelper.makeVisionJpegDataUrl(from: img, maxLongEdge: 768, quality: 0.72)
            }
        }
        if visionDataUrl == nil && ocrText.isEmpty && cleanClip.isEmpty && cleanDraft.isEmpty && cleanHint.isEmpty {
            return (false, "未采集到截图或文本内容")
        }

        let submitRes = await hostClient.submitAsyncJob(
            config: cfg,
            target: activeTarget,
            ocrText: ocrText,
            clipboardText: cleanClip,
            draftText: cleanDraft,
            userHint: cleanHint,
            sourceDesc: sourceDesc,
            visionDataUrl: visionDataUrl,
            includeImage: cfg.hostSupportsVision && visionDataUrl != nil,
            persona: cfg.copilotPersona
        )

        if submitRes.accepted {
            let snap = CopilotSharedSnapshot(
                loading: true,
                statusText: submitRes.statusText,
                errorText: "",
                advice: priorAdvice,
                updatedAtMs: 0
            )
            store.saveSnapshot(snap)
            let targetTag = activeTarget.isEmpty ? "" : " 🎯\(activeTarget)"
            let memTag = submitRes.shortMemoryTurns > 0 ? "（短记忆\(submitRes.shortMemoryTurns)轮）" : ""
            return (true, "已交给 Host 后台分析\(targetTag)\(memTag)，切到 Pollux 键盘自动弹出建议")
        }
        return (false, submitRes.error)
    }

    @discardableResult
    func requestAdvice(
        imageData: Data?,
        clipboardText: String?,
        draftText: String?,
        userHint: String = "",
        sourceDesc: String = "屏幕截图"
    ) async -> CopilotAdvice? {
        let cfg = store.loadConfig()
        let activeTarget = cfg.trimmedCurrentTarget
        let cleanHint = userHint.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanClip = clipboardText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanDraft = draftText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        let priorAdvice = store.loadSnapshot().advice
        let loadingSnap = CopilotSharedSnapshot(
            loading: true,
            statusText: activeTarget.isEmpty ? "正在识别上下文..." : "正在读取【\(activeTarget)】上下文...",
            errorText: "",
            advice: priorAdvice
        )
        store.saveSnapshot(loadingSnap)

        var ocrText = ""
        var visionDataUrl: String? = nil
        if let img = imageData, !img.isEmpty {
            ocrText = await VisionOcrHelper.recognizeText(from: img)
            visionDataUrl = VisionOcrHelper.makeVisionJpegDataUrl(from: img, maxLongEdge: 768, quality: 0.75)
        }

        if visionDataUrl == nil && ocrText.isEmpty && cleanClip.isEmpty && cleanDraft.isEmpty && cleanHint.isEmpty {
            store.saveSnapshot(CopilotSharedSnapshot(
                loading: false,
                statusText: "未采集到内容",
                errorText: "请先轻点背面截屏，或复制对方消息 / 输入部分草稿后再点参谋",
                advice: priorAdvice
            ))
            return nil
        }

        // Pre-fetch Host target profile if a target is selected and Host is configured
        var targetProfile: [String: Any]? = nil
        if !activeTarget.isEmpty && cfg.hasValidHost {
            targetProfile = await hostClient.fetchTargetProfile(config: cfg, target: activeTarget)
        }

        let contextSummary = buildCompactContextSummary(ocrText: ocrText, clipboardText: cleanClip, draftText: cleanDraft)

        var rawContent = ""
        var backendUsed = ""
        var hostError = ""

        // 1. Pollux Host TCP first — prefer Host async loaded session (with short-term memory),
        // falling back to legacy synchronous `inference:host` if connected to an older Host.
        if cfg.hasValidHost {
            let submitRes = await hostClient.submitAsyncJob(
                config: cfg,
                target: activeTarget,
                ocrText: ocrText,
                clipboardText: cleanClip,
                draftText: cleanDraft,
                userHint: cleanHint,
                sourceDesc: sourceDesc,
                visionDataUrl: visionDataUrl,
                includeImage: cfg.hostSupportsVision && visionDataUrl != nil,
                persona: cfg.copilotPersona
            )
            if submitRes.accepted {
                let priorAdviceTs = priorAdvice?.timestampMs ?? 0
                let pendingSnap = CopilotSharedSnapshot(
                    loading: true,
                    statusText: submitRes.statusText,
                    errorText: "",
                    advice: priorAdvice,
                    updatedAtMs: 0
                )
                store.saveSnapshot(pendingSnap)

                // Poll Host until background session job completes (immune to PC/iPhone clock skew)
                for _ in 0..<75 {
                    try? await Task.sleep(nanoseconds: 800_000_000)
                    let pulled = await hostClient.pullCopilotState(config: cfg, timeoutSeconds: 4)
                    if pulled.ok, let snap = pulled.snapshot, !snap.loading {
                        let gotNewAdvice = (snap.advice?.timestampMs ?? 0) != priorAdviceTs
                        if gotNewAdvice || !snap.errorText.isEmpty {
                            store.saveSnapshot(snap)
                            if let adv = snap.advice, snap.errorText.isEmpty {
                                return adv
                            }
                            hostError = snap.errorText.isEmpty ? "Host 参谋失败" : snap.errorText
                            break
                        }
                    }
                }
                if hostError.isEmpty {
                    let latest = store.loadSnapshot()
                    if !latest.loading, let adv = latest.advice, latest.errorText.isEmpty {
                        return adv
                    }
                    hostError = "Host 仍在后台计算，稍后切键盘点「同步」即可查看"
                }
            } else {
                // Legacy synchronous fallback for older Host versions
                let thinkingSnap = CopilotSharedSnapshot(
                    loading: true,
                    statusText: targetProfile != nil
                        ? "已读档【\(activeTarget)】，正在请教 Host..."
                        : (cfg.hostSupportsVision ? "正在请教 Pollux Host（识图）..." : "正在请教 Pollux Host（极速OCR）..."),
                    errorText: "",
                    advice: priorAdvice
                )
                store.saveSnapshot(thinkingSnap)
                await hostClient.pushCopilotState(
                    config: cfg,
                    snapshot: thinkingSnap,
                    currentTarget: activeTarget,
                    recentTargets: cfg.recentTargets
                )
                let hostMessages = buildMessages(
                    config: cfg,
                    targetName: activeTarget,
                    targetProfile: targetProfile,
                    ocrText: ocrText,
                    clipboardText: cleanClip,
                    draftText: cleanDraft,
                    userHint: cleanHint,
                    visionDataUrl: visionDataUrl,
                    includeImage: cfg.hostSupportsVision
                )
                let taskId = "ios-copilot-\(UUID().uuidString.prefix(8))"
                let hostRes = await hostClient.complete(config: cfg, messages: hostMessages, taskId: taskId)
                if hostRes.success {
                    rawContent = hostRes.content
                    backendUsed = targetProfile != nil ? "Host(已读档)" : "Pollux Host"
                } else {
                    hostError = hostRes.error
                }
            }
        }

        // 2. Direct OpenAI-compatible API fallback
        if rawContent.isEmpty {
            if cfg.hasValidDirectApi {
                store.saveSnapshot(CopilotSharedSnapshot(
                    loading: true,
                    statusText: hostError.isEmpty
                        ? "正在请教直连 API (\(cfg.directApiModel))..."
                        : "Host 不可用，已切换直连 API (\(cfg.directApiModel))...",
                    errorText: "",
                    advice: priorAdvice
                ))
                let directMessages = buildMessages(
                    config: cfg,
                    targetName: activeTarget,
                    targetProfile: targetProfile,
                    ocrText: ocrText,
                    clipboardText: cleanClip,
                    draftText: cleanDraft,
                    userHint: cleanHint,
                    visionDataUrl: visionDataUrl,
                    includeImage: cfg.directApiSupportsVision
                )
                let directRes = await directClient.complete(config: cfg, messages: directMessages)
                if directRes.success {
                    rawContent = directRes.content
                    backendUsed = "直连 API (\(cfg.directApiModel))"
                } else {
                    let combined = hostError.isEmpty
                        ? "直连 API 失败：\(directRes.error)"
                        : "Host 失败（\(hostError)）；直连 API 失败：\(directRes.error)"
                    let errSnap = CopilotSharedSnapshot(
                        loading: false,
                        statusText: "参谋请求失败",
                        errorText: combined,
                        advice: priorAdvice
                    )
                    store.saveSnapshot(errSnap)
                    await hostClient.pushCopilotState(config: cfg, snapshot: errSnap, currentTarget: nil, recentTargets: nil)
                    return nil
                }
            } else {
                let err = hostError.isEmpty
                    ? "尚未配置 Pollux Host 或手机直连 API，请打开 Pollux App 完成配置。"
                    : "Pollux Host 连接失败（\(hostError)），且未开启直连 API 兜底。"
                let errSnap = CopilotSharedSnapshot(
                    loading: false,
                    statusText: "无法连接模型",
                    errorText: err,
                    advice: priorAdvice
                )
                store.saveSnapshot(errSnap)
                await hostClient.pushCopilotState(config: cfg, snapshot: errSnap, currentTarget: nil, recentTargets: nil)
                return nil
            }
        }

        let advice = CopilotResponseParser.parse(
            rawContent: rawContent,
            sourceDesc: sourceDesc,
            backendUsed: backendUsed,
            targetName: activeTarget,
            contextSummary: contextSummary
        )
        let targetBadge = activeTarget.isEmpty ? "" : " · 🎯\(activeTarget)"
        let finalSnap = CopilotSharedSnapshot(
            loading: false,
            statusText: "参谋完成 · \(advice.backendUsed)\(targetBadge)",
            errorText: "",
            advice: advice,
            updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
        )
        store.saveSnapshot(finalSnap)
        if cfg.hasValidHost {
            await hostClient.pushCopilotState(
                config: cfg,
                snapshot: finalSnap,
                currentTarget: activeTarget,
                recentTargets: cfg.recentTargets
            )
        }
        return advice
    }

    /// Archives an adopted reply (or user-typed draft) together with the latest screen/clipboard context
    /// into Host's `TargetProfileStore` via `memory.consolidate`.
    @discardableResult
    func archiveAdoptedReply(
        selectedText: String,
        explicitTarget: String? = nil,
        extraContext: String = ""
    ) async -> (Bool, String) {
        let cfg = store.loadConfig()
        var snapshot = store.loadSnapshot()
        let target = (explicitTarget ?? cfg.trimmedCurrentTarget).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else {
            return (false, "未设置当前应对目标，已跳过留档")
        }
        guard cfg.hasValidHost else {
            return (false, "未配置 Pollux Host，无法远程留档")
        }

        let contextSnippet = extraContext.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? (snapshot.advice?.contextSummary ?? "")
            : extraContext
        let analysis = snapshot.advice?.analysis ?? ""

        let (ok, msg) = await hostClient.archiveTurn(
            config: cfg,
            target: target,
            contextSnippet: contextSnippet,
            selectedReply: selectedText,
            analysis: analysis
        )

        if ok {
            if var updatedAdvice = snapshot.advice {
                updatedAdvice.archivedToHost = true
                snapshot.advice = updatedAdvice
            }
            snapshot.statusText = "已归档到 Host · 🎯\(target)"
            snapshot.updatedAtMs = Int64(Date().timeIntervalSince1970 * 1000)
            store.saveSnapshot(snapshot)
            await hostClient.pushCopilotState(config: cfg, snapshot: snapshot, currentTarget: target, recentTargets: cfg.recentTargets)
        }
        return (ok, msg)
    }

    /// Pushes Keyboard's explicit target selection to Host (authoritative target).
    func pushTargetSelectionToHost() async {
        let cfg = store.loadConfig()
        guard cfg.hasValidHost else { return }
        await hostClient.pushCopilotState(
            config: cfg,
            snapshot: nil,
            currentTarget: cfg.trimmedCurrentTarget,
            recentTargets: cfg.recentTargets
        )
    }

    /// Pushes Main App's backing data (all targets + curated keyboard target whitelist) to Host
    /// WITHOUT overwriting Keyboard's currently active target.
    func pushSupportDataToHost() async {
        let cfg = store.loadConfig()
        guard cfg.hasValidHost else { return }
        await hostClient.pushCopilotState(
            config: cfg,
            snapshot: nil,
            currentTarget: nil,
            recentTargets: cfg.recentTargets,
            keyboardTargets: cfg.hasCustomKeyboardTargets ? cfg.keyboardTargets : nil,
            hasCustomKeyboardTargets: cfg.hasCustomKeyboardTargets
        )
    }

    /// Backwards-compatible alias for target push.
    func pushConfigStateToHost() async {
        await pushTargetSelectionToHost()
    }

    /// Pulls latest Back-Tap advice, active target, and curated keyboard target whitelist from Pollux Host.
    @discardableResult
    func pullLatestStateFromHost() async -> Bool {
        var cfg = store.loadConfig()
        guard cfg.hasValidHost else { return false }
        let pulled = await hostClient.pullCopilotState(config: cfg)
        guard pulled.ok else { return false }

        var cfgChanged = false
        if !pulled.recentTargets.isEmpty {
            let before = cfg.recentTargets
            cfg.mergeKnownTargets(pulled.recentTargets)
            if cfg.recentTargets != before { cfgChanged = true }
        }
        if pulled.hasCustomKeyboardTargets, let remoteKb = pulled.keyboardTargets {
            if !cfg.hasCustomKeyboardTargets || cfg.keyboardTargets != remoteKb {
                cfg.keyboardTargets = remoteKb
                cfg.hasCustomKeyboardTargets = true
                cfgChanged = true
            }
        }
        if let rt = pulled.currentTarget, rt != cfg.trimmedCurrentTarget {
            cfg.currentTarget = rt
            if !rt.isEmpty { cfg.registerTarget(rt) }
            cfgChanged = true
        }
        if cfgChanged {
            store.saveConfig(cfg)
        }

        if let snap = pulled.snapshot {
            let localSnap = store.loadSnapshot()
            let finishedTransition = localSnap.loading && !snap.loading
            let adviceChanged = (snap.advice?.timestampMs ?? 0) != (localSnap.advice?.timestampMs ?? 0)
            if finishedTransition || adviceChanged || snap.updatedAtMs >= localSnap.updatedAtMs || (localSnap.advice == nil && snap.advice != nil) {
                store.saveSnapshot(snap)
            }
        }
        return true
    }

    /// Resets Host's 6-turn short-term memory for the active target (preserves long-term TargetProfileStore).
    func resetSessionOnHost() async -> (Bool, String) {
        let cfg = store.loadConfig()
        let target = cfg.trimmedCurrentTarget
        let (ok, msg) = await hostClient.resetSession(config: cfg, target: target)
        if ok {
            let snap = CopilotSharedSnapshot(
                loading: false,
                statusText: msg,
                errorText: "",
                advice: nil,
                updatedAtMs: Int64(Date().timeIntervalSince1970 * 1000)
            )
            store.saveSnapshot(snap)
            await hostClient.pushCopilotState(config: cfg, snapshot: snap, currentTarget: nil, recentTargets: nil)
        }
        return (ok, msg)
    }

    /// Pulls known target names from Host's `TargetProfileStore` and merges them into local target catalog.
    func syncTargetsFromHost() async -> (Bool, [String], String) {
        var cfg = store.loadConfig()
        let (ok, names, err) = await hostClient.listTargetProfiles(config: cfg)
        if ok && !names.isEmpty {
            cfg.mergeKnownTargets(names)
            store.saveConfig(cfg)
            await pushSupportDataToHost()
        }
        return (ok, names, err)
    }

    private func buildCompactContextSummary(ocrText: String, clipboardText: String, draftText: String) -> String {
        var parts: [String] = []
        if !ocrText.isEmpty {
            parts.append(String(ocrText.prefix(700)))
        } else if !clipboardText.isEmpty {
            parts.append(String(clipboardText.prefix(700)))
        }
        if !draftText.isEmpty {
            parts.append("用户原草稿：\(String(draftText.prefix(200)))")
        }
        return parts.joined(separator: "\n")
    }

    private func buildMessages(
        config: CopilotConfig,
        targetName: String,
        targetProfile: [String: Any]?,
        ocrText: String,
        clipboardText: String,
        draftText: String,
        userHint: String,
        visionDataUrl: String?,
        includeImage: Bool
    ) -> [[String: Any]] {
        let persona = config.copilotPersona.trimmingCharacters(in: .whitespacesAndNewlines)
        let personaLine = persona.isEmpty ? "" : "\n用户额外风格要求：\(persona)"
        let targetLine = targetName.isEmpty
            ? ""
            : "\n当前应对目标：「\(targetName)」。如输入中包含 target_profile（历史档案/偏好/人设策略/未完事项），请严格贴合该目标的关系定位与历史记忆给出建议。"

        let systemPrompt = """
        你是用户的 iPhone 实时「模型参谋」。你的职责是只出主意、写草稿，一切点击和发送都由用户本人操作。
        请结合当前屏幕截图、离线 OCR 文本、剪贴板内容、输入框已有草稿、目标历史档案和用户补充意图，输出严格 JSON（不要 markdown 代码块）：
        {
          "analysis": "一句话点破当前聊天/页面核心情况（<=45字）",
          "next_step": "若当前页面需要用户执行某个操作或注意风险，给一句清晰指引；纯聊天回复场景可留空字符串",
          "suggestions": [
            {"label": "自然稳妥", "text": "可直接发出的回复文案"},
            {"label": "简短利落", "text": "更简洁直接的回复文案"},
            {"label": "高情商/缓和", "text": "更圆融或幽默的回复文案"}
          ]
        }
        规则：
        1. suggestions 提供 2 到 3 条差异明显的回复草稿，像真人在手机上打字一样自然，不要出现“好的，我来帮你”等 AI 腔。
        2. 如果用户输入框已有 current_input_draft，优先结合该草稿进行润色或补全。
        3. 如果当前不是聊天场景（如表单、设置、弹窗或购物页面），重点放在 next_step 操作建议上。
        4. 绝不编造屏幕或历史档案中未出现的具体金额、验证码或隐私承诺。\(targetLine)\(personaLine)
        """

        var stateObj: [String: Any] = ["platform": "ios"]
        if !targetName.isEmpty { stateObj["current_target"] = targetName }
        if let prof = targetProfile, !prof.isEmpty { stateObj["target_profile"] = prof }
        if !userHint.isEmpty { stateObj["user_intent"] = userHint }
        if !draftText.isEmpty { stateObj["current_input_draft"] = String(draftText.prefix(800)) }
        if !clipboardText.isEmpty { stateObj["clipboard_text"] = String(clipboardText.prefix(1500)) }
        if !ocrText.isEmpty { stateObj["ocr_text"] = String(ocrText.prefix(2400)) }

        let stateJsonData = (try? JSONSerialization.data(withJSONObject: stateObj, options: [])) ?? Data()
        let stateJsonText = String(data: stateJsonData, encoding: .utf8) ?? "{}"

        let userMessage: [String: Any]
        if includeImage, let imgUrl = visionDataUrl, !imgUrl.isEmpty {
            userMessage = [
                "role": "user",
                "content": [
                    ["type": "text", "text": stateJsonText],
                    ["type": "image_url", "image_url": ["url": imgUrl]],
                ],
            ]
        } else {
            userMessage = [
                "role": "user",
                "content": stateJsonText,
            ]
        }

        return [
            ["role": "system", "content": systemPrompt],
            userMessage,
        ]
    }
}
