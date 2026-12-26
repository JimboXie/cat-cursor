import AppKit

/// 设置面板深浅色动态主题色表
enum SettingsTheme {
    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { app in
            app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static let bgColor = dynamic(
        light: .white,
        dark: NSColor(srgbRed: 0.110, green: 0.110, blue: 0.118, alpha: 1)
    )
    static let cardColor = dynamic(
        light: NSColor(srgbRed: 0.961, green: 0.961, blue: 0.969, alpha: 1),
        dark: NSColor(srgbRed: 0.160, green: 0.160, blue: 0.172, alpha: 1)
    )
    static let cardBorderColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.05),
        dark: NSColor.white.withAlphaComponent(0.08)
    )
    static let stageBgColor = dynamic(
        light: NSColor(srgbRed: 0.933, green: 0.933, blue: 0.922, alpha: 1),
        dark: NSColor(srgbRed: 0.145, green: 0.145, blue: 0.141, alpha: 1)
    )
    static let hairlineColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.10)
    )
    static let shortcutBgColor = dynamic(
        light: .white,
        dark: NSColor.white.withAlphaComponent(0.08)
    )
    static let shortcutBorderColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.16),
        dark: NSColor.white.withAlphaComponent(0.22)
    )
    static let tabSelectedBgColor = dynamic(
        light: NSColor(srgbRed: 0.941, green: 0.945, blue: 0.957, alpha: 1),
        dark: NSColor.white.withAlphaComponent(0.12)
    )
    static let pillNormalBgColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.05),
        dark: NSColor.white.withAlphaComponent(0.09)
    )
    static let coatNormalBorderColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.09),
        dark: NSColor.white.withAlphaComponent(0.12)
    )
    static let themeTrackBgColor = dynamic(
        light: NSColor(srgbRed: 0.910, green: 0.914, blue: 0.925, alpha: 1),
        dark: NSColor(srgbRed: 0.095, green: 0.095, blue: 0.105, alpha: 1)
    )
    static let themeTrackBorderColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.08),
        dark: NSColor.white.withAlphaComponent(0.14)
    )
    static let themeKnobBgColor = dynamic(
        light: .white,
        dark: NSColor(srgbRed: 0.195, green: 0.200, blue: 0.220, alpha: 1)
    )
    static let themeKnobBorderColor = dynamic(
        light: NSColor.black.withAlphaComponent(0.10),
        dark: NSColor.white.withAlphaComponent(0.22)
    )
    static let themeActiveIconColor = dynamic(
        light: NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1),
        dark: NSColor(srgbRed: 0.96, green: 0.96, blue: 0.98, alpha: 1)
    )
}

/// 跟随窗口有效外观实时重绘 `CALayer` 的动态背景视图（彻底消除静态 CGColor 阴阳配色）
final class DynamicSurfaceView: NSView {
    var fillColor: NSColor? { didSet { needsDisplay = true } }
    var borderColor: NSColor? { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 0 { didSet { layer?.cornerRadius = cornerRadius } }
    var borderWidth: CGFloat = 0 { didSet { layer?.borderWidth = borderWidth } }
    var clipsContent: Bool = false { didSet { layer?.masksToBounds = clipsContent } }
    var onAppearanceChange: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        guard let layer else { return }
        layer.cornerRadius = cornerRadius
        layer.borderWidth = borderWidth
        layer.masksToBounds = clipsContent
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = fillColor?.cgColor
            layer.borderColor = borderColor?.cgColor
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
        onAppearanceChange?()
    }
}

/// 三态胶囊主题切换器（跟随系统 / 浅色 / 暗黑）
final class ThemeSegmentedControl: NSView {
    private(set) var selectedTheme: AppTheme
    var onChange: ((AppTheme) -> Void)?

    private let knobLayer = CALayer()
    private var buttons: [NSButton] = []
    private let options: [(theme: AppTheme, symbol: String, tip: String)] = [
        (.system, "display", "跟随系统"),
        (.light,  "sun.max", "浅色模式"),
        (.dark,   "moon",    "暗黑模式"),
    ]

    init(initial: AppTheme) {
        self.selectedTheme = initial
        super.init(frame: NSRect(x: 0, y: 0, width: 108, height: 32))
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false

        knobLayer.cornerRadius = 13
        knobLayer.borderWidth = 1
        knobLayer.actions = ["bounds": NSNull(), "position": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull()]
        layer?.addSublayer(knobLayer)

        for (idx, opt) in options.enumerated() {
            let btn = NSButton(frame: .zero)
            btn.isBordered = false
            btn.bezelStyle = .inline
            btn.title = ""
            btn.tag = idx
            btn.toolTip = opt.tip
            btn.target = self
            btn.action = #selector(onSegmentClicked(_:))
            btn.image = NSImage(systemSymbolName: opt.symbol, accessibilityDescription: opt.tip)?
                .withSymbolConfiguration(.init(pointSize: 13.5, weight: .medium))
            btn.imagePosition = .imageOnly
            btn.translatesAutoresizingMaskIntoConstraints = false
            addSubview(btn)
            buttons.append(btn)
        }

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 108),
            heightAnchor.constraint(equalToConstant: 32),
        ])
        for (idx, btn) in buttons.enumerated() {
            NSLayoutConstraint.activate([
                btn.topAnchor.constraint(equalTo: topAnchor, constant: 2),
                btn.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
                btn.widthAnchor.constraint(equalToConstant: 34),
                btn.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3 + CGFloat(idx) * 34),
            ])
        }
        refreshAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        super.updateLayer()
        refreshAppearance()
    }

    override func layout() {
        super.layout()
        updateKnobFrame()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refreshAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshAppearance()
    }

    func setSelectedTheme(_ theme: AppTheme) {
        selectedTheme = theme
        updateKnobFrame()
        refreshAppearance()
    }

    private func updateKnobFrame() {
        let idx = options.firstIndex(where: { $0.theme == selectedTheme }) ?? 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        knobLayer.frame = CGRect(x: 3 + CGFloat(idx) * 34, y: 3, width: 34, height: 26)
        CATransaction.commit()
    }

    func refreshAppearance() {
        guard let layer else { return }
        layer.cornerRadius = 16
        layer.borderWidth = 1
        updateKnobFrame()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer.backgroundColor = SettingsTheme.themeTrackBgColor.cgColor
            layer.borderColor = SettingsTheme.themeTrackBorderColor.cgColor
            knobLayer.backgroundColor = SettingsTheme.themeKnobBgColor.cgColor
            knobLayer.borderColor = SettingsTheme.themeKnobBorderColor.cgColor
            for (idx, btn) in buttons.enumerated() {
                let active = (options[idx].theme == selectedTheme)
                btn.contentTintColor = active ? SettingsTheme.themeActiveIconColor : .secondaryLabelColor
            }
        }
    }

    @objc private func onSegmentClicked(_ sender: NSButton) {
        guard options.indices.contains(sender.tag) else { return }
        let next = options[sender.tag].theme
        selectedTheme = next
        updateKnobFrame()
        refreshAppearance()
        onChange?(next)
    }
}

/// 支持鼠标拖动与滚轮/触控板微调的滑块
final class ScrollableSlider: NSSlider {
    var scrollStep: Double = 2.0

    override func scrollWheel(with event: NSEvent) {
        guard isEnabled else {
            super.scrollWheel(with: event)
            return
        }
        let raw = event.scrollingDeltaY != 0 ? event.scrollingDeltaY : event.scrollingDeltaX
        guard abs(raw) > 0.01 else { return }
        let delta: Double
        if event.hasPreciseScrollingDeltas {
            delta = Double(raw) * 0.35
        } else {
            delta = raw > 0 ? scrollStep : -scrollStep
        }
        let next = min(maxValue, max(minValue, doubleValue + delta))
        if abs(next - doubleValue) > 0.001 {
            doubleValue = next
            if let action, let target {
                NSApp.sendAction(action, to: target, from: self)
            }
        }
    }
}

/// 可点击的外观选择卡片（黑猫 / 橘猫）
final class CoatChoiceCard: NSView {
    let coat: CoatId
    var onSelect: ((CoatId) -> Void)?
    private let checkView = NSImageView()
    private var isSelected = false

    init(coat: CoatId, subtitle: String) {
        self.coat = coat
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 12

        let swatch = NSView()
        swatch.translatesAutoresizingMaskIntoConstraints = false
        swatch.wantsLayer = true
        swatch.layer?.cornerRadius = 15
        swatch.layer?.borderWidth = 2.0
        if coat == .black {
            swatch.layer?.backgroundColor = NSColor(srgbRed: 0.06, green: 0.06, blue: 0.06, alpha: 1).cgColor
            swatch.layer?.borderColor = NSColor(srgbRed: 0xEA / 255, green: 0xB7 / 255, blue: 0x3C / 255, alpha: 1).cgColor
        } else {
            swatch.layer?.backgroundColor = NSColor(srgbRed: 0xEE / 255, green: 0x8E / 255, blue: 0x35 / 255, alpha: 1).cgColor
            swatch.layer?.borderColor = NSColor(srgbRed: 0xB4 / 255, green: 0x52 / 255, blue: 0x0F / 255, alpha: 1).cgColor
        }

        let titleLabel = NSTextField(labelWithString: coat == .black ? "黑猫" : "橘猫")
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        let subLabel = NSTextField(labelWithString: subtitle)
        subLabel.font = .systemFont(ofSize: 11)
        subLabel.textColor = .secondaryLabelColor

        let textStack = NSStackView(views: [titleLabel, subLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        checkView.translatesAutoresizingMaskIntoConstraints = false
        checkView.image = NSImage(systemSymbolName: "checkmark.circle.fill", accessibilityDescription: nil)
        checkView.contentTintColor = .controlAccentColor

        addSubview(swatch)
        addSubview(textStack)
        addSubview(checkView)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 58),
            swatch.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            swatch.centerYAnchor.constraint(equalTo: centerYAnchor),
            swatch.widthAnchor.constraint(equalToConstant: 30),
            swatch.heightAnchor.constraint(equalToConstant: 30),
            textStack.leadingAnchor.constraint(equalTo: swatch.trailingAnchor, constant: 10),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            checkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            checkView.widthAnchor.constraint(equalToConstant: 18),
            checkView.heightAnchor.constraint(equalToConstant: 18),
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onSelect?(coat)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setSelected(isSelected)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setSelected(isSelected)
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        checkView.isHidden = !selected
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.borderWidth = selected ? 2.0 : 1.0
            if selected {
                layer?.borderColor = NSColor.controlAccentColor.cgColor
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.18 : 0.08).cgColor
            } else {
                layer?.borderColor = SettingsTheme.coatNormalBorderColor.cgColor
                layer?.backgroundColor = SettingsTheme.cardColor.cgColor
            }
        }
    }
}

/// 顶部图标 + 文字 Tab 按钮
final class HeaderTabButton: NSView {
    let tabIndex: Int
    var onClick: ((Int) -> Void)?
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var selected = false

    init(index: Int, title: String, symbol: String) {
        self.tabIndex = index
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 10

        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 18, weight: .regular))
        iconView.translatesAutoresizingMaskIntoConstraints = false

        label.stringValue = title
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconView)
        addSubview(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 78),
            heightAnchor.constraint(equalToConstant: 52),
            iconView.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.topAnchor.constraint(equalTo: iconView.bottomAnchor, constant: 3),
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
        ])
        setSelected(false)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onClick?(tabIndex)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        setSelected(selected)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setSelected(selected)
    }

    func setSelected(_ active: Bool) {
        selected = active
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if active {
                layer?.backgroundColor = SettingsTheme.tabSelectedBgColor.cgColor
                iconView.contentTintColor = .systemBlue
                label.textColor = .systemBlue
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                iconView.contentTintColor = .secondaryLabelColor
                label.textColor = .secondaryLabelColor
            }
        }
    }
}

/// 翻转坐标文档视图（修复 `NSScrollView` 初始滚动锚点居底的问题）
final class FlippedDocumentView: NSView {
    override var isFlipped: Bool { true }
}

/// 卡片式设置界面通用控件工厂
enum SettingsUI {
    static func makePageStack() -> NSStackView {
        let s = NSStackView()
        s.orientation = .vertical
        s.alignment = .leading
        s.spacing = 10
        s.translatesAutoresizingMaskIntoConstraints = false
        return s
    }

    static func wrapPage(_ stack: NSStackView) -> NSView {
        let container = FlippedDocumentView()
        container.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: container.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: container.bottomAnchor, constant: -18),
        ])
        for v in stack.arrangedSubviews where !(v is NSTextField) && stack.alignment != .centerX {
            v.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }
        return container
    }

    static func makeSectionHeader(_ text: String) -> NSView {
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12.5, weight: .semibold)
        l.textColor = .secondaryLabelColor
        return wrapPadding(l, inset: NSEdgeInsets(top: 6, left: 6, bottom: 0, right: 0))
    }

    static func makeCard(rows: [NSView]) -> NSView {
        let card = DynamicSurfaceView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.fillColor = SettingsTheme.cardColor
        card.borderColor = SettingsTheme.cardBorderColor
        card.borderWidth = 0.75
        card.cornerRadius = 12
        card.clipsContent = true

        let inner = NSStackView()
        inner.orientation = .vertical
        inner.spacing = 0
        inner.translatesAutoresizingMaskIntoConstraints = false
        for (i, r) in rows.enumerated() {
            inner.addArrangedSubview(r)
            r.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            if i < rows.count - 1 {
                let lineWrap = NSView()
                lineWrap.translatesAutoresizingMaskIntoConstraints = false
                let line = makeHairline()
                lineWrap.addSubview(line)
                NSLayoutConstraint.activate([
                    lineWrap.heightAnchor.constraint(equalToConstant: 1),
                    line.leadingAnchor.constraint(equalTo: lineWrap.leadingAnchor, constant: 14),
                    line.trailingAnchor.constraint(equalTo: lineWrap.trailingAnchor, constant: -14),
                    line.centerYAnchor.constraint(equalTo: lineWrap.centerYAnchor),
                    line.heightAnchor.constraint(equalToConstant: 0.75),
                ])
                inner.addArrangedSubview(lineWrap)
                lineWrap.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            }
        }
        card.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.topAnchor),
            inner.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            inner.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            inner.bottomAnchor.constraint(equalTo: card.bottomAnchor),
        ])
        return card
    }

    static func makeRow(title: String, subtitle: String?, right: NSView) -> (view: NSView, subtitleLabel: NSTextField?) {
        let row = NSView()
        row.translatesAutoresizingMaskIntoConstraints = false
        let tLbl = NSTextField(labelWithString: title)
        tLbl.font = .systemFont(ofSize: 13.5, weight: .medium)
        tLbl.textColor = .labelColor

        let textStack = NSStackView(views: [tLbl])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        var subLbl: NSTextField?
        if let subtitle, !subtitle.isEmpty {
            let s = NSTextField(wrappingLabelWithString: subtitle)
            s.font = .systemFont(ofSize: 11.2)
            s.textColor = .secondaryLabelColor
            textStack.addArrangedSubview(s)
            subLbl = s
        }

        right.translatesAutoresizingMaskIntoConstraints = false
        right.setContentHuggingPriority(.required, for: .horizontal)
        right.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addSubview(textStack)
        row.addSubview(right)
        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 14),
            textStack.topAnchor.constraint(equalTo: row.topAnchor, constant: 10),
            textStack.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -10),
            textStack.trailingAnchor.constraint(lessThanOrEqualTo: right.leadingAnchor, constant: -12),
            right.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -14),
            right.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: subtitle == nil ? 44 : 52),
        ])
        return (row, subLbl)
    }

    static func makeSwitch(_ on: Bool, target: AnyObject, action: Selector) -> NSSwitch {
        let sw = NSSwitch()
        sw.state = on ? .on : .off
        sw.controlSize = .small
        sw.target = target
        sw.action = action
        return sw
    }

    static func makeShortcutBadge(_ text: String) -> NSView {
        let box = DynamicSurfaceView()
        box.fillColor = SettingsTheme.shortcutBgColor
        box.borderColor = SettingsTheme.shortcutBorderColor
        box.borderWidth = 1
        box.cornerRadius = 7
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedSystemFont(ofSize: 12.5, weight: .medium)
        l.textColor = .labelColor
        l.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(l)
        NSLayoutConstraint.activate([
            l.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 10),
            l.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -10),
            l.topAnchor.constraint(equalTo: box.topAnchor, constant: 4),
            l.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -4),
        ])
        return box
    }

    static func makeHairline() -> NSView {
        let v = DynamicSurfaceView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.fillColor = SettingsTheme.hairlineColor
        return v
    }

    static func makeTick(_ text: String) -> NSTextField {
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        l.textColor = .tertiaryLabelColor
        return l
    }

    static func wrapPadding(_ child: NSView, inset: NSEdgeInsets) -> NSView {
        let w = NSView()
        w.translatesAutoresizingMaskIntoConstraints = false
        child.translatesAutoresizingMaskIntoConstraints = false
        w.addSubview(child)
        NSLayoutConstraint.activate([
            child.topAnchor.constraint(equalTo: w.topAnchor, constant: inset.top),
            child.leadingAnchor.constraint(equalTo: w.leadingAnchor, constant: inset.left),
            child.trailingAnchor.constraint(equalTo: w.trailingAnchor, constant: -inset.right),
            child.bottomAnchor.constraint(equalTo: w.bottomAnchor, constant: -inset.bottom),
        ])
        return w
    }
}
