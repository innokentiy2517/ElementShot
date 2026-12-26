import SwiftUI
import Carbon
import ServiceManagement

enum Mode: String, CaseIterable {
    case smart = "Элемент"
    case manual = "Область"
    case window = "Окно"
    case screen = "Экран"
}

struct Preferences {
    static let colors: [NSColor] = [.systemCyan, .systemBlue, .systemMint, .systemOrange,
                                     .systemPink, .systemPurple, .white]
    static let defaultPath = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0].path

    static func register() {
        UserDefaults.standard.register(defaults: [
            "key": kVK_ANSI_2, "modifiers": cmdKey | shiftKey, "color": 0, "line": 2.0,
            "dim": 0.32, "sensitivity": 0.7, "ax": true, "visual": true, "clipboard": true,
            "save": false, "path": defaultPath, "diagnostics": false
        ])
    }

    let color: NSColor
    let line: CGFloat
    let dim: CGFloat
    let sensitivity: Double
    let ax: Bool
    let visual: Bool
    let diagnostics: Bool
    let output: Output

    init(_ defaults: UserDefaults = .standard) {
        color = Self.colors[min(Self.colors.count - 1, max(defaults.integer(forKey: "color"), 0))]
        line = min(5, max(1, defaults.double(forKey: "line")))
        dim = min(0.8, max(0.05, defaults.double(forKey: "dim")))
        sensitivity = min(1, max(0, defaults.double(forKey: "sensitivity")))
        ax = defaults.bool(forKey: "ax") && AXIsProcessTrusted()
        visual = defaults.bool(forKey: "visual")
        diagnostics = defaults.bool(forKey: "diagnostics")
        let path = defaults.string(forKey: "path") ?? Self.defaultPath
        let folder = URL(fileURLWithPath: path.hasPrefix("/") ? path : Self.defaultPath, isDirectory: true)
        output = Output(clipboard: defaults.bool(forKey: "clipboard") || !defaults.bool(forKey: "save"),
                        folder: defaults.bool(forKey: "save") ? folder : nil)
    }
}

@MainActor
struct SettingsView: View {
    let changeShortcut: (Shortcut) -> Bool
    @State private var tab = CGPreflightScreenCaptureAccess() ? 0 : 2
    @State private var key = Shortcut.saved.key
    @State private var mask = Shortcut.saved.mask
    @State private var applied = Shortcut.saved
    @State private var conflict = false
    @AppStorage("clipboard") private var clipboard = true
    @AppStorage("save") private var save = false
    @AppStorage("path") private var path = Preferences.defaultPath
    @AppStorage("diagnostics") private var diagnostics = false
    @AppStorage("ax") private var ax = true
    @AppStorage("visual") private var visual = true
    @AppStorage("sensitivity") private var sensitivity = 0.7
    @AppStorage("color") private var color = 0
    @AppStorage("dim") private var dim = 0.32
    @AppStorage("line") private var line = 2.0
    @State private var screenGranted = CGPreflightScreenCaptureAccess()
    @State private var axGranted = AXIsProcessTrusted()
    @State private var login = SMAppService.mainApp.status
    @State private var loginError: String?

    var body: some View {
        TabView(selection: $tab) {
            general.tabItem { Label("Основные", systemImage: "gearshape") }.tag(0)
            appearance.tabItem { Label("Выделение", systemImage: "viewfinder") }.tag(1)
            commands.tabItem { Label("Управление", systemImage: "keyboard") }.tag(3)
            access.tabItem { Label("Доступ", systemImage: "hand.raised") }.tag(2)
        }
        .formStyle(.grouped)
        .frame(width: 552, height: 534)
        .onChange(of: key) { conflict = false }
        .onChange(of: mask) { conflict = false }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            screenGranted = CGPreflightScreenCaptureAccess()
            axGranted = AXIsProcessTrusted()
            login = SMAppService.mainApp.status
        }
    }

    private var general: some View {
        Form {
            Section("Вызов захвата") {
                LabeledContent("Текущее сочетание") {
                    Text(applied.description).font(.system(.body, design: .rounded).weight(.semibold))
                }
                HStack {
                    ForEach(Shortcut.modifiers, id: \.1) { item in
                        Toggle(item.0, isOn: Binding(get: { mask & item.1 != 0 }, set: { value in
                            mask = value ? mask | item.1 : mask & ~item.1
                        })).toggleStyle(.button)
                    }
                    Picker("Клавиша", selection: $key) {
                        ForEach(Shortcut.keys, id: \.1) { item in Text(item.0).tag(item.1) }
                    }.labelsHidden().frame(width: 68)
                    Spacer()
                    Button("Применить") {
                        let requested = Shortcut(key: key, mask: mask)
                        conflict = !changeShortcut(requested)
                        if !conflict { applied = requested }
                    }
                        .disabled(mask & (cmdKey | controlKey | optionKey) == 0)
                }
                if conflict { Text("Сочетание недоступно. Выберите другое.").foregroundStyle(.orange) }
                if mask & (cmdKey | controlKey | optionKey) == 0 {
                    Text("Добавьте ⌘, ⌥ или ⌃.").foregroundStyle(.secondary)
                }
            }
            Section("После захвата") {
                Picker("Результат", selection: Binding<Int>(
                    get: { save ? (clipboard ? 2 : 1) : 0 },
                    set: { choice in
                        clipboard = choice != 1
                        save = choice != 0
                    })) {
                    Text("Буфер обмена").tag(0)
                    Text("Файл PNG").tag(1)
                    Text("Оба варианта").tag(2)
                }.pickerStyle(.segmented).labelsHidden()
                if save {
                    HStack {
                        Image(systemName: "folder").foregroundStyle(.secondary)
                        Text(path).truncationMode(.middle).lineLimit(1).help(path)
                        Spacer()
                        Button("Выбрать…") {
                            let panel = NSOpenPanel()
                            panel.canChooseDirectories = true
                            panel.canChooseFiles = false
                            panel.canCreateDirectories = true
                            panel.directoryURL = URL(fileURLWithPath: path, isDirectory: true)
                            if panel.runModal() == .OK, let url = panel.url { path = url.path }
                        }
                    }
                }
            }
            Section {
                Toggle("Запускать при входе", isOn: Binding(get: {
                    login == .enabled || login == .requiresApproval
                }, set: { setLogin($0) }))
                if login == .requiresApproval {
                    Button("Разрешить в настройках macOS…") { SMAppService.openSystemSettingsLoginItems() }
                }
                if let loginError { Text(loginError).foregroundStyle(.orange) }
                Toggle("Диагностика в оверлее и Консоли", isOn: $diagnostics)
            }
        }
    }

    private func setLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch { loginError = error.localizedDescription }
        login = SMAppService.mainApp.status
    }

    private var appearance: some View {
        Form {
            Section("Рамка") {
                SelectionPreview(tint: Color(nsColor: Preferences.colors[min(max(0, color), Preferences.colors.count - 1)]),
                                 line: line, dim: dim)
                HStack {
                    Text("Цвет")
                    Spacer()
                    ForEach(Preferences.colors.indices, id: \.self) { i in
                        Button {
                            color = i
                        } label: {
                            Circle().fill(Color(nsColor: Preferences.colors[i]))
                                .frame(width: 20, height: 20)
                                .overlay(Circle().stroke(.primary.opacity(i == color ? 0.8 : 0), lineWidth: 2))
                        }.buttonStyle(.plain).accessibilityLabel(["Голубой", "Синий", "Мятный", "Оранжевый", "Розовый", "Фиолетовый", "Белый"][i])
                        .accessibilityAddTraits(i == color ? .isSelected : [])
                    }
                }
                HStack {
                    Slider(value: $line, in: 1...5, step: 0.5) { Text("Толщина") }
                    Text(String(format: "%.1f pt", line)).frame(width: 54, alignment: .trailing)
                }.monospacedDigit()
                HStack {
                    Slider(value: $dim, in: 0.05...0.8) { Text("Затемнение") }
                    Text(dim, format: .percent.precision(.fractionLength(0))).frame(width: 54, alignment: .trailing)
                }.monospacedDigit()
            }
            Section("Распознавание") {
                Toggle("По изображению", isOn: $visual)
                Slider(value: $sensitivity, in: 0...1) { Text("Чувствительность") }.disabled(!visual)
                Toggle("Через Универсальный доступ", isOn: $ax)
                if !visual && (!ax || !axGranted) {
                    Text("Автовыбор отключён. Доступны перетаскивание, окно и экран.")
                        .font(.callout).foregroundStyle(.secondary)
                } else if ax && !axGranted {
                    Button("Как включить Универсальный доступ…") { tab = 2 }.buttonStyle(.link)
                }
            }
        }
    }

    private var commands: some View {
        Form {
            Section("Во время захвата") {
                LabeledContent("Выбрать элемент", value: "Наведение")
                LabeledContent("Изменить уровень вложенности", value: "Прокрутка или Tab / ⇧Tab")
                LabeledContent("Выделить область", value: "Перетаскивание")
                LabeledContent("Окно или элемент", value: "Пробел")
                LabeledContent("Сделать снимок", value: "Клик или Return")
                LabeledContent("Отменить", value: "Esc или правая кнопка")
            }
            Section("Границы выделения") {
                LabeledContent("Расширить край на 1 точку", value: "Стрелка")
                LabeledContent("Сузить край на 1 точку", value: "⇧ + стрелка")
                LabeledContent("Изменить шаг на 10 точек", value: "Удерживайте ⌥")
            }
            Section("Режимы") {
                Text("1  Элемент       2  Область       3  Окно       4  Экран")
                    .monospacedDigit()
            }
        }
    }

    private var access: some View {
        Form {
            Section("Запись экрана") {
                Label(screenGranted ? "Разрешено" : "Нужно для захвата",
                      systemImage: screenGranted ? "checkmark.circle.fill" : "display")
                Text("Для захвата нажмите \(applied.description) и выберите элемент. Снимки обрабатываются на Mac.")
                    .fixedSize(horizontal: false, vertical: true)
                if !screenGranted {
                    Button("Разрешить запись экрана…") {
                        screenGranted = CGRequestScreenCaptureAccess()
                        if !screenGranted { openPrivacy("ScreenCapture") }
                    }
                    Text("После изменения разрешения macOS может попросить перезапустить ElementShot.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Универсальный доступ") {
                Label(axGranted ? "Разрешено" : "Необязательно",
                      systemImage: axGranted ? "checkmark.circle.fill" : "accessibility")
                Text("Помогает находить кнопки и панели. Без него доступны анализ изображения и ручной выбор.")
                    .fixedSize(horizontal: false, vertical: true)
                if !axGranted {
                    Button("Настроить доступ…") {
                        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
                        axGranted = AXIsProcessTrustedWithOptions(options as CFDictionary)
                        if !axGranted { openPrivacy("Accessibility") }
                    }
                }
            }
        }
    }
}

/// A local sample on the settings page, independent of screen recording.
private struct SelectionPreview: View {
    let tint: Color
    let line: CGFloat
    let dim: Double
    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let target = CGRect(x: bounds.midX - 72, y: 13, width: 144, height: size.height - 26)
            context.fill(Path(bounds), with: .linearGradient(
                Gradient(colors: [Color(red: 0.22, green: 0.29, blue: 0.59),
                                  Color(red: 0.60, green: 0.77, blue: 0.93),
                                  Color(red: 1, green: 0.76, blue: 0.54)]),
                startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            context.fill(Path(ellipseIn: CGRect(x: bounds.midX + 20, y: 24, width: 23, height: 23)),
                         with: .color(Color(red: 1, green: 0.96, blue: 0.82)))
            for i in 0...1 {
                var ridge = Path()
                ridge.move(to: CGPoint(x: 0, y: size.height))
                for x in stride(from: 0, through: Int(size.width) + 2, by: 2) {
                    let t = Double(x) / 43 + 4 * Double(i)
                    let y = 0.61 + 0.19 * Double(i) + sin(t) * 0.12 + cos(t * 2.4) * 0.06
                    ridge.addLine(to: CGPoint(x: CGFloat(x), y: size.height * y))
                }
                ridge.addLine(to: CGPoint(x: size.width, y: size.height))
                ridge.closeSubpath()
                context.fill(ridge, with: .color(i == 0 ? Color(red: 0.21, green: 0.42, blue: 0.62)
                              : Color(red: 0.09, green: 0.20, blue: 0.36)))
            }
            var shade = Path(bounds)
            shade.addRect(target)
            context.fill(shade, with: .color(.black.opacity(dim)), style: FillStyle(eoFill: true))
            context.stroke(Path(target.insetBy(dx: line/2, dy: line/2)), with: .color(tint), lineWidth: line)
        }
        .frame(height: 100)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .accessibilityLabel("Предпросмотр рамки и затемнения")
    }
}

@MainActor func openPrivacy(_ name: String) {
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(name)") {
        NSWorkspace.shared.open(url)
    }
}
