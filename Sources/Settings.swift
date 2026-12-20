import Foundation

/// Настройки: исключения слов — текстовый файл (правится руками),
/// приложения-исключения и раскладка по приложениям — UserDefaults.
final class Settings {
    private let d = UserDefaults.standard

    var excludedApps: Set<String> {
        get { Set(d.stringArray(forKey: "excludedApps") ?? []) }
        set { d.set(newValue.sorted(), forKey: "excludedApps") }
    }

    /// Приложения для кода, где пользователь сам включил правку (по умолчанию они выключены).
    var allowedApps: Set<String> {
        get { Set(d.stringArray(forKey: "allowedApps") ?? []) }
        set { d.set(newValue.sorted(), forKey: "allowedApps") }
    }

    func isExcluded(_ id: String) -> Bool { appExcluded(id, excluded: excludedApps, allowed: allowedApps) }

    func setExcluded(_ id: String, _ off: Bool) {
        if off { excludedApps.insert(id); allowedApps.remove(id) } else { excludedApps.remove(id); allowedApps.insert(id) }
    }

    /// Не править код: блоки ``` и `…`, редакторы кода в браузере.
    var protectCode: Bool {
        get { d.object(forKey: "protectCode") as? Bool ?? true }
        set { d.set(newValue, forKey: "protectCode") }
    }

    var autoSwitch: Bool {
        get { d.object(forKey: "autoSwitch") as? Bool ?? true }
        set { d.set(newValue, forKey: "autoSwitch") }
    }

    var typos: Bool {
        get { d.object(forKey: "typos") as? Bool ?? true }
        set { d.set(newValue, forKey: "typos") }
    }

    var fnSwitch: Bool {
        get { d.object(forKey: "fnSwitch") as? Bool ?? true }
        set { d.set(newValue, forKey: "fnSwitch") }
    }

    var correctionKey: CorrectionKey {
        get { d.string(forKey: "correctionKey").flatMap(CorrectionKey.init) ?? .rightOption }
        set { d.set(newValue.rawValue, forKey: "correctionKey") }
    }

    /// bundle id -> язык первых слов фраз: больше 0 — русский, меньше — английский (`appLangScore`).
    /// До 2.2.0 хранилась последняя раскладка (`appLayouts`) — с неё и начинаем.
    var appLangScores: [String: Double] {
        get {
            if let s = d.dictionary(forKey: "appLangScores") as? [String: Double] { return s }
            let old = d.dictionary(forKey: "appLayouts") as? [String: String] ?? [:]
            return old.mapValues { $0 == Lang.ru.rawValue ? 0.5 : -0.5 }
        }
        set { d.set(newValue, forKey: "appLangScores") }
    }

    private var support: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Rasklad")
    }
    var undoURL: URL { support.appendingPathComponent("undo.txt") }
    var personalURL: URL { support.appendingPathComponent("personal.txt") }

    func read(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)) ?? "" }

    func write(_ text: String, to url: URL) {
        try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: .atomic)
    }

    /// Системные «Замены текста» (их же macOS синхронизирует в глобальные настройки); включённые.
    func textReplacements() -> [(shortcut: String, phrase: String)] {
        (UserDefaults.standard.array(forKey: "NSUserDictionaryReplacementItems") as? [[String: Any]] ?? []).compactMap {
            guard ($0["on"] as? Int ?? 1) != 0, let r = $0["replace"] as? String, let w = $0["with"] as? String,
                  !r.isEmpty, !w.isEmpty else { return nil }
            return (r, w)
        }
    }

    let wordsURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Rasklad/exceptions.txt")

    /// Читается на каждом слове: файл маленький, правки подхватываются сразу.
    func exceptionWords() -> Set<String> {
        parseExceptions((try? String(contentsOf: wordsURL, encoding: .utf8)) ?? "")
    }

    func addException(_ word: String) {
        ensureWordsFile()
        let line = Data((exceptionKey(word) + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: wordsURL) { h.seekToEndOfFile(); h.write(line); try? h.close() }
    }

    let learnedURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Rasklad/learned.txt")

    /// Читается на каждом слове, как исключения: правки файла подхватываются сразу.
    func learnedRules() -> LearnedRules {
        LearnedRules(text: (try? String(contentsOf: learnedURL, encoding: .utf8)) ?? "")
    }

    func updateLearned(_ change: (inout LearnedRules) -> Void) {
        var r = learnedRules()
        change(&r)
        try? FileManager.default.createDirectory(at: learnedURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(r.text.utf8).write(to: learnedURL, options: .atomic)
    }

    func ensureWordsFile() {
        guard !FileManager.default.fileExists(atPath: wordsURL.path) else { return }
        try? FileManager.default.createDirectory(at: wordsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(tr("# Слова, которые Rasklad не переключает: по одному в строке, в любой раскладке.\n",
                     "# Words Rasklad never switches: one per line, in either layout.\n").utf8).write(to: wordsURL)
    }
}

func exceptionKey(_ word: String) -> String {
    word.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.symbols).union(.whitespaces))
}

func parseExceptions(_ text: String) -> Set<String> {
    Set(text.split(separator: "\n")
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
        .map { exceptionKey(String($0)) }.filter { !$0.isEmpty })
}

func isException(typed: String, other: String, _ words: Set<String>) -> Bool {
    words.contains(exceptionKey(typed)) || words.contains(exceptionKey(other))
}

/// Системное действие клавиши 🌐/Fn: 0 — ничего, 1 — смена источника ввода, 2 — эмодзи, 3 — диктовка.
func systemFnUsage() -> Int {
    CFPreferencesAppSynchronize("com.apple.HIToolbox" as CFString)
    return CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int ?? 1
}

/// «Caps Lock переключает на ABC и обратно» (Клавиатура → Источники ввода). nil — не задано, неизвестно.
func systemCapsSwitch() -> Bool? {
    CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
    return (CFPreferencesCopyAppValue("TISRomanSwitchState" as CFString, kCFPreferencesAnyApplication) as? Int).map { $0 != 0 }
}

/// IDE, редакторы и терминалы: правка в них по умолчанию выключена.
let codeAppIDs: Set<String> = [
    "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92", // Cursor
    "com.exafunction.windsurf", "dev.zed.Zed", "com.sublimetext.4", "com.panic.Nova", "com.barebones.bbedit",
    "com.google.android.studio", "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
    "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
]

func isCodeApp(_ id: String) -> Bool { codeAppIDs.contains(id) || id.hasPrefix("com.jetbrains.") }

/// Экран входа/блокировки и системные окна запроса пароля: здесь Rasklad не трогает ничего и никогда.
let secureAppIDs: Set<String> = ["com.apple.loginwindow", "com.apple.SecurityAgent", "com.apple.ScreenSaver.Engine",
                                  "com.apple.LocalAuthentication.UIAgent"]

func appExcluded(_ id: String, excluded: Set<String>, allowed: Set<String>) -> Bool {
    secureAppIDs.contains(id) || excluded.contains(id) || (isCodeApp(id) && !allowed.contains(id))
}

/// Только из «Программ»: из образа диска или перемещённой системой копии (App Translocation)
/// автозагрузка запомнит временный путь.
func isProperInstallPath(_ path: String, home: String) -> Bool {
    if path.contains("/AppTranslocation/") || path.hasPrefix("/Volumes/") { return false }
    return path.hasPrefix("/Applications/") || path.hasPrefix(home + "/Applications/")
}

func dictionaryNeedsUpdate(bundled: String?, installed: String?) -> Bool {
    guard let bundled, let installed else { return false }
    return bundled != installed
}

/// Пользователь мог сам что-то скопировать, пока шла вставка, — тогда его буфер не трогаем.
func shouldRestoreClipboard(current: Int, ours: Int) -> Bool { current == ours }

/// Лог в ~/Library/Logs/Rasklad.log. Слова пишутся только при `defaults write local.rasklad debug -bool true`.
let debugWords = UserDefaults.standard.bool(forKey: "debug")
let logURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Rasklad.log")

/// Журнал для сверки (раз в неделю): только события со словами — автозамена, отмена (неверная замена),
/// ручной перенабор (пропущенная замена). Пишется при `defaults write local.rasklad debug -bool true`.
let wordsLogURL = logURL.deletingLastPathComponent().appendingPathComponent("Rasklad-words.log")
func wlog(_ s: String) {
    guard debugWords else { return }
    rotateLog(wordsLogURL, limit: 5_000_000)
    let line = Data("\(Date()) \(s)\n".utf8)
    if let h = try? FileHandle(forWritingTo: wordsLogURL) { h.seekToEndOfFile(); h.write(line); try? h.close() }
    else { try? line.write(to: wordsLogURL) }
}

/// Для сверки: сколько слов набрано за день. В журнал раз в 50 слов, «слов за день N»;
/// итог дня - последнее число за дату. Только счёт, без самих слов.
func countWord() {
    guard debugWords else { return }
    let d = UserDefaults.standard, day = dayString()
    if d.string(forKey: "wordsDay") != day { d.set(day, forKey: "wordsDay"); d.set(0, forKey: "wordsCount") }
    let n = d.integer(forKey: "wordsCount") + 1
    d.set(n, forKey: "wordsCount")
    if n % 50 == 0 { wlog("слов за день \(n)") }
}

func dlog(_ s: String) {
    rotateLog(logURL, limit: 1_000_000)
    let line = Data("\(Date()) \(s)\n".utf8)
    if let h = try? FileHandle(forWritingTo: logURL) { h.seekToEndOfFile(); h.write(line); try? h.close() }
    else { try? line.write(to: logURL) }
}

/// Больше `limit` байт — переименовать в .old (прежний .old удаляется): лог не растёт бесконечно.
func rotateLog(_ url: URL, limit: Int) {
    let fm = FileManager.default
    guard let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? Int, size > limit else { return }
    let old = url.appendingPathExtension("old")
    try? fm.removeItem(at: old)
    try? fm.moveItem(at: url, to: old)
}

/// Исключено, если так говорит хоть один источник (владелец поля ввода, активное приложение macOS);
/// если приложение определить не удалось — тоже не правим.
func anyExcluded(_ ids: [String?], excluded: Set<String>, allowed: Set<String>) -> Bool {
    let known = ids.compactMap { $0 }
    return known.isEmpty || known.contains { appExcluded($0, excluded: excluded, allowed: allowed) }
}

/// Сочетание из com.apple.symbolichotkeys: (keycode, флаги CGEvent) или nil, если выключено/не задано.
/// parameters = (символ, keycode, модификаторы); модификаторы — те же биты, что у CGEventFlags.
func parseHotkey(_ entry: [String: Any]) -> (code: Int, flags: UInt64)? {
    guard (entry["enabled"] as? Int ?? (entry["enabled"] as? Bool == true ? 1 : 0)) == 1,
          let value = entry["value"] as? [String: Any], let p = value["parameters"] as? [Int], p.count == 3,
          p[1] != 65535 else { return nil }
    return (p[1], UInt64(p[2]))
}

/// «Клавиатура → Сочетания клавиш → Источники ввода → Выбрать предыдущий источник ввода» (id 60), если включено.
func previousSourceHotkey() -> (code: Int, flags: UInt64)? {
    CFPreferencesAppSynchronize("com.apple.symbolichotkeys" as CFString)
    let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, "com.apple.symbolichotkeys" as CFString)
        as? [String: Any]
    return (all?["60"] as? [String: Any]).flatMap(parseHotkey)
}

/// Нажимать ли ⌘C, чтобы взять выделенное. Ответ поля «ничего не выделено» верен не везде
/// (Electron и браузеры часто так отвечают и при выделении), поэтому верим ему только в IDE и терминалах:
/// там ⌘C без выделения копирует всю строку.
func shouldCopySelection(axSelected: String?, codeApp: Bool) -> Bool {
    codeApp ? axSelected?.isEmpty == false : true
}

/// Язык интерфейса — по предпочитаемым языкам macOS (и языку, выбранному для Rasklad в Настройках):
/// русский, если он встречается раньше английского; любой другой случай — английский.
func prefersRussian(_ preferred: [String]) -> Bool {
    Bundle.preferredLocalizations(from: ["en", "ru"], forPreferences: preferred).first == "ru"
}

let uiRussian = prefersRussian(Locale.preferredLanguages)

/// Строка интерфейса на двух языках: tr("Готово", "Done").
func tr(_ ru: String, _ en: String) -> String { uiRussian ? ru : en }

/// Поле Spotlight показывает справа от текста подсказку («— Искать в …») и тратит на неё первый Backspace.
func spotlightEatsBackspace(_ appID: String?) -> Bool { appID == "com.apple.campo" || appID == "com.apple.Spotlight" }
