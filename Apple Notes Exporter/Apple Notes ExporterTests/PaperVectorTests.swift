//
//  PaperVectorTests.swift
//  Apple Notes ExporterTests
//
//  Copyright (C) 2026 Konstantin Zaremski
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//

import XCTest
import CoreGraphics
import SQLite3
@testable import Apple_Notes_Exporter

final class PaperVectorTests: XCTestCase {

    // MARK: - Stroke point layout
    //
    // The per-point blob has no length prefix per attribute: everything hangs
    // off the two bitmasks and this width table. Getting a width wrong shifts
    // every attribute after it, which does not fail loudly -- it renders the
    // handwriting as hairlines, or silently drops the stroke because the
    // derived stride no longer divides the blob.

    /// Each case is (per-point mask, constant mask, stride, constants length)
    /// as observed in a real library. Together they over-determine the twelve
    /// attribute widths, so any change to the table breaks several at once.
    private static let observedLayouts: [(mask: Int, constantMask: Int, stride: Int, constantLength: Int)] = [
        (1, 1022, 8, 24),       // location only; everything else constant
        (3, 2044, 12, 22),      // the common pen stroke: location + time
        (7, 1016, 16, 16),      // location + time + size
        (35, 988, 14, 18),
        (39, 984, 18, 14),      // location + time + size + one quantized
        (67, 956, 14, 18),
        (99, 924, 16, 16),
        (103, 920, 20, 12),
        (131, 892, 14, 18),
        (163, 860, 16, 16),
        (167, 856, 20, 12),
        (195, 828, 16, 16),
        (227, 796, 18, 14),
        (231, 792, 22, 10),     // every quantized attribute varies
        (291, 732, 16, 16),
        (355, 668, 18, 14),
        (483, 540, 20, 12),
        (495, 528, 26, 6),      // a marker stroke
        (551, 472, 22, 10),
        (615, 408, 24, 8),
        (743, 280, 26, 6),
        (3, 4092, 12, 26),      // the widest constants blob seen
    ]

    func test_pointLayout_derivesTheStrideEveryRealStrokeWasWrittenWith() {
        for layout in Self.observedLayouts {
            let derived = PaperBundleReader.layout(mask: layout.mask, constantMask: layout.constantMask)
            XCTAssertEqual(
                derived.stride, layout.stride,
                "mask \(layout.mask): stride \(derived.stride), expected \(layout.stride)"
            )
            let constantLength = derived.constant.values.max().map { maxOffset -> Int in
                let lastBit = derived.constant.first { $0.value == maxOffset }!.key
                return maxOffset + PaperBundleReader.PointAttribute.widths[lastBit]
            } ?? 0
            XCTAssertEqual(
                constantLength, layout.constantLength,
                "mask \(layout.mask): constants \(constantLength), expected \(layout.constantLength)"
            )
        }
    }

    func test_pointLayout_findsSizeInTheConstantsWhenItDoesNotVary() {
        // A stroke drawn at an even pressure stores its width once. Time comes
        // before it in the constants blob whenever time is constant too, so
        // reading size from offset zero is only right by accident.
        let varying = PaperBundleReader.layout(mask: 39, constantMask: 984)
        XCTAssertEqual(varying.perPoint[PaperBundleReader.PointAttribute.size], 12)
        XCTAssertNil(varying.constant[PaperBundleReader.PointAttribute.size])

        let constantSize = PaperBundleReader.layout(mask: 3, constantMask: 2044)
        XCTAssertNil(constantSize.perPoint[PaperBundleReader.PointAttribute.size])
        XCTAssertEqual(constantSize.constant[PaperBundleReader.PointAttribute.size], 0)

        // Location-only: time is constant as well and leads the blob, so size
        // sits four bytes in.
        let timeAlsoConstant = PaperBundleReader.layout(mask: 1, constantMask: 1022)
        XCTAssertEqual(timeAlsoConstant.constant[PaperBundleReader.PointAttribute.size], 4)
    }

    // MARK: - Stroke outline

    func test_outline_capsTheEndsOfAStrokeInsteadOfBitingIntoThem() throws {
        // Regression: the caps were drawn with `CGContext.addArc`, whose
        // `clockwise` flag is read relative to the current transform. The page
        // context is y-flipped to put the canvas the right way up, which
        // inverts it, so each cap swept back through the body of the stroke
        // rather than past its tip. The fill then cancelled along the overlap
        // and took a crescent out of both ends of every stroke -- about a
        // quarter of its ink.
        let width = 20.0
        let stroke = (0 ... 10).map { PaperStrokePoint(x: 60 + Double($0) * 12, y: 60, width: width) }

        let size = (width: 240, height: 120)
        let context = try XCTUnwrap(CGContext(
            data: nil, width: size.width, height: size.height,
            bitsPerComponent: 8, bytesPerRow: size.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        context.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        PaperVectorPDF.addOutline(of: stroke, to: context)
        context.fillPath()

        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        func inked(_ x: Int, _ y: Int) -> Bool { pixels[(y * size.width + x) * 4] < 128 }

        // A round cap is a half-disk centred on the end point, so the end
        // point and the tip half a width beyond it are both inside the ink.
        XCTAssertTrue(inked(60, 60), "the first point of the stroke is not inked")
        XCTAssertTrue(inked(180, 60), "the last point of the stroke is not inked")
        XCTAssertTrue(inked(52, 60), "the start cap does not reach the tip")
        XCTAssertTrue(inked(188, 60), "the end cap does not reach the tip")
        XCTAssertFalse(inked(46, 60), "ink past the start cap's radius")
        XCTAssertFalse(inked(194, 60), "ink past the end cap's radius")

        // And the total area is a rectangle plus the two half-disks.
        var inkedPixels = 0
        for y in 0 ..< size.height {
            for x in 0 ..< size.width where inked(x, y) { inkedPixels += 1 }
        }
        let expected = 120.0 * width + Double.pi * (width / 2) * (width / 2)
        XCTAssertEqual(Double(inkedPixels) / expected, 1, accuracy: 0.05,
                       "filled area does not match a rectangle plus two round caps")
    }

    // MARK: - Pagination

    /// `lines` horizontal strokes, one per 100pt of canvas, each 400pt wide.
    private func ruledDocument(lines: Int) -> PaperDocument {
        var strokes: [PaperStroke] = []
        for line in 0 ..< lines {
            let y = Double(line) * 100 + 50
            let points = (0 ... 8).map {
                PaperStrokePoint(x: 100 + Double($0) * 50, y: y, width: 3)
            }
            strokes.append(PaperStroke(points: points, color: (0, 0, 0, 1),
                                       inkIdentifier: "com.apple.ink.pen", transform: .identity))
        }
        return PaperDocument(bounds: CGRect(x: 0, y: 0, width: 768, height: Double(lines) * 100 + 100),
                             strokes: strokes, images: [])
    }

    private func renderURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("paper-vector-\(UUID().uuidString).pdf")
    }

    func test_write_splitsATallCanvasAcrossPages() throws {
        let url = renderURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let pages = try PaperVectorPDF.write(ruledDocument(lines: 60), to: url, title: "Tall")
        XCTAssertGreaterThan(pages, 1, "a 6000pt canvas has to span more than one page")

        let document = try XCTUnwrap(CGPDFDocument(url as CFURL))
        XCTAssertEqual(document.numberOfPages, pages)
    }

    func test_write_drawsEveryStrokeExactlyOnce() throws {
        // Pages are packed by top edge rather than sliced at a fixed offset, so
        // the bug to guard against is a stroke landing on two pages (drawn
        // twice, cut in half on both) or on none.
        let url = renderURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let document = ruledDocument(lines: 60)
        try PaperVectorPDF.write(document, to: url, title: "Tall")

        let pdf = try XCTUnwrap(CGPDFDocument(url as CFURL))
        var drawn = 0
        for index in 1 ... pdf.numberOfPages {
            drawn += Self.fillOperatorCount(in: try XCTUnwrap(pdf.page(at: index)))
        }
        XCTAssertEqual(drawn, document.strokes.count)
    }

    func test_write_isVectorRatherThanAnImage() throws {
        let url = renderURL()
        defer { try? FileManager.default.removeItem(at: url) }

        try PaperVectorPDF.write(ruledDocument(lines: 4), to: url, title: "Short")
        let raw = try Data(contentsOf: url)
        // The whole point of this exporter: no rasterised ink anywhere.
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("/Subtype /Image"),
                       "handwriting was rasterised into the PDF")
    }

    func test_write_sliceShapeDecidesHowMuchCanvasEachPageCarries() throws {
        // The slice ratio is height-over-width, so a landscape iPad asks for a
        // short wide band and needs more pages than an upright one.
        let document = ruledDocument(lines: 60)

        let portraitURL = renderURL()
        let landscapeURL = renderURL()
        defer {
            try? FileManager.default.removeItem(at: portraitURL)
            try? FileManager.default.removeItem(at: landscapeURL)
        }

        var portrait = PaperVectorPDFOptions.default
        portrait.sliceAspectRatio = 1194.0 / 834.0        // 11-inch, upright
        let portraitPages = try PaperVectorPDF.write(document, to: portraitURL, title: "Portrait", options: portrait)

        var landscape = PaperVectorPDFOptions.default
        landscape.sliceAspectRatio = 834.0 / 1194.0       // 11-inch, on its side
        let landscapePages = try PaperVectorPDF.write(document, to: landscapeURL, title: "Landscape", options: landscape)

        XCTAssertGreaterThan(landscapePages, portraitPages)
    }

    func test_write_refusesAnEmptyCanvas() {
        // Blank paper attachments are common -- Notes creates one whenever a
        // note is started with the pencil and abandoned. The caller uses this
        // to fall back to the ordinary PDF pipeline.
        let url = renderURL()
        defer { try? FileManager.default.removeItem(at: url) }

        let empty = PaperDocument(bounds: CGRect(x: 0, y: 0, width: 768, height: 128),
                                  strokes: [], images: [])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertThrowsError(try PaperVectorPDF.write(empty, to: url, title: "Blank"))
    }

    func test_strokeTransform_scalesThePenWidthWithTheGeometry() {
        let points = [PaperStrokePoint(x: 0, y: 0, width: 4),
                      PaperStrokePoint(x: 10, y: 0, width: 4)]
        let stroke = PaperStroke(points: points, color: (0, 0, 0, 1), inkIdentifier: nil,
                                 transform: CGAffineTransform(scaleX: 2, y: 2))
        let transformed = stroke.transformedPoints
        XCTAssertEqual(transformed[1].x, 20, accuracy: 0.001)
        XCTAssertEqual(transformed[0].width, 8, accuracy: 0.001,
                       "a scaled stroke keeps its shape but drops to a hairline if the width is left alone")
    }

    // MARK: - Format wiring

    func test_pdfVectorFormat_writesAPDFAndCannotBeConcatenated() {
        XCTAssertEqual(ExportFormat.pdfVector.fileExtension, "pdf")
        XCTAssertTrue(ExportFormat.pdfVector.isBinaryFormat)
        XCTAssertFalse(ExportFormat.pdfVector.supportsConcatenation)
        XCTAssertTrue(ExportFormat.pdfVector.hasOptionsSheet)
        // "pdf" already belongs to the HTML-rendered export, so this one needs
        // a token of its own.
        XCTAssertEqual(ExportFormat.pdfVector.cliToken, "pdf-vector")
        XCTAssertEqual(ExportFormat(cliString: "pdf"), .pdf)
    }

    func test_pdfVectorConfiguration_mapsSplitModesToASliceShape() throws {
        var config = PDFVectorConfiguration.defaultConfiguration
        XCTAssertNil(config.sliceAspectRatio, "Fit Page fills the paper and has no fixed shape")

        config.splitMode = .iPadScreen
        config.iPadModel = .elevenInch
        config.iPadOrientation = .portrait
        XCTAssertEqual(try XCTUnwrap(config.sliceAspectRatio), 1194.0 / 834.0, accuracy: 0.0001)

        config.iPadOrientation = .landscape
        XCTAssertEqual(try XCTUnwrap(config.sliceAspectRatio), 834.0 / 1194.0, accuracy: 0.0001)

        config.iPadModel = .thirteenInch
        config.iPadOrientation = .portrait
        XCTAssertEqual(try XCTUnwrap(config.sliceAspectRatio), 1366.0 / 1024.0, accuracy: 0.0001)
    }

    func test_splitToken_parsesEveryAdvertisedSpellingAndItsShortForm() {
        // The CLI switches over arbitrary user text, so a token added to the
        // enum but not to the parser would be unreachable from the command
        // line with nothing failing to compile.
        for token in PDFVectorConfiguration.SplitToken.allCases {
            XCTAssertEqual(
                PDFVectorConfiguration.SplitToken(argument: token.rawValue), token,
                "\(token.rawValue) is not reachable by its advertised spelling"
            )
            XCTAssertEqual(
                PDFVectorConfiguration.SplitToken(argument: token.rawValue.uppercased()), token,
                "\(token.rawValue) is case-sensitive"
            )
            XCTAssertTrue(
                PDFVectorConfiguration.SplitToken.advertisedTokens.contains(token.rawValue),
                "\(token.rawValue) is missing from the advertised list"
            )
        }
        XCTAssertEqual(PDFVectorConfiguration.SplitToken(argument: "ipad-11"), .iPad11Portrait)
        XCTAssertEqual(PDFVectorConfiguration.SplitToken(argument: "ipad-13"), .iPad13Portrait)
        XCTAssertEqual(PDFVectorConfiguration.SplitToken(argument: "fit"), .fitPage)
        XCTAssertNil(PDFVectorConfiguration.SplitToken(argument: "ipad-12"))
        XCTAssertNil(PDFVectorConfiguration.SplitToken(argument: ""))
    }

    func test_splitToken_setsTheModeTheIPadAndTheOrientationTogether() throws {
        var config = PDFVectorConfiguration.defaultConfiguration

        config.apply(.iPad13Landscape)
        XCTAssertEqual(config.splitMode, .iPadScreen)
        XCTAssertEqual(config.iPadModel, .thirteenInch)
        XCTAssertEqual(config.iPadOrientation, .landscape)
        XCTAssertEqual(try XCTUnwrap(config.sliceAspectRatio), 1024.0 / 1366.0, accuracy: 0.0001)

        // Going back to fit-page has to drop the fixed slice shape, or the
        // pages would still be letterboxed.
        config.apply(.fitPage)
        XCTAssertEqual(config.splitMode, .fitPage)
        XCTAssertNil(config.sliceAspectRatio)
    }

    func test_pageSize_parsesTheAdvertisedNames() {
        for size in PDFConfiguration.PageSize.allCases {
            XCTAssertEqual(PDFConfiguration.pageSize(argument: size.rawValue.lowercased()), size)
            XCTAssertEqual(PDFConfiguration.pageSize(argument: size.rawValue.uppercased()), size)
            XCTAssertTrue(PDFConfiguration.advertisedPageSizes.contains(size.rawValue.lowercased()))
        }
        XCTAssertNil(PDFConfiguration.pageSize(argument: "a3"))
    }

    func test_pdfVectorConfiguration_appliesOrientationToThePaper() {
        var config = PDFVectorConfiguration.defaultConfiguration
        config.pageSize = .letter
        config.orientation = .portrait
        XCTAssertEqual(config.pageDimensions.width, 612)
        XCTAssertEqual(config.pageDimensions.height, 792)

        config.orientation = .landscape
        XCTAssertEqual(config.pageDimensions.width, 792)
        XCTAssertEqual(config.pageDimensions.height, 612)
    }

    func test_pdfVectorConfiguration_survivesSettingsSavedBeforeItExisted() throws {
        // Decoding has to tolerate an older ExportConfigurations blob, which
        // carries no pdfVector key at all.
        let legacy = """
        {"html":\(try encoded(ExportConfigurations.default.html)),\
        "pdf":\(try encoded(ExportConfigurations.default.pdf)),\
        "latex":\(try encoded(ExportConfigurations.default.latex)),\
        "rtf":\(try encoded(ExportConfigurations.default.rtf))}
        """
        let decoded = try JSONDecoder().decode(ExportConfigurations.self, from: Data(legacy.utf8))
        XCTAssertEqual(decoded.pdfVector.splitMode, .fitPage)
        XCTAssertTrue(decoded.pdfVector.maximizeContent)
    }

    private func encoded<T: Encodable>(_ value: T) throws -> String {
        String(data: try JSONEncoder().encode(value), encoding: .utf8) ?? "{}"
    }

    // MARK: - Malformed input: protobuf primitives
    //
    // Notes never writes any of this, but the bundle is a file on disk and a
    // crafted one must make the reader give up on that canvas, not trap.

    func test_varint_rejectsMoreThanTenBytes() {
        let data = Data(repeating: 0xff, count: 11) + Data([0x01])
        var index = 0
        XCTAssertNil(PaperProto.varint(data, &index))
    }

    func test_varint_rejectsATenthByteThatOverflowsUInt64() {
        // Nine continuation bytes leave exactly one bit for the tenth.
        var index = 0
        XCTAssertNil(PaperProto.varint(Data(repeating: 0xff, count: 9) + Data([0x02]), &index))
        index = 0
        XCTAssertEqual(PaperProto.varint(Data(repeating: 0xff, count: 9) + Data([0x01]), &index), UInt64.max)
    }

    func test_varint_returnsNilWhenTruncated() {
        var index = 0
        XCTAssertNil(PaperProto.varint(Data([0x80, 0x80]), &index))
        index = 0
        XCTAssertNil(PaperProto.varint(Data(), &index))
    }

    func test_intValue_isNilForAVarintTooLargeForInt() {
        // Int(UInt64) traps above Int.max.
        XCTAssertNil(PaperProto.Value.varint(UInt64(Int.max) + 1).intValue)
        XCTAssertNil(PaperProto.Value.varint(.max).intValue)
        XCTAssertEqual(PaperProto.Value.varint(UInt64(Int.max)).intValue, .max)
    }

    func test_fields_stopsAtALengthLongerThanTheData() {
        // f1 = 7, then f2 claims 100 bytes but carries 3.
        let data = Proto.varintField(1, 7) + Data([0x12, 100, 1, 2, 3])
        let fields = PaperProto.fields(data)
        XCTAssertEqual(fields.count, 1)
        XCTAssertEqual(fields.first?.value.intValue, 7)
    }

    func test_fields_stopsAtALengthThatOverflowsInt() {
        // A length of UInt64.max: converting it with Int(_:) traps, and so
        // does adding Int.max to the cursor.
        for length in [UInt64.max, UInt64(Int.max), UInt64(Int.max) - 1] {
            let data = Data([0x12]) + Proto.varint(length) + Data([1, 2, 3])
            XCTAssertTrue(PaperProto.fields(data).isEmpty, "length \(length)")
        }
    }

    func test_fields_stopsAtATruncatedFixedWidthValue() {
        XCTAssertTrue(PaperProto.fields(Data([0x09, 1, 2, 3])).isEmpty)       // fixed64, 3 of 8 bytes
        XCTAssertTrue(PaperProto.fields(Data([0x0d, 1, 2])).isEmpty)          // fixed32, 2 of 4 bytes
        XCTAssertTrue(PaperProto.fields(Data([0x08])).isEmpty)                // varint key, no value
        XCTAssertTrue(PaperProto.fields(Data([0x0b, 0x00])).isEmpty)          // wire type 3
    }

    func test_fields_readsASliceThatDoesNotStartAtZero() {
        let whole = Data([0xaa, 0xbb]) + Proto.bytesField(2, Data([9, 8, 7])) + Proto.varintField(3, 5)
        let slice = whole[2...]
        let fields = PaperProto.fields(slice)
        XCTAssertEqual(fields.count, 2)
        XCTAssertEqual(fields[0].value.bytesValue, Data([9, 8, 7]))
        XCTAssertEqual(fields[1].value.intValue, 5)
    }

    // MARK: - Malformed input: whole bundles

    func test_bundle_wellFormedMinimalStrokeDecodes() throws {
        let bundle = try PaperFixture(path: .points([(10, 20), (30, 40)], constantWidth: 2.5)).write()
        defer { bundle.remove() }

        let document = try PaperBundleReader(bundleURL: bundle.url).read()
        XCTAssertEqual(document.bounds, CGRect(x: 0, y: 0, width: 768, height: 1024))
        XCTAssertEqual(document.strokes.count, 1)
        let points = try XCTUnwrap(document.strokes.first?.points)
        XCTAssertEqual(points.count, 2)
        XCTAssertEqual(points[0].x, 10); XCTAssertEqual(points[0].y, 20)
        XCTAssertEqual(points[1].x, 30); XCTAssertEqual(points[1].y, 40)
        XCTAssertEqual(points[0].width, 2.5)

        // And the reader's output renders.
        let url = renderURL()
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try PaperVectorPDF.write(document, to: url, title: "Minimal"), 1)
    }

    func test_bundle_hugeStrideTimesCountSkipsTheStroke() throws {
        // stride 8 times this count overflows Int.
        let count = UInt64(Int.max / 8 + 1)
        let bundle = try PaperFixture(path: .raw(count: count, mask: 1, blob: Data(repeating: 0, count: 16))).write()
        defer { bundle.remove() }
        let document = try PaperBundleReader(bundleURL: bundle.url).read()
        XCTAssertTrue(document.strokes.isEmpty)
        XCTAssertTrue(document.isEmpty, "an empty result is what sends the export to the regular PDF")
    }

    func test_bundle_countTooLargeForIntSkipsTheStroke() throws {
        let bundle = try PaperFixture(path: .raw(count: .max, mask: 1, blob: Data(repeating: 0, count: 16))).write()
        defer { bundle.remove() }
        XCTAssertTrue(try PaperBundleReader(bundleURL: bundle.url).read().strokes.isEmpty)
    }

    func test_bundle_maskTooLargeForIntSkipsTheStroke() throws {
        let bundle = try PaperFixture(path: .raw(count: 2, mask: .max, blob: Data(repeating: 0, count: 16))).write()
        defer { bundle.remove() }
        XCTAssertTrue(try PaperBundleReader(bundleURL: bundle.url).read().strokes.isEmpty)
    }

    func test_bundle_blobShorterThanTheCountSkipsTheStroke() throws {
        let bundle = try PaperFixture(path: .raw(count: 3, mask: 1, blob: Data(repeating: 0, count: 16))).write()
        defer { bundle.remove() }
        XCTAssertTrue(try PaperBundleReader(bundleURL: bundle.url).read().strokes.isEmpty)
    }

    func test_bundle_pathLengthLongerThanTheDataSkipsTheStroke() throws {
        // The blob field claims 1000 bytes and carries 16.
        let body = Proto.varintField(3, 2) + Proto.varintField(4, 1)
            + Data([0x3a]) + Proto.varint(1000) + Data(repeating: 0, count: 16)
        let bundle = try PaperFixture(path: .body(body)).write()
        defer { bundle.remove() }
        XCTAssertTrue(try PaperBundleReader(bundleURL: bundle.url).read().strokes.isEmpty)
    }

    func test_bundle_truncatedRootThrows() throws {
        var fixture = PaperFixture(path: .points([(10, 20), (30, 40)], constantWidth: 2.5))
        fixture.truncateRoot = true
        let bundle = try fixture.write()
        defer { bundle.remove() }
        XCTAssertThrowsError(try PaperBundleReader(bundleURL: bundle.url).read())
    }

    func test_bundle_coordinatesPastTheCanvasLimitSkipTheStroke() throws {
        // Finite floats, but far enough out to overflow the renderer.
        let bundle = try PaperFixture(path: .points([(1e30, 0), (2e30, 0)], constantWidth: 2)).write()
        defer { bundle.remove() }
        XCTAssertTrue(try PaperBundleReader(bundleURL: bundle.url).read().strokes.isEmpty)
    }

    func test_bundle_transformThatOverflowsSkipsTheStroke() throws {
        // Every stored value is finite; the product is not.
        var fixture = PaperFixture(path: .points([(10, 20), (30, 40)], constantWidth: 2))
        fixture.transform = [1e300, 0, 0, 1e300, 0, 0]
        let bundle = try fixture.write()
        defer { bundle.remove() }
        XCTAssertTrue(try PaperBundleReader(bundleURL: bundle.url).read().strokes.isEmpty)

        var sane = PaperFixture(path: .points([(10, 20), (30, 40)], constantWidth: 2))
        sane.transform = [1, 0, 0, 1, 5, 7]
        let saneBundle = try sane.write()
        defer { saneBundle.remove() }
        let stroke = try XCTUnwrap(try PaperBundleReader(bundleURL: saneBundle.url).read().strokes.first)
        XCTAssertEqual(stroke.transformedPoints[0].x, 15)
        XCTAssertEqual(stroke.transformedPoints[0].y, 27)
    }

    func test_bundle_implausibleCanvasBoundsFallBackToZero() throws {
        var fixture = PaperFixture(path: .points([(10, 20), (30, 40)], constantWidth: 2))
        fixture.bounds = [0, 0, 768, 1e300]
        let bundle = try fixture.write()
        defer { bundle.remove() }
        let document = try PaperBundleReader(bundleURL: bundle.url).read()
        XCTAssertEqual(document.bounds, .zero)
        XCTAssertEqual(document.strokes.count, 1)
    }

    // MARK: - Malformed input: renderer

    func test_clampedInt_neverTraps() {
        XCTAssertEqual(PaperVectorPDF.clampedInt(.nan, in: 2 ... 24), 2)
        XCTAssertEqual(PaperVectorPDF.clampedInt(.infinity, in: 2 ... 24), 24)
        XCTAssertEqual(PaperVectorPDF.clampedInt(-.infinity, in: 2 ... 24), 2)
        XCTAssertEqual(PaperVectorPDF.clampedInt(1e300, in: 0 ... 9), 9)
        XCTAssertEqual(PaperVectorPDF.clampedInt(5.9, in: 0 ... 9), 5)
    }

    func test_write_survivesCoordinatesTheReaderWouldReject() throws {
        // A document built without the reader's checks: the sample and band
        // counts used to come from Int(Double) on these and trap. A narrow,
        // very tall stroke cropped to content asks for ~1e28 bands.
        let far = PaperStroke(points: [PaperStrokePoint(x: 0, y: 0, width: 2),
                                       PaperStrokePoint(x: 0, y: 1e30, width: 2)],
                              color: (0, 0, 0, 1), inkIdentifier: nil, transform: .identity)
        let document = PaperDocument(bounds: CGRect(x: 0, y: 0, width: 768, height: 1024),
                                     strokes: [far], images: [])
        var banded = PaperVectorPDFOptions.default
        banded.breakAtWhitespace = false
        banded.cropToContent = true
        for options in [PaperVectorPDFOptions.default, banded] {
            let url = renderURL()
            defer { try? FileManager.default.removeItem(at: url) }
            let pages = try PaperVectorPDF.write(document, to: url, title: "Far", options: options)
            XCTAssertGreaterThanOrEqual(pages, 1)
            XCTAssertLessThanOrEqual(pages, PaperVectorPDF.maximumBandCount)
        }
    }

    // MARK: - Helpers

    /// Count `f` (fill) operators in a page's content stream. Each stroke is
    /// emitted as exactly one filled outline.
    private static func fillOperatorCount(in page: CGPDFPage) -> Int {
        var count = 0
        let table = CGPDFOperatorTableCreate()!
        CGPDFOperatorTableSetCallback(table, "f") { _, info in
            info!.assumingMemoryBound(to: Int.self).pointee += 1
        }
        withUnsafeMutablePointer(to: &count) { pointer in
            let scanner = CGPDFScannerCreate(CGPDFContentStreamCreateWithPage(page), table, pointer)
            CGPDFScannerScan(scanner)
            CGPDFScannerRelease(scanner)
        }
        CGPDFOperatorTableRelease(table)
        return count
    }
}

// MARK: - Crafted bundle fixture

/// Protobuf encoding, the inverse of `PaperProto`, for building test records.
private enum Proto {
    static func varint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        repeat {
            var byte = UInt8(v & 0x7f)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    static func varintField(_ number: UInt64, _ value: UInt64) -> Data {
        varint(number << 3) + varint(value)
    }

    static func bytesField(_ number: UInt64, _ value: Data) -> Data {
        varint(number << 3 | 2) + varint(UInt64(value.count)) + value
    }

    static func littleEndianFloats(_ values: [Float]) -> Data {
        var out = Data()
        for v in values { withUnsafeBytes(of: v.bitPattern.littleEndian) { out.append(contentsOf: $0) } }
        return out
    }

    static func bigEndianDoubles(_ values: [Double]) -> Data {
        var out = Data()
        for v in values { withUnsafeBytes(of: v.bitPattern.bigEndian) { out.append(contentsOf: $0) } }
        return out
    }
}

/// A one-stroke paper bundle laid out the way `PaperBundleReader` documents
/// the Coherence store: context row, root record, drawing, ordered-set entry,
/// stroke properties, optional ink record, and the point path.
private struct PaperFixture {
    enum Path {
        /// Location per point, size constant.
        case points([(Double, Double)], constantWidth: Float)
        /// Count, mask and blob exactly as given.
        case raw(count: UInt64, mask: UInt64, blob: Data)
        /// The path body bytes as given.
        case body(Data)
    }

    var path: Path
    var bounds: [Double] = [0, 0, 768, 1024]
    var transform: [Double]?
    var truncateRoot = false

    init(path: Path) { self.path = path }

    struct Written {
        let url: URL
        func remove() { try? FileManager.default.removeItem(at: url) }
    }

    private static func id(_ n: UInt8) -> Data { Data([0x02] + [UInt8](repeating: 0, count: 15) + [n]) }
    private static func reference(_ id: Data) -> Data { Data([0x12, 0x11]) + id }

    /// `crdt` + version, then `{ f1: { f4: body }, f6: dictionary }`.
    private static func record(_ properties: [(name: String, entry: Data)]) -> Data {
        var body = Proto.bytesField(1, Data((0 ..< properties.count).map { UInt8($0) }))
        var dictionary = Data()
        for property in properties {
            body += Proto.bytesField(2, property.entry)
            dictionary += Proto.bytesField(2, Data(property.name.utf8))
        }
        let payload = Proto.bytesField(1, Proto.bytesField(4, body)) + Proto.bytesField(6, dictionary)
        return Data("crdt".utf8) + Data([0, 0, 0, 1]) + payload
    }

    private static func property(_ value: Data) -> Data {
        Proto.bytesField(1, Proto.varintField(1, 1) + Proto.bytesField(2, value))
    }

    private static func orderedSet(_ ids: [Data]) -> Data {
        var items = Data()
        for id in ids { items += Proto.bytesField(4, Proto.bytesField(1, reference(id))) }
        return Proto.bytesField(9, Proto.bytesField(1, items))
    }

    private func pathBody() -> Data {
        switch path {
        case .points(let points, let width):
            let floats = points.flatMap { [Float($0.0), Float($0.1)] }
            return Proto.varintField(3, UInt64(points.count))
                + Proto.varintField(4, 1)                       // location varies
                + Proto.varintField(5, 4)                       // size is constant
                + Proto.bytesField(6, Proto.littleEndianFloats([width]))
                + Proto.bytesField(7, Proto.littleEndianFloats(floats))
        case .raw(let count, let mask, let blob):
            return Proto.varintField(3, count) + Proto.varintField(4, mask) + Proto.bytesField(7, blob)
        case .body(let body):
            return body
        }
    }

    func rows() -> [(Data, Data)] {
        let rootID = Self.id(1), drawingID = Self.id(2), entryID = Self.id(3)
        let propertiesID = Self.id(4), pathID = Self.id(5), inkID = Self.id(6)

        let context = Proto.bytesField(3, Proto.bytesField(5, Proto.bytesField(2, rootID)))
        var root = Self.record([
            ("bounds", Self.property(Proto.bytesField(4, Proto.bigEndianDoubles(bounds)))),
            ("drawing", Self.property(Self.reference(drawingID)))
        ])
        if truncateRoot { root = root.prefix(root.count / 2) }
        let drawing = Self.record([("strokes", Self.orderedSet([entryID]))])

        var strokeProperties = [("properties", Self.property(Proto.bytesField(14, Proto.bytesField(2, Self.reference(pathID)))))]
        var rows: [(Data, Data)] = []
        if let transform {
            strokeProperties.insert(("inherited", Self.property(Self.reference(inkID))), at: 0)
            rows.append((inkID, Self.record([
                ("transform", Self.property(Proto.bytesField(4, Proto.bigEndianDoubles(transform))))
            ])))
        }
        let pathObject = Data("crdt".utf8) + Data([0, 0, 0, 1])
            + Proto.bytesField(1, Proto.bytesField(10, Proto.bytesField(1, Proto.bytesField(2, pathBody()))))

        rows += [
            (Data([0xff]), context),
            (rootID, root),
            (drawingID, drawing),
            (entryID, Self.reference(propertiesID)),
            (propertiesID, Self.record(strokeProperties)),
            (pathID, pathObject)
        ]
        return rows
    }

    func write() throws -> Written {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("paper-fixture-\(UUID().uuidString).bundle")
        let databaseDirectory = url.appendingPathComponent("Database")
        try FileManager.default.createDirectory(at: databaseDirectory, withIntermediateDirectories: true)

        var db: OpaquePointer?
        guard sqlite3_open(databaseDirectory.appendingPathComponent("data.sqlite3").path, &db) == SQLITE_OK else {
            throw NSError(domain: "PaperFixture", code: 1)
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, "CREATE TABLE Reference (Id BLOB PRIMARY KEY, Data BLOB)", nil, nil, nil) == SQLITE_OK else {
            throw NSError(domain: "PaperFixture", code: 2)
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (id, data) in rows() {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, "INSERT INTO Reference (Id, Data) VALUES (?, ?)", -1, &statement, nil) == SQLITE_OK else {
                throw NSError(domain: "PaperFixture", code: 3)
            }
            defer { sqlite3_finalize(statement) }
            _ = id.withUnsafeBytes { sqlite3_bind_blob(statement, 1, $0.baseAddress, Int32($0.count), transient) }
            _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient) }
            guard sqlite3_step(statement) == SQLITE_DONE else { throw NSError(domain: "PaperFixture", code: 4) }
        }
        return Written(url: url)
    }
}
