/// Functions that OpenFormula and Excel name differently. The names come from the tables of LibreOffice, the optional
/// arguments from part 4 of OpenDocument 1.3.
enum ODFFunctionNames {
    /// `FDIST` is the reason not to pass names through: it means the left tail in OpenDocument and the right one in Excel.
    private static let excelNames = [
        "CEILING": "CEILING.MATH", "FLOOR": "FLOOR.MATH", "FORMULA": "FORMULATEXT", "JIS": "DBCS", "SKEWP": "SKEW.P",
        "CHISQDIST": "CHISQ.DIST", "CHISQINV": "CHISQ.INV", "FDIST": "F.DIST", "FINV": "F.INV",
        "HYPGEOMDIST": "HYPGEOM.DIST", "LOGNORMDIST": "LOGNORM.DIST"
    ]

    /// Arguments that Excel needs and OpenFormula leaves out. Those before the first one here are needed in both.
    private static let defaults: [String: (first: Int, values: [String])] = [
        "ROUND": (1, ["0"]), "ROUNDUP": (1, ["0"]), "ROUNDDOWN": (1, ["0"]),
        "CHISQDIST": (2, ["TRUE()"]), "EXPONDIST": (2, ["TRUE()"]), "POISSON": (2, ["TRUE()"]),
        "FDIST": (3, ["TRUE()"]), "GAMMADIST": (3, ["TRUE()"]), "NORMDIST": (3, ["TRUE()"]), "HYPGEOMDIST": (4, ["FALSE()"]),
        "LOGINV": (1, ["0", "1"]), "LOGNORMDIST": (1, ["0", "1", "TRUE()"])
    ]

    private static let microsoft = Set("""
        AGGREGATE ARRAYTOTEXT BAHTTEXT BETA.DIST BETA.INV BINOM.DIST BINOM.INV BYCOL BYROW CEILING CEILING.MATH CEILING.PRECISE \
        CHISQ.DIST CHISQ.DIST.RT CHISQ.INV CHISQ.INV.RT CHISQ.TEST CHOOSECOLS CHOOSEROWS CONCAT CONFIDENCE.NORM CONFIDENCE.T \
        COVARIANCE.P COVARIANCE.S DROP ENCODEURL ERF.PRECISE ERFC.PRECISE EXPAND EXPON.DIST F.DIST.RT F.INV.RT F.TEST FILTER \
        FILTERXML FLOOR FLOOR.MATH FLOOR.PRECISE FORECAST.ETS FORECAST.ETS.CONFINT FORECAST.ETS.SEASONALITY FORECAST.ETS.STAT \
        FORECAST.LINEAR GAMMA.DIST GAMMA.INV GAMMALN.PRECISE HSTACK HYPGEOM.DIST IFS ISO.CEILING ISOMITTED LAMBDA LET \
        LOGNORM.DIST LOGNORM.INV MAKEARRAY MAP MAXIFS MINIFS MODE.MULT MODE.SNGL NEGBINOM.DIST NETWORKDAYS.INTL NORM.DIST \
        NORM.INV NORM.S.DIST NORM.S.INV PERCENTILE.EXC PERCENTILE.INC PERCENTOF PERCENTRANK.EXC PERCENTRANK.INC POISSON.DIST \
        QUARTILE.EXC QUARTILE.INC RANDARRAY RANK.AVG RANK.EQ REDUCE SCAN SEQUENCE SORT SORTBY STDEV.P STDEV.S SWITCH T.DIST \
        T.DIST.2T T.DIST.RT T.INV T.INV.2T T.TEST TAKE TEXTAFTER TEXTBEFORE TEXTJOIN TEXTSPLIT TOCOL TOROW UNIQUE VALUETOTEXT \
        VAR.P VAR.S VSTACK WEBSERVICE WEIBULL.DIST WORKDAY.INTL WRAPCOLS WRAPROWS XLOOKUP XMATCH Z.TEST
        """.split(separator: " ").map(String.init))

    private static let openFormulaNames: [String: String] = {
        var names = Dictionary(uniqueKeysWithValues: microsoft.map { ($0, "COM.MICROSOFT." + $0) })
        for name in ["CHIDIST", "CHIINV", "CHITEST", "FDIST", "FINV", "NORMSDIST", "NORMSINV", "TDIST"] { names[name] = "LEGACY." + name }
        for name in ["FORMULA", "JIS", "SKEWP", "FDIST", "FINV"] { names[excelNames[name] ?? name] = name }
        return names
    }()

    /// OpenOffice 1, whose formulas start with `oooc:`, used the names and arguments of Excel for all but these.
    static func isOldDifference(_ name: String) -> Bool {
        ["CEILING", "FLOOR", "IF", "ROUND", "ROUNDDOWN", "ROUNDUP"].contains(name.uppercased())
    }

    /// The name in Excel of a function of OpenFormula, which can be in small letters.
    static func excelName(_ name: String) -> String {
        let upper = name.uppercased()
        for prefix in ["COM.MICROSOFT.", "LEGACY."] where upper.hasPrefix(prefix) { return String(upper.dropFirst(prefix.count)) }
        return excelNames[upper] ?? name
    }

    static func openFormulaName(_ name: String) -> String { openFormulaNames[name.uppercased()] ?? name }

    /// The arguments to add to a call of this function that has `count` of them.
    static func missingArguments(of name: String, count: Int) -> [String] {
        let name = name.uppercased()
        if name == "IF" { return count == 1 ? ["TRUE()", "FALSE()"] : [] }
        guard let (first, values) = defaults[name], count >= first else { return [] }
        return Array(values.dropFirst(count - first))
    }
}
