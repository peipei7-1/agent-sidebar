# Agent 侧边栏（原生 macOS 版）

左侧悬浮的本地 AI 合集侧边栏：点哪个 AI 就切换到哪个，其他 AI 隐藏但继续后台运行。原生 AppKit 实现，不依赖 Hammerspoon。

## 功能

- 成员：豆包、TRAE CN、WorkBuddy、ChatGPT、Muse、Minis，只显示正在运行的。
- 卡片：图标在上、名字在底部居中、下方“运行中”；右侧 ≡ 拖动手柄可拖动排序，顺序自动保存。
- 点击卡片切换 AI：目标窗口恢复显示（带系统神奇效果），其他 AI 先隐藏、再延迟最小化；快速连点时直接显示、不播动画。
- 点击顶部头像/Agent：有可见 AI 窗口时最小化当前 AI；没有时恢复最后最小化的 AI。
- 最小化任意 AI 后 2 秒侧边栏自动滑出隐藏；鼠标移到左边缘/面板位置时显示且不隐藏；主动打开任意 AI 时侧边栏出现。最小化后蓝色高亮不框任何 AI。
- 右边框拖动自定义宽度（72–220，默认 88），鼠标移到边框指针变 ↔，松手保存宽度。
- 自动统一窗口大小：记住你调好的 AI 窗口位置和大小，切换时自动应用到目标窗口。
- 菜单栏图标：显示/隐藏侧边栏、退出。快捷键 `⌘⌥1`–`⌘⌥6` 切换、`⌘⌥0` 显示/隐藏。
- 首次启动会请求「辅助功能」权限（管理其他 App 窗口必需）：系统设置 → 隐私与安全性 → 辅助功能，勾选 Agent。

## 构建

本地（需 Xcode / Swift 工具链）：

```sh
swift build -c release
.build/release/Agent
```

或用 GitHub Actions：推送到仓库后，`Build` 工作流在 `macos-15` 上编译，并把打包好的 `Agent.app.zip` 作为 artifact 上传，下载解压即可用。

未做 Apple 开发者签名：首次打开如被拦截，右键点击 `Agent.app` → 打开。

## 结构

- `Package.swift` — Swift Package（swift-tools 5.9，macOS 13+）
- `Sources/Agent/main.swift` — 全部源码（AppKit 单文件）
- `.github/workflows/build.yml` — GitHub Mac 编译机自动构建并打包 `Agent.app`
