import Foundation
import SwiftOffice

extension OfficeSamples {
    static func powerPoint() -> [(String, Presentation)] {
        var slides = SlideLayoutKind.allCases.map { layout in
            Slide(
                id: SlideID(layout.rawValue), layout: layout, title: "Title & <\(layout.rawValue)>", subtitle: "Subtitle",
                notes: SpeakerNotes(awkwardText)
            )
        }
        slides.append(Slide(elements: elements()))
        slides.append(Slide(title: "Charts",
            elements: charts.map { .chart(ChartElement($0, frame: frame, name: "Chart", altText: "Alt & <x>")) }))
        slides.append(Slide(title: "Tables", elements: tables()))
        slides += transitions()
        slides.append(Slide(title: "Media", elements: media()))
        slides.append(Slide(
            title: "Comments", comments: [
                SlideComment(author: "A & B", initials: "AB", text: awkwardText, position: .pt(x: 10, y: 20), date: date),
                SlideComment(author: "A & B", initials: "AB", text: "second"), SlideComment(author: "", text: "")
            ],
            isHidden: true, showsMasterShapes: false
        ))
        slides.append(Slide(layout: .titleOnly, title: "Built", transition: .init(.fade)) {
            Column {
                Row { Card(title: "Card", value: "1", detail: "detail"); Card(title: "Card", value: "2") }
                GridBox(columns: 2) { TextBox("a"); TextBox("b"); AutoShape(.ellipse) }
                FlexibleSpace()
            }
        })
        let sections = [
            Presentation.Section(name: "First & <x>", slideIDs: [slides[0].id, slides[1].id]), Presentation.Section(name: "", slideIDs: []),
            Presentation.Section(name: "Rest", slideIDs: slides.dropFirst(2).map(\.id))
        ]
        var merged = Presentation(slides: [slides[0]])
        merged.appendSlides(of: Presentation(theme: .midnight, slides: Array(slides.suffix(3))))
        merged.appendSlides(of: Presentation(theme: .japanese, slides: Array(slides.suffix(2))))
        return [
            ("empty", Presentation()),
            ("everything", Presentation(defaultLanguage: "ja-JP", properties: properties, sections: sections, slides: slides)),
            ("dark", Presentation(slideSize: .standard4x3, theme: .midnight, slides: [slides[0]], variant: .potx)),
            ("show", Presentation(slideSize: .a4Portrait, theme: .japanese, slides: [Slide()], variant: .ppsx)), ("merged", merged)
        ]
    }

    static let frame = OfficeFrame.pt(x: 40, y: 50, width: 200, height: 120)

    static var fills: [OfficeFillStyle] {
        let stops = [
            GradientStop(position: 0, color: "#FF0000"), GradientStop(position: 50, color: .scheme(.accent2).withOpacity(40)),
            GradientStop(position: 100, color: .scheme(.accent3).tinted(20))
        ]
        return [
            .none, .solid(.system(name: "windowText", lastRGB: "000000")), .solid(.scheme(.accent1).shaded(30)),
            .linearGradient(stops: stops),
            .linearGradient(stops: [], angleDegrees: -45), .radialGradient(stops: stops, centerX: 0.2, centerY: 0.9),
            .picture(png, crop: ImageCrop(leadingPercent: 10, topPercent: 20, trailingPercent: 0, bottomPercent: 5)), .picture(gif)
        ]
    }

    static var strokes: [OfficeStrokeStyle] {
        zip(LineDash.allCases, ArrowHead.allCases + ArrowHead.allCases).map { dash, arrow in
            OfficeStrokeStyle(width: .pt(2), color: .scheme(.accent4), dash: dash, headArrow: arrow, tailArrow: arrow)
        }
    }

    static func text() -> TextBody {
        let style = TextStyle(
            fontSize: 12.5, isBold: true, isItalic: false, isUnderlined: true, isStrikethrough: true, color: "#112233",
            highlightColor: "#FFFF00",
            fonts: FontSet(latin: "Arial", eastAsian: "Yu Gothic", complexScript: "Arial", symbol: "Wingdings"), language: "de-DE",
            characterSpacing: 1.5, baselineOffsetPercent: 30, isKumimoji: true
        )
        let links: [OfficeHyperlink] = [
            .url("https://example.com/?a=1&b=2", tooltip: "Tip & <x>"), .url("mailto:a@example.com"), .slide("blank", tooltip: "Slide"),
            .nextSlide(), .previousSlide(tooltip: "Back"), .firstSlide(), .lastSlide()
        ]
        var paragraphs = [TextParagraph(awkwardText), TextParagraph(""), TextParagraph(runs: [])]
        paragraphs.append(TextParagraph(runs: links.map { TextRun("link", style: style, hyperlink: $0) } + [.lineBreak],
            endParagraphStyle: style))
        let fields: [TextFieldKind] = [.slideNumber, .date(), .date(format: "datetime3"), .footer, .header]
        paragraphs.append(TextParagraph(runs: fields.map { .field($0, style: style) }))
        let bullets: [BulletStyle] = [
            .inherited, .none, .disc, .dash, .character(""), .numbered(), .numbered(scheme: "romanUcPeriod", startAt: 4)
        ]
        paragraphs += bullets.enumerated().map { index, bullet in
            TextParagraph(runs: [TextRun("bullet")], style: ParagraphStyle(
                alignment: OfficeTextAlignment.allCases[index % 5], indentLevel: index, bullet: bullet, lineSpacingMultiple: 1.2,
                spacingBefore: 3,
                spacingAfter: 4.5, isRightToLeft: index == 2
            ))
        }
        return TextBody(
            paragraphs: paragraphs, insets: .all(.pt(3)), verticalAnchor: .bottom, wrapsText: false,
            autofit: .shrinkText(fontScalePercent: 80, lineSpaceReductionPercent: 10), direction: .rotate270, columnCount: 3,
            columnSpacing: .pt(12)
        )
    }

    static func elements() -> [PageElement] {
        var elements: [PageElement] = [
            .textBox(TextBox(text(), frame: frame, stroke: strokes[0], rotation: 370, name: "Text & <x>", altText: "Alt",
                hyperlink: .nextSlide())),
            .textBox(TextBox(TextBody(paragraphs: []))),
            .textBox(TextBox("Footer", placeholder: PlaceholderDescriptor(kind: .footer, index: 11, size: .quarter))),
            .shape(AutoShape(customGeometry: geometry, frame: frame, text: text())),
            .shape(AutoShape(.roundedRectangle, frame: frame, adjustments: ["adj": 20_000], isDecorative: true))
        ]
        elements += fills.map { .shape(AutoShape(
            .star5, frame: frame, fill: $0, stroke: strokes[1], shadow: .elevated, rotation: -10, isFlippedHorizontally: true,
            isFlippedVertically: true,
            altText: "Alt", hyperlink: .url("https://example.com")
        )) }
        elements += TextDirection.allCases.map { .shape(AutoShape(text: TextBody("x", autofit: .resizeShapeToFitText, direction: $0))) }
        elements += strokes.map { .connector(Connector(from: .pt(x: 200, y: 200), to: .pt(x: 10, y: 20), stroke: $0)) }
        elements.append(.connector(Connector(frame: frame, geometry: "bentConnector3", rotation: 90, adjustments: ["adj1": 40_000])))
        let pictures = ImagePlacement.allCases.map { placement in
            PageElement.picture(Picture(
                png, frame: frame, placement: placement, crop: ImageCrop(leadingPercent: 5), maskGeometry: .ellipse, stroke: strokes[2],
                shadow: .subtle,
                opacityPercent: 40, rotation: 5, altText: "Alt & <x>", hyperlink: .slide("blank")
            ))
        }
        elements += pictures
        elements.append(.picture(Picture(gif, frame: frame, isDecorative: true)))
        let group = ShapeGroup(frame: frame, childCoordinateFrame: .pt(x: 0, y: 0, width: 10, height: 10), elements: elements + tables())
        elements.append(.group(ShapeGroup(
            frame: frame, elements: [.group(group), .group(ShapeGroup(frame: .zero, elements: []))], rotation: 30,
            isFlippedHorizontally: true,
            isFlippedVertically: true, name: "Group", altText: "Alt"
        )))
        return elements
    }

    static func tables() -> [PageElement] {
        let borders = SlideTableCellBorders(top: strokes[1], leading: strokes[2], bottom: strokes[3], trailing: strokes[4])
        let rows = [
            SlideTableRow(cells: [
                SlideTableCell(text: text(), fill: fills[3], borders: borders, insets: .zero, verticalAnchor: .bottom, columnSpan: 2,
                    rowSpan: 2),
                SlideTableCell("x", fill: fills[6])
            ]),
            SlideTableRow(cells: ["y"], height: .zero), SlideTableRow(cells: ["a", "b", "c"])
        ]
        let widths = SlideTable.distributeWidth(.pt(300), across: 3)
        let plain = SlideTable(
            columnWidths: widths, rows: rows, hasHeaderRow: false, hasBandedRows: false, hasBandedColumns: true, styleGUID: nil,
            headerFill: nil,
            headerTextColor: nil, bandedRowFill: nil, gridBorder: nil
        )
        return [
            .table(SlideTableElement(SlideTable(columnWidths: widths, rows: rows), frame: frame, name: "Table", altText: "Alt & <x>")),
            .table(SlideTableElement(plain, frame: frame)),
            .table(SlideTableElement(SlideTable(headers: ["a", "b"], rows: [["1", "2"], ["3"]])))
        ]
    }

    static func transitions() -> [Slide] {
        let stops = [GradientStop(position: 0, color: "#FFFFFF"), GradientStop(position: 100, color: .scheme(.background2))]
        let backgrounds: [Slide.Background] = [
            .solid(.scheme(.accent1)), .picture(png), .picture(gif), .linearGradient(stops: stops), .radialGradient(stops: stops)
        ]
        var slides = Slide.Transition.Effect.allCases.enumerated().map { index, effect in
            Slide(title: effect.rawValue, background: backgrounds[index % backgrounds.count], transition: Slide.Transition(effect))
        }
        for effect in Slide.Transition.Effect.allCases {
            for (index, direction) in Slide.Transition.Direction.allCases.enumerated() {
                slides.append(Slide(title: "All options", transition: Slide.Transition(
                    effect, durationMilliseconds: 1_234, advancesOnClick: false, advanceAfterMilliseconds: 5_000, direction: direction,
                    orientation: Slide.Transition.Orientation.allCases[index % 2],
                    splitDirection: Slide.Transition.SplitDirection.allCases[index % 2],
                    goesThroughBlack: true, morphOption: Slide.Transition.MorphOption.allCases[index % 3]
                )))
            }
        }
        return slides
    }

    static func media() -> [PageElement] {
        let header: [UInt8] = [0, 0, 0, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32]
        let film = Data(header + [UInt8](repeating: 0x42, count: 16))
        let files = [
            PictureMedia(kind: .video, data: film, suggestedFileName: "film.mp4", contentType: "video/mp4"),
            PictureMedia(kind: .audio, data: film, suggestedFileName: "sound.m4a", contentType: "audio/mp4", hasP14MediaExtension: false),
            PictureMedia(kind: .video, data: film, suggestedFileName: "film.mp4", hasStandardMediaTag: false, hasMediaClickAction: false),
            PictureMedia(kind: .video, externalTarget: "https://example.com/film?a=1&b=2")
        ]
        return files.map { .picture(Picture(png, frame: frame, altText: "Media", hyperlink: .nextSlide(), media: $0)) }
    }
}
