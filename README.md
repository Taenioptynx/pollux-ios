# Pollux iOS（参谋键盘 + 敲背面一键看屏）

基于 **「模型参谋、我来操作」** 设计的纯原生 iOS 工程（Swift + SwiftUI + UIKit Keyboard Extension + Apple `AppIntents` + Vision 离线中英 OCR），与 `Pollux/Android` 完全平行独立，共用同一套 Pollux Host TCP 协议与 OpenAI 兼容直连 API 兜底。

## 核心能力

- **轻点背面 / 操作按钮一键看屏**：通过 iOS 原生 `AppIntents` 暴露「Pollux 看屏参谋」动作，配合 Apple 快捷指令「截屏」实现不存相册的后台看屏分析（Apple Vision 离线中英 OCR + 压缩多模态截图）。
- **零剪贴板直填参谋键盘（`PolluxKeyboard`）**：在微信、小红书、短信等任何 App 中点地球仪切到 Pollux 键盘，实时同步 2–3 条回复草稿与操作建议，点击即可直接填入输入框，**绝不自动发送**。
- **双链路推理**：优先连接局域网 / Tailscale 中的电脑端 **Pollux Host（8766 端口）**；Host 离线或未配置时自动回退 **手机直连 OpenAI 兼容 API**（支持 OpenAI / Gemini / DeepSeek / OpenRouter 等）。
- **免 Mac 云编译 & 自签友好**：内置 XcodeGen `project.yml`、GitHub Actions 云端打包工作流与运行时 `embedded.mobileprovision` 动态 App Group 识别（兼容免费 Apple ID + Sideloadly / AltStore / SideStore）。

---

## 无 Mac（Windows 电脑）完整装机步骤

### 第 1 步：用 GitHub Actions 免费云端编译 `.ipa`
1. 在 GitHub 新建一个仓库（公开仓库无限免费，私有仓库也有每月免费额度）。
2. 将本目录 `Pollux/iOS/` 内的全部文件（务必包含隐藏目录 `.github/workflows/build-ios-ipa.yml`）上传/推送到仓库的 `main` 分支。
3. 打开 GitHub 仓库页面 → 点击顶部 **Actions** → 选择 **Build Pollux iOS Unsigned IPA** → 点击 **Run workflow**（或推送后自动触发）。
4. 等待约 2–3 分钟编译完成，在最下方 **Artifacts** 区域下载 `Pollux-iOS-unsigned-ipa.zip`，解压得到 `Pollux-iOS-unsigned.ipa`。

### 第 2 步：在 Windows 上用免费 Apple ID 装进 iPhone
1. 在 Windows 微软商店安装苹果官方 **Apple Devices**（或 iTunes），用数据线连接 iPhone 并在手机上点「信任此电脑」。
2. 安装 **Sideloadly**（或 AltStore / SideStore），将 `Pollux-iOS-unsigned.ipa` 拖入软件，填写你的普通 Apple ID 点击 **Start** 安装。
3. 首次打开前，在 iPhone 上依次进入：
   - **设置 → 通用 → VPN 与设备管理** → 信任你的 Apple ID 证书。
   - **设置 → 隐私与安全性 → 开发者模式** → 开启并按提示重启一次。
   > 注：免费 Apple ID 每 7 天需续签一次（插线点一下 Sideloadly，或用 SideStore 无线续签）；如后续购买 Apple 开发者账号（\$99/年），可一年免重签或走 TestFlight。

### 第 3 步：在 iPhone 上完成 2 分钟启用
1. **配置模型链路**：打开 **Pollux 参谋** App，填写电脑端 **Pollux Host IP**，和/或开启 **手机直连 API 兜底** 并点「保存配置」。
2. **开启参谋键盘**：进入 iPhone **设置 → 通用 → 键盘 → 键盘 → 添加新键盘 → Pollux** → 点进 **Pollux** 开启 **「允许完全访问」**。
3. **配置「敲背面一键看屏」**：
   - 打开苹果自带 **快捷指令** App → 右上角 **+** 新建指令，命名如「Pollux看屏」：
     - 第 1 步：搜索并添加 **「截屏」**（不会保存到相册）。
     - 第 2 步：搜索并添加 **「Pollux 看屏参谋」**，把「屏幕截图」参数点选为上一步的「截屏」。
   - 进入 iPhone **设置 → 辅助功能 → 触控 → 轻点背面** → 选择「轻点两下」或「轻点三下」→ 勾选刚才建好的 **「Pollux看屏」**。
   - *(iPhone 15 Pro / 16 及以上机型推荐直接绑到 **设置 → 操作按钮 → 快捷指令**，手感更佳零误触！)*

---

## 日常使用方式
- 在微信等任意聊天界面 **敲两下手机背面**（或按操作按钮）→ 1–3 秒后收到完成提示 → 点左下角地球仪切到 **Pollux 参谋键盘** → 点选建议直接上屏，自己核对后按发送。
- 也可以复制对方最后一句或在输入框打半句草稿，直接在 Pollux 键盘点 **「帮我回」** 或语气标签（自然稳妥 / 简短直接 / 高情商 / 礼貌婉拒 / 润色草稿 / 操作指导）秒出建议。
