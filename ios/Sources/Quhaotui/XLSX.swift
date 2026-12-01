import Foundation

// MARK: - XLSX / CSV 解析（纯 Swift，不引第三方库）
//
// 背景：站方批量创建用 SheetJS 解析 xlsx/csv（含 GB2312 兜底），只读第一张表，
// 表头映射见 SPEC_DETAILS.md §1.2。原生侧自己实现最小解析：
// - ZIP：读 End of Central Directory → central directory → local file header；
//   stored（method 0）直接取，deflate（method 8）用下面纯 Swift 的 inflate。
// - XML：Foundation XMLParser 读 xl/sharedStrings.xml 与 xl/worksheets/sheet1.xml。
// - 不支持 .xls（BIFF 二进制格式）：调用方会收到“文件解析失败，请检查模板格式”。

enum XLSXError: LocalizedError {
    case invalidFile
    case unsupportedCompression
    case corruptData
    case missingSheet

    var errorDescription: String? {
        // 调用方直接 toast(error.localizedDescription)，文案与任务要求一致。
        "文件解析失败，请检查模板格式"
    }
}

/// 最小 xlsx 解析：只读第一张表，返回行→列字符串。
enum XLSXParser {
    static func parseRows(data: Data) throws -> [[String]] {
        let zip = try ZipArchive(data: data)
        var sharedStrings: [String] = []
        if let ssData = try? zip.data(for: "xl/sharedStrings.xml") {
            sharedStrings = (try? SharedStringsParser.parse(data: ssData)) ?? []
        }
        guard let sheetData = try? zip.data(for: "xl/worksheets/sheet1.xml") else {
            throw XLSXError.missingSheet
        }
        return try SheetParser.parse(data: sheetData, sharedStrings: sharedStrings)
    }
}

// MARK: - ZIP（只实现读 EOCD / central directory / local header，method 0 与 8）

private struct ZipArchive {
    struct Entry {
        var name: String
        var method: UInt16
        var compressedSize: Int
        var uncompressedSize: Int
        var localHeaderOffset: Int
    }

    let data: Data
    let entries: [Entry]

    init(data: Data) throws {
        self.data = data
        guard let eocd = ZipArchive.findEOCD(in: data) else {
            throw XLSXError.invalidFile
        }
        let cdOffset = Int(eocd.cdOffset)
        let cdCount = Int(eocd.count)
        guard cdOffset >= 0, cdOffset + 4 <= data.count else {
            throw XLSXError.invalidFile
        }
        var found: [Entry] = []
        var pos = cdOffset
        for _ in 0..<cdCount {
            guard pos + 46 <= data.count,
                  data.u32(pos) == 0x02014B50 else { break }
            let method = data.u16(pos + 10)
            let compressedSize = Int(data.u32(pos + 20))
            let uncompressedSize = Int(data.u32(pos + 24))
            let nameLen = Int(data.u16(pos + 28))
            let extraLen = Int(data.u16(pos + 30))
            let commentLen = Int(data.u16(pos + 32))
            let localOffset = Int(data.u32(pos + 42))
            guard pos + 46 + nameLen <= data.count else { break }
            let nameData = data[pos + 46 ..< pos + 46 + nameLen]
            guard let name = String(data: nameData, encoding: .utf8) else { break }
            found.append(Entry(
                name: name, method: method,
                compressedSize: compressedSize, uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset
            ))
            pos += 46 + nameLen + extraLen + commentLen
        }
        guard !found.isEmpty else { throw XLSXError.invalidFile }
        self.entries = found
    }

    func data(for name: String) throws -> Data {
        guard let entry = entries.first(where: { $0.name == name }) else {
            throw XLSXError.invalidFile
        }
        let off = entry.localHeaderOffset
        guard off + 30 <= data.count, data.u32(off) == 0x04034B50 else {
            throw XLSXError.corruptData
        }
        let nameLen = Int(data.u16(off + 26))
        let extraLen = Int(data.u16(off + 28))
        let start = off + 30 + nameLen + extraLen
        guard start >= 0, start + entry.compressedSize <= data.count else {
            throw XLSXError.corruptData
        }
        let raw = data[start ..< start + entry.compressedSize]
        switch entry.method {
        case 0:
            return Data(raw)
        case 8:
            return try Inflater.inflate(data: Data(raw), expectedSize: entry.uncompressedSize)
        default:
            throw XLSXError.unsupportedCompression
        }
    }

    private static func findEOCD(in data: Data) -> (count: UInt16, cdOffset: UInt32)? {
        // EOCD 最小 22 字节，注释最长 65535 字节：只扫文件尾部。
        let tailStart = max(0, data.count - 65557)
        guard data.count >= 22 else { return nil }
        var pos = data.count - 22
        while pos >= tailStart {
            if data.u32(pos) == 0x06054B50 {
                let count = data.u16(pos + 10)
                let cdOffset = data.u32(pos + 16)
                return (count, cdOffset)
            }
            pos -= 1
        }
        return nil
    }
}

private extension Data {
    func u16(_ offset: Int) -> UInt16 {
        guard offset + 2 <= count else { return 0 }
        return UInt16(self[offset]) | (UInt16(self[offset + 1]) << 8)
    }

    func u32(_ offset: Int) -> UInt32 {
        guard offset + 4 <= count else { return 0 }
        return UInt32(self[offset])
            | (UInt32(self[offset + 1]) << 8)
            | (UInt32(self[offset + 2]) << 16)
            | (UInt32(self[offset + 3]) << 24)
    }
}

// MARK: - DEFLATE 解压（fixed + dynamic Huffman；stored 块直通）

private enum Inflater {
    /// 长度码 257...285 的基数与附加位数。
    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31,
                                     35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2,
                                      3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    /// 距离码 0...29 的基数与附加位数。
    private static let distBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193,
                                   257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145,
                                   8193, 12289, 16385, 24577]
    private static let distExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6,
                                    7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    /// dynamic 块码长码的读取顺序。
    private static let codeLengthOrder = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    /// 防 zip 炸弹：单个条目解压上限 64MB（模板文件远小于此值）。
    private static let maxOutputSize = 64 * 1024 * 1024

    static func inflate(data: Data, expectedSize: Int) throws -> Data {
        var reader = BitReader(data: data)
        var out: [UInt8] = []
        out.reserveCapacity(min(max(expectedSize, 0), maxOutputSize))
        var isFinal = false
        while !isFinal {
            guard let finalBit = reader.readBit(), let type = reader.readBits(2) else {
                throw XLSXError.corruptData
            }
            isFinal = finalBit == 1
            switch type {
            case 0:
                // stored：对齐到字节边界，LEN/NLEN 后直接拷。
                reader.alignToByte()
                guard let len = reader.readBytes(2), reader.readBytes(2) != nil else {
                    throw XLSXError.corruptData
                }
                let length = Int(len[0]) | (Int(len[1]) << 8)
                guard let chunk = reader.readBytes(length) else {
                    throw XLSXError.corruptData
                }
                out.append(contentsOf: chunk)
            case 1:
                let litLen = Huffman(lengths: fixedLiteralLengths())
                let dist = Huffman(lengths: [UInt8](repeating: 5, count: 30))
                try inflateBlock(reader: &reader, out: &out, litLen: litLen, dist: dist)
            case 2:
                guard let hlit = reader.readBits(5),
                      let hdist = reader.readBits(5),
                      let hclen = reader.readBits(4) else {
                    throw XLSXError.corruptData
                }
                let litCount = hlit + 257
                let distCount = hdist + 1
                let codeLenCount = hclen + 4
                var codeLengths = [UInt8](repeating: 0, count: 19)
                for i in 0..<codeLenCount {
                    guard let v = reader.readBits(3) else { throw XLSXError.corruptData }
                    codeLengths[codeLengthOrder[i]] = UInt8(v)
                }
                let codeLenHuffman = Huffman(lengths: codeLengths)
                var lengths: [UInt8] = []
                lengths.reserveCapacity(litCount + distCount)
                while lengths.count < litCount + distCount {
                    guard let sym = codeLenHuffman.decode(from: &reader) else {
                        throw XLSXError.corruptData
                    }
                    switch sym {
                    case 0...15:
                        lengths.append(UInt8(sym))
                    case 16:
                        guard let prev = lengths.last,
                              let rep = reader.readBits(2) else {
                            throw XLSXError.corruptData
                        }
                        lengths.append(contentsOf: [UInt8](repeating: prev, count: rep + 3))
                    case 17:
                        guard let rep = reader.readBits(3) else {
                            throw XLSXError.corruptData
                        }
                        lengths.append(contentsOf: [UInt8](repeating: 0, count: rep + 3))
                    case 18:
                        guard let rep = reader.readBits(7) else {
                            throw XLSXError.corruptData
                        }
                        lengths.append(contentsOf: [UInt8](repeating: 0, count: rep + 11))
                    default:
                        throw XLSXError.corruptData
                    }
                }
                guard lengths.count == litCount + distCount else {
                    throw XLSXError.corruptData
                }
                let litLen = Huffman(lengths: Array(lengths[0..<litCount]))
                let dist = Huffman(lengths: Array(lengths[litCount...]))
                try inflateBlock(reader: &reader, out: &out, litLen: litLen, dist: dist)
            default:
                throw XLSXError.corruptData
            }
            if out.count > maxOutputSize { throw XLSXError.corruptData }
        }
        return Data(out)
    }

    private static func fixedLiteralLengths() -> [UInt8] {
        var lengths = [UInt8](repeating: 8, count: 288)
        for i in 144...255 { lengths[i] = 9 }
        for i in 256...279 { lengths[i] = 7 }
        return lengths
    }

    private static func inflateBlock(
        reader: inout BitReader, out: inout [UInt8],
        litLen: Huffman, dist: Huffman
    ) throws {
        while true {
            guard let sym = litLen.decode(from: &reader) else {
                throw XLSXError.corruptData
            }
            if sym == 256 { return } // 块结束
            if sym < 256 {
                out.append(UInt8(sym))
                continue
            }
            // 长度码 257...285。
            let li = sym - 257
            guard li >= 0, li < lengthBase.count,
                  let extra = reader.readBits(lengthExtra[li]) else {
                throw XLSXError.corruptData
            }
            let length = lengthBase[li] + extra
            guard let dsym = dist.decode(from: &reader),
                  dsym >= 0, dsym < distBase.count,
                  let dextra = reader.readBits(distExtra[dsym]) else {
                throw XLSXError.corruptData
            }
            let distance = distBase[dsym] + dextra
            guard distance > 0, distance <= out.count else {
                throw XLSXError.corruptData
            }
            // 逐字节拷（允许重叠引用，即回拷自身刚写入的字节）。
            for _ in 0..<length {
                out.append(out[out.count - distance])
            }
            if out.count > maxOutputSize { throw XLSXError.corruptData }
        }
    }
}

/// LSB-first 位读取器（DEFLATE 的位序）。
private struct BitReader {
    let data: Data
    var bytePos = 0
    var bitPos = 0 // 当前字节内已读位数（0...7），低位先读

    mutating func readBit() -> Int? {
        guard bytePos < data.count else { return nil }
        let bit = (Int(data[bytePos]) >> bitPos) & 1
        bitPos += 1
        if bitPos == 8 { bitPos = 0; bytePos += 1 }
        return bit
    }

    mutating func readBits(_ count: Int) -> Int? {
        var value = 0
        for i in 0..<count {
            guard let bit = readBit() else { return nil }
            value |= bit << i
        }
        return value
    }

    mutating func alignToByte() {
        if bitPos != 0 { bitPos = 0; bytePos += 1 }
    }

    mutating func readBytes(_ count: Int) -> [UInt8]? {
        alignToByte()
        guard bytePos + count <= data.count else { return nil }
        let chunk = [UInt8](data[bytePos ..< bytePos + count])
        bytePos += count
        return chunk
    }
}

/// 规范 Huffman 码：按（码长，符号）排序建表，逐位解码。
private struct Huffman {
    /// counts[len]：码长为 len 的符号个数（下标 1...15）。
    let counts: [Int]
    /// 按码长升序、符号升序排列的全部符号。
    let symbols: [Int]

    init(lengths: [UInt8]) {
        var counts = [Int](repeating: 0, count: 16)
        for len in lengths where len > 0 {
            counts[Int(len)] += 1
        }
        self.counts = counts
        var symbols: [Int] = []
        for len in 1...15 {
            for (sym, l) in lengths.enumerated() where Int(l) == len {
                symbols.append(sym)
            }
        }
        self.symbols = symbols
    }

    func decode(from reader: inout BitReader) -> Int? {
        var code = 0
        var first = 0
        var index = 0
        for len in 1...15 {
            guard let bit = reader.readBit() else { return nil }
            code |= bit
            let count = counts[len]
            if code - first < count {
                return symbols[index + (code - first)]
            }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        return nil
    }
}

// MARK: - XML 解析（sharedStrings.xml 与 sheet1.xml）

private final class SharedStringsParser: NSObject, XMLParserDelegate {
    private(set) var strings: [String] = []
    private var current = ""
    private var inSI = false
    private var inT = false
    private var inRPh = false // 注音文本 <rPh> 不计入共享字符串

    static func parse(data: Data) throws -> [String] {
        let parser = SharedStringsParser()
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { throw XLSXError.corruptData }
        return parser.strings
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String,
        namespaceURI: String?, qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "si":
            inSI = true
            current = ""
        case "t":
            if inSI, !inRPh { inT = true }
        case "rPh":
            inRPh = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inT { current += string }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String,
        namespaceURI: String?, qualifiedName qName: String?
    ) {
        switch elementName {
        case "t":
            inT = false
        case "rPh":
            inRPh = false
        case "si":
            inSI = false
            strings.append(current)
            current = ""
        default:
            break
        }
    }
}

private final class SheetParser: NSObject, XMLParserDelegate {
    let sharedStrings: [String]
    private(set) var rows: [[String]] = []
    private var currentRow: [Int: String] = [:]
    private var currentCol = 0
    private var currentType = "n"
    private var currentValue = ""
    private var currentInline = ""
    private var inV = false
    private var inT = false
    private var inIS = false

    init(sharedStrings: [String]) {
        self.sharedStrings = sharedStrings
    }

    static func parse(data: Data, sharedStrings: [String]) throws -> [[String]] {
        let parser = SheetParser(sharedStrings: sharedStrings)
        let xml = XMLParser(data: data)
        xml.delegate = parser
        guard xml.parse() else { throw XLSXError.corruptData }
        return parser.rows
    }

    func parser(
        _ parser: XMLParser, didStartElement elementName: String,
        namespaceURI: String?, qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        switch elementName {
        case "row":
            currentRow = [:]
        case "c":
            currentCol = Self.columnIndex(from: attributeDict["r"] ?? "")
            currentType = attributeDict["t"] ?? "n"
            currentValue = ""
            currentInline = ""
        case "v":
            inV = true
            currentValue = ""
        case "is":
            inIS = true
            currentInline = ""
        case "t":
            if inIS { inT = true }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if inV { currentValue += string }
        if inT { currentInline += string }
    }

    func parser(
        _ parser: XMLParser, didEndElement elementName: String,
        namespaceURI: String?, qualifiedName qName: String?
    ) {
        switch elementName {
        case "v":
            inV = false
        case "t":
            inT = false
        case "is":
            inIS = false
        case "c":
            let value: String
            switch currentType {
            case "s":
                // 共享字符串：<v> 是索引，越界时按空处理，不抛错。
                if let idx = Int(currentValue.trimmingCharacters(in: .whitespaces)),
                   idx >= 0, idx < sharedStrings.count {
                    value = sharedStrings[idx]
                } else {
                    value = ""
                }
            case "inlineStr":
                value = currentInline
            case "e":
                value = "" // 公式错误值
            default:
                // "str"（公式结果字符串）与数值都直接取 <v> 原文。
                value = currentValue
            }
            currentRow[currentCol] = value
        case "row":
            // 全空行跳过（与 SheetJS sheet_to_json 一致）；缺失的列补空字符串。
            guard currentRow.values.contains(where: { !$0.isEmpty }) else { return }
            let maxCol = currentRow.keys.max() ?? 0
            rows.append((0...maxCol).map { currentRow[$0] ?? "" })
        default:
            break
        }
    }

    /// 单元格引用（如 "C5"）→ 列号（A=0）。无引用时按 0 处理。
    private static func columnIndex(from ref: String) -> Int {
        var index = 0
        for ch in ref {
            guard ch.isLetter else { break }
            let v = Int(ch.uppercased().unicodeScalars.first?.value ?? 65) - 64
            index = index * 26 + v
        }
        return max(0, index - 1)
    }
}

// MARK: - CSV 解析（处理引号、逗号、换行；GB2312 乱码重读兜底）

/// CSV 解析：先按 UTF-8 解；解不出、或解出后含大量替换字符（U+FFFD）时，
/// 按 GB2312（CFStringEncodings.GB_2312_80）重读；GB2312 也解不出再回 UTF-8 容错解。
/// 与站方行为一致：表头含 � 时按 GB2312 重读。
enum CSVParser {
    static func parseRows(data: Data) -> [[String]] {
        let text = decodeText(data)
        return parseRows(text: text)
    }

    static func decodeText(_ data: Data) -> String {
        let gb2312 = String.Encoding(rawValue: 0x80000632) // kCFStringEncodingGB_2312_80
        if let utf8 = String(data: data, encoding: .utf8) {
            if utf8.contains("�"),
               let gb = String(data: data, encoding: gb2312),
               !gb.contains("�") {
                return gb
            }
            return utf8
        }
        if let gb = String(data: data, encoding: gb2312) {
            return gb
        }
        return String(decoding: data, as: UTF8.self)
    }

    static func parseRows(text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = text.makeIterator()
        var pending: Character?
        func next() -> Character? {
            if let p = pending { pending = nil; return p }
            return chars.next()
        }
        while let ch = next() {
            if inQuotes {
                if ch == "\"" {
                    if let peek = next() {
                        if peek == "\"" {
                            field.append("\"") // 双引号转义
                        } else {
                            inQuotes = false
                            pending = peek
                        }
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(ch)
                }
            } else if ch == "\"", field.isEmpty {
                inQuotes = true
            } else if ch == "," {
                row.append(field)
                field = ""
            } else if ch == "\n" || ch == "\r" {
                if ch == "\r", let peek = next(), peek != "\n" {
                    pending = peek
                }
                row.append(field)
                field = ""
                rows.append(row)
                row = []
            } else {
                field.append(ch)
            }
        }
        // 末尾残留（无换行结尾的文件最后一行）。
        if inQuotes || !field.isEmpty || !row.isEmpty {
            row.append(field)
            rows.append(row)
        }
        // 末尾空行不计（文件以换行结尾时上面不会多出一行；全空行在此保留，由调用方过滤）。
        return rows
    }
}
