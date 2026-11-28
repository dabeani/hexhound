// Localization: every user-facing string goes through tr() with an explicit key from
// Resources/Localizable.xcstrings (EN, DE, NL, SK, HU, CS). Explicit keys rather than
// English-as-key, so one English wording change does not orphan five translations, and
// plural variants (SK/CS have 1 / 2–4 / 5+, HU none after numbers) live in the catalog.
//
// Deliberately NOT translated: the debug log (a diagnostic for developers, the same
// language as the web and Android logs) and anything sent to CoreScope.
import Foundation

func tr(_ key: String, _ args: CVarArg...) -> String {
    let format = Bundle.main.localizedString(forKey: key, value: nil, table: nil)
    if args.isEmpty { return format }
    // NSString(format:locale:arguments:) applies the catalog's plural rules.
    return withVaList(args) { NSString(format: format, locale: Locale.current, arguments: $0) as String }
}
