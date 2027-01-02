import Foundation
import Testing
@testable import HermesHQNative

@MainActor @Suite struct SheetCalculationTests {
    @Test(arguments: [
        ("_xlfn.IFNA(1/0,99)", "#DIV/0!"), ("IFNA(#VALUE!,99)", "#VALUE!"), ("IFNA(NA(),99)", "99"),
        ("IFNA(MATCH(9,A1:A3,0),99)", "99"), ("IFNA(\"#N/A\",99)", "#N/A"), ("IFERROR(IFNA(1/0,99),42)", "42"),
        ("IFNA(Growth,99)", "unsupported"), ("IFERROR(Growth,99)", "unsupported"), ("IFNA(#N/AX,99)", "unsupported"),
        ("IFNA(XIRR(A1:A3),99)", "unsupported"),
        ("AND(B1)", "#VALUE!"), ("OR(B1:B2)", "#VALUE!"), ("AND(B3)", "#VALUE!"), ("AND(A1:B2)", "TRUE"),
        ("AND(A1:A3)", "FALSE"), ("AND(A1,B3)", "TRUE"), ("OR(A3,B3)", "FALSE"), ("OR(\"TRUE\",FALSE)", "TRUE"),
        ("AND(\"other\")", "#VALUE!"), ("AND(B4)", "#DIV/0!"), ("OR(TRUE,B4)", "#DIV/0!"), ("AND(B3:B4)", "#DIV/0!"),
        ("PRODUCT(B1:B2)", "0"), ("PRODUCT(B1:B3,2)", "2"), ("PRODUCT(A1:A2)", "6"), ("PRODUCT(A1:A3)", "0"),
        ("10^400", "#NUM!"), ("IFERROR(10^400,42)", "42"), ("IFERROR(POWER(10,400),42)", "42"),
        ("IFERROR((-1)^0.5,42)", "42"), ("IFERROR(POWER(-1,0.5),42)", "42"), ("IFERROR(10^400>0,42)", "42"),
        ("IFERROR(1E308*2,42)", "42"), ("IFERROR(1E308+1E308,42)", "42"), ("2^3", "8"), ("POWER(2,3)", "8"),
        ("IFERROR(ROUND(1,400),0)", "1"), ("ROUND(123,-400)", "0"), ("ROUND(-2.675,2)", "-2.68"),
        ("ROUND(155,-1)", "160"), ("ROUNDUP(1.231,400)", "1.231"), ("ROUNDDOWN(1.231,2)", "1.23"),
    ]) func formulas(source: String, expected: String) throws {
        let grid: [[SheetFormula.Value]] = [
            [.number(2), .blank], [.number(3), .blank], [.number(0), .words("note")], [.truth(true), .error("#DIV/0!")],
        ]
        let run = SheetFormula(cell: { _, row, column in grid[row][column] }, extent: { _ in (4, 2) })
        let result: String
        do { result = try run.value(source).words }
        catch let failure as SheetFormula.Failure { result = failure.words }
        catch is SheetFormula.Unsupported { result = "unsupported" }
        #expect(result == expected)
    }

    @Test(arguments: [",", ";"]) func separators(_ sep: String) throws {
        let run = SheetFormula(cell: { _, _, _ in .blank }, extent: { _ in (0, 0) })
        #expect(try run.value("IFERROR(1/0\(sep)\"ok\")") == .words("ok"))
        #expect(try run.value("IFNA(#N/A\(sep)9)") == .number(9))
        #expect(try run.value("IFERROR(7\(sep)1/0)") == .number(7))
        #expect(try run.value("IF(FALSE\(sep)\(sep)7)") == .number(7))
        #expect(try run.value("IFERROR(1/0\(sep))") == .blank)
        #expect(try run.value("IFERROR(1/0+IF(TRUE\(sep)\"a;b,c\"\(sep)0)\(sep)7)") == .number(7))
    }

    @Test(arguments: [
        (1234.5, "0.00E-00", "1.23E03"), (0.0012345, "0.00E-00", "1.23E-03"),
        (1234.5, "0.00E+00 \"kg\"", "1.23E+03 kg"), (-0.0012345, "0.00E+000\" m/s\"", "-1.23E-003 m/s"),
        (-1234.5, "0.00E-00;[Red](0.00E-00)", "(1.23E03)"), (0, "0.00E+00", "0.00E+00"),
        (1.2, "0.0#E+0", "1.2E+0"), (1e120, "0.00E+00", "1.00E+120"),
        (0.001234567891234, "##0.00E+00", "0.001234567891234"), (0.0012345, "0.00E+##", "0.0012345"),
    ]) func scientific(number: Double, code: String, expected: String) {
        #expect(SheetNumberFormat.text(number, code: code).text == expected)
    }

    @Test func storedAndCalculatedCellsShowAndCopyTheSameValues() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".xlsx")
        defer { try? FileManager.default.removeItem(at: file) }
        let data = try #require(Data(base64Encoded: Self.book, options: .ignoreUnknownCharacters))
        try data.write(to: file)
        let page = try #require(await SheetBook.open(file)?.page(0))
        let rows = [
            ["Input", "Source", "Result", "Amount"],
            ["TRUE", "#DIV/0!", "#DIV/0!", "1.23E-03"],
            ["2", "#N/A", "99", "1.23E+03 kg"],
            ["3", "#N/A", "#N/A", "1.23E+03"],
            ["0", "#DIV/0!", "#DIV/0!", "1.23E+03 kg"],
            ["", "99", "#DIV/0!", "1.23E+03 kg"],
            ["note", "#DIV/0!", "#DIV/0!", "=IFNA(Growth,99)"],
            ["", "FALSE", "TRUE", "0"],
            ["", "#VALUE!", "#VALUE!", "6"],
        ]
        #expect(page.rows.map { row in page.columns.map { row.cell($0)?.text ?? "" } } == rows)
        #expect(page.plain == rows.map { $0.joined(separator: "\t") }.joined(separator: "\n"))
    }

    // Same cells as the Calculations.xlsx fixture in qa15-workbook.spec.ts.
    private static let book = """
        UEsDBBQAAAAIAAAAIQA23perkwAAAOoAAAAPAAAAeGwvd29ya2Jvb2sueG1sjY9LDoMwDESvEvkANXTRBQI27abHSINpIpIY2UHt8Yv47LvyWDN+1rQflunF
        PJlvilk78KXMDaI6T8nqhWfKqzOyJFvWVd6os5Ad1BOVFPFaVTdMNmTYCY38w+BxDI4e7JZEuewQoWhL4Kw+zAp9u33QY5psE3Vwt9EtRwzM5jyHDmow0oRV
        yHOoAfsWz2M8+/U/UEsDBBQAAAAIAAAAIQC2VKrPjgAAAPEAAAAaAAAAeGwvX3JlbHMvd29ya2Jvb2sueG1sLnJlbHONzz0OwjAMBeCrVDlA3TIwoCYTS1fE
        BaLUbaI2P7KNgNsTMaAiMTBZfpa+Jw8X3KyEnNiHws0jbom18iLlBMDOY7Tc5oKpXuZM0UpdaYFi3WoXhEPXHYH2hjLD3mzGSSsap14112fBf+w8z8HhObtb
        xCQ/KuCeaWWPKBW1tKBo9YkY3qNvq6rADPD1oXkBUEsDBBQAAAAIAAAAIQBJeBGnuQAAAE0BAAANAAAAeGwvc3R5bGVzLnhtbG2QMQ+CMBCFd39FcwuDkTsN
        MBjaxWji7OJKoICxLYSWRP+9RYhKsEuv372799LUuqeSl1pKxx5aGcuhdq7dI9q8ljqzYdNK4ztl0+nM+WdXoW07mRV2GNIKd0QJ6uxmQKSm1yftLMub3jgO
        OxAr5s/E2XidCw7bJAI27jw0heRAIdFxQwQo/qnjmTp4q9dEDO4VBDi54GQv0lwqdS0/OSIf7VH+LHzbzMgQaMniJdsOCCcDX30/ULwAUEsDBBQAAAAIAAAA
        IQAPgoxGcAEAAFsEAAAYAAAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sjZRbb4JAEIXf+yusfbHRMAtIVbJushbbmDTaYNvXhtKlNOUWWNSf3wUthFuVtz1z
        9nwzEwDvw/gncRnjvYPvBcm873Ie6QCJ7TLfSqQwYoGoOGHsW1wc4y9IophZn/kl3wMFoTvwre+gT3CuGRa3yFVPPDgO9wTbPT7vJzwW9R1ZBVHKMewIBrtW
        2oZpbLP2msmS1Ou4R/0wDcoaZNA6/iN3ytUAJkSHvB88J5BWD2s6kAGNZrNbDE7mvjFWb4CuyzuZO/ctlMJ2DBNrk3MCkhCSFXWsdbeT2ZRmI4K3BtoGU5sw
        5TiOAElnSGr7zrpY4yZLvZiFqolim2VSidDax3GINtROmz8HgyJwaZobs5GZ1YRMFX2htKJkhNDwBHH+eW3+1hWEnFWHo2tj8ECftstRBXEiN7R89EcRzN1K
        q52jZflU1emkFnTURw392dwYr/cvAzrV6cX5k4q3WNu0KRfxoqVxLR5D+dljKP4n5BdQSwECFAMUAAAACAAAACEANt6Xq5MAAADqAAAADwAAAAAAAAAAAAAA
        gAEAAAAAeGwvd29ya2Jvb2sueG1sUEsBAhQDFAAAAAgAAAAhALZUqs+OAAAA8QAAABoAAAAAAAAAAAAAAIABwAAAAHhsL19yZWxzL3dvcmtib29rLnhtbC5y
        ZWxzUEsBAhQDFAAAAAgAAAAhAEl4Eae5AAAATQEAAA0AAAAAAAAAAAAAAIABhgEAAHhsL3N0eWxlcy54bWxQSwECFAMUAAAACAAAACEAD4KMRnABAABbBAAA
        GAAAAAAAAAAAAAAAgAFqAgAAeGwvd29ya3NoZWV0cy9zaGVldDEueG1sUEsFBgAAAAAEAAQABgEAABAEAAAAAA==
        """
}
