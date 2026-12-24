import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Supported keyboard languages across Latin, Cyrillic, and Arabic scripts.
/// English remains the default and retains its exact legacy resource names and behavior.
enum KeyboardLanguage: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case english = "en"
    case spanish = "es"
    case french = "fr"
    case german = "de"
    case portuguese = "pt"
    case italian = "it"
    case russian = "ru"
    case arabic = "ar"
    case turkish = "tr"
    case indonesian = "id"

    var id: String { rawValue }

    /// Maps a BCP-47 language identifier (for example, "es-MX", "pt_BR", "ar-EG", "in-ID")
    /// to a supported keyboard language.
    static func matching(languageIdentifier: String) -> KeyboardLanguage? {
        let normalized = languageIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "_", with: "-")
        guard let code = normalized.split(separator: "-").first else { return nil }
        if code == "in" { return .indonesian }
        return KeyboardLanguage(rawValue: String(code))
    }

    /// Returns the first supported language from the user's preferred iOS languages, falling back to English.
    static func systemDefault(preferredLanguages: [String] = Locale.preferredLanguages) -> KeyboardLanguage {
        for identifier in preferredLanguages {
            if let match = matching(languageIdentifier: identifier) {
                return match
            }
        }
        return .english
    }

    /// Returns all supported languages found in the user's preferred iOS languages list, in priority order.
    static func systemEnabledLanguages(preferredLanguages: [String] = Locale.preferredLanguages) -> [KeyboardLanguage] {
        var result = [KeyboardLanguage]()
        for identifier in preferredLanguages {
            if let match = matching(languageIdentifier: identifier), !result.contains(match) {
                result.append(match)
            }
        }
        return result.isEmpty ? [.english] : result
    }

    var nativeName: String {
        switch self {
        case .english: "English"
        case .spanish: "Español"
        case .french: "Français"
        case .german: "Deutsch"
        case .portuguese: "Português"
        case .italian: "Italiano"
        case .russian: "Русский"
        case .arabic: "العربية"
        case .turkish: "Türkçe"
        case .indonesian: "Bahasa Indonesia"
        }
    }

    var englishName: String {
        switch self {
        case .english: "English"
        case .spanish: "Spanish"
        case .french: "French"
        case .german: "German"
        case .portuguese: "Portuguese"
        case .italian: "Italian"
        case .russian: "Russian"
        case .arabic: "Arabic"
        case .turkish: "Turkish"
        case .indonesian: "Indonesian"
        }
    }

    var shortCode: String {
        rawValue.uppercased()
    }

    var layoutName: String {
        switch self {
        case .english, .portuguese, .italian, .turkish, .indonesian: "QWERTY"
        case .spanish: "QWERTY + Ñ"
        case .french: "AZERTY"
        case .german: "QWERTZ"
        case .russian: "ЙЦУКЕН"
        case .arabic: "العربية · RTL"
        }
    }

    var localeIdentifier: String {
        switch self {
        case .english: "en_US"
        case .spanish: "es_ES"
        case .french: "fr_FR"
        case .german: "de_DE"
        case .portuguese: "pt_BR"
        case .italian: "it_IT"
        case .russian: "ru_RU"
        case .arabic: "ar_SA"
        case .turkish: "tr_TR"
        case .indonesian: "id_ID"
        }
    }

    var speechLocaleIdentifier: String {
        switch self {
        case .english: "en-US"
        case .spanish: "es-ES"
        case .french: "fr-FR"
        case .german: "de-DE"
        case .portuguese: "pt-BR"
        case .italian: "it-IT"
        case .russian: "ru-RU"
        case .arabic: "ar-SA"
        case .turkish: "tr-TR"
        case .indonesian: "id-ID"
        }
    }

    var textCheckerLanguage: String {
        switch self {
        case .english: "en_US"
        case .spanish: "es"
        case .french: "fr"
        case .german: "de"
        case .portuguese: "pt_BR"
        case .italian: "it"
        case .russian: "ru"
        case .arabic: "ar"
        case .turkish: "tr"
        case .indonesian: "id"
        }
    }

    var locale: Locale { Locale(identifier: localeIdentifier) }
    var speechLocale: Locale { Locale(identifier: speechLocaleIdentifier) }
    var isRightToLeft: Bool { self == .arabic }
    var hasCase: Bool { self != .arabic }
    var allowsApostropheInWords: Bool { self == .english || self == .french || self == .italian }
    var preservesCapitalizationInLexicon: Bool { self == .german }
    var usesTurkishCase: Bool { self == .turkish }

    /// Bundled resource base names. English keeps its original filenames untouched.
    var vocabularyResource: String {
        self == .english ? "English" : "Words_\(rawValue)"
    }

    var contextModelResource: String {
        self == .english ? "ContextModel" : "ContextModel_\(rawValue)"
    }

    var predictorResource: String {
        self == .english ? "EnglishPredictor" : "Predictor_\(rawValue)"
    }

    var swipeModelResource: String {
        self == .english ? "SwipeModel" : "SwipeModel_\(rawValue)"
    }

    var emojiOverlayResource: String? {
        self == .english ? nil : "Emoji_\(rawValue)"
    }

    /// Three letter rows for the primary letters layer (excluding the optional number row).
    var letterRows: [String] {
        switch self {
        case .english, .portuguese, .italian, .turkish, .indonesian:
            ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        case .spanish:
            ["qwertyuiop", "asdfghjklñ", "zxcvbnm"]
        case .french:
            ["azertyuiop", "qsdfghjklm", "wxcvbn'"]
        case .german:
            ["qwertzuiop", "asdfghjkl", "yxcvbnm"]
        case .russian:
            ["йцукенгшщзх", "фывапролджэ", "ячсмитьбю"]
        case .arabic:
            ["ضصثقفغعهخحج", "شسيبلاتنمكط", "ذءرىةوزظد"]
        }
    }

    /// Optional shifted letter rows for scripts without case (Arabic hamza and harakat).
    /// Stored as explicit per-key strings so combining marks never merge into one grapheme cluster.
    var shiftedLetterRows: [[String]]? {
        guard self == .arabic else { return nil }
        return [
            ["\u{064B}", "\u{064C}", "\u{064D}", "\u{064E}", "\u{064F}", "\u{0650}", "\u{0652}", "\u{0651}", "\u{0640}", "«", "»"],
            ["أ", "إ", "آ", "ؤ", "ئ", "ل", "ا", "ى", "ة", "ك", "ط"],
            ["ذ", "ء", "ر", "؟", "،", "؛", "و", "ز", "ظ"]
        ]
    }

    var columnCount: Int {
        letterRows.map(\.count).max() ?? 10
    }

    var splitHalfColumns: Int {
        columnCount > 10 ? 6 : 5
    }

    var commaKey: String {
        self == .arabic ? "،" : ","
    }

    var commaAlternate: String {
        self == .arabic ? "؛" : "/"
    }

    var periodPicker: [[String]] {
        switch self {
        case .spanish:
            [
                ["(", ")", "/", "-", "¡", "¿"],
                ["…", "\"", "'", ",", "?", "!"]
            ]
        case .french, .russian:
            [
                ["«", "»", "/", "-", ":", ";"],
                ["…", "\"", "'", ",", "?", "!"]
            ]
        case .german:
            [
                ["„", "“", "/", "-", ":", ";"],
                ["…", "\"", "'", ",", "?", "!"]
            ]
        case .arabic:
            [
                ["(", ")", "/", "-", ":", "؛"],
                ["…", "\"", "'", "،", "؟", "!"]
            ]
        default:
            [
                ["(", ")", "/", "-", ":", ";"],
                ["…", "\"", "'", ",", "?", "!"]
            ]
        }
    }

    /// Positional Pixel-style alternate symbols matching MonkeyBoard's muscle memory.
    private static let positionalAlternates: [[String]] = [
        ["%", "\\", "|", "=", "[", "]", "<", ">", "{", "}", "~"],
        ["@", "#", "$", "_", "&", "-", "+", "(", ")", "/", "^"],
        ["*", "\"", "'", ":", ";", "!", "?", "`", "~"]
    ]

    /// Diacritics or script variants offered alongside the printed alternate symbol on hold.
    private var letterVariants: [String: [String]] {
        switch self {
        case .english, .indonesian:
            [:]
        case .spanish:
            [
                "a": ["á", "à", "ä"],
                "e": ["é", "è", "ë"],
                "i": ["í", "ì", "ï"],
                "o": ["ó", "ò", "ö"],
                "u": ["ú", "ü", "ù"],
                "n": ["ñ"]
            ]
        case .french:
            [
                "e": ["é", "è", "ê", "ë"],
                "a": ["à", "â", "æ", "ä"],
                "c": ["ç"],
                "u": ["ù", "û", "ü"],
                "o": ["ô", "œ", "ö"],
                "i": ["î", "ï"],
                "y": ["ÿ"]
            ]
        case .german:
            [
                "a": ["ä", "à", "á"],
                "o": ["ö", "ò", "ó"],
                "u": ["ü", "ù", "ú"],
                "s": ["ß"]
            ]
        case .portuguese:
            [
                "a": ["á", "ã", "â", "à"],
                "e": ["é", "ê", "è"],
                "i": ["í", "ì"],
                "o": ["ó", "õ", "ô", "ò"],
                "u": ["ú", "ü", "ù"],
                "c": ["ç"]
            ]
        case .italian:
            [
                "a": ["à", "á"],
                "e": ["è", "é"],
                "i": ["ì", "í", "î"],
                "o": ["ò", "ó"],
                "u": ["ù", "ú"]
            ]
        case .russian:
            [
                "е": ["ё"],
                "ь": ["ъ"]
            ]
        case .arabic:
            [
                "ا": ["أ", "إ", "آ", "ٱ"],
                "ي": ["ئ", "ى"],
                "و": ["ؤ"],
                "ة": ["ه"],
                "ه": ["ة"],
                "ء": ["ئ", "ؤ"],
                "ل": ["لا", "لأ", "لإ"]
            ]
        case .turkish:
            [
                "c": ["ç"],
                "g": ["ğ"],
                "i": ["ı", "î"],
                "o": ["ö", "ô"],
                "s": ["ş"],
                "u": ["ü", "û"]
            ]
        }
    }

    #if canImport(UIKit)
    /// Returns the hold configuration for a key on the letters layer of this language.
    func hold(for key: Key, row: Int? = nil, columnIndex: Int? = nil) -> Key.Hold? {
        guard case let .text(value) = key else { return nil }
        if value == "." {
            return Key.Hold(symbol: "…", picker: periodPicker)
        }
        if value == "," || value == "،" {
            return Key.Hold(symbol: commaAlternate)
        }
        let symbol: String?
        if self == .english {
            symbol = key.alternate
        } else if let row, let col = columnIndex,
                  Self.positionalAlternates.indices.contains(row),
                  Self.positionalAlternates[row].indices.contains(col) {
            symbol = Self.positionalAlternates[row][col]
        } else {
            symbol = positionalAlternate(for: value) ?? key.alternate
        }
        guard let symbol else { return nil }
        if let variants = letterVariants[value], !variants.isEmpty {
            return Key.Hold(symbol: symbol, picker: [[symbol] + variants], defaultSelection: (0, 0))
        }
        return Key.Hold(symbol: symbol)
    }
    #endif

    private func positionalAlternate(for keyText: String) -> String? {
        for (r, rowStr) in letterRows.enumerated() {
            for (c, ch) in rowStr.enumerated() where String(ch) == keyText {
                if Self.positionalAlternates.indices.contains(r),
                   Self.positionalAlternates[r].indices.contains(c) {
                    return Self.positionalAlternates[r][c]
                }
            }
        }
        return nil
    }

    /// Locale-aware lowercasing (preserving Turkish İ -> i and I -> ı).
    func lowercased(_ text: String) -> String {
        usesTurkishCase ? text.lowercased(with: locale) : text.lowercased()
    }

    /// Locale-aware uppercasing (preserving Turkish i -> İ and ı -> I).
    func uppercased(_ text: String) -> String {
        usesTurkishCase ? text.uppercased(with: locale) : text.uppercased()
    }

    /// Uppercases the first character using the language's locale.
    func capitalizedFirst(_ text: String) -> String {
        guard let first = text.first else { return text }
        return uppercased(String(first)) + text.dropFirst()
    }

    /// Compiled fast alphabet lookup for this language.
    var alphabet: KeyboardAlphabet {
        KeyboardAlphabet.cached(for: self)
    }

    /// Fallback next-word suggestions used only when models are unavailable.
    var fallbackFollowing: [String: [String]] {
        switch self {
        case .english:
            [
                "i": ["am", "have", "will"], "i'm": ["going", "not", "in"], "can": ["you", "we", "I"],
                "thank": ["you", "everyone", "them"], "let": ["me", "us", "it"], "see": ["you", "the", "if"],
                "on": ["the", "my", "a"], "in": ["the", "a", "my"], "how": ["are", "do", "about"],
                "we": ["can", "are", "should"], "you": ["can", "are", "have"], "to": ["the", "be", "do"],
                "good": ["morning", "night", "luck"], "at": ["the", "home", "work"], "what": ["is", "do", "a"],
                "have": ["a", "to", "been"], "are": ["you", "we", "the"], "let's": ["meet", "go", "do"]
            ]
        case .spanish:
            [
                "hola": ["como", "qué", "todos"], "buenos": ["días", "aires"], "buenas": ["noches", "tardes"],
                "muchas": ["gracias", "veces", "cosas"], "por": ["favor", "qué", "eso"],
                "en": ["el", "la", "un"], "de": ["la", "los", "un"], "que": ["no", "se", "te"],
                "no": ["se", "te", "me"], "estoy": ["bien", "en", "aquí"], "vamos": ["a", "al", "con"]
            ]
        case .french:
            [
                "je": ["suis", "vais", "ne"], "tu": ["es", "vas", "as"], "il": ["est", "a", "va"],
                "nous": ["sommes", "avons", "allons"], "vous": ["êtes", "avez", "pouvez"],
                "merci": ["beaucoup", "bien", "pour"], "bonjour": ["tout", "à", "je"],
                "c'est": ["un", "une", "pas"], "dans": ["le", "la", "les"], "pour": ["le", "la", "vous"]
            ]
        case .german:
            [
                "ich": ["bin", "habe", "kann"], "wir": ["sind", "haben", "können"], "du": ["bist", "hast", "kannst"],
                "es": ["ist", "gibt", "war"], "das": ["ist", "war", "kann"], "in": ["der", "den", "einem"],
                "guten": ["Morgen", "Tag", "Abend"], "vielen": ["Dank", "Leuten", "Fällen"]
            ]
        case .portuguese:
            [
                "eu": ["estou", "vou", "tenho"], "você": ["está", "vai", "pode"], "bom": ["dia", "trabalho", "fim"],
                "boa": ["noite", "tarde", "sorte"], "muito": ["obrigado", "bem", "bom"],
                "não": ["sei", "posso", "tem"], "em": ["um", "uma", "casa"], "para": ["o", "a", "você"]
            ]
        case .italian:
            [
                "ciao": ["come", "a", "tutti"], "buon": ["giorno", "lavoro", "viaggio"],
                "grazie": ["mille", "mille!", "per"], "non": ["so", "posso", "ho"],
                "sono": ["qui", "in", "molto"], "che": ["cosa", "non", "sei"], "per": ["favore", "la", "il"]
            ]
        case .russian:
            [
                "привет": ["как", "я", "мы"], "как": ["дела", "ты", "вы"], "доброе": ["утро", "время"],
                "спасибо": ["большое", "за", "тебе"], "я": ["не", "буду", "хочу"], "мы": ["не", "будем", "можем"],
                "не": ["знаю", "могу", "буду"], "в": ["этом", "том", "доме"]
            ]
        case .arabic:
            [
                "السلام": ["عليكم"], "صباح": ["الخير", "النور"], "مساء": ["الخير", "النور"],
                "كيف": ["حالك", "حالكم", "يمكن"], "شكرا": ["لك", "جزيلا", "لكم"],
                "في": ["هذا", "هذه", "البيت"], "من": ["فضلك", "أجل", "هذا"], "لا": ["أعلم", "أعرف", "بأس"]
            ]
        case .turkish:
            [
                "merhaba": ["nasılsın", "ben", "arkadaşlar"], "günaydın": ["nasılsın", "herkese"],
                "çok": ["güzel", "teşekkür", "iyi"], "teşekkür": ["ederim", "ediyorum"],
                "ben": ["de", "bir", "şimdi"], "bu": ["bir", "çok", "gün"], "ne": ["zaman", "kadar", "var"]
            ]
        case .indonesian:
            [
                "selamat": ["pagi", "siang", "malam"], "terima": ["kasih"], "apa": ["kabar", "yang", "kamu"],
                "saya": ["tidak", "akan", "sudah"], "tidak": ["ada", "bisa", "tahu"],
                "di": ["rumah", "sini", "mana"], "untuk": ["itu", "kamu", "kita"]
            ]
        }
    }

    /// High-confidence automatic substitutions for each language (omitted apostrophes, common typos, diacritics).
    var substitutions: [String: String] {
        switch self {
        case .english:
            [
                "te": "the", "teh": "the", "thsi": "this", "adn": "and", "alot": "a lot",
                "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't",
                "wont": "won't", "isnt": "isn't", "arent": "aren't", "doesnt": "doesn't",
                "didnt": "didn't", "youre": "you're", "youd": "you'd", "youll": "you'll", "youve": "you've",
                "theyre": "they're", "theyd": "they'd", "theyll": "they'll", "theyve": "they've",
                "weve": "we've", "hes": "he's", "shes": "she's", "thats": "that's", "thatll": "that'll",
                "theres": "there's", "whats": "what's", "heres": "here's", "whos": "who's", "hows": "how's",
                "itll": "it'll", "aint": "ain't", "wheres": "where's", "whens": "when's",
                "wouldve": "would've", "couldve": "could've", "shouldve": "should've",
                "mightve": "might've", "mustve": "must've", "neednt": "needn't",
                "therell": "there'll", "whatll": "what'll", "wholl": "who'll", "yall": "y'all",
                "wouldnt": "wouldn't", "couldnt": "couldn't", "shouldnt": "shouldn't", "mustnt": "mustn't",
                "wasnt": "wasn't", "werent": "weren't", "hasnt": "hasn't", "havent": "haven't", "hadnt": "hadn't"
            ]
        case .spanish:
            [
                "tambien": "también", "manana": "mañana", "despues": "después", "aqui": "aquí",
                "asi": "así", "dia": "día", "dias": "días", "todavia": "todavía", "algun": "algún",
                "ningun": "ningún", "quiza": "quizá", "quizas": "quizás", "ademas": "además",
                "rapido": "rápido", "facil": "fácil", "dificil": "difícil", "ultimo": "último",
                "numero": "número", "telefono": "teléfono", "musica": "música", "pelicula": "película",
                "sabado": "sábado", "miercoles": "miércoles", "espanol": "español", "espana": "España"
            ]
        case .french:
            [
                "cest": "c'est", "jai": "j'ai", "nest": "n'est", "sest": "s'est", "quest": "qu'est",
                "quil": "qu'il", "quelle": "qu'elle", "dun": "d'un", "dune": "d'une",
                "aujourdhui": "aujourd'hui", "sil": "s'il", "peutetre": "peut-être",
                "ca": "ça", "deja": "déjà", "tres": "très", "apres": "après", "etre": "être",
                "ete": "été", "francais": "français", "garcon": "garçon", "voila": "voilà",
                "meme": "même", "bientot": "bientôt", "plutot": "plutôt", "hopital": "hôpital",
                "hotel": "hôtel", "idee": "idée", "annee": "année", "journee": "journée", "soiree": "soirée"
            ]
        case .german:
            [
                "fuer": "für", "fur": "für", "uber": "über", "ueber": "über", "konnen": "können",
                "koennen": "können", "mussen": "müssen", "muessen": "müssen", "mochte": "möchte",
                "moechte": "möchte", "naturlich": "natürlich", "natuerlich": "natürlich",
                "gluck": "Glück", "glueck": "Glück", "schon": "schön", "schoen": "schön",
                "groesser": "größer", "grosser": "größer", "strasse": "Straße", "heisst": "heißt",
                "weiss": "weiß", "zuruck": "zurück", "zurueck": "zurück", "spater": "später",
                "spaeter": "später", "wahr": "wahr", "grusse": "Grüße", "gruesse": "Grüße"
            ]
        case .portuguese:
            [
                "nao": "não", "voce": "você", "voces": "vocês", "tambem": "também", "ja": "já",
                "entao": "então", "ate": "até", "so": "só", "estao": "estão", "sao": "são",
                "irmao": "irmão", "coracao": "coração", "informacao": "informação", "atencao": "atenção",
                "situacao": "situação", "alguem": "alguém", "ninguem": "ninguém", "porem": "porém",
                "facil": "fácil", "dificil": "difícil", "rapido": "rápido", "ultimo": "último",
                "numero": "número", "sabado": "sábado", "manha": "manhã", "portugues": "português"
            ]
        case .italian:
            [
                "perche": "perché", "piu": "più", "cosi": "così", "gia": "già", "puo": "può",
                "cio": "ciò", "pero": "però", "citta": "città", "universita": "università",
                "verita": "verità", "liberta": "libertà", "felicita": "felicità", "caffe": "caffè",
                "lunedi": "lunedì", "martedi": "martedì", "mercoledi": "mercoledì",
                "giovedi": "giovedì", "venerdi": "venerdì", "poiche": "poiché", "finche": "finché"
            ]
        case .russian:
            [
                "еще": "ещё", "все": "всё", "ее": "её", "привет": "привет",
                "хорошо": "хорошо", "сейчас": "сейчас"
            ]
        case .arabic:
            [
                "انا": "أنا", "انت": "أنت", "ان": "أن", "الى": "إلى", "او": "أو",
                "ايضا": "أيضا", "اهلا": "أهلا", "انشاء": "إنشاء",
                "اكثر": "أكثر", "افضل": "أفضل", "احمد": "أحمد", "اريد": "أريد", "احب": "أحب"
            ]
        case .turkish:
            [
                "tesekkur": "teşekkür", "tesekkurler": "teşekkürler", "guzel": "güzel",
                "icin": "için", "degil": "değil", "cok": "çok", "simdi": "şimdi",
                "gunaydin": "günaydın", "turkiye": "Türkiye", "turkce": "Türkçe",
                "nasil": "nasıl", "nasilsin": "nasılsın", "gorusuruz": "görüşürüz",
                "ozur": "özür", "buyuk": "büyük", "kucuk": "küçük", "cunku": "çünkü",
                "baska": "başka", "soyle": "söyle", "ogrenmek": "öğrenmek"
            ]
        case .indonesian:
            [
                "yg": "yang", "tdk": "tidak", "dgn": "dengan", "utk": "untuk", "dlm": "dalam",
                "sdh": "sudah", "blm": "belum", "bgt": "banget", "bkn": "bukan", "sm": "sama",
                "krn": "karena", "tp": "tapi", "jg": "juga", "sy": "saya", "ak": "aku"
            ]
        }
    }

    /// Words where both the bare and accented/apostrophe spelling are valid and require context.
    var ambiguousDiacriticPairs: [String: String] {
        switch self {
        case .english:
            ["ill": "I'll", "id": "I'd", "lets": "let's", "its": "it's", "well": "we'll", "were": "we're", "wed": "we'd"]
        case .spanish:
            ["esta": "está", "si": "sí", "se": "sé", "de": "dé", "te": "té", "que": "qué", "como": "cómo", "donde": "dónde", "cuando": "cuándo", "quien": "quién", "cual": "cuál", "mas": "más", "tu": "tú", "el": "él", "mi": "mí", "solo": "sólo", "este": "esté"]
        case .french:
            ["a": "à", "ou": "où", "la": "là", "des": "dès", "du": "dû", "sur": "sûr", "mur": "mûr"]
        case .german:
            ["schon": "schön", "konnte": "könnte", "wurde": "würde", "hatte": "hätte", "ware": "wäre", "uber": "über"]
        case .portuguese:
            ["e": "é", "esta": "está", "ate": "até", "pais": "país", "pode": "pôde", "por": "pôr", "tem": "têm", "vem": "vêm"]
        case .italian:
            ["e": "è", "si": "sì", "la": "là", "li": "lì", "da": "dà", "ne": "né", "se": "sé", "te": "tè"]
        case .russian:
            ["все": "всё", "еще": "ещё", "ее": "её", "узнаем": "узнаём"]
        case .arabic:
            ["ان": "أن", "او": "أو", "الى": "إلى", "انا": "أنا"]
        case .turkish:
            ["kar": "kâr", "hala": "hâlâ", "oldu": "öldü", "uc": "üç", "gore": "göre"]
        case .indonesian:
            [:]
        }
    }

    /// Returns true if a scalar is a valid letter for this language's script.
    func isLanguageLetter(_ ch: Character) -> Bool {
        alphabet.keyIndex(for: ch) != nil || (allowsApostropheInWords && (ch == "'" || ch == "’"))
    }
}

/// Fast, immutable character-to-key-index mapping and layout geometry for a KeyboardLanguage.
/// Every supported language maps to at most 32 base keys so UInt32 / UInt64 bitmasks remain O(1).
struct KeyboardAlphabet: Sendable {
    let language: KeyboardLanguage
    /// Base key characters in deterministic order (0..<count, where count <= 32).
    let keys: [Character]
    let count: Int
    /// Normalized layout coordinates (x in 0..<cols, y in 0..<3) matching KeyboardLayout.
    let coordinates: [(x: Double, y: Double)]
    /// Adjacent key indices within Euclidean distance 1.45 on this language's layout.
    let adjacentKeys: [[Int]]
    /// Indices of keys on the bottom letter row (used for accidental-key-instead-of-space splits).
    let bottomRowIndices: Set<Int>
    /// Direct lookup table for ASCII bytes (0..<128); -1 means not mapped.
    private let asciiMap: [Int8]
    /// Lookup table for non-ASCII Unicode scalars (lowercased or uppercase or accented variants).
    private let unicodeMap: [UInt32: UInt8]
    /// Multi-key expansions for ligatures / digraph letters (e.g. ß -> ss, œ -> oe, æ -> ae).
    private let multiKeyExpansions: [UInt32: [UInt8]]
    /// Secondary folded character map for diacritic-stripped comparison (e.g. Spanish ñ -> n).
    private let asciiFoldMap: [UInt32: String]

    private static let cache: [KeyboardLanguage: KeyboardAlphabet] = {
        var result = [KeyboardLanguage: KeyboardAlphabet]()
        for language in KeyboardLanguage.allCases {
            result[language] = KeyboardAlphabet(language: language)
        }
        return result
    }()

    static func cached(for language: KeyboardLanguage) -> KeyboardAlphabet {
        cache[language]!
    }

    init(language: KeyboardLanguage) {
        self.language = language
        let rows = language.letterRows
        let cols = Double(language.columnCount)

        // For English, preserve exact a=0...z=25 ordering so legacy MKS1 SwipeModel
        // and all English index expectations match byte-for-byte.
        var orderedKeys = [Character]()
        var keyPositions = [Character: (x: Double, y: Double)]()
        var bottomChars = Set<Character>()

        for (rowIndex, rowStr) in rows.enumerated() {
            let chars = Array(rowStr)
            let rowInset = (cols - Double(chars.count)) / 2.0
            for (colIndex, ch) in chars.enumerated() {
                guard ch.isLetter else { continue }
                let x = rowInset + Double(colIndex) + 0.5
                let y = Double(rowIndex) + 0.5
                keyPositions[ch] = (x, y)
                if rowIndex == rows.count - 1 { bottomChars.insert(ch) }
            }
        }

        if language == .english {
            for scalar in UInt32(97)...UInt32(122) {
                orderedKeys.append(Character(UnicodeScalar(scalar)!))
            }
        } else if language == .spanish {
            for scalar in UInt32(97)...UInt32(122) {
                orderedKeys.append(Character(UnicodeScalar(scalar)!))
            }
            orderedKeys.append("ñ")
        } else if language.letterRows[0].first?.isASCII == true {
            // Latin layouts (French AZERTY, German QWERTZ, Portuguese, Italian, Turkish, Indonesian)
            // all keep a=0...z=25 indices while using their language's exact layout coordinates!
            for scalar in UInt32(97)...UInt32(122) {
                orderedKeys.append(Character(UnicodeScalar(scalar)!))
            }
        } else {
            // Non-Latin scripts (Russian Cyrillic, Arabic): row-major order on the keyboard.
            for rowStr in rows {
                for ch in rowStr where ch.isLetter {
                    if !orderedKeys.contains(ch) {
                        orderedKeys.append(ch)
                    }
                }
            }
        }

        precondition(orderedKeys.count <= 32, "Alphabet size \(orderedKeys.count) exceeds 32-key bitmask limit")
        self.keys = orderedKeys
        self.count = orderedKeys.count

        var coords = [(x: Double, y: Double)]()
        var charToIdx = [Character: UInt8]()
        var bottomSet = Set<Int>()
        for (i, ch) in orderedKeys.enumerated() {
            charToIdx[ch] = UInt8(i)
            coords.append(keyPositions[ch] ?? (0, 0))
            if bottomChars.contains(ch) { bottomSet.insert(i) }
        }
        self.coordinates = coords
        self.bottomRowIndices = bottomSet

        var adj = Array(repeating: [Int](), count: orderedKeys.count)
        for i in 0..<orderedKeys.count {
            for j in 0..<orderedKeys.count where i != j {
                let dx = coords[i].x - coords[j].x
                let dy = coords[i].y - coords[j].y
                if hypot(dx, dy) <= 1.45 {
                    adj[i].append(j)
                }
            }
        }
        self.adjacentKeys = adj

        var ascii = Array(repeating: Int8(-1), count: 128)
        var uni = [UInt32: UInt8]()
        var multi = [UInt32: [UInt8]]()
        var fold = [UInt32: String]()

        func register(_ ch: Character, to idx: UInt8) {
            for variant in [String(ch), language.uppercased(String(ch)), language.lowercased(String(ch))] {
                guard variant.unicodeScalars.count == 1, let s = variant.unicodeScalars.first else { continue }
                if s.value < 128 {
                    ascii[Int(s.value)] = Int8(idx)
                } else {
                    uni[s.value] = idx
                }
            }
        }

        for (i, ch) in orderedKeys.enumerated() {
            register(ch, to: UInt8(i))
        }

        // Register language-specific diacritics, case variants, and script equivalents.
        func mapVariant(_ chars: String, to base: Character, foldTo: String? = nil) {
            guard let idx = charToIdx[base] else { return }
            let targetFold = foldTo ?? String(base)
            for ch in chars {
                register(ch, to: idx)
                for variant in [String(ch), language.uppercased(String(ch)), language.lowercased(String(ch))] {
                    if variant.unicodeScalars.count == 1, let s = variant.unicodeScalars.first {
                        fold[s.value] = targetFold
                    }
                }
            }
        }

        func mapMulti(_ ch: Character, to expansion: String) {
            var indices = [UInt8]()
            for c in expansion {
                if let idx = charToIdx[c] { indices.append(idx) }
            }
            guard !indices.isEmpty else { return }
            for variant in [String(ch), language.uppercased(String(ch)), language.lowercased(String(ch))] {
                if variant.unicodeScalars.count == 1, let s = variant.unicodeScalars.first {
                    multi[s.value] = indices
                    fold[s.value] = expansion
                    if let first = indices.first { uni[s.value] = first }
                }
            }
        }

        switch language {
        case .english, .indonesian:
            break
        case .spanish:
            mapVariant("áàäâ", to: "a")
            mapVariant("éèëê", to: "e")
            mapVariant("íìïî", to: "i")
            mapVariant("óòöô", to: "o")
            mapVariant("úùüû", to: "u")
            // Keep ñ as its own key (index 26), but also fold ñ -> n for diacritic-stripped matching.
            fold[UInt32("ñ".unicodeScalars.first!.value)] = "n"
            fold[UInt32("Ñ".unicodeScalars.first!.value)] = "n"
        case .french:
            mapVariant("àâäá", to: "a")
            mapVariant("éèêë", to: "e")
            mapVariant("îïíì", to: "i")
            mapVariant("ôöóò", to: "o")
            mapVariant("ùûüú", to: "u")
            mapVariant("ç", to: "c")
            mapVariant("ÿ", to: "y")
            mapMulti("œ", to: "oe")
            mapMulti("æ", to: "ae")
        case .german:
            mapVariant("äàáâ", to: "a")
            mapVariant("öòóô", to: "o")
            mapVariant("üùúû", to: "u")
            mapVariant("éèê", to: "e")
            mapMulti("ß", to: "ss")
        case .portuguese:
            mapVariant("áàâãä", to: "a")
            mapVariant("éèêë", to: "e")
            mapVariant("íìîï", to: "i")
            mapVariant("óòôõö", to: "o")
            mapVariant("úùûü", to: "u")
            mapVariant("ç", to: "c")
        case .italian:
            mapVariant("àáâä", to: "a")
            mapVariant("èéêë", to: "e")
            mapVariant("ìíîï", to: "i")
            mapVariant("òóôö", to: "o")
            mapVariant("ùúûü", to: "u")
        case .turkish:
            mapVariant("ç", to: "c")
            mapVariant("ğ", to: "g")
            mapVariant("ıîİ", to: "i")
            mapVariant("öô", to: "o")
            mapVariant("ş", to: "s")
            mapVariant("üû", to: "u")
            mapVariant("â", to: "a")
            // Explicitly ensure Turkish dotted/dotless I map to 'i' key index.
            if let iIdx = charToIdx["i"] {
                uni[0x0131] = iIdx // ı
                uni[0x0130] = iIdx // İ
                ascii[Int(Character("I").asciiValue!)] = Int8(iIdx)
                fold[0x0131] = "i"
                fold[0x0130] = "i"
            }
        case .russian:
            mapVariant("ё", to: "е")
            mapVariant("ъ", to: "ь")
        case .arabic:
            // Normalize alef/hamza variants to their primary keyboard key for swipe and fuzzy lookup.
            mapVariant("أإآٱ", to: "ا")
            mapVariant("ؤ", to: "و")
            mapVariant("ئ", to: "ي")
            // Keep ة and ى as distinct keyboard keys, while also folding for tolerant lookup.
            fold[UInt32("أ".unicodeScalars.first!.value)] = "ا"
            fold[UInt32("إ".unicodeScalars.first!.value)] = "ا"
            fold[UInt32("آ".unicodeScalars.first!.value)] = "ا"
            fold[UInt32("ٱ".unicodeScalars.first!.value)] = "ا"
            fold[UInt32("ؤ".unicodeScalars.first!.value)] = "و"
            fold[UInt32("ئ".unicodeScalars.first!.value)] = "ي"
            fold[UInt32("ى".unicodeScalars.first!.value)] = "ي"
            fold[UInt32("ة".unicodeScalars.first!.value)] = "ه"
        }

        self.asciiMap = ascii
        self.unicodeMap = uni
        self.multiKeyExpansions = multi
        self.asciiFoldMap = fold
    }

    @inline(__always)
    func keyIndex(forASCII byte: UInt8) -> Int? {
        guard byte < 128 else { return nil }
        let idx = asciiMap[Int(byte)]
        return idx >= 0 ? Int(idx) : nil
    }

    @inline(__always)
    func keyIndex(for scalar: Unicode.Scalar) -> Int? {
        if scalar.value < 128 {
            let idx = asciiMap[Int(scalar.value)]
            return idx >= 0 ? Int(idx) : nil
        }
        return unicodeMap[scalar.value].map(Int.init)
    }

    @inline(__always)
    func keyIndex(for ch: Character) -> Int? {
        guard let first = ch.unicodeScalars.first else { return nil }
        return keyIndex(for: first)
    }

    /// Expands a word into its sequence of on-keyboard key indices (preserving repeats; skips apostrophes/harakat).
    func keyIndices(for word: String) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(word.count)
        for scalar in word.unicodeScalars {
            if let expanded = multiKeyExpansions[scalar.value] {
                result.append(contentsOf: expanded)
            } else if let idx = keyIndex(for: scalar) {
                result.append(UInt8(idx))
            }
        }
        return result
    }

    /// Deduplicates consecutive repeated key indices for swipe paths.
    func swipeKeys(for word: String) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(word.count)
        for scalar in word.unicodeScalars {
            if let expanded = multiKeyExpansions[scalar.value] {
                for code in expanded where result.last != code {
                    result.append(code)
                }
            } else if let idx = keyIndex(for: scalar) {
                let code = UInt8(idx)
                if result.last != code {
                    result.append(code)
                }
            }
        }
        return result
    }

    /// Produces a diacritic/hamza-folded lowercase key string for tolerant matching.
    func fold(_ word: String) -> String {
        let lower = language.lowercased(word)
        var out = ""
        out.reserveCapacity(lower.count)
        for scalar in lower.unicodeScalars {
            // Skip Arabic harakat / tatweel combining marks.
            if language == .arabic && ((0x064B...0x065F).contains(scalar.value) || scalar.value == 0x0640 || scalar.value == 0x0670) {
                continue
            }
            if let folded = asciiFoldMap[scalar.value] {
                out.append(folded)
            } else if scalar.value == 0x2019 || scalar.value == 0x2018 {
                out.append("'")
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// Euclidean distance between two key indices on this language's layout.
    func keyDistance(_ a: Int, _ b: Int) -> Double {
        if a == b { return 0 }
        guard a >= 0, a < count, b >= 0, b < count else { return 5.0 }
        let pa = coordinates[a], pb = coordinates[b]
        return hypot(pa.x - pb.x, pa.y - pb.y)
    }

    func keyDistanceSquared(_ a: Character, _ b: Character) -> Double {
        guard let ia = keyIndex(for: a), let ib = keyIndex(for: b) else { return 9.0 }
        if ia == ib { return 0 }
        let pa = coordinates[ia], pb = coordinates[ib]
        let dx = pa.x - pb.x, dy = pa.y - pb.y
        return dx * dx + dy * dy
    }

    /// Two bits per letter encode presence and repetition for fast edit-distance pruning.
    func letterMask(_ word: String) -> UInt64 {
        var seen: UInt64 = 0
        var repeats: UInt64 = 0
        for code in keyIndices(for: word) {
            let bit = UInt64(1) << UInt64(code)
            repeats |= seen & bit
            seen |= bit
        }
        return seen | (repeats << 32)
    }
}
