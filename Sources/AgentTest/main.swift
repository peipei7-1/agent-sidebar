// Agent 侧边栏（原生 macOS 版）
// 左侧悬浮面板管理本地 AI 程序：点哪个切换到哪个，其他隐藏但后台继续运行。
// AppKit 单文件实现，macOS 13+。

import AppKit
import ApplicationServices
import Foundation

// MARK: - 成员定义

struct AIApp {
    let label: String
    let bundleID: String?      // Muse 为 nil，按名称匹配
    let nameAliases: [String]
    let color: NSColor
}

func defaultApps() -> [AIApp] {
    return [
        AIApp(label: "豆包", bundleID: "com.bot.pc.doubao", nameAliases: ["豆包", "Doubao"],
              color: NSColor(calibratedRed: 0.30, green: 0.55, blue: 1.00, alpha: 1)),
        AIApp(label: "TRAE CN", bundleID: "cn.trae.app", nameAliases: ["TRAE CN", "Trae CN"],
              color: NSColor(calibratedRed: 0.10, green: 0.85, blue: 0.55, alpha: 1)),
        AIApp(label: "WorkBuddy", bundleID: "com.tencent.workbuddy.mac", nameAliases: ["WorkBuddy"],
              color: NSColor(calibratedRed: 0.45, green: 0.35, blue: 1.00, alpha: 1)),
        AIApp(label: "ChatGPT", bundleID: "com.openai.codex", nameAliases: ["ChatGPT"],
              color: NSColor(calibratedRed: 0.10, green: 0.65, blue: 0.55, alpha: 1)),
        AIApp(label: "Muse", bundleID: nil, nameAliases: ["Muse"],
              color: NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.25, alpha: 1)),
        AIApp(label: "Minis", bundleID: "com.openminis.app", nameAliases: ["Minis"],
              color: NSColor(calibratedRed: 0.85, green: 0.45, blue: 0.85, alpha: 1)),
    ]
}

struct VisibleApp {
    let entry: AIApp
    let app: NSRunningApplication
}

// MARK: - AX 辅助函数

func axWindows(of app: NSRunningApplication) -> [AXUIElement] {
    let axApp = AXUIElementCreateApplication(app.processIdentifier)
    var value: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value)
    guard err == .success, let raw = value else { return [] }
    if let windows = raw as? [AXUIElement] {
        return windows
    }
    return []
}

func axBool(_ element: AXUIElement, _ attribute: String) -> Bool {
    var value: CFTypeRef?
    let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
    guard err == .success, let raw = value else { return false }
    if let number = raw as? NSNumber {
        return number.boolValue
    }
    return false
}

func axSetBool(_ element: AXUIElement, _ attribute: String, _ flag: Bool) {
    let cfValue: CFBoolean = flag ? kCFBooleanTrue : kCFBooleanFalse
    _ = AXUIElementSetAttributeValue(element, attribute as CFString, cfValue)
}

func axFrame(of window: AXUIElement) -> CGRect? {
    var posValue: CFTypeRef?
    var sizeValue: CFTypeRef?
    let posErr = AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &posValue)
    let sizeErr = AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &sizeValue)
    guard posErr == .success, sizeErr == .success,
          let posRaw = posValue, let sizeRaw = sizeValue,
          CFGetTypeID(posRaw) == AXValueGetTypeID(),
          CFGetTypeID(sizeRaw) == AXValueGetTypeID() else {
        return nil
    }
    var point = CGPoint.zero
    var size = CGSize.zero
    let posOK = AXValueGetValue(posRaw as! AXValue, .cgPoint, &point)
    let sizeOK = AXValueGetValue(sizeRaw as! AXValue, .cgSize, &size)
    guard posOK, sizeOK else { return nil }
    return CGRect(origin: point, size: size)
}

func axSetFrame(_ window: AXUIElement, _ frame: CGRect) {
    var point = frame.origin
    var size = frame.size
    if let posValue = AXValueCreate(.cgPoint, &point) {
        _ = AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, posValue)
    }
    if let sizeValue = AXValueCreate(.cgSize, &size) {
        _ = AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, sizeValue)
    }
}

// MARK: - 面板窗口

final class SidebarPanel: NSPanel {
    override var canBecomeKey: Bool { return false }
    override var canBecomeMain: Bool { return false }
}

// MARK: - 侧边栏视图（自绘 + 鼠标处理）

final class SidebarView: NSView {
    weak var controller: AgentController?

    // 拖动状态
    private var mouseDownPoint: NSPoint?
    private var mouseDownZone: String = ""   // header / card / handle / resize / none
    private var mouseDownLabel: String?
    private var resizeStartWidth: CGFloat = 0
    private var dragStartRow: Int = -1
    private var dragCurrentRow: Int = -1
    private var dragOffsetTop: CGFloat = 0   // 拖动卡片的纵向偏移（向下为正）
    private var didDrag: Bool = false

    override var isFlipped: Bool { return false }

    // 以“距顶部距离”换算矩形，方便按从上到下的布局写坐标
    private func rectFromTop(x: CGFloat, top: CGFloat, w: CGFloat, h: CGFloat) -> NSRect {
        return NSRect(x: x, y: bounds.height - top - h, width: w, height: h)
    }

    private func drawCentered(_ text: String, in rect: NSRect, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    private func drawLeft(_ text: String, in rect: NSRect, font: NSFont, color: NSColor) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .left
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: paragraph,
        ]
        (text as NSString).draw(in: rect, withAttributes: attrs)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let c = controller else { return }
        let width = bounds.width

        // 背景：圆角半透明深色 + 细亮边
        let bgRect = NSRect(x: 0.5, y: 0.5, width: width - 1, height: bounds.height - 1)
        let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: 20, yRadius: 20)
        NSColor(calibratedRed: 0.10, green: 0.11, blue: 0.14, alpha: 0.92).setFill()
        bgPath.fill()
        NSColor(calibratedWhite: 1, alpha: 0.18).setStroke()
        bgPath.lineWidth = 1
        bgPath.stroke()

        // 顶部：头像占位圆圈 + Agent
        let avatarRect = rectFromTop(x: 8, top: 16, w: 28, h: 28)
        let avatarPath = NSBezierPath(ovalIn: avatarRect)
        NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.25, alpha: 1).setFill()
        avatarPath.fill()
        drawCentered("A", in: rectFromTop(x: 8, top: 21, w: 28, h: 20),
                     font: NSFont.boldSystemFont(ofSize: 15),
                     color: NSColor.white)
        drawLeft("Agent", in: rectFromTop(x: 40, top: 23, w: max(10, width - 42), h: 22),
                 font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                 color: NSColor.white)

        // AI 卡片
        let visible = c.visibleApps
        for (row, item) in visible.enumerated() {
            let isDragging = (mouseDownZone == "handle" && item.entry.label == mouseDownLabel && didDrag)
            var cardTop = 70 + CGFloat(row) * 84
            if isDragging {
                cardTop += dragOffsetTop
            }
            let isSelected = (c.selectedLabel == item.entry.label && !c.selectionCleared)

            let cardRect = rectFromTop(x: 6, top: cardTop, w: width - 12, h: 76)
            let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: 14, yRadius: 14)
            if isDragging {
                NSColor(calibratedRed: 0.95, green: 0.55, blue: 0.15, alpha: 1).setFill()
            } else if isSelected {
                NSColor(calibratedRed: 0.16, green: 0.38, blue: 0.95, alpha: 1).setFill()
            } else {
                NSColor(calibratedWhite: 1, alpha: 0.055).setFill()
            }
            cardPath.fill()
            if isSelected {
                NSColor(calibratedRed: 0.45, green: 0.65, blue: 1.00, alpha: 0.9).setStroke()
            } else {
                NSColor(calibratedWhite: 1, alpha: 0.09).setStroke()
            }
            cardPath.lineWidth = 1
            cardPath.stroke()

            // 图标（上）
            let iconRect = rectFromTop(x: width / 2 - 14, top: cardTop + 6, w: 28, h: 28)
            if let icon = item.app.icon {
                icon.draw(in: iconRect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                let fallback = NSBezierPath(roundedRect: iconRect, xRadius: 7, yRadius: 7)
                item.entry.color.setFill()
                fallback.fill()
                let first = String(item.entry.label.prefix(1))
                drawCentered(first, in: rectFromTop(x: width / 2 - 14, top: cardTop + 11, w: 28, h: 20),
                             font: NSFont.boldSystemFont(ofSize: 14),
                             color: NSColor.white)
            }

            // 运行中绿点（图标右下角）
            let dotRect = rectFromTop(x: width / 2 + 6, top: cardTop + 26, w: 11, h: 11)
            let dotPath = NSBezierPath(ovalIn: dotRect)
            NSColor(calibratedRed: 0.20, green: 0.85, blue: 0.45, alpha: 1).setFill()
            dotPath.fill()
            NSColor(calibratedRed: 0.07, green: 0.08, blue: 0.11, alpha: 1).setStroke()
            dotPath.lineWidth = 2
            dotPath.stroke()

            // 名字（底部居中）
            drawCentered(item.entry.label,
                         in: rectFromTop(x: 4, top: cardTop + 38, w: width - 8, h: 18),
                         font: NSFont.systemFont(ofSize: 11),
                         color: NSColor.white)

            // 运行中
            drawCentered("运行中",
                         in: rectFromTop(x: 6, top: cardTop + 58, w: width - 12, h: 14),
                         font: NSFont.systemFont(ofSize: 10),
                         color: NSColor(calibratedWhite: 1, alpha: isSelected ? 0.85 : 0.45))

            // ≡ 拖动手柄（右侧）
            drawCentered("≡",
                         in: rectFromTop(x: width - 24, top: cardTop + 24, w: 18, h: 22),
                         font: NSFont.systemFont(ofSize: 16),
                         color: NSColor(calibratedWhite: 1, alpha: 0.45))
        }
    }

    // 右边框 ↔ 指针
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas {
            removeTrackingArea(area)
        }
        let edgeRect = NSRect(x: bounds.width - 8, y: 0, width: 8, height: bounds.height)
        let area = NSTrackingArea(rect: edgeRect,
                                  options: [.mouseEnteredAndExited, .cursorUpdate, .activeAlways],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
    }

    override func cursorUpdate(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseEntered(with event: NSEvent) {
        NSCursor.resizeLeftRight.set()
    }

    override func mouseExited(with event: NSEvent) {
        NSCursor.arrow.set()
    }

    // 把视图坐标换成“距顶部距离”
    private func topDistance(of point: NSPoint) -> CGFloat {
        return bounds.height - point.y
    }

    override func mouseDown(with event: NSEvent) {
        guard let c = controller else { return }
        let point = convert(event.locationInWindow, from: nil)
        mouseDownPoint = point
        didDrag = false
        dragOffsetTop = 0
        mouseDownLabel = nil
        dragStartRow = -1
        dragCurrentRow = -1

        // 右边框拖动调宽优先
        if point.x >= bounds.width - 8 {
            mouseDownZone = "resize"
            resizeStartWidth = c.sidebarWidth
            NSCursor.resizeLeftRight.set()
            return
        }

        let top = topDistance(of: point)
        if top < 66 {
            mouseDownZone = "header"
            return
        }

        let row = Int((top - 70) / 84)
        let visible = c.visibleApps
        guard row >= 0, row < visible.count else {
            mouseDownZone = "none"
            return
        }
        let label = visible[row].entry.label
        mouseDownLabel = label
        dragStartRow = row
        dragCurrentRow = row
        if point.x >= bounds.width - 28 {
            mouseDownZone = "handle"
        } else {
            mouseDownZone = "card"
            // 按下先把蓝色高亮切过去，再切窗口
            c.selectedLabel = label
            c.selectionCleared = false
            needsDisplay = true
            displayIfNeeded()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let c = controller, let start = mouseDownPoint else { return }
        let point = convert(event.locationInWindow, from: nil)
        let dx = point.x - start.x
        let dyTop = start.y - point.y   // 向下拖为正

        if mouseDownZone == "resize" {
            didDrag = true
            let newWidth = min(220, max(72, resizeStartWidth + dx))
            c.setSidebarWidth(newWidth, save: false)
            NSCursor.resizeLeftRight.set()
            return
        }

        if mouseDownZone == "handle", let label = mouseDownLabel {
            if abs(dyTop) > 3 {
                didDrag = true
            }
            dragOffsetTop = dyTop
            // 实时换位
            let visible = c.visibleApps
            if dragCurrentRow >= 0, visible.count > 1 {
                let baseTop = 70 + CGFloat(dragStartRow) * 84
                var targetRow = Int(((baseTop + dyTop - 70) / 84).rounded())
                targetRow = min(visible.count - 1, max(0, targetRow))
                if targetRow != dragCurrentRow {
                    c.moveVisibleApp(label: label, toVisibleRow: targetRow)
                    dragCurrentRow = targetRow
                    dragStartRow = targetRow
                    mouseDownPoint = point
                    dragOffsetTop = 0
                }
            }
            needsDisplay = true
            return
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let c = controller else { return }
        let zone = mouseDownZone
        let label = mouseDownLabel
        let wasDrag = didDrag
        mouseDownZone = ""
        mouseDownLabel = nil
        mouseDownPoint = nil
        dragOffsetTop = 0
        didDrag = false
        needsDisplay = true

        switch zone {
        case "resize":
            c.setSidebarWidth(c.sidebarWidth, save: true)
            NSCursor.arrow.set()
        case "header":
            if !wasDrag {
                c.headerClicked()
            }
        case "card":
            if !wasDrag, let label = label {
                c.switchTo(label: label)
            }
        case "handle":
            c.saveOrder()
        default:
            break
        }
    }
}

// MARK: - 主控制器

final class AgentController: NSObject {
    var apps: [AIApp] = []
    var visibleApps: [VisibleApp] = []
    var selectedLabel: String?
    var selectionCleared: Bool = false
    var sidebarWidth: CGFloat = 88

    private var panel: SidebarPanel?
    private var sidebarView: SidebarView?
    private var statusItem: NSStatusItem?

    private var keepSidebar: Bool = false
    private var autoHidden: Bool = false
    private var hideDeadline: Date?
    private var slideProgress: CGFloat = 0    // 0 隐藏，1 显示
    private var slideTarget: CGFloat = 0
    private var slideTimer: Timer?
    private var pollTimer: Timer?

    private var lastMinimizedLabel: String?
    private var suppressMinimizeUntil: Date = Date.distantPast
    private var suppressActivateUntil: Date = Date.distantPast
    private var suppressCaptureUntil: Date = Date.distantPast
    private var lastSwitchAt: Date = Date.distantPast
    private var lastSwitchLabel: String?
    private var switchGeneration: Int = 0
    private var hasVisibleMap: [String: Bool] = [:]
    private var lastSignature: String = ""
    private var unifiedFrame: CGRect?
    private var globalMonitors: [Any] = []

    private let defaults = UserDefaults.standard

    func start() {
        loadState()
        requestAccessibility()
        setupPanel()
        setupStatusItem()
        setupObservers()
        refreshVisible()
        // 初始状态：最前是 AI 就显示，否则 2 秒后隐藏
        if let front = NSWorkspace.shared.frontmostApplication,
           let entry = entry(for: front) {
            selectedLabel = entry.label
            keepSidebar = true
            slideProgress = 1
            slideTarget = 1
        } else {
            keepSidebar = false
            hideDeadline = Date().addingTimeInterval(2)
            slideProgress = 1
            slideTarget = 1
        }
        updatePanelFrame()
        panel?.orderFrontRegardless()
        sidebarView?.needsDisplay = true

        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.poll()
        }
    }

    // MARK: 状态存取

    private func loadState() {
        var list = defaultApps()
        if let saved = defaults.stringArray(forKey: "agentAppOrder"), !saved.isEmpty {
            var ordered: [AIApp] = []
            var remaining = list
            for label in saved {
                if let idx = remaining.firstIndex(where: { $0.label == label }) {
                    ordered.append(remaining.remove(at: idx))
                }
            }
            ordered.append(contentsOf: remaining)
            list = ordered
        }
        apps = list

        if defaults.object(forKey: "agentSidebarWidth") != nil {
            let w = defaults.double(forKey: "agentSidebarWidth")
            sidebarWidth = min(220, max(72, CGFloat(w)))
        } else {
            sidebarWidth = 88
        }

        if let arr = defaults.array(forKey: "agentUnifiedFrame") as? [Double], arr.count == 4 {
            unifiedFrame = CGRect(x: arr[0], y: arr[1], width: arr[2], height: arr[3])
        }
    }

    func saveOrder() {
        defaults.set(apps.map { $0.label }, forKey: "agentAppOrder")
    }

    func setSidebarWidth(_ width: CGFloat, save: Bool) {
        sidebarWidth = min(220, max(72, width))
        if save {
            defaults.set(Double(sidebarWidth), forKey: "agentSidebarWidth")
        }
        updatePanelFrame()
        sidebarView?.needsDisplay = true
    }

    private func saveUnifiedFrame(_ frame: CGRect) {
        unifiedFrame = frame
        defaults.set([Double(frame.origin.x), Double(frame.origin.y),
                      Double(frame.size.width), Double(frame.size.height)],
                     forKey: "agentUnifiedFrame")
    }

    private func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    // MARK: 面板与菜单栏

    private func panelHeight() -> CGFloat {
        return 70 + CGFloat(max(visibleApps.count, 0)) * 84 + 8
    }

    private func shownFrame() -> NSRect {
        let screen = NSScreen.main ?? NSScreen.screens.first
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let h = panelHeight()
        let y = visible.midY - h / 2
        return NSRect(x: visible.minX + 8, y: y, width: sidebarWidth, height: h)
    }

    private func updatePanelFrame() {
        guard let panel = panel else { return }
        let shown = shownFrame()
        // easeOutCubic
        let t = slideProgress
        let eased = 1 - pow(1 - t, 3)
        let hiddenX = shown.minX - (sidebarWidth + 24)
        let x = hiddenX + (shown.minX - hiddenX) * eased
        panel.setFrame(NSRect(x: x, y: shown.minY, width: shown.width, height: shown.height),
                       display: true)
    }

    private func setupPanel() {
        let frame = shownFrame()
        let p = SidebarPanel(contentRect: frame,
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered,
                             defer: false)
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.becomesKeyOnlyIfNeeded = true
        p.hidesOnDeactivate = false

        let view = SidebarView(frame: NSRect(origin: .zero, size: frame.size))
        view.controller = self
        view.autoresizingMask = [.width, .height]
        p.contentView = view
        panel = p
        sidebarView = view
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            if let image = NSImage(systemSymbolName: "sidebar.left", accessibilityDescription: "Agent") {
                button.image = image
            } else {
                button.title = "A"
            }
        }
        let menu = NSMenu()
        let toggle = NSMenuItem(title: "显示/隐藏侧边栏", action: #selector(toggleSidebar), keyEquivalent: "")
        toggle.target = self
        menu.addItem(toggle)
        menu.addItem(NSMenuItem.separator())
        let quit = NSMenuItem(title: "退出 Agent", action: #selector(quitApp), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)
        item.menu = menu
        statusItem = item
    }

    @objc private func toggleSidebar() {
        if autoHidden || slideTarget == 0 {
            keepSidebar = true
            autoHidden = false
            hideDeadline = nil
            animateSlide(to: 1)
        } else {
            keepSidebar = false
            autoHidden = true
            hideDeadline = nil
            animateSlide(to: 0)
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }

    private func animateSlide(to target: CGFloat) {
        if slideTarget == target, slideTimer != nil {
            return
        }
        slideTarget = target
        if target == 1 {
            panel?.orderFrontRegardless()
        }
        slideTimer?.invalidate()
        let step: CGFloat = (1.0 / 60.0) / 0.24
        slideTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] timer in
            guard let self = self else {
                timer.invalidate()
                return
            }
            if self.slideProgress < self.slideTarget {
                self.slideProgress = min(self.slideTarget, self.slideProgress + step)
            } else if self.slideProgress > self.slideTarget {
                self.slideProgress = max(self.slideTarget, self.slideProgress - step)
            }
            self.updatePanelFrame()
            if self.slideProgress == self.slideTarget {
                timer.invalidate()
                self.slideTimer = nil
                if self.slideTarget == 0 {
                    self.panel?.orderOut(nil)
                }
            }
        }
    }

    // MARK: 监听

    private func setupObservers() {
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                           object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  let entry = self.entry(for: app) else {
                return
            }
            // 主动打开/切到任意 AI：侧边栏出现并留着
            if Date() < self.suppressActivateUntil {
                return
            }
            let isOurSwitch = (self.lastSwitchLabel == entry.label
                               && Date().timeIntervalSince(self.lastSwitchAt) < 1.5)
            self.selectedLabel = entry.label
            self.selectionCleared = false
            self.keepSidebar = true
            self.autoHidden = false
            self.hideDeadline = nil
            self.animateSlide(to: 1)
            self.sidebarView?.needsDisplay = true
            if !isOurSwitch {
                // 直接打开某个 AI 时，其他 AI 自动收起
                self.suppressMinimizeUntil = Date().addingTimeInterval(2.5)
                self.hideOthers(except: entry.label, rapid: false)
            }
        }
        center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification,
                           object: nil, queue: .main) { [weak self] _ in
            self?.refreshVisible()
            self?.sidebarView?.needsDisplay = true
        }
        center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                           object: nil, queue: .main) { [weak self] _ in
            self?.refreshVisible()
            self?.sidebarView?.needsDisplay = true
        }

        // 点击桌面立即隐藏（仅在 AI 已最小化、等待倒计时时）
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] _ in
            guard let self = self else { return }
            if !self.keepSidebar, !self.autoHidden, self.slideTarget == 1 {
                let mouse = NSEvent.mouseLocation
                if mouse.x > self.shownFrame().maxX + 4 {
                    self.autoHidden = true
                    self.hideDeadline = nil
                    self.animateSlide(to: 0)
                }
            }
        }) {
            globalMonitors.append(monitor)
        }

        // 快捷键 ⌘⌥1..6 切换，⌘⌥0 显示/隐藏
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown], handler: { [weak self] event in
            guard let self = self else { return }
            let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
            guard flags == [.command, .option],
                  let chars = event.charactersIgnoringModifiers,
                  let digit = Int(chars) else {
                return
            }
            if digit == 0 {
                self.toggleSidebar()
            } else if digit >= 1, digit <= self.visibleApps.count {
                self.switchTo(label: self.visibleApps[digit - 1].entry.label)
            }
        }) {
            globalMonitors.append(monitor)
        }
    }

    // MARK: 成员匹配

    func entry(for app: NSRunningApplication) -> AIApp? {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            return nil
        }
        for entry in apps {
            if let bundleID = entry.bundleID {
                if app.bundleIdentifier == bundleID {
                    return entry
                }
            } else {
                // Muse 按名称匹配
                if let name = app.localizedName, entry.nameAliases.contains(name) {
                    return entry
                }
            }
        }
        // bundle 对不上时再按名称兜底（Muse 除外已在上面处理）
        if let name = app.localizedName {
            for entry in apps where entry.bundleID != nil {
                if entry.nameAliases.contains(name) {
                    return entry
                }
            }
        }
        return nil
    }

    func refreshVisible() {
        let running = NSWorkspace.shared.runningApplications
        var result: [VisibleApp] = []
        for entry in apps {
            for app in running {
                if app.isTerminated { continue }
                var matched = false
                if let bundleID = entry.bundleID {
                    matched = (app.bundleIdentifier == bundleID)
                    if !matched, let name = app.localizedName, entry.nameAliases.contains(name) {
                        matched = true
                    }
                } else if let name = app.localizedName, entry.nameAliases.contains(name) {
                    matched = true
                }
                if matched {
                    result.append(VisibleApp(entry: entry, app: app))
                    break
                }
            }
        }
        visibleApps = result
    }

    func moveVisibleApp(label: String, toVisibleRow row: Int) {
        refreshVisible()
        guard row >= 0, row < visibleApps.count else { return }
        let targetLabel = visibleApps[row].entry.label
        guard targetLabel != label,
              let fromIdx = apps.firstIndex(where: { $0.label == label }),
              let toIdx = apps.firstIndex(where: { $0.label == targetLabel }) else {
            return
        }
        let moved = apps.remove(at: fromIdx)
        apps.insert(moved, at: toIdx)
        refreshVisible()
        saveOrder()
        sidebarView?.needsDisplay = true
    }

    // MARK: 窗口状态

    private func hasVisibleWindow(_ item: VisibleApp) -> Bool {
        if item.app.isHidden {
            return false
        }
        let windows = axWindows(of: item.app)
        if windows.isEmpty {
            // AX 拿不到窗口时退回看 app 是否隐藏
            return !item.app.isHidden
        }
        for window in windows {
            if !axBool(window, kAXMinimizedAttribute as String) {
                return true
            }
        }
        return false
    }

    private func minimizeApp(_ item: VisibleApp) {
        let windows = axWindows(of: item.app)
        if windows.isEmpty {
            item.app.hide()
            return
        }
        for window in windows {
            axSetBool(window, kAXMinimizedAttribute as String, true)
        }
    }

    private func activateApp(_ app: NSRunningApplication) {
        app.unhide()
        if #available(macOS 14.0, *) {
            app.activate()
        } else {
            app.activate(options: [.activateIgnoringOtherApps])
        }
    }

    // MARK: 切换

    func switchTo(label: String) {
        refreshVisible()
        guard let target = visibleApps.first(where: { $0.entry.label == label }) else {
            // 没在运行就尝试启动
            if let entry = apps.first(where: { $0.label == label }),
               let bundleID = entry.bundleID,
               let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
                let config = NSWorkspace.OpenConfiguration()
                NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
            }
            return
        }

        let now = Date()
        let rapid = now.timeIntervalSince(lastSwitchAt) < 1.2
        lastSwitchAt = now
        lastSwitchLabel = label
        switchGeneration += 1

        selectedLabel = label
        selectionCleared = false
        keepSidebar = true
        autoHidden = false
        hideDeadline = nil
        suppressMinimizeUntil = now.addingTimeInterval(2.5)
        animateSlide(to: 1)
        sidebarView?.needsDisplay = true
        sidebarView?.displayIfNeeded()

        // 目标：取消最小化 + 应用统一大小 + 激活
        let windows = axWindows(of: target.app)
        for window in windows {
            axSetBool(window, kAXMinimizedAttribute as String, false)
        }
        if let frame = unifiedFrame, let first = windows.first {
            suppressCaptureUntil = now.addingTimeInterval(1.0)
            axSetFrame(first, frame)
        }
        activateApp(target.app)

        // 其他 AI 收起
        hideOthers(except: label, rapid: rapid)
    }

    private func hideOthers(except label: String, rapid: Bool) {
        let generation = switchGeneration
        for item in visibleApps where item.entry.label != label {
            item.app.hide()
            if !rapid {
                // 延迟在隐藏状态下最小化，下次打开带神奇效果；
                // 快速连点时 generation 变化，旧指令自动作废、直接显示
                let app = item.app
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    guard let self = self, self.switchGeneration == generation else { return }
                    for window in axWindows(of: app) {
                        axSetBool(window, kAXMinimizedAttribute as String, true)
                    }
                }
            }
        }
    }

    // MARK: 顶部头像开关

    func headerClicked() {
        refreshVisible()
        // 找当前有可见窗口的 AI：优先选中的，其次最前的，再其次任意一个
        var candidate: VisibleApp?
        if let selected = selectedLabel,
           let item = visibleApps.first(where: { $0.entry.label == selected }),
           hasVisibleWindow(item) {
            candidate = item
        }
        if candidate == nil,
           let front = NSWorkspace.shared.frontmostApplication,
           let entry = entry(for: front),
           let item = visibleApps.first(where: { $0.entry.label == entry.label }),
           hasVisibleWindow(item) {
            candidate = item
        }
        if candidate == nil {
            candidate = visibleApps.first(where: { hasVisibleWindow($0) })
        }

        if let item = candidate {
            // 最小化当前 AI，蓝色不框任何 AI，2 秒后隐藏
            lastMinimizedLabel = item.entry.label
            selectedLabel = item.entry.label
            selectionCleared = true
            keepSidebar = false
            suppressActivateUntil = Date().addingTimeInterval(4)
            hideDeadline = Date().addingTimeInterval(2)
            sidebarView?.needsDisplay = true
            minimizeApp(item)
        } else {
            // 恢复最后最小化的 AI
            let label = lastMinimizedLabel ?? selectedLabel ?? visibleApps.first?.entry.label
            if let label = label {
                switchTo(label: label)
            }
        }
    }

    // MARK: 轮询

    private func mouseInPanelZone() -> Bool {
        let shown = shownFrame()
        let zone = NSRect(x: 0, y: shown.minY - 10,
                          width: shown.maxX + 4, height: shown.height + 20)
        return zone.contains(NSEvent.mouseLocation)
    }

    private func poll() {
        refreshVisible()

        // 签名变化才重画/改高度
        let signature = visibleApps.map { "\($0.entry.label):\($0.app.processIdentifier)" }.joined(separator: ",")
            + "|\(selectedLabel ?? "-")|\(selectionCleared)|\(Int(sidebarWidth))"
        if signature != lastSignature {
            lastSignature = signature
            updatePanelFrame()
            sidebarView?.needsDisplay = true
        }

        let now = Date()

        // 最小化检测：选中 AI 从有可见窗口变成没有（用户点黄色按钮等）
        for item in visibleApps {
            let visible = hasVisibleWindow(item)
            let wasVisible = hasVisibleMap[item.entry.label] ?? visible
            hasVisibleMap[item.entry.label] = visible
            if wasVisible, !visible, now > suppressMinimizeUntil {
                if item.entry.label == selectedLabel || item.entry.label == lastSwitchLabel {
                    lastMinimizedLabel = item.entry.label
                    selectionCleared = true
                    keepSidebar = false
                    suppressActivateUntil = now.addingTimeInterval(4)
                    if hideDeadline == nil {
                        hideDeadline = now.addingTimeInterval(2)
                    }
                    sidebarView?.needsDisplay = true
                }
            }
        }

        // 自动统一大小：记住最前 AI 窗口的 frame
        if now > suppressCaptureUntil,
           let front = NSWorkspace.shared.frontmostApplication,
           let entry = entry(for: front),
           let item = visibleApps.first(where: { $0.entry.label == entry.label }),
           !item.app.isHidden {
            let windows = axWindows(of: item.app)
            for window in windows where !axBool(window, kAXMinimizedAttribute as String) {
                if let frame = axFrame(of: window),
                   frame.size.width > 300, frame.size.height > 200 {
                    if let current = unifiedFrame {
                        let dx = abs(current.origin.x - frame.origin.x)
                        let dy = abs(current.origin.y - frame.origin.y)
                        let dw = abs(current.size.width - frame.size.width)
                        let dh = abs(current.size.height - frame.size.height)
                        if dx > 2 || dy > 2 || dw > 2 || dh > 2 {
                            saveUnifiedFrame(frame)
                        }
                    } else {
                        saveUnifiedFrame(frame)
                    }
                }
                break
            }
        }

        // 显示/隐藏逻辑
        if keepSidebar || mouseInPanelZone() {
            if slideTarget == 0 {
                autoHidden = false
                animateSlide(to: 1)
            }
            if mouseInPanelZone() {
                hideDeadline = nil
            }
        } else if let deadline = hideDeadline, now >= deadline {
            hideDeadline = nil
            autoHidden = true
            animateSlide(to: 0)
        }
    }
}

// MARK: - 入口

final class AppDelegate: NSObject, NSApplicationDelegate {
    let controller = AgentController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller.start()
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
