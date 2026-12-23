using System;
using System.Collections.Generic;
using System.Drawing;
using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;

namespace ChupQuay
{
    internal sealed class SensitiveRegion
    {
        public Rectangle Rect;
        public string Label;
        public string Text;
        public bool Enabled = true;
    }

    // Local OCR with Windows.Media.Ocr (built into Windows 10/11). Image never leaves the machine.
    internal static class OcrHelper
    {
        private static readonly Regex[] Patterns =
        {
            new Regex(@"[\w.+-]+@[\w-]+\.[\w.]+", RegexOptions.Compiled),                                     // email
            new Regex(@"\b[A-Za-z]{2}(?:[ .-]?\d){13}\b", RegexOptions.Compiled),                                // thẻ BHYT (2 chữ + 13 số, khoảng trắng tùy cách in)
            new Regex(@"\b\d{3}[ .]\d{3}[ .]\d{3}[ .]\d{3}\b", RegexOptions.Compiled),                        // CCCD nhóm
            new Regex(@"\b\d{12}\b", RegexOptions.Compiled),                                                   // CCCD
            new Regex(@"(\+84|0)[ .-]?(3|5|7|8|9)(\d[ .-]?){8}\b", RegexOptions.Compiled),                    // SĐT VN
            new Regex(@"\b(BA|BN|HS|HSBA|MRN)[ .-]?\d{4,}\b", RegexOptions.Compiled | RegexOptions.IgnoreCase), // mã BN/hồ sơ
            new Regex(@"\b[A-Z]{2,4}\d{6,}\b", RegexOptions.Compiled),                                         // mã dạng chữ+số
        };
        private static readonly string[] Labels =
            { "Email", "Thẻ BHYT", "CCCD", "CCCD", "Số điện thoại", "Mã BN/hồ sơ", "Mã" };

        // Labeled fields are matched on diacritic-free text so OCR output with or
        // without Vietnamese diacritics ("Họ tên" / "Ho ten") both work. Only the
        // value after the label is proposed, never the label itself, and a bare
        // date (ngày khám...) is not treated as a date of birth.
        private sealed class FieldDef
        {
            public Regex LabelRegex;
            public string Label;
            public int Kind; // 0 = họ tên, 1 = ngày sinh, 2 = địa chỉ
        }

        private static readonly FieldDef[] Fields =
        {
            new FieldDef { Kind = 0, Label = "Họ tên",
                LabelRegex = new Regex(@"\b(ho\s*(va\s*)?ten|ten\s*(benh\s*nhan|bn|khach\s*hang)|patient\s*name|full\s*name)\b", RegexOptions.Compiled) },
            new FieldDef { Kind = 1, Label = "Ngày sinh",
                LabelRegex = new Regex(@"\b(ngay\s*sinh|sinh\s*ngay|nam\s*sinh|date\s*of\s*birth|dob)\b", RegexOptions.Compiled) },
            new FieldDef { Kind = 2, Label = "Địa chỉ",
                LabelRegex = new Regex(@"\b(dia\s*chi|noi\s*o(\s*hien\s*tai)?|thuong\s*tru|tam\s*tru|address)\b", RegexOptions.Compiled) },
        };

        // Labels that end a field value on the same OCR line (two-column forms
        // often OCR as one line: "Họ tên: ... Giới tính: ...").
        private static readonly Regex KnownLabel = new Regex(
            @"\b(ho\s*(va\s*)?ten|ten\s*(benh\s*nhan|bn)|ngay\s*sinh|nam\s*sinh|dia\s*chi|noi\s*o|thuong\s*tru|gioi\s*tinh|tuoi|so\s*dien\s*thoai|dien\s*thoai|sdt|cccd|cmnd|the\s*bhyt|so\s*the|ma\s*(bn|benh\s*nhan|ho\s*so|ba)|email|nghe\s*nghiep|dan\s*toc|quoc\s*tich|khoa|phong\s*kham|chan\s*doan|ngay\s*(kham|vao|ra)|bac\s*si|doi\s*tuong|nguoi\s*than|lien\s*he)\b",
            RegexOptions.Compiled);

        private static readonly Regex DatePattern = new Regex(
            @"\b\d{1,2}\s*[/.\-]\s*\d{1,2}\s*[/.\-]\s*\d{2,4}\b|\b(19|20)\d{2}\b", RegexOptions.Compiled);

        // Address continuation / unlabeled address line: at least two address
        // tokens (đường, phường, quận...) plus a digit or comma.
        private static readonly Regex AddressToken = new Regex(
            @"\b(duong|pho|hem|ngo|ap|xa|phuong|quan|huyen|thi\s*tran|thi\s*xa|thanh\s*pho|tp|tinh|khu\s*pho|to\s*dan\s*pho)\b",
            RegexOptions.Compiled);

        private sealed class LineData
        {
            public List<OcrWord> Words;
            public List<int[]> Spans;
            public string Text;
            public string Norm;
        }

        // One output char per input char, so match indexes map back to the
        // original OCR text (and its word rectangles) unchanged.
        private static string Normalize(string s)
        {
            var sb = new StringBuilder(s.Length);
            foreach (char c in s)
            {
                if (c == 'đ' || c == 'Đ') { sb.Append('d'); continue; }
                string decomposed = c.ToString().Normalize(NormalizationForm.FormD);
                char baseChar = decomposed.Length > 0 ? decomposed[0] : c;
                sb.Append(char.ToLower(baseChar, CultureInfo.InvariantCulture));
            }
            return sb.ToString();
        }

        public static async Task<List<SensitiveRegion>> ScanAsync(Bitmap image)
        {
            var engine = OcrEngine.TryCreateFromUserProfileLanguages();
            if (engine == null)
                throw new InvalidOperationException(
                    "Windows chưa có ngôn ngữ OCR. Vào Cài đặt Windows → Thời gian & ngôn ngữ → Ngôn ngữ, thêm Tiếng Việt hoặc English rồi thử lại.");

            double scale = 1.0;
            Bitmap work = image;
            uint maxDim = OcrEngine.MaxImageDimension;
            if (image.Width > maxDim || image.Height > maxDim)
            {
                scale = Math.Min((double)maxDim / image.Width, (double)maxDim / image.Height);
                work = CaptureHelper.Resize(image, (int)(image.Width * scale), (int)(image.Height * scale));
            }
            else if (Math.Max(image.Width, image.Height) < 1200)
            {
                // Small region captures: upscale 2x so Windows OCR can read
                // small HIS text. Rectangles are divided by scale below.
                scale = Math.Min(2.0, (double)maxDim / Math.Max(image.Width, image.Height));
                if (scale > 1.1)
                    work = CaptureHelper.Resize(image, (int)(image.Width * scale), (int)(image.Height * scale));
                else scale = 1.0;
            }
            try
            {
                byte[] bgra = CaptureHelper.BitmapToBgra(work);
                var buffer = Windows.Security.Cryptography.CryptographicBuffer.CreateFromByteArray(bgra);
                using (var bmp = SoftwareBitmap.CreateCopyFromBuffer(buffer, BitmapPixelFormat.Bgra8,
                           work.Width, work.Height, BitmapAlphaMode.Premultiplied))
                {
                    OcrResult result = await engine.RecognizeAsync(bmp);
                    var lines = new List<LineData>();
                    foreach (var line in result.Lines)
                    {
                        var data = new LineData
                        {
                            Words = new List<OcrWord>(line.Words),
                            Spans = new List<int[]>(),
                            Text = ""
                        };
                        foreach (var w in data.Words)
                        {
                            if (data.Text.Length > 0) data.Text += " ";
                            int start = data.Text.Length;
                            data.Text += w.Text;
                            data.Spans.Add(new[] { start, data.Text.Length });
                        }
                        data.Norm = Normalize(data.Text);
                        lines.Add(data);
                    }

                    var regions = new List<SensitiveRegion>();
                    // Labeled fields first so a phone/code inside an address is
                    // covered by the address region instead of duplicating it.
                    for (int i = 0; i < lines.Count; i++)
                        ScanLabeledFields(lines, i, regions, image, scale);
                    for (int i = 0; i < lines.Count; i++)
                        ScanPatterns(lines[i], regions, image, scale);
                    return regions;
                }
            }
            finally
            {
                if (!ReferenceEquals(work, image)) work.Dispose();
            }
        }

        private static void ScanPatterns(LineData line, List<SensitiveRegion> regions, Bitmap image, double scale)
        {
            for (int p = 0; p < Patterns.Length; p++)
                foreach (Match m in Patterns[p].Matches(line.Text))
                    AddRegion(line, m.Index, m.Index + m.Length, Labels[p], m.Value, regions, image, scale);
        }

        private static void ScanLabeledFields(List<LineData> lines, int index,
            List<SensitiveRegion> regions, Bitmap image, double scale)
        {
            LineData line = lines[index];
            foreach (var field in Fields)
            {
                foreach (Match labelMatch in field.LabelRegex.Matches(line.Norm))
                {
                    int valueStart = labelMatch.Index + labelMatch.Length;
                    int valueEnd = line.Text.Length;
                    Match nextLabel = KnownLabel.Match(line.Norm, valueStart);
                    if (nextLabel.Success) valueEnd = nextLabel.Index;
                    TrimRange(line.Text, ref valueStart, ref valueEnd);

                    if (valueEnd > valueStart)
                    {
                        AddFieldValue(line, valueStart, valueEnd, field, regions, image, scale);
                        // Wrapped address: the next line continues it when it
                        // carries address tokens and no new label.
                        if (field.Kind == 2 && index + 1 < lines.Count)
                            TryAddressContinuation(lines[index + 1], regions, image, scale);
                    }
                    else if (index + 1 < lines.Count)
                    {
                        // Label alone on its line: value sits on the next line.
                        TryNextLineValue(lines[index + 1], field, regions, image, scale);
                    }
                }
            }

            // Unlabeled address line (wrapped address without its label nearby).
            if (AddressToken.Matches(line.Norm).Count >= 2 &&
                (line.Text.IndexOf(',') >= 0 || Regex.IsMatch(line.Text, @"\d")) &&
                !KnownLabel.IsMatch(line.Norm))
            {
                int start = 0, end = line.Text.Length;
                TrimRange(line.Text, ref start, ref end);
                if (end > start)
                    AddRegion(line, start, end, "Địa chỉ", line.Text.Substring(start, end - start),
                        regions, image, scale);
            }
        }

        private static void AddFieldValue(LineData line, int start, int end, FieldDef field,
            List<SensitiveRegion> regions, Bitmap image, double scale)
        {
            string value = line.Text.Substring(start, end - start);
            if (field.Kind == 1)
            {
                Match date = DatePattern.Match(value);
                if (!date.Success) return; // label without a readable date: propose nothing
                AddRegion(line, start + date.Index, start + date.Index + date.Length,
                    field.Label, date.Value, regions, image, scale);
                return;
            }
            if (field.Kind == 0 && !Regex.IsMatch(value, @"[^\W\d_]")) return; // name needs a letter
            AddRegion(line, start, end, field.Label, value, regions, image, scale);
        }

        private static void TryNextLineValue(LineData next, FieldDef field,
            List<SensitiveRegion> regions, Bitmap image, double scale)
        {
            Match firstLabel = KnownLabel.Match(next.Norm);
            if (firstLabel.Success && firstLabel.Index <= 2) return; // next line is another field
            int start = 0, end = next.Text.Length;
            if (firstLabel.Success) end = firstLabel.Index;
            TrimRange(next.Text, ref start, ref end);
            if (end <= start) return;
            string value = next.Text.Substring(start, end - start);
            if (field.Kind == 0 && (value.Split(' ').Length > 6 || Regex.IsMatch(value, @"\d"))) return;
            AddFieldValue(next, start, end, field, regions, image, scale);
        }

        private static void TryAddressContinuation(LineData next,
            List<SensitiveRegion> regions, Bitmap image, double scale)
        {
            Match firstLabel = KnownLabel.Match(next.Norm);
            if (firstLabel.Success && firstLabel.Index <= 2) return;
            if (AddressToken.Matches(next.Norm).Count < 1) return;
            int start = 0, end = next.Text.Length;
            if (firstLabel.Success) end = firstLabel.Index;
            TrimRange(next.Text, ref start, ref end);
            if (end > start)
                AddRegion(next, start, end, "Địa chỉ", next.Text.Substring(start, end - start),
                    regions, image, scale);
        }

        private static void TrimRange(string text, ref int start, ref int end)
        {
            while (start < end && (char.IsWhiteSpace(text[start]) || ":|-.".IndexOf(text[start]) >= 0)) start++;
            while (end > start && (char.IsWhiteSpace(text[end - 1]) || ":|,".IndexOf(text[end - 1]) >= 0)) end--;
        }

        private static void AddRegion(LineData line, int charStart, int charEnd, string label, string text,
            List<SensitiveRegion> regions, Bitmap image, double scale)
        {
            RectangleF union = RectangleF.Empty;
            for (int i = 0; i < line.Words.Count; i++)
            {
                if (line.Spans[i][1] <= charStart || line.Spans[i][0] >= charEnd) continue;
                var r = line.Words[i].BoundingRect;
                var rf = new RectangleF((float)r.X, (float)r.Y, (float)r.Width, (float)r.Height);
                union = union.IsEmpty ? rf : RectangleF.Union(union, rf);
            }
            if (union.IsEmpty) return;
            var rect = new Rectangle(
                (int)(union.X / scale) - 4, (int)(union.Y / scale) - 3,
                (int)(union.Width / scale) + 8, (int)(union.Height / scale) + 6);
            rect.Intersect(new Rectangle(0, 0, image.Width, image.Height));
            if (rect.Width < 4 || rect.Height < 4) return;
            foreach (var existing in regions)
            {
                Rectangle overlap = Rectangle.Intersect(existing.Rect, rect);
                if (overlap.IsEmpty) continue;
                int smaller = Math.Min(existing.Rect.Width * existing.Rect.Height, rect.Width * rect.Height);
                if (overlap.Width * overlap.Height > smaller / 2) return; // duplicate / already covered
            }
            regions.Add(new SensitiveRegion { Rect = rect, Label = label, Text = text });
        }
    }
}
