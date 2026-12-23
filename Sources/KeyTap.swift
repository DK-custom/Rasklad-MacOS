import AppKit
import Carbon

/// Метка наших синтетических событий, чтобы перехват их не учитывал.
let ownEventTag: Int64 = 0x524B4C44

/// Слушает набор (listen-only CGEventTap), копит клавиши текущего слова,
/// по пробелу проверяет слово и при неверной раскладке перенабирает его.
/// Одиночная клавиша исправления (по умолчанию правый ⌥, с ⇧ или без) — `onRightOption`.
final class KeyTap {
    /// Перечитывается, когда пользователь добавляет или убирает раскладки в системе.
    var layouts: Layouts
    let settings: Settings
    var onRightOption: (ModifierTap.Kind) -> Void = { _ in }
    var onFn: () -> Void = {}
    /// Fn оказалась частью сочетания (Fn+стрелка) — вернуть раскладку.
    var onFnCancel: () -> Void = {}
    var onFix: (_ typed: String, _ fixed: String) -> Void = { _, _ in }
    /// remembered — слово добавлено в исключения (вторая отмена), иначе только возвращено.
    var onUndo: (_ typed: String, _ remembered: Bool) -> Void = { _, _ in }
    private var undoMemory: UndoMemory
    /// Первое слово фразы в приложении: язык — для раскладки приложения (id владельца поля, язык слова).
    var onPhraseLang: (String, Lang) -> Void = { _, _ in }
    private var phraseApp: String?        // в каком приложении уже учтено первое слово текущей фразы
    /// Автозамену стёрли Backspace целиком: если следом набрали те же клавиши — это отмена.
    private var erasing: (typed: String, from: Lang, need: Int, done: Int)?
    private var retypeWatch: (typed: String, from: Lang)?
    private var personalSaved = Date()
    private var personalDirty = false
    /// Клавиша или клик пользователя (true — клик).
    var onActivity: (Bool) -> Void = { _ in }
    private var typing = TypingState()
    private var keys: [Int] { typing.keys }
    private var lastSkip: String?
    private var fieldBefore: String?   // текст поля перед курсором, прочитан при последней проверке слова
    private var lastAppPair: String?
    private var lastFix: (typed: String, from: Lang, text: String, learned: LearnedKey?, early: Bool)? // для отмены, до следующей клавиши
    /// Раннюю замену в этом слове отменили: до конца слова его не трогаем.
    private var earlyRefused = false
    /// Выученные замены. Наблюдение — ручной перенабор целого слова; повторное нажатие на том же слове его отзывает.
    typealias LearnedKey = (typed: String, target: Lang, prev: String)
    private var lastObserved: LearnedKey?
    /// Слово перенабрали посреди набора: учтём на пробеле, если после этого букв не добавили (иначе — часть слова).
    private var pendingObserve: (key: LearnedKey, fixed: String, length: Int)?
    /// Знак, придвинутый к слову (убран пробел перед ним), — для отмены; later — придвинут после пробела за ним.
    private var lastPunctFix: (ch: Character, later: Bool)?
    /// «git ,» в английской: «,» может быть «б» — пробел убираем, только если за знаком нажали пробел.
    private var deferredPunct: (ch: Character, lang: Lang)?
    var correctionKey: CorrectionKey = .rightOption { didSet { ropt = correctionKey.tap } }
    private var ropt = ModifierTap.rightOption, fnPress = FnPress()
    private var tap: CFMachPort?
    /// Нажатия, пришедшие во время проверки слова: забраны из очереди перехвата, обрабатываются после неё.
    private var held: [(type: CGEventType, event: CGEvent)] = []
    private var holding = false
    private static let queueMode = CFRunLoopMode("local.rasklad.queue" as CFString)
    var running: Bool { tap.map { CGEvent.tapIsEnabled(tap: $0) } ?? false }

    init(layouts: Layouts, settings: Settings) {
        self.layouts = layouts
        self.settings = settings
        correctionKey = settings.correctionKey
        ropt = correctionKey.tap
        undoMemory = UndoMemory(text: settings.read(settings.undoURL))
        personalWords = PersonalWords(text: settings.read(settings.personalURL))
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) {
            [weak self] _ in self?.savePersonal(force: true)
        }
    }

    /// Личный словарь — в памяти; на диск не чаще раза в минуту и при выходе.
    func savePersonal(force: Bool = false) {
        guard force || (personalDirty && Date().timeIntervalSince(personalSaved) > 60) else { return }
        settings.write(personalWords.text, to: settings.personalURL)
        personalSaved = Date()
        personalDirty = false
    }

    private func forgetPersonal(_ words: String?...) {
        for w in words.compactMap({ $0 }) { personalWords.forget(exceptionKey(w)) }
        personalDirty = true
    }

    /// Ручное исправление слова (выделением): учесть как выученную замену и убрать из личного словаря.
    func learnFromManual(typed: String, fixed: String, target: Lang) {
        settings.updateLearned { $0.observe(typed: typed, fixed: fixed, target: target, prev: "") }
        personalWords.forget(typed)
        personalDirty = true
    }

    /// false — нет права «Мониторинг ввода».
    func start() -> Bool {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true); return running }
        let types: [CGEventType] = [.keyDown, .flagsChanged, .leftMouseDown, .rightMouseDown]
        let mask = types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap,
                                          options: .listenOnly, eventsOfInterest: mask,
                                          callback: { _, type, event, ctx in
            Unmanaged<KeyTap>.fromOpaque(ctx!).takeUnretainedValue().receive(type, event)
            return Unmanaged.passUnretained(event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, Self.queueMode)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func receive(_ type: CGEventType, _ e: CGEvent) {
        if holding, type != .tapDisabledByTimeout, type != .tapDisabledByUserInput {
            if e.getIntegerValueField(.eventSourceUserData) != ownEventTag, let c = e.copy() { held.append((type, c)) }
            return
        }
        handle(type, e)
        while !holding, !held.isEmpty { let h = held.removeFirst(); handle(h.type, h.event) }
    }

    /// Забрать из очереди перехвата то, что нажали, пока шла проверка: приложение эти нажатия уже получило
    /// раньше наших Backspace. Клавиши букв; nil - было и другое (клик, пробел, сочетание), править нельзя.
    private func takeQueue() -> [Int]? {
        holding = true
        while CFRunLoopRunInMode(Self.queueMode, 0, true) == .handledSource {}
        holding = false
        var next: [Int] = []
        for h in held {
            let code = Int(h.event.getIntegerValueField(.keyboardEventKeycode)), f = h.event.flags
            if h.type == .flagsChanged, code == kVK_Shift || code == kVK_RightShift { continue }
            guard h.type == .keyDown, f.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty else { return nil }
            next.append(encodeKey(code: code, shift: f.contains(.maskShift), caps: f.contains(.maskAlphaShift)))
        }
        return next
    }

    private func handle(_ type: CGEventType, _ e: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            dlog("tap был отключён системой (\(type.rawValue)), включён снова")
            return
        }
        if e.getIntegerValueField(.eventSourceUserData) == ownEventTag { return }
        // Поля паролей (защищённый ввод), экран блокировки, окна запроса пароля — не запоминаем и не правим.
        // Только Fn по-прежнему меняет раскладку: она ничего не набирает, а штатное 🌐 у пользователя отключено.
        if IsSecureEventInputEnabled() || secureAppIDs.contains(frontAppID() ?? "") {
            typing.reset()
            lastFix = nil
            lastObserved = nil
            pendingObserve = nil
            erasing = nil
            retypeWatch = nil
            ropt.other()
            let code = Int(e.getIntegerValueField(.keyboardEventKeycode))
            fnEvent(type == .flagsChanged ? fnPress.flagsChanged(code: code, flags: e.flags.rawValue) : fnPress.other())
            return
        }
        let code = Int(e.getIntegerValueField(.keyboardEventKeycode))

        if type == .flagsChanged {
            if let kind = ropt.flagsChanged(code: code, flags: e.flags.rawValue) {
                DispatchQueue.main.async { self.onRightOption(kind) }
            }
            fnEvent(fnPress.flagsChanged(code: code, flags: e.flags.rawValue))
            return
        }
        ropt.other()
        fnEvent(fnPress.other())
        trackErase(type == .keyDown ? code : nil, f: e.flags)
        lastFix = nil
        lastPunctFix = nil
        lastObserved = nil
        onActivity(type != .keyDown)
        guard type == .keyDown else {   // клик мышью — курсор мог уйти
            typing.reset(); pendingObserve = nil; phraseApp = nil; retypeWatch = nil; return
        }

        let f = e.flags
        let k = encodeKey(code: code, shift: f.contains(.maskShift), caps: f.contains(.maskAlphaShift))
        let lang = layouts.current()
        let ch = (0...50).contains(code) ? lang.flatMap { char(k, layouts.chars($0)) } : nil
        let modified = !f.intersection([.maskCommand, .maskControl, .maskAlternate]).isEmpty
        // знак английской раскладки через ⌃⌥ (⌃⌥Б → «,») — это набор текста, а не сочетание клавиш
        let modPunct = modified ? modifiedPunct(code: code, flags: f.rawValue, layouts.enChars) : nil
        let typedChar = modPunct ?? (modified ? nil : ch)
        let punct = typedChar.flatMap { spaceBeforePunct(recent: typing.recent, char: $0) ? $0 : nil }
        let confirmed = code == 49 && !modified ? deferredPunct : nil
        deferredPunct = nil
        if let punct, let lang, modPunct == nil, settings.autoSwitch, punctMayBeLetter(punct, lang, layouts) {
            deferredPunct = (punct, lang)   // может оказаться началом слова в неверной раскладке
        }
        let later = deferredPunct != nil
        defer {
            if let punct, let lang, !later { fixSpaceBeforePunct(punct, lang) }
            if let c = confirmed { fixSpaceBeforePunct(c.ch, c.lang, later: true) }
        }
        if let mp = modPunct { typing.punctTyped(mp); return }
        // Enter, Tab: слово закончено без пробела («пшерги» → «github» в конце сообщения) — перенабор тоже в счёт
        if (code == 36 || code == 48), !modified, pendingObserve != nil, observeAllowed() { observePending() }
        if code == 36 || code == 48 { phraseApp = nil }
        if typing.keyDown(code: code, key: k, char: ch, modified: modified, lang: lang) == .wordEnd {
            if !keys.isEmpty { countWord() }
            let (lang, ambiguous) = check()
            typing.endWord(lang: lang, ambiguous: ambiguous)
            earlyRefused = false
        } else if keys.isEmpty { pendingObserve = nil; earlyRefused = false } // слово стёрли или сбросили — учитывать нечего
        else if !modified, ch?.isLetter == true { earlyFix() }
    }

    /// Backspace сразу после автозамены: считаем стёртые символы. Стёрли слово целиком (с пробелом) и
    /// начали набирать заново — следующее слово сверяем с исходным (`retypeWatch`). ⌥/⌘+Backspace — сразу всё.
    private func trackErase(_ code: Int?, f: CGEventFlags) {
        guard code == 51 else {
            if let e = erasing, e.done >= e.need, code != nil { retypeWatch = (e.typed, e.from) }
            erasing = nil
            return
        }
        let step = f.intersection([.maskCommand, .maskAlternate]).isEmpty ? 1 : 1000
        if let fix = lastFix { erasing = (fix.typed, fix.from, fix.text.count + (fix.early ? 0 : 1), step) }
        else if erasing != nil { erasing!.done += step }
    }

    private func fnEvent(_ e: FnPress.Event?) {
        switch e {
        case .down: onFn()          // сразу, в момент нажатия: индикатор у курсора покажет уже новую раскладку
        case .cancel: DispatchQueue.main.async { self.onFnCancel() }
        case nil: break
        }
    }

    /// Почему слово сейчас нельзя править как текст: поле — редактор кода или курсор внутри ``` / `…`.
    /// Заодно запоминает текст поля перед курсором (`fieldBefore`).
    private func codeReason() -> String? {
        let ctx = focusedFieldContext()
        fieldBefore = ctx.before
        if isCodeEditor(ctx.classes) { return "редактор кода" }
        if caretInCode(caretAncestry()) { return "блок кода в поле" } // ``` уже стал блоком: клики и стрелки не сбивают
        return insideCode(field: ctx.before, typed: typing.recent) ? "внутри кода Markdown" : nil
    }

    /// Сначала неверная раскладка (если включено автопереключение), затем мелкая опечатка в текущей,
    /// затем неверная раскладка вместе с опечаткой.
    /// В коде (IDE и терминалы, редакторы кода, ``` и `…`) не правим — только ручная клавиша исправления.
    /// Возвращает язык, на котором оказалось слово (язык фразы для следующих), и неоднозначно ли оно.
    private func check() -> (Lang?, Bool) {
        let started = CFAbsoluteTimeGetCurrent()
        // приложение — заново, без кеша; исключено, если так говорит владелец поля ввода или macOS
        let ids = [inputApp(fresh: true)?.bundleIdentifier, NSWorkspace.shared.frontmostApplication?.bundleIdentifier]
        let pair = ids[0] == ids[1] ? nil : "поле ввода \(ids[0] ?? "?"), активное \(ids[1] ?? "?")"
        if pair != lastAppPair { if let pair { dlog("приложение: \(pair)") }; lastAppPair = pair }
        guard !keys.isEmpty, let cur = layouts.current(),
              !anyExcluded(ids, excluded: settings.excludedApps, allowed: settings.allowedApps) else { return (nil, false) }
        fieldBefore = settings.protectCode ? nil : focusedFieldContext().before // иначе прочитает codeReason()
        let why = !settings.protectCode ? nil
            : wordTouchesCode(text(keys, layouts.chars(cur))) ? "граница кода `" : codeReason()
        let note = why.map { "\($0) в \(frontAppID() ?? "?")" }
        if note != lastSkip { // в лог — только смена причины, без слов
            if let note { dlog("правка пропущена: \(note)") }
            lastSkip = note
        }
        if why != nil, !isCodeFence(text(keys, layouts.chars(cur)), cur) { return (nil, false) } // ``` закрывает и код
        if earlyRefused { return (cur, false) } // раннюю замену отменили — слово оставляем как набрано
        var typed = text(keys, layouts.chars(cur))
        // слово только что перенабрали вручную — раскладку выбрал пользователь, обратно не исправляем («16e» → «16у»)
        if observePending() { return (cur, false) }
        let app = frontAppID() ?? "?"
        if let w = retypeWatch {   // стёрли автозамену и набрали то же самое — отмена, не исправляем снова
            retypeWatch = nil
            if w.from == cur, exceptionKey(w.typed) == exceptionKey(typed) {
                let remember = undoMemory.undo(typed)
                settings.write(undoMemory.text, to: settings.undoURL)
                forgetPersonal(w.typed, nil)
                if remember { settings.addException(typed) }
                wlog("отмена стиранием \(app): \(typed)\(remember ? " (в исключения)" : "")")
                return (cur, false)
            }
        }
        // начало слова набрали до клика или стрелки: в буфере только конец, его «исправление» испортит слово
        // («р|егулировки» → «ррегулировки»)
        if startsMidWord(fieldBefore, typed: typed) {
            dlog("правка пропущена: начало слова набрано раньше, в \(app)")
            return (nil, false)
        }
        // «5 шт», «12,5 кг»: сокращение после числа — не трогаем при любом языке фразы и язык не меняем
        if isAbbreviation(typed, cur), afterNumber(typing.recent) { return (nil, false) }
        let words = settings.exceptionWords()
        var result: (erase: Int, text: String, typed: String, target: Lang)?
        var learned: LearnedKey?
        var source = "" // почему замена: в журнал сверки
        let other = text(keys, layouts.chars(cur.other))
        let mixed = Set(typing.langs.compactMap { $0 }).count > 1
        if !mixed, let r = replacementFix(typed: typed, other: other, cur) {
            result = r
            source = "замена текста"
        } else if mixed {
            // слово начали в одной раскладке, закончили в другой — читаем клавиши целиком в каждой
            if settings.autoSwitch, let m = mixedFix(keys: keys, langs: typing.langs, layouts, context: typing.phraseLang),
               m.text != m.typed, !isException(typed: m.typed, other: m.text, words) {
                result = (keys.count + 1, m.text, m.typed, m.target)
                source = "смешанное"
            }
            typed = String(zip(keys, typing.langs).compactMap { k, l in l.flatMap { char(k, layouts.chars($0)) } })
        } else if settings.autoSwitch, let r = learnedFix(cur) {
            result = (keys.count + 1, text(keys, layouts.chars(cur.other)), typed, cur.other)
            learned = r
            source = "выученное"
        } else if settings.autoSwitch,
           let fix = phraseFix(prev: typing.ambiguousPrev, keys: keys, current: cur, layouts, context: typing.phraseLang) {
            if !isException(typed: typed, other: text(keys, layouts.chars(fix.target)), words) {
                result = fix
                let last = exceptionKey(String(fix.text.split(separator: " ").last ?? ""))
                source = personalWords.knows(last, fix.target) ? "личный" : fix.text.contains(" ") ? "фраза" : "раскладка"
            }
        } else if settings.typos, !words.contains(exceptionKey(typed)) {
            if let t = typoFix(typed, lang: cur) {
                result = (keys.count + 1, t, typed, cur)
                source = "опечатка"
            } else if settings.autoSwitch, let f = layoutTypoFix(keys: keys, current: cur, layouts) {
                result = (keys.count + 1, f.text, typed, f.target) // неверная раскладка и опечатка сразу
                source = "раскладка+опечатка"
            }
        }
        // случайный Caps Lock посреди слова: и в исправленном слове, и в обычном
        var caseFixed = false
        if let r = result, let c = caseFix(r.text, r.target) { result?.text = c; caseFixed = true; source += "+регистр" }
        else if result == nil, !words.contains(exceptionKey(typed)), !isAbbreviation(typed, cur), let c = caseFix(typed, cur) {
            result = (keys.count + 1, c, typed, cur); caseFixed = true; source = "регистр"
        }
        let tail = typing.punctAfter // знак через ⌃⌥ после слова — уже в поле: стереть и вернуть как набран
        if !tail.isEmpty, let r = result { result = (r.erase + tail.count, r.text + tail, r.typed + tail, r.target) }
        guard let result else {
            let ambiguous = isAmbiguous(keys: keys, current: cur, layouts)
            if !mixed, personalCandidate(typed: typed, other: other, cur) {
                personalWords.see(typed, cur)
                personalDirty = true
                savePersonal()
            }
            let lang = phraseLangAfter(fixed: nil, current: cur, ambiguous: ambiguous)
            if let lang { firstWord(lang) }
            return (lang, ambiguous)
        }
        // Пока проверяли слово (орфография и Accessibility бывают медленными), могли нажать следующие клавиши:
        // они уже в поле перед нашими Backspace, и те стёрли бы новые буквы, оставив старые («рефы» → «ррифы»).
        // Начало следующего слова стираем и набираем заново вместе с этим; что-то другое - не правим.
        let queued = takeQueue(), spent = Int((CFAbsoluteTimeGetCurrent() - started) * 1000)
        guard let next = queued.flatMap({ typedAhead($0, layouts.chars(result.target)) }) else {
            dlog("правка пропущена: набор продолжился во время проверки (\(spent) мс) в \(app)")
            return (nil, false)
        }
        dlog("правка: проверка \(spent) мс, букв набрано за это время: \(next.count), в \(app)")
        if caseFixed, capsLock() { setCapsLock(false) } // Caps Lock включили случайно — выключаем
        lastFix = (result.typed, cur, result.text, learned, false)
        // erase включает набранный пробел
        retype(erase: result.erase + next.count, with: result.text + " " + next, switchTo: result.target)
        wlog("авто (\(source)) \(frontAppID() ?? "?"): \(result.typed) → \(result.text)")
        if let k = learned { settings.updateLearned { $0.touch(typed: k.typed, target: k.target) } }
        onFix(result.typed, result.text)
        firstWord(result.target)
        return (result.target, false)
    }

    /// Первое слово фразы — язык приложения (по владельцу поля ввода, не по активному окну).
    private func firstWord(_ lang: Lang) {
        guard let id = inputApp()?.bundleIdentifier, id != phraseApp, !secureAppIDs.contains(id) else { return }
        phraseApp = id
        DispatchQueue.main.async { self.onPhraseLang(id, lang) }
    }

    /// Системная «Замена текста» для набранного в своей или в другой раскладке. Только в веб-полях
    /// (браузеры, Electron) сторонних приложений: в своих полях macOS делает замену сама, дважды не надо.
    private func replacementFix(typed: String, other: String, _ cur: Lang) -> (erase: Int, text: String, typed: String, target: Lang)? {
        let items = settings.textReplacements()
        guard !items.isEmpty else { return nil }
        let hit = textReplacement(typed, items).map { ($0, cur) }
            ?? (settings.autoSwitch ? textReplacement(other, items).map { ($0, cur.other) } : nil)
        guard let (phrase, target) = hit, !(frontAppID() ?? "com.apple.").hasPrefix("com.apple."),
              !caretAncestry(limit: 1).isEmpty else { return nil }
        return (keys.count + 1, phrase, typed, target)
    }

    /// «слово ,» → «слово,»: знак уже ушёл в поле, поэтому стираем его вместе с пробелом и ставим вплотную.
    /// Только с «Исправлять опечатки», вне кода и приложений-исключений.
    /// `later` — за знаком уже набран пробел: «слово , » → «слово, ».
    private func fixSpaceBeforePunct(_ ch: Character, _ lang: Lang, later: Bool = false) {
        let ids = [inputApp(fresh: true)?.bundleIdentifier, NSWorkspace.shared.frontmostApplication?.bundleIdentifier]
        guard settings.typos, !anyExcluded(ids, excluded: settings.excludedApps, allowed: settings.allowedApps),
              !(settings.protectCode && codeReason() != nil), takeQueue() == [] else { return }
        if later {
            retype(erase: 3, with: String(ch) + " ", switchTo: lang)
            typing.spaceBeforePunctFixedLater()
        } else {
            retype(erase: 2, with: String(ch), switchTo: lang)
            typing.spaceBeforePunctFixed()
        }
        lastPunctFix = (ch, later)
    }

    /// Клавиша исправления сразу после автозамены: вернуть как было. Первая отмена слова — только вернуть,
    /// повторная за сеанс — ещё и запомнить в исключениях.
    func undoLastFix() -> Bool {
        if let p = lastPunctFix, let lang = layouts.current() {   // вернуть пробел перед знаком
            lastPunctFix = nil
            if p.later { retype(erase: 2, with: " " + String(p.ch) + " ", switchTo: lang) }
            else { retype(erase: 1, with: " " + String(p.ch), switchTo: lang) }
            dlog("отмена: пробел перед знаком возвращён")
            return true
        }
        guard let f = lastFix else { return false }
        lastFix = nil
        if f.early {   // до пробела: пробела ещё нет, слово продолжают набирать в прежней раскладке
            retype(erase: f.text.count, with: f.typed, switchTo: f.from)
            typing.wordConverted(to: f.from)
            earlyRefused = true
        } else {
            retype(erase: f.text.count + 1, with: f.typed + " ", switchTo: f.from)
        }
        typing.phraseLang = f.from
        if let k = f.learned {   // отменили выученную замену — минус одно исправление, в исключения не пишем
            settings.updateLearned { $0.forget(typed: k.typed, target: k.target, prev: k.prev) }
            wlog("отмена выученной \(frontAppID() ?? "?"): \(f.text) → \(f.typed)")
            onUndo(f.typed, false)
            dlog("отмена выученной замены")
            return true
        }
        let remember = undoMemory.undo(f.typed)
        settings.write(undoMemory.text, to: settings.undoURL)
        forgetPersonal(f.typed, f.text)   // замена могла быть по личному словарю — значит, слово выучено зря
        wlog("отмена \(frontAppID() ?? "?"): \(f.text) → \(f.typed)\(remember ? " (в исключения)" : "")")
        if remember { settings.addException(f.typed) }
        onUndo(f.typed, remember)
        dlog(remember ? "отмена автозамены, слово добавлено в исключения" : "отмена автозамены")
        return true
    }

    /// Раннее переключение (после буквы, до пробела): набранное — выученная замена или своё слово другого языка,
    /// а в текущей раскладке это не слово и не начало слова. Дальше слово набирается уже в новой раскладке.
    /// Сначала дешёвые проверки (в памяти), Accessibility — только если замена нашлась.
    private func earlyFix() {
        guard settings.autoSwitch, !earlyRefused, pendingObserve == nil, let cur = layouts.current(),
              typing.langs.allSatisfy({ $0 == cur }), typing.punctAfter.isEmpty else { return }
        let typed = text(keys, layouts.chars(cur)), other = text(keys, layouts.chars(cur.other))
        guard typed.count == keys.count, other.count == keys.count, typed.allSatisfy(\.isLetter) else { return }
        guard !personalWords.knows(typed, cur) else { return }   // своё слово этого языка
        let learned = learnedFix(cur)
        let personal = learned == nil && personalWords.knows(other, cur.other)
        guard learned != nil || personal, !isException(typed: typed, other: other, settings.exceptionWords()),
              earlySwitch(typed: typed, current: cur, known: true) else { return }
        let ids = [inputApp(fresh: true)?.bundleIdentifier, NSWorkspace.shared.frontmostApplication?.bundleIdentifier]
        guard !anyExcluded(ids, excluded: settings.excludedApps, allowed: settings.allowedApps),
              !(settings.protectCode && codeReason() != nil) else { return }
        if !settings.protectCode { fieldBefore = focusedFieldContext().before }
        guard !startsMidWord(fieldBefore, typed: typed) else { return }   // начало слова набрано до клика
        guard takeQueue() == [] else { return } // следующая буква уже в поле
        retype(erase: keys.count, with: other, switchTo: cur.other)
        typing.wordConverted(to: cur.other)
        lastFix = (typed, cur, other, learned, true)
        wlog("авто (\(personal ? "личный" : "выученное"), до пробела) \(frontAppID() ?? "?"): \(typed) → \(other)")
        if let k = learned { settings.updateLearned { $0.touch(typed: k.typed, target: k.target) } }
        onFix(typed, other)
    }

    /// Клавиша исправления посреди слова: перенабрать его в другой раскладке (буфер клавиш остаётся тем же).
    func convertCurrentWord() -> Bool {
        guard !keys.isEmpty, let cur = layouts.current() else { return false }
        let other = text(keys, layouts.chars(cur.other))
        guard other.count == keys.count else { return false }
        retype(erase: keys.count, with: other, switchTo: cur.other)
        lastObserved = nil
        let prev = phraseContext(previousWord(in: typing.recent, skipping: keys.count + typing.punctAfter.count), layouts)
        pendingObserve = ((text(keys, layouts.chars(cur)).lowercased(), cur.other, prev), other, keys.count)
        wlog("вручную, слово \(frontAppID() ?? "?"): \(text(keys, layouts.chars(cur))) → \(other)")
        return true
    }

    /// Сразу, из обработчика нажатия: если отложить, следующая клавиша пользователя успеет раньше Backspace,
    /// и стёрта будет она, а не конец слова. Раскладку переключаем до набора — приложения, которые читают
    /// код клавиши, а не символ, переведут его уже в нужной раскладке.
    /// Клавиша исправления сразу после пробела: перенабрать только что законченное слово в другой
    /// раскладке (повторное нажатие вернёт обратно). После любой клавиши или клика слово уже забыто.
    func convertLastWord() -> Bool {
        guard typing.keys.isEmpty, let w = typing.lastWord,
              let r = lastWordConversion(keys: w.keys, langs: w.langs, layouts) else { return false }
        retype(erase: r.erase, with: r.text + " ", switchTo: r.target)
        typing.lastWordConverted(to: r.target)
        dlog("предыдущее слово перенабрано в \(r.target)")
        let typed = String(zip(w.keys, w.langs).compactMap { k, l in l.flatMap { char(k, layouts.chars($0)) } })
        wlog("вручную, предыдущее \(frontAppID() ?? "?"): \(typed) → \(r.text)")
        if let k = lastObserved {   // второе нажатие вернуло слово обратно — наблюдение не в счёт
            settings.updateLearned { $0.forget(typed: k.typed, target: k.target, prev: k.prev) }
            lastObserved = nil
        } else {
            let prev = phraseContext(previousWord(in: typing.recent, skipping: w.keys.count + 1), layouts)
            let k: LearnedKey = (typed.lowercased(), r.target, prev)
            settings.updateLearned { $0.observe(typed: k.typed, fixed: r.text, target: k.target, prev: k.prev) }
            personalWords.forget(k.typed)
            personalDirty = true
            lastObserved = k
        }
        return true
    }

    /// Выученная замена для текущего слова: правило есть, и окружение (предыдущее слово) совпало.
    private func learnedFix(_ cur: Lang) -> LearnedKey? {
        let typed = text(keys, layouts.chars(cur)), rules = settings.learnedRules()
        guard rules.knows(typed: typed, target: cur.other) else { return nil }
        let prev = phraseContext(previousWord(in: typing.recent, skipping: keys.count + typing.punctAfter.count), layouts)
        return rules.matches(typed: typed, target: cur.other, prev: prev) ? (typed.lowercased(), cur.other, prev) : nil
    }

    /// Учиться можно: приложение не исключено и курсор не в коде.
    private func observeAllowed() -> Bool {
        let ids = [inputApp(fresh: true)?.bundleIdentifier, NSWorkspace.shared.frontmostApplication?.bundleIdentifier]
        return !anyExcluded(ids, excluded: settings.excludedApps, allowed: settings.allowedApps)
            && !(settings.protectCode && codeReason() != nil)
    }

    /// На конце слова: слово, перенабранное посреди набора, учитываем, если после перенабора букв не добавили
    /// (знаки в конце — «github.» — не в счёт).
    /// true — слово на этом конце и есть перенабранное вручную.
    @discardableResult private func observePending() -> Bool {
        defer { pendingObserve = nil }
        lastObserved = nil
        guard let p = pendingObserve, let cur = layouts.current(),
              p.length == wordLength(text(keys, layouts.chars(cur))) else { return false }
        settings.updateLearned { $0.observe(typed: p.key.typed, fixed: p.fixed, target: p.key.target, prev: p.key.prev) }
        personalWords.forget(p.key.typed)
        personalDirty = true
        lastObserved = p.key
        return true
    }

    private func retype(erase: Int, with text: String, switchTo lang: Lang) {
        // Spotlight тратит первый Backspace на свою подсказку справа от текста («— Искать в …»),
        // а системе о ней не сообщает (ни выделения, ни лишних символов) — стираем на один больше.
        let erase = erase + (spotlightEatsBackspace(frontAppID()) ? 1 : 0)
        for _ in 0..<erase { postKey(CGKeyCode(kVK_Delete)) }
        for ch in text { postChar(ch, key: layouts.key(for: ch, in: lang)) }
        // Раскладку — последней: Chromium (Chrome, Claude, Slack) теряет первое нажатие сразу после смены
        // раскладки, и неудалённой оставалась первая буква («jобязателен»). Символы несут сам текст — раскладка
        // для них не нужна. Та же раскладка — не дёргаем индикатор.
        if layouts.current() != lang { selectLayout(layouts.source(lang)) }
    }
}


private func tagged(_ e: CGEvent?, _ flags: CGEventFlags) -> CGEvent? {
    e?.flags = flags // явно: удерживаемые пользователем модификаторы не примешиваются
    e?.setIntegerValueField(.eventSourceUserData, value: ownEventTag)
    return e
}

func postKey(_ code: CGKeyCode, flags: CGEventFlags = []) {
    for down in [true, false] {
        tagged(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down), flags)?.post(tap: .cghidEventTap)
    }
}

/// Символ как нажатие: код и ⇧ настоящей клавиши раскладки (если есть) плюс сам символ —
/// большинство приложений берут символ, а игры и удалённые рабочие столы — код клавиши.
func postChar(_ ch: Character, key: (code: Int, shift: Bool)?) {
    var units = Array(String(ch).utf16)
    let code = CGKeyCode(key?.code ?? (ch == " " ? kVK_Space : 0))
    for down in [true, false] {
        let e = tagged(CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down), key?.shift == true ? .maskShift : [])
        e?.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
        e?.post(tap: .cghidEventTap)
    }
}
