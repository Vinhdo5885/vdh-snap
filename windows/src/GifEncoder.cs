using System;
using System.Collections.Generic;
using System.IO;

namespace ChupQuay
{
    // Animated GIF89a encoder: median-cut palette (256 colors/frame) + LZW.
    // Input frames are packed RGB bytes (3 bytes/pixel, row-major, top-down).
    public sealed class GifEncoder
    {
        private readonly Stream _out;
        private readonly int _width;
        private readonly int _height;
        private bool _headerWritten;

        public GifEncoder(Stream output, int width, int height)
        {
            _out = output; _width = width; _height = height;
        }

        public void WriteFrame(byte[] rgb, int delayCentiseconds)
        {
            if (!_headerWritten) WriteHeader();
            var palette = MedianCutPalette(rgb, 256);
            var indices = MapToPalette(rgb, palette);
            // Graphic Control Extension
            _out.WriteByte(0x21); _out.WriteByte(0xF9); _out.WriteByte(0x04);
            _out.WriteByte(0x00); // disposal 0, no transparency
            WriteShort(delayCentiseconds);
            _out.WriteByte(0x00); _out.WriteByte(0x00);
            // Image Descriptor with local color table (256 entries)
            _out.WriteByte(0x2C);
            WriteShort(0); WriteShort(0); WriteShort(_width); WriteShort(_height);
            _out.WriteByte(0x87); // local table, 8-bit, 256 colors
            for (int i = 0; i < 256; i++)
            {
                if (i < palette.Count)
                {
                    _out.WriteByte(palette[i].R); _out.WriteByte(palette[i].G); _out.WriteByte(palette[i].B);
                }
                else { _out.WriteByte(0); _out.WriteByte(0); _out.WriteByte(0); }
            }
            LzwEncode(indices);
        }

        public void Finish()
        {
            if (!_headerWritten) WriteHeader();
            _out.WriteByte(0x3B);
            _out.Flush();
        }

        private void WriteHeader()
        {
            _headerWritten = true;
            WriteAscii("GIF89a");
            WriteShort(_width); WriteShort(_height);
            _out.WriteByte(0x70); // no global color table
            _out.WriteByte(0x00); _out.WriteByte(0x00);
            // NETSCAPE2.0 loop forever
            _out.WriteByte(0x21); _out.WriteByte(0xFF); _out.WriteByte(0x0B);
            WriteAscii("NETSCAPE2.0");
            _out.WriteByte(0x03); _out.WriteByte(0x01);
            WriteShort(0); _out.WriteByte(0x00);
        }

        private void WriteShort(int v) { _out.WriteByte((byte)(v & 0xFF)); _out.WriteByte((byte)((v >> 8) & 0xFF)); }
        private void WriteAscii(string s) { foreach (char c in s) _out.WriteByte((byte)c); }

        private struct Rgb { public byte R, G, B; }

        private static List<Rgb> MedianCutPalette(byte[] rgb, int maxColors)
        {
            // Sample pixels (cap ~60k) for speed.
            int pixels = rgb.Length / 3;
            int step = Math.Max(1, pixels / 60000);
            var samples = new List<int>();
            for (int i = 0; i < pixels; i += step)
                samples.Add((rgb[i * 3] << 16) | (rgb[i * 3 + 1] << 8) | rgb[i * 3 + 2]);
            var boxes = new List<List<int>> { samples };
            while (boxes.Count < maxColors)
            {
                int bestBox = -1, bestRange = -1, bestChannel = 0;
                for (int b = 0; b < boxes.Count; b++)
                {
                    if (boxes[b].Count < 2) continue;
                    int rMin = 255, rMax = 0, gMin = 255, gMax = 0, bMin = 255, bMax = 0;
                    foreach (int p in boxes[b])
                    {
                        int r = (p >> 16) & 255, g = (p >> 8) & 255, bl = p & 255;
                        if (r < rMin) rMin = r; if (r > rMax) rMax = r;
                        if (g < gMin) gMin = g; if (g > gMax) gMax = g;
                        if (bl < bMin) bMin = bl; if (bl > bMax) bMax = bl;
                    }
                    int range = Math.Max(rMax - rMin, Math.Max(gMax - gMin, bMax - bMin));
                    if (range > bestRange)
                    {
                        bestRange = range; bestBox = b;
                        bestChannel = (rMax - rMin >= gMax - gMin && rMax - rMin >= bMax - bMin) ? 16
                            : (gMax - gMin >= bMax - bMin ? 8 : 0);
                    }
                }
                if (bestBox < 0 || bestRange == 0) break;
                var box = boxes[bestBox];
                int shift = bestChannel;
                box.Sort((a, b2) => ((a >> shift) & 255).CompareTo((b2 >> shift) & 255));
                int mid = box.Count / 2;
                var left = box.GetRange(0, mid);
                var right = box.GetRange(mid, box.Count - mid);
                boxes[bestBox] = left;
                boxes.Add(right);
            }
            var palette = new List<Rgb>();
            foreach (var box in boxes)
            {
                if (box.Count == 0) continue;
                long r = 0, g = 0, b = 0;
                foreach (int p in box) { r += (p >> 16) & 255; g += (p >> 8) & 255; b += p & 255; }
                palette.Add(new Rgb { R = (byte)(r / box.Count), G = (byte)(g / box.Count), B = (byte)(b / box.Count) });
            }
            if (palette.Count == 0) palette.Add(new Rgb());
            return palette;
        }

        private static byte[] MapToPalette(byte[] rgb, List<Rgb> palette)
        {
            int pixels = rgb.Length / 3;
            var indices = new byte[pixels];
            var cache = new Dictionary<int, byte>();
            for (int i = 0; i < pixels; i++)
            {
                int r = rgb[i * 3], g = rgb[i * 3 + 1], b = rgb[i * 3 + 2];
                int key = ((r >> 3) << 10) | ((g >> 3) << 5) | (b >> 3);
                byte idx;
                if (cache.TryGetValue(key, out idx)) { indices[i] = idx; continue; }
                int best = 0, bestDist = int.MaxValue;
                for (int p = 0; p < palette.Count; p++)
                {
                    int dr = r - palette[p].R, dg = g - palette[p].G, db = b - palette[p].B;
                    int d = dr * dr * 3 + dg * dg * 4 + db * db * 2;
                    if (d < bestDist) { bestDist = d; best = p; }
                }
                idx = (byte)best;
                cache[key] = idx;
                indices[i] = idx;
            }
            return indices;
        }

        private void LzwEncode(byte[] indices)
        {
            const int minCodeSize = 8;
            _out.WriteByte((byte)minCodeSize);
            var block = new List<byte>();
            int bitBuffer = 0, bitCount = 0;
            Action<int, int> emit = (code, size) =>
            {
                bitBuffer |= code << bitCount;
                bitCount += size;
                while (bitCount >= 8)
                {
                    block.Add((byte)(bitBuffer & 0xFF));
                    bitBuffer >>= 8; bitCount -= 8;
                    if (block.Count == 255)
                    {
                        _out.WriteByte(255);
                        _out.Write(block.ToArray(), 0, 255);
                        block.Clear();
                    }
                }
            };
            int clearCode = 1 << minCodeSize;      // 256
            int eoiCode = clearCode + 1;           // 257
            int nextCode = eoiCode + 1;            // 258
            int codeSize = minCodeSize + 1;        // 9
            var table = new Dictionary<int, int>(); // (prefix<<8)|next -> code
            emit(clearCode, codeSize);
            int prefix = indices.Length > 0 ? indices[0] : 0;
            for (int i = 1; i < indices.Length; i++)
            {
                int k = indices[i];
                int key = (prefix << 8) | k;
                int code;
                if (table.TryGetValue(key, out code)) { prefix = code; continue; }
                emit(prefix, codeSize);
                if (nextCode < 4096)
                {
                    table[key] = nextCode++;
                    if (nextCode > (1 << codeSize) && codeSize < 12) codeSize++;
                }
                else
                {
                    emit(clearCode, codeSize);
                    table.Clear();
                    nextCode = eoiCode + 1;
                    codeSize = minCodeSize + 1;
                }
                prefix = k;
            }
            if (indices.Length > 0) emit(prefix, codeSize);
            emit(eoiCode, codeSize);
            if (bitCount > 0) block.Add((byte)(bitBuffer & 0xFF));
            if (block.Count > 0)
            {
                _out.WriteByte((byte)block.Count);
                _out.Write(block.ToArray(), 0, block.Count);
            }
            _out.WriteByte(0x00); // block terminator
        }
    }
}
