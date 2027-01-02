import Foundation

/// A finished file of an export
public struct ReportFile: Sendable, Equatable {
    public var name: String, type: String, data: Data
    public init(name: String, type: String, data: Data) { self.name = name; self.type = type; self.data = data }
}

/// Rows of numbers for evaluation: as CSV with fixed English column names, as Excel sheet with the names the app gives them.
public struct ReportTable: Sendable, Equatable {
    public enum Cell: Sendable, Equatable {
        case text(String?), number(Double?), date(String?)
    }
    /// Name of the CSV file and key of the sheet's title
    public var name: String, columns: [String], rows: [[Cell]]
    public init(_ name: String, _ columns: [String], _ rows: [[Cell]]) { self.name = name; self.columns = columns; self.rows = rows }

    /// RFC 4180, UTF-8 with byte order mark (Excel would otherwise garble umlauts)
    public var csv: Data {
        func field(_ s: String) -> String {
            // A folder or film named "=…" must not become a formula
            let t = s.first.map { "=+-@\t\r".contains($0) } == true ? "'" + s : s
            return t.contains { $0 == "," || $0 == "\"" || $0.isNewline } ? "\"" + t.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : t
        }
        let lines = [columns.joined(separator: ",")] + rows.map { r in
            r.map { c in
                switch c {
                case .text(let s), .date(let s): field(s ?? "")
                case .number(let x): x.flatMap { $0.isFinite ? Self.plain($0) : nil } ?? ""
                }
            }.joined(separator: ",")
        }
        return Data([0xEF, 0xBB, 0xBF]) + Data((lines.joined(separator: "\r\n") + "\r\n").utf8)
    }

    static func plain(_ x: Double) -> String { x == x.rounded() && abs(x) < 1e15 ? String(Int64(x)) : String(x) }
}

/// ZIP without compression: enough for a few hundred kilobytes, and an Excel file is a ZIP as well.
public enum ZipArchive {
    public static func data(_ files: [ReportFile], at date: Date = Date()) -> Data {
        var out = Data(), directory = Data()
        let c = Calendar(identifier: .gregorian).dateComponents(in: .current, from: date)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | (c.second ?? 0) / 2)
        let day = UInt16(max(0, (c.year ?? 1980) - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        for f in files {
            let name = Data(f.name.utf8), offset = UInt32(out.count)
            var common = Data()
            // Version 2.0, names in UTF-8, stored
            common.add(UInt16(20)); common.add(UInt16(0x0800)); common.add(UInt16(0)); common.add(time); common.add(day)
            common.add(crc32(f.data)); common.add(UInt32(f.data.count)); common.add(UInt32(f.data.count))
            common.add(UInt16(name.count)); common.add(UInt16(0))
            out.add(UInt32(0x0403_4B50)); out += common; out += name; out += f.data
            directory.add(UInt32(0x0201_4B50)); directory.add(UInt16(20)); directory += common
            directory.add(UInt16(0)); directory.add(UInt16(0)); directory.add(UInt16(0)); directory.add(UInt32(0)); directory.add(offset)
            directory += name
        }
        let start = UInt32(out.count)
        out += directory
        out.add(UInt32(0x0605_4B50)); out.add(UInt32(0)); out.add(UInt16(files.count)); out.add(UInt16(files.count))
        out.add(UInt32(directory.count)); out.add(start); out.add(UInt16(0))
        return out
    }

    private static let table: [UInt32] = (0..<256).map { i in (0..<8).reduce(UInt32(i)) { c, _ in c & 1 == 1 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 } }
    static func crc32(_ d: Data) -> UInt32 { ~d.reduce(~UInt32(0)) { table[Int(($0 ^ UInt32($1)) & 0xFF)] ^ ($0 >> 8) } }
}

private extension Data {
    mutating func add<T: FixedWidthInteger>(_ x: T) { Swift.withUnsafeBytes(of: x.littleEndian) { append(contentsOf: $0) } }
}

/// Excel file with one sheet per table: numbers and dates are real ones, the heading stays in view, every column can be filtered.
public enum ExcelFile {
    public static func data(_ tables: [ReportTable], sheet: (String) -> String, column: (String) -> String, value: (_ column: String, _ text: String) -> String = { $1 }, zone: TimeZone = .current) -> Data {
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let rel = "http://schemas.openxmlformats.org/officeDocument/2006/relationships", pack = "http://schemas.openxmlformats.org/package/2006"
        let numbers = tables.indices.map { $0 + 1 }
        var files: [ReportFile] = []
        func add(_ n: String, _ x: String) { files.append(ReportFile(name: n, type: "", data: Data((head + x).utf8))) }
        add("[Content_Types].xml", "<Types xmlns=\"\(pack)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml\"/>"
            + numbers.map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>" }.joined() + "</Types>")
        add("_rels/.rels", "<Relationships xmlns=\"\(pack)/relationships\"><Relationship Id=\"rId1\" Type=\"\(rel)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
        var used = Set<String>()
        let names = tables.map { t in
            // At most 31 characters, none of []:*?/\ and every name once
            var n = String(sheet(t.name).filter { !"[]:*?/\\".contains($0) }.prefix(28)), i = 2
            while !used.insert(n.lowercased()).inserted { n = String(n.prefix(26)) + " \(i)"; i += 1 }
            return n
        }
        add("xl/workbook.xml", "<workbook xmlns=\"\(main)\" xmlns:r=\"\(rel)\"><sheets>"
            + numbers.map { "<sheet name=\"\(ReportDocument.escape(names[$0 - 1]))\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined() + "</sheets></workbook>")
        add("xl/_rels/workbook.xml.rels", "<Relationships xmlns=\"\(pack)/relationships\">"
            + numbers.map { "<Relationship Id=\"rId\($0)\" Type=\"\(rel)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined()
            + "<Relationship Id=\"rId\(tables.count + 1)\" Type=\"\(rel)/styles\" Target=\"styles.xml\"/></Relationships>")
        // 0 plain, 1 heading, 2 date with time
        add("xl/styles.xml", "<styleSheet xmlns=\"\(main)\"><fonts count=\"2\"><font><sz val=\"11\"/><name val=\"Calibri\"/></font><font><b/><sz val=\"11\"/><color rgb=\"FFFFFFFF\"/><name val=\"Calibri\"/></font></fonts><fills count=\"3\"><fill><patternFill patternType=\"none\"/></fill><fill><patternFill patternType=\"gray125\"/></fill><fill><patternFill patternType=\"solid\"><fgColor rgb=\"FF1F3A5F\"/></patternFill></fill></fills><borders count=\"1\"><border/></borders><cellStyleXfs count=\"1\"><xf/></cellStyleXfs><cellXfs count=\"3\"><xf xfId=\"0\"/><xf xfId=\"0\" fontId=\"1\" fillId=\"2\" applyFont=\"1\" applyFill=\"1\"/><xf xfId=\"0\" numFmtId=\"22\" applyNumberFormat=\"1\"/></cellXfs></styleSheet>")
        for (i, t) in tables.enumerated() {
            let titles = t.columns.map(column)
            func text(_ s: String, _ at: String, _ style: Int = 0) -> String {
                "<c r=\"\(at)\" t=\"inlineStr\" s=\"\(style)\"><is><t xml:space=\"preserve\">\(ReportDocument.escape(clean(s)))</t></is></c>"
            }
            var x = "<worksheet xmlns=\"\(main)\"><sheetViews><sheetView workbookViewId=\"0\"><pane ySplit=\"1\" topLeftCell=\"A2\" activePane=\"bottomLeft\" state=\"frozen\"/></sheetView></sheetViews><cols>"
            for (n, c) in titles.enumerated() {
                let longest = t.rows.prefix(200).map { r in
                    switch r[n] {
                    case .text(let s): s?.count ?? 0
                    case .date: 16
                    case .number: 8
                    }
                }.max() ?? 0
                x += "<col min=\"\(n + 1)\" max=\"\(n + 1)\" width=\"\(min(48, max(longest, c.count + 4) + 2))\" customWidth=\"1\"/>"
            }
            x += "</cols><sheetData><row r=\"1\">" + titles.enumerated().map { text($1, letters($0) + "1", 1) }.joined() + "</row>"
            for (r, row) in t.rows.enumerated() {
                x += "<row r=\"\(r + 2)\">"
                for (n, c) in row.enumerated() {
                    let at = letters(n) + String(r + 2)
                    switch c {
                    case .text(let s?) where !s.isEmpty: x += text(value(t.columns[n], s), at)
                    case .number(let v?) where v.isFinite: x += "<c r=\"\(at)\"><v>\(v)</v></c>"
                    case .date(let s?): x += serial(s, zone).map { "<c r=\"\(at)\" s=\"2\"><v>\($0)</v></c>" } ?? text(s, at)
                    default: break
                    }
                }
                x += "</row>"
            }
            x += "</sheetData><autoFilter ref=\"A1:\(letters(max(0, t.columns.count - 1)))\(t.rows.count + 1)\"/></worksheet>"
            add("xl/worksheets/sheet\(i + 1).xml", x)
        }
        return ZipArchive.data(files)
    }

    static func letters(_ n: Int) -> String { (n >= 26 ? letters(n / 26 - 1) : "") + String(UnicodeScalar(UInt8(65 + n % 26))) }

    /// Days since 30 December 1899, in the wall time of the device
    static func serial(_ iso: String, _ zone: TimeZone) -> Double? {
        guard let d = try? Date(iso, strategy: .iso8601) else { return nil }
        return (d.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: d))) / 86_400 + 25_569
    }

    /// XML 1.0 knows no control characters
    private static func clean(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" }))
    }
}
