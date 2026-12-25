import AppKit

/// 设置面板深浅色动态主题色表
enum SettingsTheme {
    static let bgColor = NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.122, alpha: 1)
            : NSColor.white
    }
    static let cardColor = NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor.white.withAlphaComponent(0.06)
            : NSColor(srgbRed: 0.962, green: 0.962, blue: 0.968, alpha: 1)
    }
    static let stageBgColor = NSColor(name: nil) { app in
        app.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.155, green: 0.155, blue: 0.148, alpha: 1)
            : NSColor(srgbRed: 0.935, green: 0.935, blue: 0.924, alpha: 1)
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setSelected(isSelected)
    }

    func setSelected(_ selected: Bool) {
        isSelected = selected
        checkView.isHidden = !selected
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        layer?.borderWidth = selected ? 2.0 : 1.0
        if selected {
            layer?.borderColor = NSColor.controlAccentColor.cgColor
            layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.16 : 0.08).cgColor
        } else {
            layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.06) : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)).cgColor
        }
    }
}

/// 顶部图标 + 文字 Tab 按钮（1:1 呼应参考图顶部导航栏）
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setSelected(selected)
    }

    func setSelected(_ active: Bool) {
        selected = active
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if active {
            layer?.backgroundColor = (isDark ? NSColor.white.withAlphaComponent(0.11) : NSColor(srgbRed: 0.945, green: 0.948, blue: 0.956, alpha: 1)).cgColor
            iconView.contentTintColor = .systemBlue
            label.textColor = .systemBlue
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            iconView.contentTintColor = .secondaryLabelColor
            label.textColor = .secondaryLabelColor
        }
    }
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
        let container = NSView()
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
        let card = NSView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.wantsLayer = true
        card.layer?.cornerRadius = 12
        card.layer?.backgroundColor = SettingsTheme.cardColor.cgColor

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
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 7
        box.layer?.borderWidth = 1
        box.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.55).cgColor
        box.layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        let l = NSTextField(labelWithString: text)
        l.font = .monospacedSystemFont(ofSize: 12.5, weight: .medium)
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
        let v = NSView()
        v.translatesAutoresizingMaskIntoConstraints = false
        v.wantsLayer = true
        v.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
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
