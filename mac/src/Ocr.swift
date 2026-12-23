import AppKit
import Vision

// OCR chạy local bằng Vision của macOS, ảnh không gửi lên mạng.
// Mẫu nhận diện mang từ bản Windows: SĐT/CCCD/email/mã BN/thẻ BHYT
// và trường có nhãn Họ tên/Ngày sinh/Địa chỉ (khớp cả khi mất dấu).
struct OcrRegion {
    var rect: CGRect // px ảnh, gốc trên-trái
    var label: String
    var text: String
}

private struct OcrLine {
    var text: String
    var norm: String
    var words: [(start: Int, end: Int, rect: CGRect)] // vị trí ký tự + khung px
}

enum OcrHelper {
    private static let patterns: [(regex: String, label: String)] = [
        (#"[\w.+-]+@[\w-]+\.[\w.]+"#, "Email"),
        (#"\b[A-Za-z]{2}(?:[ .-]?\d){13}\b"#, "Thẻ BHYT"),
        (#"\b\d{3}[ .]\d{3}[ .]\d{3}[ .]\d{3}\b"#, "CCCD"),
        (#"\b\d{12}\b"#, "CCCD"),
        (#"(\+84|0)[ .-]?(3|5|7|8|9)(\d[ .-]?){8}\b"#, "Số điện thoại"),
        (#"\b(BA|BN|HS|HSBA|MRN)[ .-]?\d{4,}\b"#, "Mã BN/hồ sơ"),
        (#"\b[A-Z]{2,4}\d{6,}\b"#, "Mã")
    ]
    private static let fields: [(regex: String, label: String, kind: Int)] = [
        (#"\b(ho\s*(va\s*)?ten|ten\s*(benh\s*nhan|bn|khach\s*hang)|patient\s*name|full\s*name)\b"#, "Họ tên", 0),
        (#"\b(ngay\s*sinh|sinh\s*ngay|nam\s*sinh|date\s*of\s*birth|dob)\b"#, "Ngày sinh", 1),
        (#"\b(dia\s*chi|noi\s*o(\s*hien\s*tai)?|thuong\s*tru|tam\s*tru|address)\b"#, "Địa chỉ", 2)
    ]
    private static let knownLabel = #"\b(ho\s*(va\s*)?ten|ten\s*(benh\s*nhan|bn)|ngay\s*sinh|nam\s*sinh|dia\s*chi|noi\s*o|thuong\s*tru|gioi\s*tinh|tuoi|so\s*dien\s*thoai|dien\s*thoai|sdt|cccd|cmnd|the\s*bhyt|so\s*the|ma\s*(bn|benh\s*nhan|ho\s*so|ba)|email|nghe\s*nghiep|dan\s*toc|quoc\s*tich|khoa|phong\s*kham|chan\s*doan|ngay\s*(kham|vao|ra)|bac\s*si|doi\s*tuong|nguoi\s*than|lien\s*he)\b"#
    private static let datePattern = #"\b\d{1,2}\s*[/.\-]\s*\d{1,2}\s*[/.\-]\s*\d{2,4}\b|\b(19|20)\d{2}\b"#
    private static let addressToken = #"\b(duong|pho|hem|ngo|ap|xa|phuong|quan|huyen|thi\s*tran|thi\s*xa|thanh\s*pho|tp|tinh|khu\s*pho|to\s*dan\s*pho)\b"#

    static func scan(image: NSImage, completion: @escaping ([OcrRegion]) -> Void) {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            completion([]); return
        }
        let imgW = CGFloat(cg.width), imgH = CGFloat(cg.height)
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            if let supported = try? request.supportedRecognitionLanguages() {
                let wanted = ["vi-VT", "en-US"].filter { supported.contains($0) }
                if !wanted.isEmpty { request.recognitionLanguages = wanted }
            }
            let handler = VNImageRequestHandler(cgImage: cg, options: [:])
            do { try handler.perform([request]) } catch {
                DispatchQueue.main.async { completion([]) }
                return
            }
            var lines: [OcrLine] = []
            let observations = (request.results ?? []).sorted {
                $0.boundingBox.origin.y > $1.boundingBox.origin.y
            }
            for obs in observations {
                guard let cand = obs.topCandidates(1).first else { continue }
                let text = cand.string
                var words: [(Int, Int, CGRect)] = []
                var idx = text.startIndex
                var charPos = 0
                while idx < text.endIndex {
                    if text[idx] == " " {
                        idx = text.index(after: idx); charPos += 1; continue
                    }
                    var end = idx
                    var endPos = charPos
                    while end < text.endIndex && text[end] != " " {
                        end = text.index(after: end); endPos += 1
                    }
                    if let box = try? cand.boundingBox(for: idx..<end) {
                        let b = box.boundingBox // chuẩn hóa, gốc dưới-trái
                        let r = CGRect(x: b.origin.x * imgW,
                                       y: (1 - b.origin.y - b.height) * imgH,
                                       width: b.width * imgW, height: b.height * imgH)
                        words.append((charPos, endPos, r))
                    }
                    idx = end; charPos = endPos
                }
                if !words.isEmpty {
                    lines.append(OcrLine(text: text, norm: normalize(text), words: words))
                }
            }
            var regions: [OcrRegion] = []
            for i in lines.indices { scanLabeled(lines: lines, index: i, imgW: imgW, imgH: imgH, into: &regions) }
            for line in lines { scanPatterns(line: line, imgW: imgW, imgH: imgH, into: &regions) }
            DispatchQueue.main.async { completion(regions) }
        }
    }

    // Một ký tự ra một ký tự để vị trí khớp văn bản gốc.
    private static func normalize(_ s: String) -> String {
        var out = ""
        for c in s {
            if c == "đ" || c == "Đ" { out.append("d"); continue }
            let stripped = String(c).applyingTransform(.stripDiacritics, reverse: false) ?? String(c)
            out.append(stripped.first.map { Character($0.lowercased()) } ?? c)
        }
        return out
    }

    private static func matches(_ pattern: String, in s: String, from: Int = 0) -> [(Int, Int, String)] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        let ns = s as NSString
        let range = NSRange(location: from, length: max(0, ns.length - from))
        return re.matches(in: s, range: range).map {
            ($0.range.location, $0.range.location + $0.range.length, ns.substring(with: $0.range))
        }
    }

    private static func scanPatterns(line: OcrLine, imgW: CGFloat, imgH: CGFloat, into regions: inout [OcrRegion]) {
        for p in patterns {
            for m in matches(p.regex, in: line.text) {
                addRegion(line: line, start: m.0, end: m.1, label: p.label, text: m.2,
                          imgW: imgW, imgH: imgH, into: &regions)
            }
        }
    }

    private static func scanLabeled(lines: [OcrLine], index: Int, imgW: CGFloat, imgH: CGFloat,
                                    into regions: inout [OcrRegion]) {
        let line = lines[index]
        for field in fields {
            for labelMatch in matches(field.regex, in: line.norm) {
                var vStart = labelMatch.1
                var vEnd = (line.text as NSString).length
                if let next = matches(knownLabel, in: line.norm, from: vStart).first {
                    vEnd = next.0
                }
                trim(line.text, &vStart, &vEnd)
                if vEnd > vStart {
                    addFieldValue(line: line, start: vStart, end: vEnd, label: field.label,
                                  kind: field.kind, imgW: imgW, imgH: imgH, into: &regions)
                    if field.kind == 2 && index + 1 < lines.count {
                        tryAddressContinuation(next: lines[index + 1], imgW: imgW, imgH: imgH, into: &regions)
                    }
                } else if index + 1 < lines.count {
                    tryNextLineValue(next: lines[index + 1], label: field.label, kind: field.kind,
                                     imgW: imgW, imgH: imgH, into: &regions)
                }
            }
        }
        // Dòng địa chỉ không nhãn (địa chỉ xuống dòng)
        if matches(addressToken, in: line.norm).count >= 2
            && (line.text.contains(",") || !matches(#"\d"#, in: line.text).isEmpty)
            && matches(knownLabel, in: line.norm).isEmpty {
            var s = 0, e = (line.text as NSString).length
            trim(line.text, &s, &e)
            if e > s {
                addRegion(line: line, start: s, end: e, label: "Địa chỉ",
                          text: substring(line.text, s, e), imgW: imgW, imgH: imgH, into: &regions)
            }
        }
    }

    private static func addFieldValue(line: OcrLine, start: Int, end: Int, label: String, kind: Int,
                                      imgW: CGFloat, imgH: CGFloat, into regions: inout [OcrRegion]) {
        let value = substring(line.text, start, end)
        if kind == 1 {
            guard let d = matches(datePattern, in: value).first else { return }
            addRegion(line: line, start: start + d.0, end: start + d.1, label: label, text: d.2,
                      imgW: imgW, imgH: imgH, into: &regions)
            return
        }
        if kind == 0 && matches(#"[^\W\d_]"#, in: value).isEmpty { return }
        addRegion(line: line, start: start, end: end, label: label, text: value,
                  imgW: imgW, imgH: imgH, into: &regions)
    }

    private static func tryNextLineValue(next: OcrLine, label: String, kind: Int,
                                         imgW: CGFloat, imgH: CGFloat, into regions: inout [OcrRegion]) {
        let first = matches(knownLabel, in: next.norm).first
        if let f = first, f.0 <= 2 { return }
        var s = 0, e = (next.text as NSString).length
        if let f = first { e = f.0 }
        trim(next.text, &s, &e)
        guard e > s else { return }
        let value = substring(next.text, s, e)
        if kind == 0 && (value.split(separator: " ").count > 6 || !matches(#"\d"#, in: value).isEmpty) { return }
        addFieldValue(line: next, start: s, end: e, label: label, kind: kind,
                      imgW: imgW, imgH: imgH, into: &regions)
    }

    private static func tryAddressContinuation(next: OcrLine, imgW: CGFloat, imgH: CGFloat,
                                               into regions: inout [OcrRegion]) {
        let first = matches(knownLabel, in: next.norm).first
        if let f = first, f.0 <= 2 { return }
        if matches(addressToken, in: next.norm).isEmpty { return }
        var s = 0, e = (next.text as NSString).length
        if let f = first { e = f.0 }
        trim(next.text, &s, &e)
        guard e > s else { return }
        addRegion(line: next, start: s, end: e, label: "Địa chỉ",
                  text: substring(next.text, s, e), imgW: imgW, imgH: imgH, into: &regions)
    }

    private static func trim(_ text: String, _ start: inout Int, _ end: inout Int) {
        let ns = text as NSString
        let head: Set<Character> = [" ", ":", "|", "-", "."]
        let tail: Set<Character> = [" ", ":", "|", ","]
        while start < end && head.contains(Character(ns.substring(with: NSRange(location: start, length: 1)))) { start += 1 }
        while end > start && tail.contains(Character(ns.substring(with: NSRange(location: end - 1, length: 1)))) { end -= 1 }
    }

    private static func substring(_ s: String, _ a: Int, _ b: Int) -> String {
        (s as NSString).substring(with: NSRange(location: a, length: max(0, b - a)))
    }

    private static func addRegion(line: OcrLine, start: Int, end: Int, label: String, text: String,
                                  imgW: CGFloat, imgH: CGFloat, into regions: inout [OcrRegion]) {
        var union: CGRect? = nil
        for w in line.words where w.end > start && w.start < end {
            union = union.map { $0.union(w.rect) } ?? w.rect
        }
        guard var r = union else { return }
        r = r.insetBy(dx: -4, dy: -3).intersection(CGRect(x: 0, y: 0, width: imgW, height: imgH))
        guard r.width >= 4, r.height >= 4 else { return }
        for existing in regions {
            let overlap = existing.rect.intersection(r)
            if overlap.isNull || overlap.isEmpty { continue }
            let smaller = min(existing.rect.width * existing.rect.height, r.width * r.height)
            if overlap.width * overlap.height > smaller / 2 { return }
        }
        regions.append(OcrRegion(rect: r, label: label, text: text))
    }
}
