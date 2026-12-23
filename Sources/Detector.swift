import AppKit

/// Слово есть в системном словаре языка (знаки препинания проверка пропускает).
/// Слова целиком из заглавных проверка считает аббревиатурами и пропускает — их проверяем строчными.
func isWord(_ text: String, _ lang: Lang) -> Bool {
    let letters = text.filter(\.isLetter)
    let word = letters.count >= 2 && letters.allSatisfy(\.isUppercase) ? text.lowercased() : text
    return NSSpellChecker.shared.checkSpelling(of: word, startingAt: 0, language: lang.rawValue,
                                        wrap: false, inSpellDocumentWithTag: 0, wordCount: nil).location == NSNotFound
}

/// Набранные клавиши (`encodeKey`) в раскладке `current`: если в ней слова нет,
/// а в другой раскладке есть — вернуть исправленный текст и целевую раскладку.
/// `context` — язык предыдущих слов фразы: слово, которое есть в обоих языках («руку»/here),
/// переключаем, только если фраза уже идёт на другом языке.
func correction(keys: [Int], current: Lang, _ l: Layouts, context: Lang? = nil) -> (text: String, target: Lang)? {
    // Знак в конце обычно набран верно, а слово — в другой раскладке: «cegth,» (не «суперб») → «супер,»,
    // «руддщ,» (не «hello^») → «hello,». Если в другой раскладке на месте знака буква («,» — «б»), сначала
    // целиком («j,» → «об», «uhb,» → «гриб»), иначе сначала слово без знака; знак — как набран.
    let typed = text(keys, l.chars(current))
    let tail = typed.reversed().prefix { ",.;:!?".contains($0) }.count
    let whole = { wholeCorrection(keys: keys, current: current, l, context: context) }
    guard typed.count == keys.count, tail > 0, tail < keys.count else { return whole() }
    let core = { wholeCorrection(keys: Array(keys.dropLast(tail)), current: current, l, context: context)
        .map { ($0.text + typed.suffix(tail), $0.target) } }
    return text(Array(keys.suffix(tail)), l.chars(current.other)).allSatisfy(\.isLetter)
        ? whole() ?? core() : core() ?? whole()
}

private func wholeCorrection(keys: [Int], current: Lang, _ l: Layouts, context: Lang?) -> (text: String, target: Lang)? {
    let target = current.other
    let typed = text(keys, l.chars(current))
    var other = text(keys, l.chars(target))
    guard typed.count == keys.count, other.count == keys.count else { return nil }
    if isCodeFence(typed, current) || numberWithPoint(typed, current) { return (other, target) }
    let letters = max(other.filter(\.isLetter).count, typed.filter(\.isLetter).count)
    let abbreviation = isAbbreviation(typed, current)
    if (1...3).contains(letters) {
        // короткие: только по спискам частых слов. Посреди фразы на языке раскладки не трогаем
        // («5 шт» не «5 in») — слово неоднозначное, следующее слово на другом языке исправит оба.
        // Русские сокращения, совпадающие с частыми английскими (шт/in, рук/her), без контекста
        // (одна ячейка таблицы) тоже не трогаем; в английской фразе — исправляем.
        // В английской фразе короткое русское («apple b google» → «и») исправляем сразу: иначе слово
        // между двумя английскими так и остаётся. Заглавная одиночная буква — имя (plan B, vitamin D).
        if modelCode(typed, other, current, context: context) { return (other, target) }
        if current == .en, typed.contains(where: \.isNumber) { return nil }   // латиница с цифрой — модель (16e, x5)
        let t = typed.lowercased(), o = other.lowercased()
        if personalWords.knows(t, current) { return nil }                        // своё слово пользователя
        if personalWords.knows(o, target), !commonShort[current]!.contains(t), !abbreviation { return (other, target) }
        let inOwnPhrase = context == current && !(current == .en && !(letters == 1 && typed.first!.isUppercase))
        guard shortSwitches(typed, other, current), !inOwnPhrase, context == target || !abbreviation else { return nil }
        return (other, target)
    }
    if personalWords.knows(typed, current) { return nil }
    if personalWords.knows(other, target), !isWord(typed, current), !abbreviation { return (other, target) }
    // «github» для проверки не слово, а «GitHub» — слово: берём написание, которое она предлагает
    if letters >= 4, !isWord(other, target), !isWord(typed, current), let c = caseOnlyWord(other, target) { other = c }
    guard letters >= 2, isWord(other, target), context == target || !abbreviation else { return nil }
    if !isWord(typed, current) { return (other, target) }
    return context == target && letters >= 3 ? (other, target) : nil
}

/// Слово, которое проверка орфографии знает только в другом регистре: «github» → «GitHub».
func caseOnlyWord(_ word: String, _ lang: Lang) -> String? {
    guard let c = NSSpellChecker.shared.correction(
        forWordRange: NSRange(location: 0, length: (word as NSString).length), in: word,
        language: lang.rawValue, inSpellDocumentWithTag: 0),
          c != word, c.lowercased() == word.lowercased(), isWord(c, lang) else { return nil }
    return c
}

/// Обычное слово языка: короткие (до 3 букв) — по спискам частых, длинные — по проверке орфографии.
func plainWord(_ word: String, _ lang: Lang) -> Bool {
    word.filter(\.isLetter).count <= 3 ? commonShort[lang]!.contains(word.lowercased()) : isWord(word, lang)
}

/// Длина слова без знаков в конце: «github.» — 6.
func wordLength(_ typed: String) -> Int {
    typed.count - typed.reversed().prefix { ",.;:!?".contains($0) }.count
}

/// Знак, который в другой раскладке — буква («,» — «б», «.» — «ю»): после пробела это может быть
/// начало слова в неверной раскладке («git ,eltn» — «git будет»), а не знак после лишнего пробела.
func punctMayBeLetter(_ ch: Character, _ lang: Lang, _ l: Layouts) -> Bool {
    guard let idx = l.chars(lang).first(where: { $0.value == ch })?.key else { return false }
    return l.chars(lang.other)[idx]?.isLetter ?? false
}

/// Раннее переключение, до пробела: слово в конце сообщения кончается Enter, а на Enter не исправляем
/// (в чатах Enter отправляет сообщение). `known` — другое прочтение — выученная замена или своё слово.
/// Набранное в текущей раскладке должно быть не словом и не началом слова (у «пше» есть «пшеница»).
func earlySwitch(typed: String, current: Lang, known: Bool) -> Bool {
    guard known, typed.count >= 2, typed.allSatisfy(\.isLetter) else { return false }
    let t = typed.lowercased()
    guard !commonShort[current]!.contains(t), !isWord(t, current) else { return false }
    return !hasCompletions(t, current)
}

func hasCompletions(_ w: String, _ lang: Lang) -> Bool {
    let range = NSRange(location: 0, length: (w as NSString).length)
    return !(NSSpellChecker.shared.completions(forPartialWordRange: range, in: w, language: lang.rawValue,
                                               inSpellDocumentWithTag: 0) ?? []).isEmpty
}

/// Число с точкой или запятой, набранное в русской раскладке: «1ю2» → «1.2», «1б5» → «1,5» (версии, дроби).
func numberWithPoint(_ typed: String, _ current: Lang) -> Bool {
    guard current == .ru, typed.first?.isNumber == true, typed.last?.isNumber == true else { return false }
    return typed.contains { "юб".contains($0) } && typed.allSatisfy { $0.isNumber || "юб".contains($0) }
        && !typed.contains("юю") && !typed.contains("бб")
}

/// «]]]» в русской раскладке — это ``` (клавиша ` в русской раскладке Mac даёт «]»): открыть или закрыть блок кода.
func isCodeFence(_ typed: String, _ current: Lang) -> Bool { current == .ru && typed == "]]]" }

/// Табличные сокращения и единицы: без английского контекста не меняем ни раскладку («шт» — in,
/// «рук» — her, «ру» — he), ни опечатку, ни регистр («упак», «мВт»); после числа — никогда.
/// Служебные слова (то, в, с) сюда не входят: они задают язык фразы.
let tableAbbreviations: [Lang: Set<String>] = [.ru: Set("""
    шт ед чел экз упак пач компл руб коп тыс млн млрд гр табл разд рук ру стр рис илл прим
    кг г мг т ц л мл м см мм км га вт квт мвт гвт ч мин сек кв куб
    """.split(whereSeparator: \.isWhitespace).map(String.init)), .en: []]

/// Набранное (с точкой, в любом регистре, с цифрами впереди: «5шт», «руб.») — табличное сокращение.
func isAbbreviation(_ typed: String, _ lang: Lang) -> Bool {
    let core = typed.filter(\.isLetter).lowercased()
    return !core.isEmpty && typed.drop(while: \.isNumber).allSatisfy({ $0.isLetter || $0 == "." })
        && tableAbbreviations[lang]!.contains(core)
}

/// Слово в конце `recent` идёт сразу за числом: «5 шт», «5шт», «12,5 кг», «1 000 руб», через обычный
/// или неразрывный пробел. Tab и новая строка — уже другая ячейка: числа там нет.
func afterNumber(_ recent: String) -> Bool {
    var s = Substring(recent)
    while let c = s.last, c.isLetter || ",.;:!?".contains(c) { s.removeLast() }
    if let c = s.last, " \u{00A0}\u{202F}".contains(c) { s.removeLast() }
    return s.last?.isNumber ?? false
}

/// Буква с цифрой в русской раскладке — латинская модель (ь6 → m6, ф4 → a4): в английской фразе или если
/// так по-русски слово не начинается (ь, ъ, ы). Обратно не меняем: латиница с цифрой (x5, i7) — обычная модель.
func modelCode(_ typed: String, _ other: String, _ current: Lang, context: Lang?) -> Bool {
    let letters = typed.filter(\.isLetter)
    guard current == .ru, let first = letters.first, typed.contains(where: \.isNumber),
          typed.allSatisfy({ $0.isLetter || $0.isNumber }), other.allSatisfy({ $0.isLetter || $0.isNumber }),
          other.filter(\.isLetter).count == letters.count, !commonShort[.ru]!.contains(letters.lowercased()) else { return false }
    return context == .en || "ьъы".contains(first.lowercased())
}

/// Язык фразы после слова: исправленное — язык исправления; неоднозначное («руку», «шт») язык
/// не задаёт — решит следующее слово; иначе — текущая раскладка.
func phraseLangAfter(fixed: Lang?, current: Lang, ambiguous: Bool) -> Lang? {
    fixed ?? (ambiguous ? nil : current)
}

/// Короткое слово: в другой раскладке — частое слово, а набранное частым не является («шт» → in).
/// Сравниваем позиции, где буква хотя бы в одной раскладке (на месте буквы может стоять знак:
/// «ё» на клавише \, «ю» на точке).
func shortSwitches(_ typed: String, _ other: String, _ current: Lang) -> Bool {
    let pairs = zip(typed, other).filter { $0.0.isLetter || $0.1.isLetter }
    let o = String(pairs.map(\.1)).lowercased(), t = String(pairs.map(\.0)).lowercased()
    return commonShort[current.other]!.contains(o) && !commonShort[current]!.contains(t)
}

/// Слово есть в обоих языках («руку» / here, короткое «шт» / in) — само по себе не решить,
/// решает следующее слово фразы.
func isAmbiguous(keys: [Int], current: Lang, _ l: Layouts) -> Bool {
    let typed = text(keys, l.chars(current)), other = text(keys, l.chars(current.other))
    guard typed.count == keys.count, other.count == keys.count else { return false }
    let letters = max(other.filter(\.isLetter).count, typed.filter(\.isLetter).count)
    if (1...3).contains(letters) { return shortSwitches(typed, other, current) }
    return isWord(typed, current) && isWord(other, current.other)
}

/// Устойчивые сочетания из частых коротких слов: каждое по отдельности есть в обоих языках, а вместе —
/// явно один язык. Исправляются на втором слове, не дожидаясь третьего.
let setPhrases: [Lang: Set<String>] = [
    .ru: ["так как", "так что", "как бы", "что ли", "все же", "всё же", "а то", "и так", "как раз", "раз так",
          "так же", "то же", "что же", "как же", "да ну", "ну да", "не то", "вот так"],
    .en: ["in the", "of the", "to the", "on the", "at the", "by the", "for the", "and the", "is it", "it is",
          "so on", "as if", "if so", "or so", "to be", "of it", "in it", "on it", "at all", "and so"],
]

/// Исправление слова; если предыдущие слова были неоднозначными, а это явно на другом языке —
/// исправить все («руку цу» → «here we»). erase — сколько символов стереть, включая набранные пробелы.
func phraseFix(prev: [[Int]], keys: [Int], current: Lang, _ l: Layouts, context: Lang?)
    -> (erase: Int, text: String, typed: String, target: Lang)? {
    // устойчивое сочетание из двух коротких («nfr rfr» → «так как»): сразу, даже посреди фразы на другом языке
    let target = current.other
    if let last = prev.last {
        let pair = text(last, l.chars(target)) + " " + text(keys, l.chars(target))
        if pair.count == last.count + keys.count + 1, setPhrases[target]!.contains(pair.lowercased()) {
            return (last.count + keys.count + 2, pair, text(last, l.chars(current)) + " " + text(keys, l.chars(current)), target)
        }
    }
    guard let fix = correction(keys: keys, current: current, l, context: context) else { return nil }
    // неоднозначные слова прямо перед этим, подряд («nfr rfr yfib» → «так как наши»)
    var words: [[Int]] = []
    if fix.target == current.other {
        for w in prev.reversed() { guard isAmbiguous(keys: w, current: current, l) else { break }; words.insert(w, at: 0) }
    }
    let erase = words.reduce(keys.count + 1) { $0 + $1.count + 1 }
    let fixed = (words.map { text($0, l.chars(fix.target)) } + [fix.text]).joined(separator: " ")
    let typed = (words.map { text($0, l.chars(current)) } + [text(keys, l.chars(current))]).joined(separator: " ")
    return (erase, fixed, typed, fix.target)
}

/// Слово набрано частью в одной раскладке, частью в другой («ска;b» — «скажи», где «жи» уже в EN):
/// читаем все клавиши целиком в каждой раскладке и берём ту, где получилось слово.
/// `langs` — раскладка каждого нажатия; если оба прочтения — слова, решает язык фразы, иначе раскладка последней клавиши.
func mixedFix(keys: [Int], langs: [Lang?], _ l: Layouts, context: Lang? = nil)
    -> (text: String, typed: String, target: Lang)? {
    let used = Set(langs.compactMap { $0 })
    guard used.count > 1, langs.count == keys.count else { return nil }
    let typed = String(zip(keys, langs).compactMap { k, lang in lang.flatMap { char(k, l.chars($0)) } })
    func reading(_ lang: Lang) -> String? {
        let t = text(keys, l.chars(lang))
        guard t.count == keys.count else { return nil }
        let letters = t.filter(\.isLetter).count
        if (1...3).contains(letters) { return commonShort[lang]!.contains(t.lowercased()) ? t : nil }
        return letters >= 2 && isWord(t, lang) ? t : nil
    }
    let found = [Lang.ru, .en].compactMap { lang in reading(lang).map { (lang, $0) } }
    let last = langs.last.flatMap { $0 }
    guard let pick = found.count == 1 ? found[0]
            : found.first(where: { $0.0 == context }) ?? found.first(where: { $0.0 == last }) ?? found.first
    else { return nil }
    return (pick.1, typed, pick.0)
}

/// Случайный Caps Lock посреди слова: строчные в начале, дальше только заглавные (≥2).
/// «правописанИЕ» → «правописание»; строчная только первая — Caps Lock плюс ⇧ на ней: «пРИВЕТ» → «Привет».
/// Только если исправленное — слово. Проверка орфографии к регистру частых слов безразлична («приВЕТ» для неё
/// слово), поэтому настоящие слова такого вида (macOS, iOS, mRNA) узнаём по списку и окончанию «OS».
let mixedCaseWords: Set<String> = ["mRNA", "tRNA", "eID", "eSIM", "iMAC", "kWT"]

func caseFix(_ typed: String, _ lang: Lang) -> String? {
    let chars = Array(typed)
    guard let first = chars.firstIndex(where: \.isLetter), let last = chars.lastIndex(where: \.isLetter) else { return nil }
    let core = Array(chars[first...last])
    guard core.count >= 3, core.allSatisfy(\.isLetter),
          let up = core.firstIndex(where: \.isUppercase), up > 0, core.count - up >= 2,
          core[..<up].allSatisfy(\.isLowercase), core[up...].allSatisfy(\.isUppercase) else { return nil }
    let word = String(core)
    guard !word.hasSuffix("OS"), !mixedCaseWords.contains(word) else { return nil }
    let fixed = up == 1 ? String(core[0]).uppercased() + String(core[1...]).lowercased() : word.lowercased()
    guard isWord(fixed, lang) else { return nil }
    return String(chars[..<first]) + fixed + String(chars[(last + 1)...])
}

/// Одиночное нажатие модификатора (с ⇧ или без): нажали и отпустили без других клавиш и модификаторов.
struct ModifierTap {
    enum Kind { case plain, shifted }
    let code: Int        // keycode модификатора
    let downBit: UInt64  // бит флагов, означающий «эта клавиша зажата»
    let others: UInt64   // модификаторы, при которых нажатие не считается одиночным
    private var armed = false, shifted = false
    private static let shift: UInt64 = 0x20000

    static let rightOption = ModifierTap(code: 61, downBit: 0x40, others: 0x40000 | 0x100000 | 0x20) // ⌃ ⌘ левый ⌥
    static let fn = ModifierTap(code: 63, downBit: 0x800000, others: 0x40000 | 0x100000 | 0x80000)   // ⌃ ⌘ ⌥

    init(code: Int, downBit: UInt64, others: UInt64) {
        self.code = code
        self.downBit = downBit
        self.others = others
    }

    /// flagsChanged; не nil — пора выполнить действие.
    mutating func flagsChanged(code: Int, flags: UInt64) -> Kind? {
        switch code {
        case 56, 60: // ⇧ левый/правый не мешает, а запоминается
            if flags & Self.shift != 0 { shifted = true }
            return nil
        case self.code:
            if flags & downBit != 0 {
                armed = flags & others == 0
                shifted = flags & Self.shift != 0
                return nil
            }
            defer { armed = false }
            return armed ? (shifted ? .shifted : .plain) : nil
        default:
            armed = false
            return nil
        }
    }

    /// Любая клавиша или клик между нажатием и отпусканием.
    mutating func other() { armed = false }
}

/// Клавиша исправления (отмена замены, конвертация, с ⇧ — определение). По умолчанию правый ⌥.
/// У ⌥ и ⌘ — правая или левая; Control на клавиатуре MacBook один, поэтому без «правый/левый».
enum CorrectionKey: String, CaseIterable {
    case rightOption, leftOption, rightCommand, leftCommand, control

    var title: String {
        switch self {
        case .rightOption: tr("Правый ⌥ Option", "Right ⌥ Option")
        case .leftOption: tr("Левый ⌥ Option", "Left ⌥ Option")
        case .rightCommand: tr("Правый ⌘ Command", "Right ⌘ Command")
        case .leftCommand: tr("Левый ⌘ Command", "Left ⌘ Command")
        case .control: "⌃ Control"
        }
    }

    /// Для подсказок и меню: «правый ⌥».
    var short: String {
        switch self {
        case .rightOption: tr("правый ⌥", "right ⌥")
        case .leftOption: tr("левый ⌥", "left ⌥")
        case .rightCommand: tr("правый ⌘", "right ⌘")
        case .leftCommand: tr("левый ⌘", "left ⌘")
        case .control: "⌃ Control"
        }
    }

    var symbol: String {
        switch self {
        case .rightOption, .leftOption: "⌥"
        case .rightCommand, .leftCommand: "⌘"
        case .control: "⌃"
        }
    }

    var tap: ModifierTap {
        switch self {
        case .rightOption: .rightOption
        case .leftOption: ModifierTap(code: 58, downBit: 0x20, others: 0x40000 | 0x100000 | 0x40)     // ⌃ ⌘ правый ⌥
        case .rightCommand: ModifierTap(code: 54, downBit: 0x10, others: 0x40000 | 0x80000 | 0x08)    // ⌃ ⌥ левый ⌘
        case .leftCommand: ModifierTap(code: 55, downBit: 0x08, others: 0x40000 | 0x80000 | 0x10)     // ⌃ ⌥ правый ⌘
        case .control: ModifierTap(code: 59, downBit: 0x01, others: 0x80000 | 0x100000 | 0x2000)      // ⌥ ⌘ правый ⌃
        }
    }
}

/// Нажатие: keycode*4 + ⇧(1) + Caps Lock(2). Caps Lock хранится отдельно, потому что
/// одна клавиша бывает буквой в одной раскладке и знаком в другой (' и «э»).
func encodeKey(code: Int, shift: Bool, caps: Bool) -> Int { code * 4 + (shift ? 1 : 0) + (caps ? 2 : 0) }

/// Символ нажатия в раскладке (`chars`: keycode*2+shift); Caps Lock — как ⇧, но только на её буквах.
func char(_ key: Int, _ chars: [Int: Character]) -> Character? {
    let code = key / 4, shift = key & 1 != 0, caps = key & 2 != 0
    let letter = chars[code * 2]?.isLetter ?? false
    return chars[code * 2 + ((caps && letter) != shift ? 1 : 0)]
}

func text(_ keys: [Int], _ chars: [Int: Character]) -> String { String(keys.compactMap { char($0, chars) }) }

/// Начало следующего слова, набранное, пока проверялось предыдущее: текст в раскладке `chars`.
/// nil - там не только буквы (пробел, Backspace, Enter): перенабрать вместе со словом нельзя.
func typedAhead(_ keys: [Int], _ chars: [Int: Character]) -> String? {
    let s = text(keys, chars)
    return s.count == keys.count && s.allSatisfy(\.isLetter) ? s : nil
}

/// Частые слова до 3 букв. Для коротких слов проверка орфографии бесполезна: она принимает
/// одиночные буквы, сокращения и редкие формы (z, шт, иге, tot), поэтому решаем по этим спискам.
let commonShort: [Lang: Set<String>] = [
    .ru: Set("""
        я в и с к у о а не на ок по за из от до об во со ко то он мы вы ты она оно они как так что где кто
        чем там тут вот уже еще ещё был это его её ее мне вам нам все всё вся всю для при про над под без
        или да нет ну ли же бы два три раз сам мой моя мою мои наш ваш их ему ей им нас вас эта эти эту
        тот той чей чья чьё дом год час день кот лес мир сон дал дай иди
        """.split(whereSeparator: \.isWhitespace).map(String.init)),
    .en: Set("""
        a i an as at be by do go he if in is it me my no of on or so to up us we am ok oh hi i'm i'd
        the and are but can did for get got has had her him his how its let may new not now old one our
        out own say see she too two use was way who why yes yet you all any big few man men off put run
        set try day end far ask add ago lot top bad buy car cat dog eat fix god job key law low sit
        bye bug log app web
        act age aim air arm art bag bar bed bet bid bit box boy bus cap cop cry cup cut dad die dry due ear
        egg eye fat fee fit fly fun gap gas gym hat hip hit hot hug ice ill jet joy kid kit lab lay leg lie
        lip mad map max mid min mix mom mud nap nor nut odd oil owe pad pal pan pay pen per pie pin pit pop
        pot pro raw red rid row sad sat saw sea sky son sum sun tag tan tap tax tea ten tie tip toe ton toy
        van vet via war wax wet win won wow yep zip
        """.split(whereSeparator: \.isWhitespace).map(String.init)),
]

/// Расстояние Левенштейна с перестановкой соседних символов (optimal string alignment).
func editDistance(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b)
    if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
    var d = (0...a.count).map { i in (0...b.count).map { j in i == 0 ? j : (j == 0 ? i : 0) } }
    for i in 1...a.count {
        for j in 1...b.count {
            let cost = a[i - 1] == b[j - 1] ? 0 : 1
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + cost)
            if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
        }
    }
    return d[a.count][b.count]
}

/// Другая форма того же слова, а не опечатка: отличается только конечной гласной («пайплайны» → «пайплайна»)
/// или окончанием множественного числа («кейсы» → «кейс», «tokens» → «token»). Проверка орфографии
/// не знает профессиональных слов и предлагает ближайшую известную форму — менять её нельзя.
func isOtherForm(_ a: String, _ b: String) -> Bool {
    let a = a.lowercased(), b = b.lowercased(), vowels = Set("аеёиоуыэюяaeiouy")
    func vowel(_ c: Character?) -> Bool { c.map(vowels.contains) ?? false }
    if a.count == b.count, a.dropLast() == b.dropLast(), vowel(a.last), vowel(b.last) { return true }
    // исправление теряет множественное число набранного («embedings» -> «embedding»); дописать пропущенное
    // в конце можно («becaus» -> «because»)
    func plural(_ w: String) -> Bool { w.hasSuffix("ы") || w.hasSuffix("и") || (w.last?.isASCII == true && w.hasSuffix("s")) }
    if plural(a), !plural(b), !b.hasPrefix(a) { return true }
    // набранное длиннее и исправление отбрасывает окончание; дописать пропущенное - опечатка («becaus»)
    guard a.count > b.count, a.hasPrefix(b) else { return false }
    let (long, short) = (a, b)
    let tail = long.dropFirst(short.count)
    // лишняя гласная, повторяющая предыдущую («helloo»), — опечатка
    return tail == "s" || tail == "es" || (tail.count == 1 && vowel(tail.first) && tail.first != short.last)
}

/// Ряды букв на клавиатуре (русская ЙЦУКЕН и английская QWERTY): соседние клавиши - в одном ряду рядом
/// или в соседнем ряду со сдвигом не больше одной клавиши.
private let keyRows = ["йцукенгшщзхъ", "фывапролджэ", "ячсмитьбю", "qwertyuiop", "asdfghjkl", "zxcvbnm"].map(Array.init)
private let keyPlace: [Character: (row: Int, col: Int)] = {
    var m: [Character: (Int, Int)] = [:]
    for (r, row) in keyRows.enumerated() { for (c, ch) in row.enumerated() { m[ch] = (r, c) } }
    return m
}()

func neighborKeys(_ a: Character, _ b: Character) -> Bool {
    guard let x = keyPlace[a], let y = keyPlace[b], x.row / 3 == y.row / 3 else { return false }
    if x.row == y.row { return abs(x.col - y.col) == 1 }
    let (up, down) = x.row < y.row ? (x, y) : (y, x)
    return down.row - up.row == 1 && (down.col == up.col || down.col == up.col - 1)
}

/// Похоже на опечатку при наборе: каждая замена буквы - соседняя клавиша; если правка одна, ещё гласная
/// вместо гласной («превет»). Пропуск, лишняя и переставленная буква - всегда опечатка. Иначе это
/// незнакомое словарю слово, которое проверка орфографии подменяет похожим («кейсы» -> «кексы»).
func typoLike(_ a: String, _ b: String) -> Bool {
    let a = Array(a.lowercased()), b = Array(b.lowercased()), vowels = Set("аеёиоуыэюяaeiouy")
    var d = (0...a.count).map { i in (0...b.count).map { j in i == 0 ? j : (j == 0 ? i : 0) } }
    for i in 1...max(a.count, 1) where i <= a.count {
        for j in 1...max(b.count, 1) where j <= b.count {
            d[i][j] = min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { d[i][j] = min(d[i][j], d[i - 2][j - 2] + 1) }
        }
    }
    // обратный проход: какие замены понадобились
    var i = a.count, j = b.count, subs: [(Character, Character)] = []
    while i > 0 || j > 0 {
        if i > 0, j > 0, a[i - 1] == b[j - 1], d[i][j] == d[i - 1][j - 1] { i -= 1; j -= 1 }
        else if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1], d[i][j] == d[i - 2][j - 2] + 1 { i -= 2; j -= 2 }
        else if i > 0, j > 0, d[i][j] == d[i - 1][j - 1] + 1 { subs.append((a[i - 1], b[j - 1])); i -= 1; j -= 1 }
        else if i > 0, d[i][j] == d[i - 1][j] + 1 { i -= 1 }
        else { j -= 1 }
    }
    let single = d[a.count][b.count] == 1
    return subs.allSatisfy { neighborKeys($0.0, $0.1) || (single && vowels.contains($0.0) && vowels.contains($0.1)) }
}

/// Исправление мелкой опечатки в набранном слове (знаки по краям сохраняются).
/// `correct` — вариант исправления для ядра слова или nil, если слово верное или вариантов нет.
func typoFix(_ typed: String, _ correct: (String) -> String?) -> String? {
    let chars = Array(typed)
    guard let first = chars.firstIndex(where: \.isLetter), let last = chars.lastIndex(where: \.isLetter) else { return nil }
    let core = String(chars[first...last])
    guard core.count >= 4, core.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" }),
          !core.allSatisfy({ !$0.isLetter || $0.isUppercase }), // аббревиатуры не трогаем
          let fixed = correct(core), fixed != core, !fixed.contains(" "), !dropsFirstLetter(core, fixed), !isOtherForm(core, fixed), typoLike(core, fixed),
          editDistance(core.lowercased(), fixed.lowercased()) <= (core.count >= 7 ? 2 : 1) else { return nil }
    return String(chars[..<first]) + fixed + String(chars[(last + 1)...])
}

/// «робо» → «обо»: проверка орфографии просто выбросила первую букву. Удвоенная («ппривет») - опечатка.
private func dropsFirstLetter(_ core: String, _ fixed: String) -> Bool {
    let c = Array(core.lowercased())
    return String(c.dropFirst()) == fixed.lowercased() && c[0] != c[1]
}

/// Неверная раскладка и опечатка сразу («ghbtdn» → «привет»): в текущей раскладке это не слово и не опечатка,
/// а в другой — опечатка. Только от 5 букв: короткое сочетание легко «исправить» во что угодно.
/// Исправленное слово должно найтись в словарях macOS: проверка орфографии принимает и бессмыслицу
/// вроде «пкфапфтф», а словарь находит только настоящие слова (в любой форме).
func layoutTypoFix(keys: [Int], current: Lang, _ l: Layouts) -> (text: String, target: Lang)? {
    let target = current.other
    let typed = text(keys, l.chars(current)), other = text(keys, l.chars(target))
    guard typed.count == keys.count, other.count == keys.count, other.filter(\.isLetter).count >= 5,
          !isWord(typed, current), !isAbbreviation(typed, current), typoFix(typed, lang: current) == nil,
          let fixed = typoFix(other, lang: target), inDictionaries(fixed) else { return nil }
    return (fixed, target)
}

/// Приставки для `derivedWord`: от длинных к коротким, чтобы «пере» проверялась раньше «пре».
private let ruPrefixes = ["недо", "пере", "пред", "раз", "рас", "без", "бес", "под", "над", "про", "при", "пре",
                          "от", "вы", "до", "за", "на", "об", "по", "из", "ис", "во", "со", "в", "с", "у", "о"]
private let nounEndings = ["ниями", "ниях", "нием", "ние", "ния", "нию", "нии", "ний"]

/// Настоящее слово, которого нет ни в проверке орфографии, ни в словарях: приставка к известному слову
/// («пере» + «установка») или существительное от глагола («сворачивание» от «сворачивать»). Не опечатка.
func derivedWord(_ word: String, _ lang: Lang) -> Bool {
    guard lang == .ru else { return false }
    let w = word.lowercased()
    for p in ruPrefixes where w.hasPrefix(p) {
        let rest = String(w.dropFirst(p.count))
        if rest.count >= 5, isWord(rest, .ru) { return true }
    }
    for e in nounEndings where w.hasSuffix(e) {
        let stem = w.dropLast(e.count)
        if stem.count >= 4, let v = stem.last, "аяе".contains(v), isWord(stem + "ть", .ru) { return true }
    }
    return false
}

/// Предлог слитно со словом: «приэтом» → «при этом». Только если целиком это не слово, а после предлога — слово.
private let ruPrepositions = ["через", "перед", "после", "около", "без", "для", "над", "под", "про", "при"]
func prepositionSplit(_ typed: String) -> String? {
    let chars = Array(typed)
    guard let first = chars.firstIndex(where: \.isLetter), let last = chars.lastIndex(where: \.isLetter) else { return nil }
    let core = String(chars[first...last])
    guard core.allSatisfy(\.isLetter), !isWord(core, .ru), !inDictionaries(core) else { return nil }
    for p in ruPrepositions where core.lowercased().hasPrefix(p) {
        let rest = String(core.dropFirst(p.count))
        guard rest.count >= 3, rest.first!.isLowercase, isWord(rest, .ru), inDictionaries(rest) else { continue }
        return String(chars[..<first]) + core.prefix(p.count) + " " + rest + String(chars[(last + 1)...])
    }
    return nil
}

func inDictionaries(_ word: String) -> Bool {
    let w = word.trimmingCharacters(in: .punctuationCharacters)
    return DCSCopyTextDefinition(nil, w as CFString, CFRange(location: 0, length: (w as NSString).length)) != nil
}

func typoFix(_ typed: String, lang: Lang) -> String? {
    guard !isAbbreviation(typed, lang) else { return nil } // «упак», «компл» — не опечатки
    if lang == .ru, let split = prepositionSplit(typed) { return split }
    return typoFix(typed) { core in
        // слово есть в словарях macOS (проверка орфографии не знает форм вроде «генерируется») — не опечатка
        guard !isWord(core, lang), !inDictionaries(core), !derivedWord(core, lang), let fixed = NSSpellChecker.shared.correction(
            forWordRange: NSRange(location: 0, length: (core as NSString).length), in: core,
            language: lang.rawValue, inSpellDocumentWithTag: 0) else { return nil }
        // проверка иногда предлагает вариант, которого сама не считает словом («пкфапфтф») — такой не берём
        // и вариант, которого нет в словарях macOS («аккаунтом» → «акаунтом»): жаргон проверка правит в бессмыслицу
        return isWord(fixed, lang) && inDictionaries(fixed) ? fixed : nil
    }
}

/// Курсор внутри кода Markdown: незакрытый блок ``` или незакрытая `…` в текущей строке.
/// `before` — текст перед курсором.
func insideCode(_ before: String) -> Bool {
    let blocks = before.components(separatedBy: "```")
    if blocks.count % 2 == 0 { return true } // нечётное число ``` — блок открыт
    let line = blocks.last!.split(separator: "\n", omittingEmptySubsequences: false).last ?? ""
    return line.filter { $0 == "`" }.count % 2 == 1
}

/// `field` — текст поля перед курсором (nil — поле его не отдаёт), `typed` — недавно набранное.
/// Редакторы с оформлением (Claude, Slack, Notion) превращают ``` + пробел в блок кода и убирают кавычки
/// из текста поля. Поэтому верим и набранному, если набранное после открывающей кавычки всё ещё стоит
/// в поле перед курсором: после отправки сообщения или очистки поля его там нет — защита снимается.
func insideCode(field: String?, typed: String) -> Bool {
    guard let field else { return insideCode(typed) }
    if insideCode(field) { return true }
    guard insideCode(typed), let mark = typed.lastIndex(of: "`") else { return false }
    let squeeze = { (s: Substring) in String(s.filter { !$0.isWhitespace }) }
    let after = squeeze(typed[typed.index(after: mark)...])
    return !squeeze(field[...]).isEmpty && squeeze(field[...]).hasSuffix(after)
}

/// Слово начато раньше, чем помнит буфер (клик, стрелка, Esc посреди слова его сбрасывают): в поле прямо перед
/// набранным стоит буква того же алфавита. `before` - текст поля перед курсором; он может отставать на пробел
/// и последнюю букву или уже содержать начало следующего слова.
func startsMidWord(_ before: String?, typed: String) -> Bool {
    guard let before, let first = typed.first(where: \.isLetter) else { return false }
    let near = before.suffix(typed.count + 12)
    for part in [typed[...], typed.dropLast()] where !part.isEmpty {
        guard let r = near.range(of: part, options: [.backwards, .caseInsensitive]) else { continue }
        let after = near[r.upperBound...]   // после слова - только пробел и начало следующего
        guard after.isEmpty || (part.count == typed.count && after.first!.isWhitespace && !after.dropFirst().contains(where: \.isWhitespace)),
              r.lowerBound > near.startIndex else { return false }
        let ch = near[near.index(before: r.lowerBound)]
        return ch.isLetter && ch.isASCII == first.isASCII
    }
    return false
}

/// В слове набран ` — оно открывает или закрывает код. Закрывающее слово проверяется уже после кавычки:
/// в поле кавычки парные (а поля с оформлением их и вовсе убирают), но само слово — ещё код.
func wordTouchesCode(_ typed: String) -> Bool { typed.contains("`") }

/// Курсор в блоке кода поля с оформлением: элемент под курсором или его предок (кроме самого поля,
/// оно последнее) — <code> (подроль AXCodeStyleGroup) или с классом про код (`<pre class="code-block">`).
func caretInCode(_ nodes: [(role: String, subrole: String, classes: [String])]) -> Bool {
    nodes.dropLast().contains { n in
        n.subrole == "AXCodeStyleGroup" || n.classes.contains { $0.lowercased().contains("code") }
    }
}

/// Поле — редактор кода на веб-странице (Monaco, CodeMirror, Ace): по классам элемента и его предков.
func isCodeEditor(_ classes: [String]) -> Bool {
    let markers = ["monaco-editor", "inputarea", "cm-content", "cm-editor", "CodeMirror", "ace_text-input", "ace_editor"]
    return classes.contains { c in markers.contains { c.hasPrefix($0) } }
}

/// Буфер набора: клавиши текущего слова и недавний текст (по нему узнаём ``` и `, если поле не отдаёт текст).
/// Где курсор после клика, стрелок или сочетаний с ⌘/⌃/⌥, неизвестно — тогда всё сбрасываем.
struct TypingState {
    enum Result { case none, wordEnd }
    private(set) var keys: [Int] = []   // encodeKey
    /// Раскладка, в которой было каждое нажатие: слово могут начать в одной, а закончить в другой.
    private(set) var langs: [Lang?] = []
    private(set) var recent = ""
    /// Язык слов текущей фразы — для слов, которые есть в обоих языках. Enter, клик, стрелки сбрасывают.
    var phraseLang: Lang?
    /// Клавиши предыдущего слова, если оно было неоднозначным и сразу за ним идёт текущее.
    private(set) var ambiguousPrev: [[Int]] = []
    /// Только что законченное слово — пока после пробела ничего не нажимали (для ручной правки клавишей
    /// исправления). Любая клавиша, клик, Enter, Backspace — забыть: курсор мог уйти.
    private(set) var lastWord: (keys: [Int], langs: [Lang?])?
    /// Знаки, набранные через ⌃⌥ сразу после слова («cegth» + ⌃⌥Б): слово проверяем на пробеле, знаки дописываем.
    private(set) var punctAfter = ""

    /// keyDown; `char` — символ в текущей раскладке; `modified` — с ⌘, ⌃ или ⌥.
    /// `.wordEnd` — пробел: проверить слово, затем `endWord()`.
    mutating func keyDown(code: Int, key: Int, char: Character?, modified: Bool, lang: Lang? = nil) -> Result {
        if code != 49 { lastWord = nil }
        if modified { reset(); return .none }
        switch code {
        case 49: return .wordEnd                                       // пробел
        case 51:                                                       // Backspace
            if keys.isEmpty { ambiguousPrev = [] }                     // стирают уже предыдущее слово
            if !punctAfter.isEmpty { punctAfter.removeLast() }
            else if !keys.isEmpty { keys.removeLast(); langs.removeLast() }
            if !recent.isEmpty { recent.removeLast() }
        case 36, 48:                                                   // Enter, Tab: не переключаем
            punctAfter = ""
            keys.removeAll()
            langs.removeAll()
            phraseLang = nil
            ambiguousPrev = []
            remember(code == 36 ? "\n" : "\t")
        case 0...50:
            if !punctAfter.isEmpty { punctAfter = ""; keys.removeAll(); langs.removeAll() } // «a,b» — уже не то слово
            keys.append(key)
            langs.append(lang)
            if let char { remember(String(char)) }
        default: reset()                                               // стрелки, Esc, F-клавиши…
        }
        return .none
    }

    /// `lang` — на каком языке оказалось слово (nil — не знаем, язык фразы прежний).
    /// `ambiguous` — слово есть в обоих языках: следующее слово может исправить и его.
    mutating func endWord(lang: Lang? = nil, ambiguous: Bool = false) {
        // цепочка неоднозначных подряд (не больше 4); знак после слова её рвёт — его не перенабрать
        ambiguousPrev = ambiguous && !keys.isEmpty && punctAfter.isEmpty ? Array((ambiguousPrev + [keys]).suffix(4)) : []
        punctAfter = ""
        lastWord = keys.isEmpty ? nil : (keys, langs)
        keys.removeAll()
        langs.removeAll()
        if let lang { phraseLang = lang }
        remember(" ")
    }

    /// Текущее слово перенабрано в другой раскладке (раннее переключение или его отмена): клавиши те же.
    mutating func wordConverted(to lang: Lang) { langs = Array(repeating: lang, count: keys.count) }

    /// Предыдущее слово перенабрали в другой раскладке — повторное нажатие вернёт обратно.
    mutating func lastWordConverted(to lang: Lang) {
        guard let w = lastWord else { return }
        lastWord = (w.keys, Array(repeating: lang, count: w.keys.count))
        phraseLang = lang
    }

    /// Знак набран сочетанием (⌃⌥Б → «,»): в слово не добавляем — клавиша Б при следующем пробеле
    /// прочиталась бы как буква, — но в недавний текст пишем, чтобы видеть пробел перед знаком.
    /// Сразу после слова знак запоминаем отдельно: слово проверим на пробеле и допишем знак как набран.
    mutating func punctTyped(_ ch: Character) {
        lastWord = nil
        remember(String(ch))
        if !keys.isEmpty { punctAfter.append(ch); return } // слово перед знаком — проверим на пробеле
        langs.removeAll()
        ambiguousPrev = []
    }

    /// Пробел перед только что набранным знаком убран — так же и в недавнем тексте. Сам знак из буфера
    /// слова убираем: иначе клавиша исправления после отмены перенабрала бы его как слово («,» → «^»).
    mutating func spaceBeforePunctFixed() {
        keys.removeAll()
        langs.removeAll()
        guard recent.count >= 2 else { return }
        let ch = recent.removeLast()
        if recent.last == " " { recent.removeLast() }
        recent.append(ch)
    }

    /// То же, когда за знаком уже набран пробел: «слово , » → «слово, ».
    mutating func spaceBeforePunctFixedLater() {
        guard recent.count >= 3, recent.hasSuffix(" ") else { return }
        recent.removeLast()
        spaceBeforePunctFixed()
        recent.append(" ")
        lastWord = nil   // «,» уже знак, а не слово — клавиша исправления его не перенаберёт
    }

    mutating func reset() {
        punctAfter = ""
        lastWord = nil
        keys.removeAll()
        langs.removeAll()
        recent = ""
        phraseLang = nil
        ambiguousPrev = []
    }

    private mutating func remember(_ s: String) {
        recent += s
        if recent.count > 4000 { recent.removeFirst(recent.count - 4000) }
    }
}

/// Отмена автозамены: первая — только вернуть набранное (случайная отмена не должна навсегда
/// блокировать слово), вторая для того же слова за 30 дней — запомнить в исключениях.
/// Хранится на диске (undo.txt: «слово<Tab>день первой отмены»), переживает перезапуск.
struct UndoMemory {
    private(set) var first: [String: String] = [:]

    init() {}

    init(text: String, today: String = dayString()) {
        for line in text.split(separator: "\n") {
            let p = line.split(separator: "\t").map(String.init)
            if p.count == 2, daysBetween(p[1], today) <= 30 { first[p[0]] = p[1] }
        }
    }

    var text: String { first.sorted { $0.key < $1.key }.map { "\($0.key)\t\($0.value)\n" }.joined() }

    /// true — пора добавить слово в исключения.
    mutating func undo(_ word: String, today: String = dayString()) -> Bool {
        let k = exceptionKey(word)
        if let d = first[k], daysBetween(d, today) <= 30 { first[k] = nil; return true }
        first[k] = today
        return false
    }
}

/// День «2026-12-14» — для сроков выученного (без часов: сроки в днях).
func dayString(_ date: Date = Date()) -> String {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    return f.string(from: date)
}

/// Дней от `a` до `b`; непонятная дата — 0 (не устарела).
func daysBetween(_ a: String, _ b: String) -> Int {
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "yyyy-MM-dd"
    guard let da = f.date(from: a), let db = f.date(from: b) else { return 0 }
    return Calendar(identifier: .gregorian).dateComponents([.day], from: da, to: db).day ?? 0
}

/// Системные «Замены текста» (Настройки → Клавиатура): набранное совпало с сокращением — фраза.
/// macOS делает их сама только в своих полях; в браузерах и Electron — Rasklad.
func textReplacement(_ word: String, _ items: [(shortcut: String, phrase: String)]) -> String? {
    let w = word.lowercased()
    guard !w.isEmpty else { return nil }
    return items.first { $0.shortcut.lowercased() == w && $0.phrase != word }?.phrase
}

/// Раскладка приложения — по языку первых слов фраз, с затуханием: одно слово не перевешивает привычку.
func appLangScore(_ old: Double, _ lang: Lang) -> Double { old * 0.8 + (lang == .ru ? 0.2 : -0.2) }
func appLang(_ score: Double) -> Lang? { score > 0.05 ? .ru : score < -0.05 ? .en : nil }

/// Личный словарь: слова, которых нет в системной проверке или в списках коротких (pr, git, gemma),
/// но пользователь набирает их в своей раскладке и не исправляет. С трёх раз за 30 дней — слово языка:
/// его не переключаем, а набранное в другой раскладке («зк») переключаем в него.
/// Файл personal.txt: «число<Tab>язык<Tab>слово<Tab>день». Не видели 180 дней — забыто; не больше 2000 слов.
struct PersonalWords {
    /// count — сколько раз, day — последний день, days — в скольких разных днях.
    struct Entry: Equatable { var count: Int; var day: String; var days: Int = 1 }
    private(set) var words: [Lang: [String: Entry]] = [.ru: [:], .en: [:]]
    static let limit = 2000

    init() {}

    init(text: String, today: String = dayString()) {
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: "\t").map(String.init)
            guard p.count == 4 || p.count == 5, let n = Int(p[0]), n > 0, let lang = Lang(rawValue: p[1]),
                  daysBetween(p[3], today) <= 180 else { continue }
            words[lang]![p[2]] = Entry(count: n, day: p[3], days: p.count == 5 ? Int(p[4]) ?? 1 : 1)
        }
    }

    var text: String {
        tr("# Личный словарь: сколько раз набрано без исправления, язык, слово, последний день, разных дней.\n"
           + "# Слово языка — с трёх раз не меньше чем в два дня. Строку можно удалить.\n",
           "# Personal words: times typed without correction, language, word, last day, distinct days.\n"
           + "# A word of that language from three uses on at least two days. Delete a line to forget it.\n")
        + [Lang.ru, .en].flatMap { lang in words[lang]!.sorted { $0.key < $1.key }
            .map { "\($0.value.count)\t\(lang.rawValue)\t\($0.key)\t\($0.value.day)\t\($0.value.days)\n" } }.joined()
    }

    /// Защита от случайной бессмыслицы: три раза, и не в один день.
    func knows(_ word: String, _ lang: Lang) -> Bool {
        guard let e = words[lang]![word.lowercased()] else { return false }
        return e.count >= 3 && e.days >= 2
    }

    mutating func see(_ word: String, _ lang: Lang, today: String = dayString()) {
        let k = word.lowercased()
        var e = words[lang]![k] ?? Entry(count: 0, day: today)
        if e.count < 3, daysBetween(e.day, today) > 30 { e = Entry(count: 0, day: today, days: 1) } // редкие не копятся
        if e.day != today { e.days += 1 }
        e.count += 1
        e.day = today
        words[lang]![k] = e
        let all = [Lang.ru, .en].flatMap { l in words[l]!.map { (l, $0.key, $0.value) } }
        guard all.count > Self.limit else { return }
        for (l, w, _) in all.sorted(by: { ($0.2.day, $0.2.count) < ($1.2.day, $1.2.count) }).prefix(all.count - Self.limit) {
            words[l]![w] = nil
        }
    }

    /// Слово перенабрали вручную — это не слово этого языка.
    mutating func forget(_ word: String) {
        for l in [Lang.ru, .en] { words[l]![word.lowercased()] = nil }
    }
}

/// Слова, которые пользователь пишет сам (личный словарь); KeyTap держит его в памяти.
var personalWords = PersonalWords()

/// Слово стоит запомнить в личный словарь: набрано буквами, его нет ни в проверке, ни в списках коротких,
/// и в другой раскладке оно тоже не слово (иначе его бы переключили).
func personalCandidate(typed: String, other: String, _ lang: Lang) -> Bool {
    let letters = typed.filter(\.isLetter).count
    let w = Array(typed.lowercased())
    let smash = w.count >= 4 && zip(w, w.dropFirst()).allSatisfy { $0 == $1 || neighborKeys($0, $1) } // asdf, фыва
    return (2...30).contains(letters) && typed.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" }) && !smash
        && !isAbbreviation(typed, lang) && !plainWord(typed, lang) && !plainWord(other, lang.other)
}

enum ForgetResult { case forgotten, notLearned, empty, failed }

/// Забыть слово из «Запомнить правописание». Только выученное пользователем: слово из словаря
/// (или которого нет вовсе) не трогаем — его нельзя «сломать» этой командой.
func forgetLearnedWord(_ raw: String) -> ForgetResult {
    let word = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty else { return .empty }
    let sc = NSSpellChecker.shared
    guard sc.hasLearnedWord(word) else { return .notLearned }
    sc.unlearnWord(word)
    return sc.hasLearnedWord(word) ? .failed : .forgotten
}

/// Fn/🌐: переключаем раскладку при нажатии — индикатор «РУ/A» у курсора показывается сразу и иначе
/// показал бы прежнюю. Если, пока Fn зажата, нажали другую клавишу или модификатор (Fn+стрелка, Fn+⌘) —
/// это сочетание, а не смена языка: `.cancel`, раскладку вернуть.
struct FnPress {
    enum Event { case down, cancel }
    private var held = false
    private static let fnBit: UInt64 = 0x800000
    private static let others: UInt64 = 0x40000 | 0x100000 | 0x80000 // ⌃ ⌘ ⌥

    mutating func flagsChanged(code: Int, flags: UInt64) -> Event? {
        if code == 63 {
            let down = flags & Self.fnBit != 0
            held = down && flags & Self.others == 0
            return held ? .down : nil
        }
        return other()
    }

    /// Клавиша, клик или другой модификатор: если Fn зажата и раскладку уже сменили — откат.
    mutating func other() -> Event? {
        guard held else { return nil }
        held = false
        return .cancel
    }
}

/// Ручная правка предыдущего слова (клавиша исправления сразу после пробела): перенабрать его
/// в другой раскладке. erase — слово и набранный после него пробел.
func lastWordConversion(keys: [Int], langs: [Lang?], _ l: Layouts) -> (erase: Int, text: String, target: Lang)? {
    guard !keys.isEmpty, let from = langs.last.flatMap({ $0 }) ?? l.current() else { return nil }
    let target = from.other
    let t = text(keys, l.chars(target))
    guard t.count == keys.count else { return nil }
    return (keys.count + 1, t, target)
}

/// Знаки, которые пишутся вплотную к слову; тире, открывающие скобки и кавычки — нет.
let closingPunctuation: Set<Character> = [",", ".", "!", "?", ":", ";", ")", "»", "”"]

/// Набран знак препинания, а перед ним ровно один пробел после буквы или цифры: «слово ,» — пробел лишний.
/// `recent` — текст до этого знака.
func spaceBeforePunct(recent: String, char: Character) -> Bool {
    guard closingPunctuation.contains(char), recent.last == " " else { return false }
    let beforeSpace = recent.dropLast().last
    return beforeSpace.map { $0.isLetter || $0.isNumber } ?? false
}

/// ⌃⌥ + клавиша, которая в английской раскладке даёт закрывающий знак (⌃⌥Б → «,», ⌃⌥Ю → «.») —
/// так ставят знаки английской раскладки, не переключаясь. `enChars` — таблица keycode*2+shift.
func modifiedPunct(code: Int, flags: UInt64, _ enChars: [Int: Character]) -> Character? {
    let ctrl: UInt64 = 0x40000, alt: UInt64 = 0x80000, cmd: UInt64 = 0x100000, shift: UInt64 = 0x20000
    guard flags & ctrl != 0, flags & alt != 0, flags & cmd == 0,
          let ch = enChars[code * 2 + (flags & shift != 0 ? 1 : 0)], closingPunctuation.contains(ch) else { return nil }
    return ch
}

/// Выученная замена: слово, которое вы перенабрали клавишей исправления после такого-то слова.
/// `count` — сколько раз так исправляли (1 — наблюдение, 2 и больше — правило); `prev` — предыдущее
/// слово (`phraseContext`), пусто — начало фразы.
struct LearnedRule: Equatable {
    var count: Int
    var target: Lang
    var prev: String
    var typed: String
    var fixed: String
    /// День последнего исправления или срабатывания; не срабатывало 90 дней — правило забыто.
    var used: String = dayString()
}

/// Файл learned.txt: строка «число<Tab>язык<Tab>предыдущее слово<Tab>набрано → стало», «^» — начало фразы.
/// Правило действует в своём окружении; замена, выученная в трёх разных окружениях, — везде.
/// Почта, домен, путь, число с точкой: «kostin.ds.pro», «a@b», «1.2» — точка, @ или / внутри. Знак в конце («gmail.») — нет.
func isAddress(_ s: String) -> Bool {
    let core = s.trimmingCharacters(in: .punctuationCharacters)
    return core.contains { "@/.".contains($0) }
}

struct LearnedRules {
    private(set) var rules: [LearnedRule] = []

    init() {}

    init(text: String, today: String = dayString()) {
        for line in text.split(separator: "\n") where !line.hasPrefix("#") {
            let p = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard p.count == 4 || p.count == 5, let n = Int(p[0]), n > 0, let lang = Lang(rawValue: p[1]) else { continue }
            let pair = p[3].components(separatedBy: " → ")
            let used = p.count == 5 ? p[4] : today   // строки 2.1.x без даты — с сегодняшнего дня
            guard pair.count == 2, pair[0].contains(where: \.isLetter), !pair[1].isEmpty, !isAddress(pair[1]), daysBetween(used, today) <= 90 else { continue }
            rules.append(LearnedRule(count: n, target: lang, prev: p[2] == "^" ? "" : p[2], typed: pair[0], fixed: pair[1],
                                     used: used))
        }
    }

    var text: String {
        tr("# Выученные замены: число исправлений, язык, предыдущее слово (^ — начало фразы), набрано → стало, день.\n"
           + "# С двух исправлений замена делается сама (не слово — с первого); 90 дней без дела — забыта; строку можно удалить.\n",
           "# Learned replacements: times corrected, language, previous word (^ = start of phrase), typed → result, day.\n"
           + "# Automatic from two corrections (one if the typed text is no word); forgotten after 90 idle days; delete a line to forget it.\n")
        + rules.map { "\($0.count)\t\($0.target.rawValue)\t\($0.prev.isEmpty ? "^" : $0.prev)\t\($0.typed) → \($0.fixed)\t\($0.used)\n" }.joined()
    }

    private func index(_ typed: String, _ target: Lang, _ prev: String) -> Int? {
        rules.firstIndex { $0.typed == typed && $0.target == target && $0.prev == prev }
    }

    mutating func observe(typed: String, fixed: String, target: Lang, prev: String, today: String = dayString()) {
        let t = typed.lowercased()
        guard t.contains(where: \.isLetter), !isAddress(fixed) else { return } // «]]]», почта и домены — не учимся
        if let i = index(t, target, prev) { rules[i].count += 1; rules[i].used = today }
        else { rules.append(LearnedRule(count: 1, target: target, prev: prev, typed: t, fixed: fixed.lowercased(), used: today)) }
    }

    /// Правило сработало — продлить срок всем записям этого слова.
    mutating func touch(typed: String, target: Lang, today: String = dayString()) {
        let t = typed.lowercased()
        for i in rules.indices where rules[i].typed == t && rules[i].target == target { rules[i].used = today }
    }

    /// Минус одно исправление; ноль — запись удаляется.
    mutating func forget(typed: String, target: Lang, prev: String) {
        guard let i = index(typed.lowercased(), target, prev) else { return }
        rules[i].count -= 1
        if rules[i].count <= 0 { rules.remove(at: i) }
    }

    /// Набранное не слово своего языка («зк», «пшерги») — правило с первого исправления и в любом окружении:
    /// ошибиться почти негде. Настоящее слово («нам» / yfv) — два исправления в одном окружении или три окружения.
    func matches(typed: String, target: Lang, prev: String) -> Bool {
        let t = typed.lowercased()
        let same = rules.filter { $0.typed == t && $0.target == target }
        if !same.isEmpty, t.count >= 2, !plainWord(t, target.other) { return true }
        return same.contains { $0.prev == prev && $0.count >= 2 } || Set(same.map(\.prev)).count >= 3
    }

    /// Есть ли вообще записи для этого слова — чтобы не считать окружение (проверка орфографии) зря.
    func knows(typed: String, target: Lang) -> Bool {
        let t = typed.lowercased()
        return rules.contains { $0.typed == t && $0.target == target }
    }
}

/// Слово перед текущим в недавнем тексте: отбросить `skipping` последних символов (текущее слово, пробел),
/// дальше нужен пробел и перед ним слово. Знак, новая строка, начало текста — начало фразы (пусто).
/// В слово входят и клавиши, дающие буквы в русской раскладке ([ ] ' ` ;), но не , и . — это обычно знаки.
func previousWord(in recent: String, skipping: Int) -> String {
    var s = Substring(recent).dropLast(skipping)
    guard s.last == " " else { return "" }
    s.removeLast()
    let run = s.reversed().prefix { $0.isLetter || $0.isNumber || "[]'`;".contains($0) }
    return String(run.reversed())
}

/// Окружение не зависит от раскладки: «фззду» и «apple» — одно и то же «apple». Читаем клавиши в обеих
/// раскладках и берём то, что слово: сначала в алфавите, которым набрано («в», не «d»), иначе английское прочтение.
/// Короткие решаем по спискам частых слов: одиночные буквы проверка орфографии принимает все.
func phraseContext(_ word: String, _ l: Layouts) -> String {
    let w = word.lowercased()
    guard !w.isEmpty else { return "" }
    let inv = { (lang: Lang) in Dictionary(l.chars(lang).map { ($1, $0) }, uniquingKeysWith: min) }
    let en = inv(.en), ru = inv(.ru)
    let keys = w.compactMap { ch -> Int? in
        guard let idx = en[ch] ?? ru[ch] else { return nil }
        return encodeKey(code: idx / 2, shift: idx % 2 == 1, caps: false)
    }
    guard keys.count == w.count else { return w }
    let enText = text(keys, l.chars(.en)), ruText = text(keys, l.chars(.ru))
    let ownRu = w.contains { ("а"..."я").contains($0) || $0 == "ё" }
    for (t, lang) in ownRu ? [(ruText, Lang.ru), (enText, .en)] : [(enText, .en), (ruText, .ru)] where plainWord(t, lang) {
        return t
    }
    return enText
}
