import Foundation

/// Минимальный документ Word: заголовок, сведения, выжимка, реплики.
enum Docx {
    struct Run {
        var text: String
        var bold = false
        var gray = false
        /// В половинках пункта, 0 - по умолчанию.
        var size = 0
    }

    static func render(_ t: Transcript) throws -> Data {
        var body = ""
        func para(_ runs: Run...) {
            body += "<w:p>"
            for r in runs {
                body += "<w:r><w:rPr>"
                if r.bold { body += "<w:b/>" }
                if r.gray { body += #"<w:color w:val="808080"/>"# }
                if r.size > 0 { body += #"<w:sz w:val="\#(r.size)"/>"# }
                body += #"</w:rPr><w:t xml:space="preserve">"# + escape(r.text) + "</w:t></w:r>"
            }
            body += "</w:p>"
        }

        para(Run(text: t.title, bold: true, size: 36))
        para(Run(text: Format.info(t).joined(separator: " · "), gray: true))
        let summary = Summary.short(t.summary).trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty {
            for raw in summary.split(separator: "\n") {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("#") {
                    para(Run(text: line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces), bold: true, size: 26))
                } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                    para(Run(text: "• " + line.dropFirst(2).trimmingCharacters(in: .whitespaces)))
                } else if !line.isEmpty {
                    para(Run(text: line))
                }
            }
            para()
        }
        var marks = t.marks[...]
        for r in Format.replies(t.segments) {
            while let m = marks.first, m.at <= r.end {
                para(Run(text: "отметка \(Format.clock(m.at)) \(m.note)", gray: true))
                marks = marks.dropFirst()
            }
            para(Run(text: Format.clock(r.start) + " ", gray: true), Run(text: Format.speaker(r.speaker), bold: true),
                 Run(text: r.text + (r.unsure.isEmpty ? "" : " [?]")))
        }
        for m in marks { para(Run(text: "отметка \(Format.clock(m.at)) \(m.note)", gray: true)) }

        let doc = #"<?xml version="1.0" encoding="UTF-8" standalone="yes"?>"# + "\n" +
            #"<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>"# +
            body + "</w:body></w:document>"
        var zip = Zip()
        zip.add("[Content_Types].xml", Data(types.utf8))
        zip.add("_rels/.rels", Data(rels.utf8))
        zip.add("word/document.xml", Data(doc.utf8))
        return zip.finish()
    }

    static func escape(_ s: String) -> String {
        var out = ""
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            // XML 1.0 не допускает управляющих символов, кроме табуляции и переводов строки.
            case "\t", "\n", "\r": out.unicodeScalars.append(c)
            default: if c.value >= 0x20 { out.unicodeScalars.append(c) }
            }
        }
        return out
    }

    static let types = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
    <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
    <Default Extension="xml" ContentType="application/xml"/>
    <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
    </Types>
    """

    static let rels = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
    <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """
}

/// Zip без сжатия: docx - это zip, а в Foundation нет записи архивов.
struct Zip {
    private var data = Data()
    private var central = Data()
    private var count: UInt16 = 0

    mutating func add(_ name: String, _ content: Data) {
        let nameData = Data(name.utf8)
        let crc = CRC32.checksum(content)
        let offset = UInt32(data.count)
        var local = Data()
        local.le32(0x0403_4b50)
        local.le16(20)
        local.le16(0x0800) // имена в UTF-8
        local.le16(0) // без сжатия
        local.le16(0)
        local.le16(0x21) // 1980-01-01
        local.le32(crc)
        local.le32(UInt32(content.count))
        local.le32(UInt32(content.count))
        local.le16(UInt16(nameData.count))
        local.le16(0)
        data += local + nameData + content

        var c = Data()
        c.le32(0x0201_4b50)
        c.le16(20)
        c.le16(20)
        c.le16(0x0800)
        c.le16(0)
        c.le16(0)
        c.le16(0x21)
        c.le32(crc)
        c.le32(UInt32(content.count))
        c.le32(UInt32(content.count))
        c.le16(UInt16(nameData.count))
        c.le16(0)
        c.le16(0)
        c.le16(0)
        c.le16(0)
        c.le32(0)
        c.le32(offset)
        central += c + nameData
        count += 1
    }

    func finish() -> Data {
        var end = Data()
        end.le32(0x0605_4b50)
        end.le16(0)
        end.le16(0)
        end.le16(count)
        end.le16(count)
        end.le32(UInt32(central.count))
        end.le32(UInt32(data.count))
        end.le16(0)
        return data + central + end
    }
}

enum CRC32 {
    static let table: [UInt32] = (0..<256).map { i in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}

extension Data {
    mutating func le16(_ v: UInt16) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }

    mutating func le32(_ v: UInt32) {
        Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) }
    }
}
