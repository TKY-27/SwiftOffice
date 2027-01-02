// The public AST retains canonical function names. Resolve each name once
// per cached expression. Synthesized lambdas use the same table at evaluation.
enum FunctionDomain: Sendable {
    case database, logical, information, math, statistics, distribution, lookup, text, date, financial, bonds, lambdaFunctions, unknown

    init(_ name: String) {
        switch name {
        case "DAVERAGE", "DCOUNT", "DCOUNTA", "DGET", "DMAX", "DMIN", "DPRODUCT", "DSTDEV", "DSTDEVP", "DSUM", "DVAR",
             "DVARP":
            self = .database
        case "AND", "FALSE", "IF", "IFERROR", "IFNA", "IFS", "LET", "NOT", "OR", "SWITCH", "TRUE", "XOR":
            self = .logical
        case "CELL", "ERROR.TYPE", "FORMULATEXT", "INFO", "ISBLANK", "ISERR", "ISERROR", "ISEVEN", "ISFORMULA",
             "ISLOGICAL", "ISNA", "ISNONTEXT", "ISNUMBER", "ISODD", "ISREF", "ISTEXT", "N", "NA", "SHEET", "SHEETS", "T",
             "TYPE":
            self = .information
        case "ABS", "ACOS", "ACOSH", "ACOT", "ACOTH", "AGGREGATE", "ARABIC", "ASIN", "ASINH", "ATAN", "ATAN2", "ATANH",
             "BASE", "BESSELI", "BESSELJ", "BESSELK", "BESSELY", "BIN2DEC", "BIN2HEX", "BIN2OCT", "BITAND", "BITLSHIFT",
             "BITOR", "BITRSHIFT", "BITXOR", "CEILING", "CEILING.MATH", "CEILING.PRECISE", "COMBIN", "COMBINA", "COMPLEX",
             "CONVERT", "COS", "COSH", "COT", "COTH", "CSC", "CSCH", "DEC2BIN", "DEC2HEX", "DEC2OCT", "DECIMAL", "DEGREES",
             "DELTA", "ECMA.CEILING", "ERF", "ERF.PRECISE", "ERFC", "ERFC.PRECISE", "EVEN", "EXP", "FACT", "FACTDOUBLE", "FLOOR",
             "FLOOR.MATH", "FLOOR.PRECISE", "GCD", "GESTEP", "HEX2BIN", "HEX2DEC", "HEX2OCT", "IMABS", "IMAGINARY",
             "IMARGUMENT", "IMCONJUGATE", "IMCOS", "IMCOSH", "IMCOT", "IMCSC", "IMCSCH", "IMDIV", "IMEXP", "IMLN",
             "IMLOG10", "IMLOG2", "IMPOWER", "IMPRODUCT", "IMREAL", "IMSEC", "IMSECH", "IMSIN", "IMSINH", "IMSQRT",
             "IMSUB", "IMSUM", "IMTAN", "INT", "ISO.CEILING", "LCM", "LN", "LOG", "LOG10", "MDETERM", "MINVERSE", "MMULT",
             "MOD", "MROUND", "MULTINOMIAL", "MUNIT", "OCT2BIN", "OCT2DEC", "OCT2HEX", "ODD", "PI", "POWER", "PRODUCT",
             "QUOTIENT", "RADIANS", "RAND", "RANDARRAY", "RANDBETWEEN", "ROMAN", "ROUND", "ROUNDDOWN", "ROUNDUP", "SEC",
             "SECH", "SEQUENCE", "SERIESSUM", "SIGN", "SIN", "SINH", "SQRT", "SQRTPI", "SUBTOTAL", "SUM", "SUMIF",
             "SUMIFS", "SUMPRODUCT", "SUMSQ", "SUMX2MY2", "SUMX2PY2", "SUMXMY2", "TAN", "TANH", "TRUNC":
            self = .math
        case "AVEDEV", "AVERAGE", "AVERAGEA", "AVERAGEIF", "AVERAGEIFS", "BINOM.DIST", "BINOMDIST", "CONFIDENCE",
             "CONFIDENCE.NORM", "CORREL", "COUNT", "COUNTA", "COUNTBLANK", "COUNTIF", "COUNTIFS", "COVAR",
             "COVARIANCE.P", "COVARIANCE.S", "DEVSQ", "EXPON.DIST", "EXPONDIST", "FORECAST", "FORECAST.ETS",
             "FORECAST.ETS.CONFINT", "FORECAST.ETS.SEASONALITY", "FORECAST.ETS.STAT", "FORECAST.LINEAR", "GEOMEAN", "HARMEAN",
             "INTERCEPT", "LARGE", "MAX", "MAXA", "MAXIFS", "MEDIAN", "MIN", "MINA", "MINIFS", "MODE", "MODE.MULT",
             "MODE.SNGL", "NORM.DIST", "NORM.INV", "NORM.S.DIST", "NORM.S.INV", "NORMDIST", "NORMINV", "NORMSDIST",
             "NORMSINV", "PERCENTILE", "PERCENTILE.EXC", "PERCENTILE.INC", "PERMUT", "PERMUTATIONA", "POISSON",
             "POISSON.DIST", "QUARTILE", "QUARTILE.EXC", "QUARTILE.INC", "RANK", "RANK.AVG", "RANK.EQ", "RSQ", "SLOPE",
             "SMALL", "STDEV", "STDEV.P", "STDEV.S", "STDEVA", "STDEVP", "STDEVPA", "STEYX", "VAR", "VAR.P",
             "VAR.S", "VARA", "VARP", "VARPA":
            self = .statistics
        case "BETADIST", "BETAINV", "CHISQ.TEST", "CHITEST", "F.TEST", "FTEST", "GAMMADIST", "GAMMAINV", "HYPGEOMDIST", "LOGINV",
             "LOGNORMDIST", "NEGBINOMDIST", "T.TEST", "TTEST", "Z.TEST", "ZTEST",
             "BETA.DIST", "BETA.INV", "BINOM.DIST.RANGE", "BINOM.INV", "CHIDIST", "CHIINV", "CHISQ", "CHISQ.DIST",
             "CHISQ.DIST.RT", "CHISQ.INV", "CHISQ.INV.RT", "CONFIDENCE.T", "CRITBINOM", "F.DIST", "F.DIST.RT", "F.INV",
             "F.INV.RT", "FDIST", "FINV", "FISHER", "FISHERINV", "FREQUENCY", "GAMMA", "GAMMA.DIST", "GAMMA.INV",
             "GAMMALN", "GAMMALN.PRECISE", "GAUSS", "GROWTH", "HYPGEOM.DIST", "KURT", "LINEST", "LOGEST", "LOGNORM.DIST",
             "LOGNORM.INV", "NEGBINOM.DIST", "PEARSON", "PERCENTRANK", "PERCENTRANK.EXC", "PERCENTRANK.INC", "PHI", "PROB",
             "SKEW", "SKEW.P", "STANDARDIZE", "T.DIST", "T.DIST.2T", "T.DIST.RT", "T.INV", "T.INV.2T", "TDIST", "TINV",
             "TREND", "TRIMMEAN", "WEIBULL", "WEIBULL.DIST":
            self = .distribution
        case "ADDRESS", "AREAS", "CHOOSE", "CHOOSECOLS", "CHOOSEROWS", "COLUMN", "COLUMNS", "DROP", "EXPAND", "FILTER", "GETPIVOTDATA",
             "GROUPBY", "HLOOKUP", "HSTACK", "HYPERLINK", "INDEX", "INDIRECT", "LOOKUP", "MATCH", "OFFSET", "PERCENTOF",
             "PIVOTBY", "ROW", "ROWS", "SINGLE", "SORT", "SORTBY", "TAKE", "TOCOL", "TOROW", "TRANSPOSE", "TRIMRANGE",
             "UNIQUE", "VLOOKUP", "VSTACK", "WRAPCOLS", "WRAPROWS", "XLOOKUP", "XMATCH",
             "_TRO_ALL", "_TRO_LEADING", "_TRO_TRAILING":
            self = .lookup
        case "ARRAYTOTEXT", "ASC", "BAHTTEXT", "CHAR", "CLEAN", "CODE", "CONCAT", "CONCATENATE", "DBCS", "DOLLAR", "ENCODEURL", "EXACT",
             "FIND", "FINDB", "FIXED", "JIS", "LEFT", "LEFTB", "LEN", "LENB", "LOWER", "MID", "MIDB", "NUMBERVALUE",
             "PHONETIC", "PROPER", "REGEXEXTRACT", "REGEXREPLACE", "REGEXTEST", "REPLACE", "REPLACEB", "REPT", "RIGHT",
             "RIGHTB", "SEARCH", "SEARCHB", "SUBSTITUTE", "TEXT", "TEXTAFTER", "TEXTBEFORE", "TEXTJOIN", "TEXTSPLIT",
             "TRIM", "UNICHAR", "UNICODE", "UPPER", "VALUE", "VALUETOTEXT", "WIDECHAR", "YEN":
            self = .text
        case "DATE", "DATEDIF", "DATEVALUE", "DAY", "DAYS", "DAYS360", "EDATE", "EOMONTH", "HOUR", "ISOWEEKNUM", "MINUTE",
             "MONTH", "NETWORKDAYS", "NETWORKDAYS.INTL", "NOW", "SECOND", "TIME", "TIMEVALUE", "TODAY", "WEEKDAY",
             "WEEKNUM", "WORKDAY", "WORKDAY.INTL", "YEAR", "YEARFRAC":
            self = .date
        case "AMORDEGRC", "AMORLINC", "CUMIPMT", "CUMPRINC", "DB", "DDB", "DOLLARDE", "DOLLARFR", "EFFECT", "FV",
             "FVSCHEDULE", "IPMT", "IRR",
             "ISPMT", "MIRR", "NOMINAL", "NPER", "NPV", "PDURATION", "PMT", "PPMT", "PV", "RATE", "RRI", "SLN", "SYD",
             "VDB", "XIRR", "XNPV":
            self = .financial
        case "ACCRINT", "ACCRINTM", "COUPDAYBS", "COUPDAYS", "COUPDAYSNC", "COUPNCD", "COUPNUM", "COUPPCD", "DISC",
             "DURATION", "INTRATE", "MDURATION", "ODDFPRICE", "ODDFYIELD", "ODDLPRICE", "ODDLYIELD", "PRICE", "PRICEDISC",
             "PRICEMAT", "RECEIVED", "TBILLEQ", "TBILLPRICE", "TBILLYIELD", "YIELD", "YIELDDISC", "YIELDMAT":
            self = .bonds
        case "BYCOL", "BYROW", "ISOMITTED", "LAMBDA", "MAKEARRAY", "MAP", "REDUCE", "SCAN":
            self = .lambdaFunctions
        default: self = .unknown
        }
    }
}

extension FunctionDomain {
    /// Whether an error in any argument is an error of the function. Others look at errors, count them, leave them out, or give
    /// them back as one cell of several.
    func passesErrors(_ name: String) -> Bool {
        switch self {
        case .math, .statistics, .distribution, .text, .date, .financial, .bonds:
            return ![
                "AGGREGATE", "ARRAYTOTEXT", "AVERAGEIF", "AVERAGEIFS", "COUNT", "COUNTA", "COUNTBLANK", "COUNTIF", "COUNTIFS",
                "MAXIFS", "MINIFS", "PHONETIC", "SUBTOTAL", "SUMIF", "SUMIFS", "VALUETOTEXT"
            ].contains(name)
        case .lookup:
            return [
                "ADDRESS", "HLOOKUP", "INDEX", "INDIRECT", "LOOKUP", "MATCH", "OFFSET", "VLOOKUP", "XLOOKUP", "XMATCH"
            ].contains(name)
        case .logical: return ["AND", "NOT", "OR", "XOR"].contains(name)
        case .information: return ["ISEVEN", "ISODD", "N", "T"].contains(name)
        case .database, .lambdaFunctions, .unknown: return false
        }
    }

    /// What a function that passes errors on does with an argument.
    enum ArgumentUse {
        /// It calculates with the value.
        case value
        /// It looks at all cells, as `SUM` does.
        case everyCell
        /// It takes cells from a reference, and other arguments say which. An error in one of them may not matter, but an
        /// error instead of the reference does. Checked in Excel: `XLOOKUP(9,A1,1/0,42)` is `#DIV/0!`, and with a reference to
        /// a cell that has this error it is 42.
        case reference
        /// It is a replacement for results that are missing.
        case fallback
    }

    static func use(ofArgument index: Int, in name: String) -> ArgumentUse {
        switch (name, index) {
        case ("XLOOKUP", 3), ("TEXTAFTER", 5), ("TEXTBEFORE", 5), ("TEXTSPLIT", 5): .fallback
        case ("INDEX", 0), ("OFFSET", 0), ("HLOOKUP", 1), ("VLOOKUP", 1), ("MATCH", 1), ("XMATCH", 1),
             ("LOOKUP", 1...2), ("XLOOKUP", 1...2): .reference
        // These have any number of arguments, but take one value from each of those here.
        case ("CONCATENATE", _), ("NPV", 0), ("TEXTJOIN", 1): .value
        default: (ExcelFormulaLimits.signatures[name]?.maximum ?? 0) >= 254 ? .everyCell : .value
        }
    }
}
