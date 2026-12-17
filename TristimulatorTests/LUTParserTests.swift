//
//  LUTParserTests.swift
//  TristimulatorTests
//
//  Parsers behind the Quick Look LUT previews (.cube, .spi1d, ASC CDL
//  .cdl/.cc/.ccc, .spimtx). The parser sources live in TristimulatorLUTCore/,
//  which is compiled into this test target directly, so no import is needed.
//

import Testing
import Foundation
import simd

private func near(_ a: Float, _ b: Float, _ tol: Float = 1e-6) -> Bool { abs(a - b) <= tol }
private func near(_ a: Double, _ b: Double, _ tol: Double = 1e-9) -> Bool { abs(a - b) <= tol }
private func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ tol: Double = 1e-9) -> Bool {
    near(a.x, b.x, tol) && near(a.y, b.y, tol) && near(a.z, b.z, tol)
}

// MARK: - File format routing

@Suite("LUT file formats")
struct LUTFileFormatTests {
    @Test func extensionsAreCaseInsensitive() {
        #expect(LUTFileFormat(pathExtension: "cube") == .cube)
        #expect(LUTFileFormat(pathExtension: "CUBE") == .cube)
        #expect(LUTFileFormat(pathExtension: "Spi1D") == .spi1d)
        #expect(LUTFileFormat(pathExtension: "CCC") == .ccc)
        #expect(LUTFileFormat(pathExtension: "spimtx") == .spimtx)
        #expect(LUTFileFormat(url: URL(fileURLWithPath: "/tmp/show.CDL")) == .cdl)
    }

    @Test func exrAndOthersAreNotLUTs() {
        #expect(LUTFileFormat(pathExtension: "exr") == nil)
        #expect(LUTFileFormat(pathExtension: "clf") == nil)
        #expect(LUTFileFormat(pathExtension: "") == nil)
    }

    @Test func cdlFamily() {
        #expect(LUTFileFormat.cc.isCDLFamily)
        #expect(LUTFileFormat.ccc.isCDLFamily)
        #expect(LUTFileFormat.cdl.isCDLFamily)
        #expect(!LUTFileFormat.cube.isCDLFamily)
    }
}

// MARK: - .cube

@Suite("Cube LUT parser")
struct CubeLUTParserTests {
    @Test func oneDimensional() throws {
        let text = "# comment\nTITLE \"Gamma 2\"\nLUT_1D_SIZE 3\n\n0 0 0\n0.25 0.25 0.25\n1 1 1\n"
        let lut = try CubeLUTParser.parse(text)
        #expect(lut.title == "Gamma 2")
        #expect(lut.lut3D == nil)
        #expect(!lut.hasShaper)
        let t = try #require(lut.lut1D)
        #expect(t.count == 3)
        #expect(t.isNeutral)
        #expect(near(t.values[1].y, 0.25))
        #expect(near(t.inputValue(at: 1, channel: 0), 0.5))
        #expect(t.outputRange == 0...1)
    }

    @Test func crlfAndIndentedComments() throws {
        let text = "TITLE \"CRLF\"\r\n  # indented comment\r\nLUT_1D_SIZE 2\r\n0 0 0\r\n1 0.5 0.25\r\n"
        let t = try #require(try CubeLUTParser.parse(text).lut1D)
        #expect(t.count == 2)
        #expect(near(t.values[1].z, 0.25))
        #expect(!t.isNeutral)
    }

    @Test func classicMacLineEndings() throws {
        let t = try #require(try CubeLUTParser.parse("LUT_1D_SIZE 2\r0 0 0\r1 1 1\r").lut1D)
        #expect(t.count == 2)
    }

    @Test func threeDimensionalRedFastest() throws {
        // Identity 2³ cube written in .cube order: R fastest, then G, then B.
        var rows: [String] = []
        for b in 0...1 { for g in 0...1 { for r in 0...1 { rows.append("\(r) \(g) \(b)") } } }
        let text = "LUT_3D_SIZE 2\n" + rows.joined(separator: "\n")
        let lut = try CubeLUTParser.parse(text)
        let c = try #require(lut.lut3D)
        #expect(lut.lut1D == nil)
        #expect(c.size == 2)
        #expect(c[r: 1, g: 0, b: 0] == SIMD3<Float>(1, 0, 0))
        #expect(c[r: 0, g: 1, b: 0] == SIMD3<Float>(0, 1, 0))
        #expect(c[r: 0, g: 0, b: 1] == SIMD3<Float>(0, 0, 1))
        #expect(c.values[1] == SIMD3<Float>(1, 0, 0))   // second row is r = 1
        #expect(c.inputValue(r: 1, g: 1, b: 0) == SIMD3<Float>(1, 1, 0))
        #expect(c.outputBounds.min == SIMD3<Float>(0, 0, 0))
        #expect(c.outputBounds.max == SIMD3<Float>(1, 1, 1))
    }

    @Test func iridasDomain() throws {
        let text = """
        LUT_3D_SIZE 2
        DOMAIN_MIN -0.125 0 0
        DOMAIN_MAX 1.5 1 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let c = try #require(try CubeLUTParser.parse(text).lut3D)
        #expect(c.domainMin == SIMD3<Float>(-0.125, 0, 0))
        #expect(c.domainMax == SIMD3<Float>(1.5, 1, 2))
        #expect(c.inputValue(r: 1, g: 0, b: 1) == SIMD3<Float>(1.5, 0, 2))
    }

    @Test func resolveShaperPlusCube() throws {
        var text = "TITLE \"Resolve\"\nLUT_1D_SIZE 4\nLUT_1D_INPUT_RANGE -0.5 4.0\nLUT_3D_SIZE 2\nLUT_3D_INPUT_RANGE 0.0 1.0\n"
        text += "0 0 0\n0.3 0.3 0.3\n0.6 0.6 0.6\n1 1 1\n"
        for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(r) \(g) \(b)\n" } } }
        let lut = try CubeLUTParser.parse(text)
        #expect(lut.hasShaper)
        let s = try #require(lut.lut1D)
        let c = try #require(lut.lut3D)
        #expect(s.count == 4)
        #expect(s.domainMin == SIMD3<Float>(repeating: -0.5))
        #expect(s.domainMax == SIMD3<Float>(repeating: 4))
        #expect(near(s.values[2].x, 0.6))
        #expect(c.size == 2)
        #expect(c.domainMin == SIMD3<Float>(repeating: 0))
        #expect(c.values.first == SIMD3<Float>(0, 0, 0))
        #expect(c.values.last == SIMD3<Float>(1, 1, 1))
    }

    @Test func domainKeywordsApplyToShaperNotCube() throws {
        var text = "LUT_1D_SIZE 2\nLUT_3D_SIZE 2\nDOMAIN_MIN 0 0 0\nDOMAIN_MAX 2 2 2\n0 0 0\n1 1 1\n"
        for b in 0...1 { for g in 0...1 { for r in 0...1 { text += "\(r) \(g) \(b)\n" } } }
        let lut = try CubeLUTParser.parse(text)
        #expect(lut.lut1D?.domainMax == SIMD3<Float>(repeating: 2))
        #expect(lut.lut3D?.domainMax == SIMD3<Float>(repeating: 1))
    }

    @Test func unknownKeywordsAreIgnored() throws {
        let text = "LUT_IN_VIDEO_RANGE\nLUT_1D_SIZE 2\n0 0 0\n1 1 1\n"
        #expect(try CubeLUTParser.parse(text).lut1D?.count == 2)
    }

    @Test func nanRowsCountAsData() throws {
        let text = "LUT_1D_SIZE 2\nnan nan nan\n1 1 1\n"
        let t = try #require(try CubeLUTParser.parse(text).lut1D)
        #expect(t.values[0].x.isNaN)
        #expect(t.outputRange == 1...1)
    }

    @Test func wrongRowCountFails() {
        #expect(throws: LUTParseError.self) {
            try CubeLUTParser.parse("LUT_3D_SIZE 2\n0 0 0\n1 1 1\n")
        }
    }

    @Test func missingSizeFails() {
        #expect(throws: LUTParseError.self) { try CubeLUTParser.parse("TITLE \"x\"\n") }
        #expect(throws: LUTParseError.self) { try CubeLUTParser.parse("0 0 0\n1 1 1\n") }
    }

    @Test func malformedRowsFail() {
        #expect(throws: LUTParseError.self) { try CubeLUTParser.parse("LUT_1D_SIZE 2\n0 0\n1 1 1\n") }
        #expect(throws: LUTParseError.self) { try CubeLUTParser.parse("LUT_1D_SIZE 2\n0 0 0\n1 x 1\n") }
        #expect(throws: LUTParseError.self) { try CubeLUTParser.parse("LUT_1D_SIZE 1\n0 0 0\n") }
        #expect(throws: LUTParseError.self) { try CubeLUTParser.parse("LUT_3D_SIZE 300\n") }
        #expect(throws: LUTParseError.self) {
            try CubeLUTParser.parse("LUT_1D_SIZE 2\nDOMAIN_MIN 1 1 1\nDOMAIN_MAX 0 0 0\n0 0 0\n1 1 1\n")
        }
    }

    @Test func keywordAfterDataFails() {
        let error = #expect(throws: LUTParseError.self) {
            try CubeLUTParser.parse("LUT_1D_SIZE 2\n0 0 0\nDOMAIN_MAX 2 2 2\n1 1 1\n")
        }
        #expect(error?.line == 3)
    }

    @Test func errorReportsLineNumber() {
        let error = #expect(throws: LUTParseError.self) {
            try CubeLUTParser.parse("LUT_1D_SIZE 2\n# c\n0 0 0\n1 1\n")
        }
        #expect(error?.line == 4)
    }

    @Test func latticeIndices() {
        #expect(LUT3DTable.latticeLineIndices(forSize: 2) == [0, 1])
        #expect(LUT3DTable.latticeLineIndices(forSize: 17) == Array(0..<17))
        #expect(LUT3DTable.latticeLineIndices(forSize: 33) == [0, 4, 8, 12, 16, 20, 24, 28, 32])
        let i65 = LUT3DTable.latticeLineIndices(forSize: 65)
        #expect(i65.count == 13)
        #expect(i65.first == 0 && i65.last == 64)
        #expect(i65 == i65.sorted() && Set(i65).count == i65.count)
        let i256 = LUT3DTable.latticeLineIndices(forSize: 256)
        #expect(i256.count == 13 && i256.last == 255)
    }
}

// MARK: - .spi1d

@Suite("SPI 1D parser")
struct Spi1DParserTests {
    @Test func oneComponent() throws {
        let text = "Version 1\nFrom -7.5 3.75\nLength 3\nComponents 1\n{\n  0.1\n  0.5\n  0.9\n}\n"
        let t = try Spi1DParser.parse(text)
        #expect(t.count == 3)
        #expect(t.components == 1)
        #expect(t.isNeutral)
        #expect(t.domainMin == SIMD3<Float>(repeating: -7.5))
        #expect(t.domainMax == SIMD3<Float>(repeating: 3.75))
        #expect(near(t.inputValue(at: 1, channel: 2), -1.875))
        #expect(t.values[2] == SIMD3<Float>(repeating: 0.9))
    }

    @Test func threeComponentsAndCRLF() throws {
        let text = "Version 1\r\nFrom 0.0 1.0\r\nLength 2\r\nComponents 3\r\n{\r\n0 0.1 0.2\r\n1 0.9 0.8\r\n}\r\n"
        let t = try Spi1DParser.parse(text)
        #expect(t.components == 3)
        #expect(!t.isNeutral)
        #expect(t.values[0] == SIMD3<Float>(0, 0.1, 0.2))
        #expect(t.values[1] == SIMD3<Float>(1, 0.9, 0.8))
    }

    @Test func twoComponentsZeroBlue() throws {
        let text = "Version 1\nLength 2\nComponents 2\n{\n0 0.5\n1 0.75\n}\n"
        let t = try Spi1DParser.parse(text)
        #expect(t.values[1] == SIMD3<Float>(1, 0.75, 0))
        #expect(t.domainMin == SIMD3<Float>(repeating: 0))   // From defaults to 0 1
        #expect(t.domainMax == SIMD3<Float>(repeating: 1))
    }

    @Test func headerErrors() {
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("From 0 1\nLength 2\nComponents 1\n{\n0\n1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 2\nLength 2\nComponents 1\n{\n0\n1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nComponents 1\n{\n0\n1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nLength 2\nComponents 4\n{\n0\n1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nFrom 1 0\nLength 2\nComponents 1\n{\n0\n1\n}\n") }
    }

    @Test func dataErrors() {
        // Too few, too many, wrong arity, unterminated.
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nLength 3\nComponents 1\n{\n0\n1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nLength 1\nComponents 1\n{\n0\n1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nLength 2\nComponents 1\n{\n0\n1\n2\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nLength 2\nComponents 3\n{\n0 0\n1 1 1\n}\n") }
        #expect(throws: LUTParseError.self) { try Spi1DParser.parse("Version 1\nLength 2\nComponents 1\n{\n0\n1\n") }
    }
}

// MARK: - ASC CDL

@Suite("ASC CDL parser")
struct CDLParserTests {
    static let singleCC = """
    <?xml version="1.0" encoding="UTF-8"?>
    <ColorCorrection id="sh010_grade" xmlns="urn:ASC:CDL:v1.01">
        <Description>warm up</Description>
        <SOPNode>
            <Description>sop</Description>
            <Slope>1.1 1.0 0.9</Slope>
            <Offset>0.01 0 -0.02</Offset>
            <Power>1.0 1.05 0.95</Power>
        </SOPNode>
        <SatNode>
            <Saturation>0.8</Saturation>
        </SatNode>
    </ColorCorrection>
    """

    @Test func singleColorCorrection() throws {
        let doc = try CDLParser.parse(Self.singleCC)
        #expect(doc.rootElement == "ColorCorrection")
        #expect(doc.corrections.count == 1)
        let cc = doc.corrections[0]
        #expect(cc.id == "sh010_grade")
        #expect(cc.slope == SIMD3(1.1, 1.0, 0.9))
        #expect(cc.offset == SIMD3(0.01, 0, -0.02))
        #expect(cc.power == SIMD3(1.0, 1.05, 0.95))
        #expect(cc.saturation == 0.8)
        #expect(cc.descriptions == ["warm up", "sop"])
        #expect(cc.hasSOP && cc.hasSaturation)
        #expect(!cc.isIdentity())
    }

    @Test func collection() throws {
        let xml = """
        <ColorCorrectionCollection xmlns="urn:ASC:CDL:v1.01">
          <InputDescription>LogC4</InputDescription>
          <ViewingDescription>ACES 2.0 SDR</ViewingDescription>
          <Description>reel 1 looks</Description>
          <ColorCorrection id="a">
            <SOPNode><Slope>1 1 1</Slope><Offset>0 0 0</Offset><Power>1 1 1</Power></SOPNode>
            <SatNode><Saturation>1</Saturation></SatNode>
          </ColorCorrection>
          <ColorCorrection id="b">
            <SOPNode><Slope>2 2 2</Slope><Offset>0 0 0</Offset><Power>1 1 1</Power></SOPNode>
          </ColorCorrection>
          <ColorCorrection>
            <SatNode><Saturation>1.5</Saturation></SatNode>
          </ColorCorrection>
        </ColorCorrectionCollection>
        """
        let doc = try CDLParser.parse(xml)
        #expect(doc.rootElement == "ColorCorrectionCollection")
        #expect(doc.corrections.map(\.id) == ["a", "b", nil])
        #expect(doc.inputDescription == "LogC4")
        #expect(doc.viewingDescription == "ACES 2.0 SDR")
        #expect(doc.descriptions == ["reel 1 looks"])
        #expect(doc.corrections[0].isIdentity())
        #expect(doc.corrections[1].saturation == 1)        // SatNode missing → 1
        #expect(!doc.corrections[1].hasSaturation)
        #expect(doc.corrections[2].slope == SIMD3(1, 1, 1)) // SOPNode missing → identity SOP
        #expect(!doc.corrections[2].hasSOP)
        #expect(doc.corrections[2].saturation == 1.5)
    }

    @Test func colorDecisionList() throws {
        let xml = """
        <?xml version="1.0"?>
        <ColorDecisionList xmlns="urn:ASC:CDL:v1.01">
          <ColorDecision>
            <MediaRef ref="A001C001.mov"/>
            <ColorCorrection id="d1">
              <SOPNode><Slope>0.9 0.9 0.9</Slope><Offset>0.1 0.1 0.1</Offset><Power>1 1 1</Power></SOPNode>
            </ColorCorrection>
          </ColorDecision>
          <ColorDecision>
            <ColorCorrection id="d2">
              <SOPNode><Slope>1 1 1</Slope><Offset>0 0 0</Offset><Power>2 2 2</Power></SOPNode>
              <SatNode><Saturation>0</Saturation></SatNode>
            </ColorCorrection>
          </ColorDecision>
        </ColorDecisionList>
        """
        let doc = try CDLParser.parse(xml)
        #expect(doc.rootElement == "ColorDecisionList")
        #expect(doc.corrections.map(\.id) == ["d1", "d2"])
        #expect(doc.corrections[1].power == SIMD3(2, 2, 2))
    }

    @Test func prefixedElementsAndAltSatSpelling() throws {
        let xml = """
        <cdl:ColorCorrection xmlns:cdl="urn:ASC:CDL:v1.2" id="p">
          <cdl:SOPNode><cdl:Slope>1.5 1.5 1.5</cdl:Slope></cdl:SOPNode>
          <cdl:SATNode><cdl:Saturation>1.2</cdl:Saturation></cdl:SATNode>
        </cdl:ColorCorrection>
        """
        let cc = try #require(try CDLParser.parse(xml).corrections.first)
        #expect(cc.id == "p")
        #expect(cc.slope == SIMD3(1.5, 1.5, 1.5))
        #expect(cc.saturation == 1.2)
    }

    @Test func malformed() {
        #expect(throws: LUTParseError.self) {
            try CDLParser.parse("<ColorCorrection><SOPNode><Slope>1 1</Slope></SOPNode></ColorCorrection>")
        }
        #expect(throws: LUTParseError.self) {
            try CDLParser.parse("<ColorCorrection><SatNode><Saturation>lots</Saturation></SatNode></ColorCorrection>")
        }
        #expect(throws: LUTParseError.self) { try CDLParser.parse("<ColorCorrectionCollection></ColorCorrectionCollection>") }
        #expect(throws: LUTParseError.self) { try CDLParser.parse("<ColorCorrection><SOPNode>") }
        #expect(throws: LUTParseError.self) { try CDLParser.parse("not xml at all") }
    }

    @Test func sopEvaluationASC() {
        // out = clamp(x·s + o, 0, 1) ^ p
        #expect(near(CDLMath.sop(0.5, slope: 1.2, offset: 0.1, power: 2, style: .asc), 0.49))
        #expect(CDLMath.sop(0.1, slope: 1, offset: -0.2, power: 2, style: .asc) == 0)
        #expect(CDLMath.sop(0.9, slope: 2, offset: 0, power: 0.5, style: .asc) == 1)
    }

    @Test func sopEvaluationNoClamp() {
        #expect(near(CDLMath.sop(0.9, slope: 2, offset: 0, power: 0.5, style: .noClamp), 1.8.squareRoot()))
        // Negative results skip the power and pass through.
        #expect(near(CDLMath.sop(0.1, slope: 1, offset: -0.2, power: 2, style: .noClamp), -0.1))
    }

    @Test func saturationPreservesRec709Luma() {
        let rgb = SIMD3<Double>(0.6, 0.3, 0.1)
        let luma = (rgb * CDLMath.rec709Luma).sum()
        let out = CDLMath.saturate(rgb, 0.5, style: .noClamp)
        #expect(near((out * CDLMath.rec709Luma).sum(), luma, 1e-12))
        #expect(near(CDLMath.saturate(rgb, 0, style: .asc), SIMD3(repeating: luma), 1e-12))
        #expect(near(CDLMath.saturate(rgb, 1, style: .asc), rgb, 1e-12))
    }

    @Test func fullCorrection() throws {
        let cc = try #require(try CDLParser.parse(Self.singleCC).corrections.first)
        let out = cc.apply(SIMD3(0.5, 0.5, 0.5))
        let r = pow(0.5 * 1.1 + 0.01, 1.0)
        let g = pow(0.5 * 1.0, 1.05)
        let b = pow(0.5 * 0.9 - 0.02, 0.95)
        let sop = SIMD3(r, g, b)
        let luma = (sop * CDLMath.rec709Luma).sum()
        let expected = SIMD3(repeating: luma) + 0.8 * (sop - SIMD3(repeating: luma))
        #expect(near(out, expected, 1e-12))
        #expect(near(cc.sop(0.5, channel: 2), b))
    }
}

// MARK: - .spimtx

@Suite("SPI matrix parser")
struct SpiMtxParserTests {
    @Test func identity() throws {
        let m = try SpiMtxParser.parse("1 0 0 0\n0 1 0 0\n0 0 1 0\n")
        #expect(m.isIdentity())
        #expect(m.determinant == 1)
        #expect(m.preservesWhite)
        #expect(m.apply(SIMD3(0.2, 0.4, 0.6)) == SIMD3(0.2, 0.4, 0.6))
    }

    @Test func offsetIsIn16BitCodeValues() throws {
        let m = try SpiMtxParser.parse("1 0 0 65535  0 1 0 0  0 0 1 -6553.5")
        #expect(m.rawOffset == SIMD3(65535, 0, -6553.5))
        #expect(near(m.offset, SIMD3(1, 0, -0.1)))
        #expect(!m.isIdentity())
        #expect(near(m.apply(SIMD3(0, 0.5, 0.5)), SIMD3(1, 0.5, 0.4)))
    }

    @Test func matrixMath() throws {
        let m = try SpiMtxParser.parse("""
        0.6 0.3 0.1 0
        0.2 0.7 0.1 0
        0.0 0.1 0.9 0
        """)
        #expect(m.preservesWhite)
        #expect(near(m.rowSums, SIMD3(1, 1, 1), 1e-12))
        #expect(m.column(0) == SIMD3(0.6, 0.2, 0.0))
        // det = 0.6(0.63-0.01) - 0.3(0.18-0) + 0.1(0.02-0)
        #expect(near(m.determinant, 0.6 * 0.62 - 0.3 * 0.18 + 0.1 * 0.02, 1e-12))
        #expect(near(m.apply(SIMD3(1, 1, 1)), SIMD3(1, 1, 1), 1e-12))
    }

    @Test func wrongCountOrJunkFails() {
        #expect(throws: LUTParseError.self) { try SpiMtxParser.parse("1 0 0\n0 1 0\n0 0 1\n") }
        #expect(throws: LUTParseError.self) { try SpiMtxParser.parse("1 0 0 0 0 1 0 0 0 0 1 x") }
        #expect(throws: LUTParseError.self) { try SpiMtxParser.parse("") }
    }
}


// MARK: - .spi3d

@Suite struct Spi3DParserTests {
    /// Writes an identity-ish n³ spi3d with entries in blue-fastest order (as OCIO bakes it).
    private func spi3d(_ n: Int, transform: (Int, Int, Int) -> (Float, Float, Float) = { r, g, b in
        (Float(r), Float(g), Float(b)) }, header: String? = nil) -> String {
        var s = header ?? "SPILUT 1.0\n3 3\n\(n) \(n) \(n)\n"
        for r in 0..<n { for g in 0..<n { for b in 0..<n {
            let v = transform(r, g, b)
            s += "\(r) \(g) \(b) \(v.0) \(v.1) \(v.2)\n"
        } } }
        return s
    }

    @Test func parsesCubicIdentityInRedFastestOrder() throws {
        let t = try Spi3DParser.parse(spi3d(3))
        #expect(t.size == 3)
        #expect(t.values.count == 27)
        #expect(t.domainMin == SIMD3(repeating: 0))
        #expect(t.domainMax == SIMD3(repeating: 1))
        #expect(t[r: 2, g: 0, b: 1] == SIMD3<Float>(2, 0, 1))
        #expect(t.values[1] == SIMD3<Float>(1, 0, 0))   // red varies fastest
    }

    @Test func acceptsEntriesInAnyOrderWithCommentsAndBlanks() throws {
        var body = ""
        for r in 0..<2 { for g in 0..<2 { for b in 0..<2 { body += "\(r) \(g) \(b) \(r) \(g) \(b)\n" } } }
        let shuffled = body.split(separator: "\n").reversed().joined(separator: "\n\n# note\n")
        let t = try Spi3DParser.parse("spilut 1.0\r\n3 3\r\n2 2 2\r\n" + shuffled.replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(t[r: 1, g: 0, b: 0] == SIMD3<Float>(1, 0, 0))
        #expect(t[r: 0, g: 1, b: 1] == SIMD3<Float>(0, 1, 1))
    }

    @Test func rejectsNonUniformSize() {
        #expect(throws: LUTParseError.self) { try Spi3DParser.parse("SPILUT 1.0\n3 3\n2 2 3\n") }
    }

    @Test func rejectsBadHeaderAndSize() {
        #expect(throws: LUTParseError.self) { try Spi3DParser.parse("CUBE 1.0\n3 3\n2 2 2\n") }
        #expect(throws: LUTParseError.self) { try Spi3DParser.parse("SPILUT 1.0\n3 3\nabc\n") }
        #expect(throws: LUTParseError.self) { try Spi3DParser.parse("SPILUT 1.0\n3 3\n1 1 1\n0 0 0 0 0 0\n") }
        #expect(throws: LUTParseError.self) { try Spi3DParser.parse("SPILUT 1.0\n3 3\n") }
    }

    @Test func rejectsOutOfRangeDuplicateMissingAndNonNumeric() {
        #expect(throws: LUTParseError.self) {
            try Spi3DParser.parse(spi3d(2).replacingOccurrences(of: "1 1 1 1.0 1.0 1.0", with: "1 1 2 1.0 1.0 1.0"))
        }
        #expect(throws: LUTParseError.self) {
            try Spi3DParser.parse(spi3d(2).replacingOccurrences(of: "1 1 1 1.0 1.0 1.0", with: "0 0 0 1.0 1.0 1.0"))
        }
        #expect(throws: LUTParseError.self) {
            try Spi3DParser.parse(spi3d(2).replacingOccurrences(of: "1 1 1 1.0 1.0 1.0\n", with: ""))
        }
        #expect(throws: LUTParseError.self) {
            try Spi3DParser.parse(spi3d(2).replacingOccurrences(of: "1 1 1 1.0 1.0 1.0", with: "1 1 1 1.0 x 1.0"))
        }
    }

    @Test func ignoresTrailingLinesOnceComplete() throws {
        let t = try Spi3DParser.parse(spi3d(2) + "garbage after the table\n0 0 0 9 9 9\n")
        #expect(t[r: 0, g: 0, b: 0] == SIMD3<Float>(0, 0, 0))
    }

    @Test func formatDetection() {
        #expect(LUTFileFormat(pathExtension: "SPI3D") == .spi3d)
    }
}


// MARK: - 3D preview camera

@Suite struct LUT3DCameraStateTests {
    private func freshDefaults() -> UserDefaults {
        let name = "LUT3DCameraStateTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func missingSavedStateGivesDefaults() {
        #expect(LUT3DCameraState.load(from: freshDefaults()) == .default)
        #expect(LUT3DCameraState(propertyList: "garbage") == .default)
    }

    @Test func roundTripsThroughUserDefaults() {
        let d = freshDefaults()
        let cam = LUT3DCameraState(yaw: -1.25, pitch: 0.8, distance: 5.5, target: SIMD3(0.25, -0.5, 0.125))
        cam.save(to: d)
        #expect(LUT3DCameraState.load(from: d) == cam)
    }

    @Test func sanitisesNonFiniteAndOutOfRangeValues() {
        let s = LUT3DCameraState(propertyList: ["yaw": Double.nan, "pitch": 9.0, "distance": 0.01,
                                                "targetX": 30.0, "targetY": 0.0, "targetZ": 0.0])
        #expect(s.yaw == LUT3DCameraState.defaultYaw)
        #expect(s.pitch == LUT3DCameraState.pitchLimit)
        #expect(s.distance == LUT3DCameraState.distanceRange.lowerBound)
        #expect(abs(simd_length(s.target) - LUT3DCameraState.maxPan) < 1e-5)

        let far = LUT3DCameraState(propertyList: ["distance": 1e9, "pitch": -9.0, "targetZ": Double.infinity])
        #expect(far.distance == LUT3DCameraState.distanceRange.upperBound)
        #expect(far.pitch == -LUT3DCameraState.pitchLimit)
        #expect(far.target == .zero)
    }

    @Test func isDefaultUsesASmallTolerance() {
        #expect(LUT3DCameraState.default.isDefault)
        var c = LUT3DCameraState.default
        c.yaw += 5e-4
        c.distance -= 5e-4
        #expect(c.isDefault)
        c.pitch += 0.01
        #expect(!c.isDefault)
        var panned = LUT3DCameraState.default
        panned.target = SIMD3(0.002, 0, 0)
        #expect(!panned.isDefault)
        var zoomed = LUT3DCameraState.default
        zoomed.distance = 5
        #expect(!zoomed.isDefault)
        var wrapped = LUT3DCameraState.default
        wrapped.yaw += 2 * .pi
        #expect(wrapped.isDefault)
    }

    @Test func wrapsYaw() {
        let s = LUT3DCameraState(yaw: 3 * .pi, pitch: 0, distance: 3, target: .zero).sanitized()
        #expect(abs(abs(s.yaw) - .pi) < 1e-4)
    }
}


// MARK: - .cc sniffing (CDL vs C++ source)

@Suite struct CDLSnifferTests {
    private func sniff(_ s: String) -> Bool { CDLSniffer.looksLikeCDL(Data(s.utf8)) }

    @Test func detectsBareColorCorrection() {
        #expect(sniff("<ColorCorrection id=\"shot_010\">\n  <SOPNode/>\n</ColorCorrection>\n"))
        #expect(sniff("<colorcorrection>"))
    }

    @Test func detectsAfterDeclarationBOMWhitespaceAndComments() {
        #expect(sniff("<?xml version=\"1.0\"?><ColorCorrection id=\"a\">"))
        #expect(sniff("\u{FEFF}\n  <?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!-- graded in Resolve -->\n<!-- v2 -->\n<ColorCorrection>"))
        #expect(sniff("\r\n\t<!DOCTYPE x>\n<ColorCorrectionCollection xmlns=\"urn:ASC:CDL:v1.01\">"))
        #expect(sniff("<?xml version=\"1.0\"?>\n<ColorDecisionList>"))
    }

    @Test func rejectsCppSource() {
        #expect(!sniff("#include <iostream>\n\nint main() { return 0; }\n"))
        #expect(!sniff("// ColorCorrection helpers\nnamespace foo {\n}\n"))
        #expect(!sniff("/* <ColorCorrection> in a comment */\nclass ColorCorrection {};\n"))
        #expect(!sniff("namespace foo { struct Bar; }"))
        #expect(!sniff(""))
        #expect(!sniff("<?xml version=\"1.0\"?><Project/>"))
    }

    @Test func rejectsUnterminatedHeader() {
        #expect(!sniff("<!-- never closed <ColorCorrection>"))
    }

    @Test func extensionsRoutedThroughCppSource() {
        #expect(CDLSniffer.cppSourceExtensions == ["cc", "cpp", "cxx", "cp", "c++"])
    }
}
