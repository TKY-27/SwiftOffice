/// An underline or a line through text, measured down from the baseline.
struct TextLineBar {
    let offset: Double
    let thickness: Double

    static func bars(underline: Bool, strikethrough: Bool, fontSize: Double) -> [TextLineBar] {
        let thickness = max(fontSize * 0.05, 0.5)
        return (underline ? [TextLineBar(offset: fontSize * 0.1, thickness: thickness)] : [])
            + (strikethrough ? [TextLineBar(offset: -fontSize * 0.3, thickness: thickness)] : [])
    }
}
