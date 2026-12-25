import Foundation
import SwiftOfficeCore
import SwiftXLSX

/// Errors in the cells of OpenDocument, which has no type for them. LibreOffice marks such cells with
/// `calcext:value-type="error"` and shows the error in the language of the user, as a word or as `Err:502`.
enum ODFCellErrors {
    /// `#GETTING_DATA` and the like can be text that someone wrote.
    private static let known: [ExcelError] = [.null, .div0, .value, .ref, .name, .num, .na, .spill, .calc]

    /// Words of German, French, Spanish, Italian, Dutch, Portuguese, Swedish, Danish, Norwegian, Finnish, Polish, Czech,
    /// Hungarian, Russian and Turkish that differ from the English ones.
    private static let words: [String: ExcelError] = {
        let lists: [(ExcelError, String)] = [
            (.null, "#NUL! #¡NULO! #NULLO! #LEEG! #NULO! #SKÄRNING! #TYHJÄ! #ZERO! #NULLA! #ПУСТО! #BOŞ!"),
            (.div0, "#¡DIV/0! #DEEL/0! #DIVISION/0! #JAKO/0! #DZIEL/0! #DĚLENÍ_NULOU! #ZÉRÓOSZTÓ! #ДЕЛ/0! #SAYI/0!"),
            (.value, "#WERT! #VALEUR! #¡VALOR! #VALORE! #WAARDE! #VALOR! #VÄRDEFEL! #VÆRDI! #VERDI! #ARVO! #ARG! #HODNOTA! #ÉRTÉK! "
                + "#ЗНАЧ! #DEĞER!"),
            (.ref, "#BEZUG! #¡REF! #RIF! #VERW! #REFERENS! #REFERENCE! #VIITTAUS! #ADR! #ODKAZ! #HIV! #ССЫЛКА! #BAŞV!"),
            (.name, "#NOM? #¿NOMBRE? #NOME? #NAAM? #NAMN? #NAVN? #NIMI? #NAZWA? #NÁZEV? #NÉV? #ИМЯ? #AD?"),
            (.num, "#ZAHL! #NOMBRE! #¡NUM! #GETAL! #NÚM! #OGILTIGT! #TALL! #LUKU! #LICZBA! #ČÍSLO! #SZÁM! #ЧИСЛО! #SAYI!"),
            (.na, "#NV #N/D #N/D! #N/B #SAKNAS! #I/T #PUUTTUU! #NENÍ_K_DISPOZICI #HIÁNYZIK #Н/Д #YOK")
        ]
        let pairs = lists.flatMap { error, list in list.split(separator: " ").map { (String($0), error) } }
        return Dictionary(pairs) { first, _ in first }
    }()

    static func error(_ text: String) -> ExcelError? {
        ExcelError(rawValue: text).flatMap { known.contains($0) ? $0 : nil }
    }

    /// What a cell marked as an error shows. A word of another language is still an error.
    static func marked(_ text: String) -> ExcelError {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let error = error(word) ?? words[word] { return error }
        // `Err:502`, or `Chyba:502` in Czech.
        switch word.split(separator: ":").last.flatMap({ Int($0) }) {
        case 503, 523: return .num
        case 521: return .null
        case 524: return .ref
        case 525: return .name
        case 532: return .div0
        default: return .value
        }
    }
}
