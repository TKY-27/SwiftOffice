/// Office reads elements that a chart leaves out in two ways. In a file that Office 2007 wrote, by the name and the version in
/// its `docProps/app.xml`, they mean "off". In any other file they have the default of the schema, which is mostly "on": axes
/// are gone, corners are round, lines are curves. A chart that leaves such a file has to say what it left out.
///
/// The rule was observed in Office for Mac 16. The values are those that Office 2007 never writes and later versions always do.
extension OPCPackage {
    /// Whether missing elements of the charts mean what they mean in Office 2007.
    package func isFromOffice2007(limits: SecurityLimits = .standard) -> Bool {
        let path = Self.resolveDocPropPartPath(
            rootRels: relationships(for: "/"), suffix: "/extended-properties", fallback: "/docProps/app.xml"
        )
        // A part that nobody can read says nothing.
        guard let root = try? xmlPart(path, limits: limits)?.root else { return false }
        let name = root.firstChild(localName: "Application")?.textContent ?? ""
        return ["Microsoft Office PowerPoint", "Microsoft Office Word", "Microsoft Excel"].contains(name)
            && root.firstChild(localName: "AppVersion")?.textContent == "12.0000"
    }

    package func isChart(_ path: String) -> Bool {
        contentType(forPart: path)?.lowercased().contains("drawingml.chart+xml") == true
    }

    /// The root of a chart part with everything that it leaves to Office 2007.
    package func chartRoot(_ path: String, limits: SecurityLimits) throws(OfficeError) -> XMLElement? {
        guard var root = try xmlPart(path, limits: limits)?.root else { return nil }
        if isFromOffice2007(limits: limits) { root.fillInOffice2007Chart() }
        return root
    }

    /// Writes into charts what they leave to Office 2007.
    package mutating func fillInOffice2007Charts(_ paths: [String], limits: SecurityLimits) throws(OfficeError) {
        for path in paths where isChart(path) {
            // Nobody can open a part that is not XML, and it stays as it is.
            guard var document = try? xmlPart(path, limits: limits) else { continue }
            let old = document.root
            document.root.fillInOffice2007Chart()
            if document.root != old { try setXMLPart(path, contentType: nil, document: document) }
        }
    }
}

extension XMLElement {
    /// The children of an element up to the last one that Office 2007 leaves out, in the order of the schema, with the values
    /// of those.
    private static let office2007Children: [String: String] = {
        let labels = """
        numFmt spPr txPr dLblPos showLegendKey=0 showVal=0 showCatName=0 showSerName=0 showPercent=0 showBubbleSize=0
        """
        let axis = """
        axId scaling delete=0 axPos majorGridlines minorGridlines title numFmt majorTickMark=out minorTickMark=none
        """
        let axisEnd = "tickLblPos spPr txPr crossAx crosses crossesAt auto=0"
        let series = "idx order tx spPr"
        let data = "dPt dLbls trendline errBars cat val xVal yVal"
        // Excel 16.112 wants to repair a file with `bubble3D` in `bubbleChart`, although the schema allows it there.
        var children = [
            "chartSpace": "date1904=0 lang roundedCorners=0",
            "chart": """
            title autoTitleDeleted=0 pivotFmts view3D floor sideWall backWall plotArea legend plotVisOnly=0 dispBlanksAs=gap \
            showDLblsOverMax=0
            """,
            "title": "tx layout overlay=0", "legend": "legendPos legendEntry layout overlay=0",
            "view3D": "rotX hPercent rotY depthPercent rAngAx=0",
            "dLbls": "dLbl \(labels) separator showLeaderLines=0", "dLbl": "idx layout tx \(labels)",
            "valAx": axis, "serAx": axis, "dateAx": "\(axis) \(axisEnd)",
            "catAx": "\(axis) \(axisEnd) lblAlgn lblOffset tickLblSkip tickMarkSkip noMultiLvlLbl=0",
            "lineChart": "grouping varyColors=0 ser dLbls dropLines hiLowLines upDownBars marker=0 smooth=0",
            "scatterChart": "scatterStyle varyColors=0", "radarChart": "radarStyle varyColors=0",
            "ofPieChart": "ofPieType varyColors=0", "bubbleChart": "varyColors=0 ser dLbls bubble3D bubbleScale showNegBubbles=0",
            "trendline": "name spPr trendlineType order period forward backward intercept dispRSqr=0 dispEq=0",
            "errBars": "errDir errBarType errValType noEndCap=0", "externalData": "autoUpdate=0",
            "dTable": "showHorzBorder=0 showVertBorder=0 showOutline=0 showKeys=0",
            "pictureOptions": "applyToFront=0 applyToSides=0 applyToEnd=0"
        ]
        for name in ["barChart", "bar3DChart"] {
            children[name] = "barDir grouping varyColors=0"
            children[name + "/ser"] = series + " invertIfNegative=0"
        }
        for name in ["line3DChart", "areaChart", "area3DChart"] { children[name] = "grouping varyColors=0" }
        for name in ["pieChart", "pie3DChart", "doughnutChart"] { children[name] = "varyColors=0" }
        for name in ["surfaceChart", "surface3DChart"] { children[name] = "wireframe=0" }
        for name in ["lineChart", "line3DChart", "stockChart", "scatterChart"] {
            children[name + "/ser"] = "\(series) marker \(data) smooth=0"
        }
        children["bubbleChart/ser"] = "\(series) invertIfNegative=0 pictureOptions \(data) bubbleSize bubble3D=0"
        for name in ["barChart", "bar3DChart", "bubbleChart"] { children[name + "/dPt"] = "idx invertIfNegative=0 marker bubble3D=0" }
        children["dPt"] = "idx invertIfNegative marker bubble3D=0"
        return children
    }()

    /// Adds the elements that a chart part of Office 2007 leaves out. What is there stays.
    package mutating func fillInOffice2007Chart() { fillInOffice2007Children(plot: "") }

    private mutating func fillInOffice2007Children(plot: String) {
        let plot = localName.hasSuffix("Chart") ? localName : plot
        for index in children.indices {
            guard case .element(var child) = children[index], child.prefix == prefix, child.localName != "extLst" else { continue }
            child.fillInOffice2007Children(plot: plot)
            children[index] = .element(child)
        }
        guard let names = Self.office2007Children["\(plot)/\(localName)"] ?? Self.office2007Children[localName],
              // Labels that are deleted say nothing else.
              childIndex("delete") == nil || !localName.hasPrefix("dLbl") else { return }
        var before = Set<String>()
        for name in names.split(whereSeparator: \.isWhitespace) {
            let parts = name.split(separator: "=").map(String.init)
            if parts.count == 2, childIndex(parts[0]) == nil {
                insert(XMLElement((prefix.map { $0 + ":" } ?? "") + parts[0], [("val", parts[1])]), after: before)
            }
            before.insert(parts[0])
        }
    }

    /// Inserts a child behind the last one with one of these names, or as the first.
    package mutating func insert(_ node: XMLElement, after names: Set<String>) {
        let index = children.lastIndex { if case .element(let child) = $0 { names.contains(child.localName) } else { false } }
        children.insert(.element(node), at: index.map { $0 + 1 } ?? 0)
    }
}
