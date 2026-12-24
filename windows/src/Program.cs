using System;
using System.Collections.Generic;
using System.Collections.Specialized;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.IO;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Forms;

namespace ChupQuay
{
    internal static class Program
    {
        [STAThread]
        private static void Main()
        {
            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new MainForm());
        }

        public static string OutputFolder
        {
            get
            {
                string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.MyVideos), "VDH-Snap");
                Directory.CreateDirectory(dir);
                return dir;
            }
        }
        private static Icon _appIcon;
        public static Icon AppIcon
        {
            get
            {
                if (_appIcon == null)
                {
                    try { _appIcon = Icon.ExtractAssociatedIcon(Application.ExecutablePath); }
                    catch { _appIcon = SystemIcons.Application; }
                }
                return _appIcon;
            }
        }
        public static string TimestampName(string ext)
        {
            return Path.Combine(OutputFolder, DateTime.Now.ToString("yyyyMMdd-HHmmss-fff") + ext);
        }
    }

    internal static class Native
    {
        [DllImport("user32.dll")] public static extern bool RegisterHotKey(IntPtr hWnd, int id, uint modifiers, uint vk);
        [DllImport("user32.dll")] public static extern bool UnregisterHotKey(IntPtr hWnd, int id);
        [DllImport("user32.dll")] public static extern bool SetWindowDisplayAffinity(IntPtr hWnd, uint affinity);
        [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
        [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
        [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }
        public const uint MOD_CONTROL = 0x0002, MOD_SHIFT = 0x0004;
        public const int WM_HOTKEY = 0x0312;
    }

    internal static class CaptureHelper
    {
        public static Rectangle VirtualScreen { get { return SystemInformation.VirtualScreen; } }

        public static Bitmap Capture(Rectangle rect)
        {
            var bmp = new Bitmap(rect.Width, rect.Height, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(bmp))
                g.CopyFromScreen(rect.Location, Point.Empty, rect.Size, CopyPixelOperation.SourceCopy);
            return bmp;
        }

        public static byte[] BitmapToBgra(Bitmap bmp)
        {
            var rect = new Rectangle(0, 0, bmp.Width, bmp.Height);
            BitmapData data = bmp.LockBits(rect, ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
            try
            {
                var bytes = new byte[bmp.Width * bmp.Height * 4];
                if (data.Stride == bmp.Width * 4)
                    Marshal.Copy(data.Scan0, bytes, 0, bytes.Length);
                else
                    for (int y = 0; y < bmp.Height; y++)
                        Marshal.Copy(IntPtr.Add(data.Scan0, y * data.Stride), bytes, y * bmp.Width * 4, bmp.Width * 4);
                return bytes;
            }
            finally { bmp.UnlockBits(data); }
        }

        public static Bitmap Resize(Bitmap src, int width, int height)
        {
            var dst = new Bitmap(width, height, PixelFormat.Format32bppArgb);
            using (var g = Graphics.FromImage(dst))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                g.DrawImage(src, 0, 0, width, height);
            }
            return dst;
        }

        private static ImageCodecInfo JpegCodec
        {
            get
            {
                foreach (var c in ImageCodecInfo.GetImageEncoders())
                    if (c.FormatID == ImageFormat.Jpeg.Guid) return c;
                return null;
            }
        }

        public static byte[] ToJpeg(Bitmap bmp, long quality)
        {
            using (var ms = new MemoryStream())
            {
                var codec = JpegCodec;
                if (codec == null) { bmp.Save(ms, ImageFormat.Jpeg); }
                else
                {
                    using (var p = new EncoderParameters(1))
                    {
                        p.Param[0] = new EncoderParameter(System.Drawing.Imaging.Encoder.Quality, quality);
                        bmp.Save(ms, codec, p);
                    }
                }
                return ms.ToArray();
            }
        }
    }

    // ---------- Region selection overlay ----------
    internal sealed class RegionSelectForm : Form
    {
        private readonly Bitmap _frozen;
        private readonly Rectangle _bounds;
        private Point _start;
        private Rectangle _selected;
        private bool _dragging;
        public Rectangle Result { get; private set; }
        public bool HasResult { get; private set; }
        public string Action { get; private set; }
        public string InitialTool { get; private set; }
        private Panel _toolbar;
        private Panel _sideBar;

        public RegionSelectForm(Bitmap frozen, Rectangle bounds)
        {
            _frozen = frozen; _bounds = bounds;
            FormBorderStyle = FormBorderStyle.None;
            StartPosition = FormStartPosition.Manual;
            Bounds = bounds;
            TopMost = true;
            Cursor = Cursors.Cross;
            DoubleBuffered = true;
            KeyPreview = true;
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            // Explicit destination size: DrawImage(img, 0, 0) scales by
            // Graphics DPI / bitmap DPI and misaligns at 125%/150% scaling.
            e.Graphics.DrawImage(_frozen, new Rectangle(0, 0, Width, Height));
            using (var dim = new SolidBrush(Color.FromArgb(110, 0, 0, 0)))
            {
                if (_selected.Width > 0 && _selected.Height > 0)
                {
                    var r = _selected;
                    e.Graphics.FillRectangle(dim, 0, 0, Width, r.Top);
                    e.Graphics.FillRectangle(dim, 0, r.Bottom, Width, Height - r.Bottom);
                    e.Graphics.FillRectangle(dim, 0, r.Top, r.Left, r.Height);
                    e.Graphics.FillRectangle(dim, r.Right, r.Top, Width - r.Right, r.Height);
                    using (var pen = new Pen(Color.DeepSkyBlue, 2))
                        e.Graphics.DrawRectangle(pen, r);
                    string label = r.Width + " x " + r.Height;
                    using (var f = new Font("Segoe UI", 11, FontStyle.Bold))
                    using (var bg = new SolidBrush(Color.FromArgb(200, 0, 0, 0)))
                    {
                        var size = e.Graphics.MeasureString(label, f);
                        float ly = Math.Max(0, r.Top - size.Height - 4);
                        e.Graphics.FillRectangle(bg, r.Left, ly, size.Width + 8, size.Height + 2);
                        e.Graphics.DrawString(label, f, Brushes.White, r.Left + 4, ly + 1);
                    }
                }
                else e.Graphics.FillRectangle(dim, ClientRectangle);
            }
            using (var f = new Font("Segoe UI", 12, FontStyle.Bold))
            {
                string hint = "Kéo chuột chọn vùng  •  Esc: hủy";
                var size = e.Graphics.MeasureString(hint, f);
                using (var bg = new SolidBrush(Color.FromArgb(200, 0, 0, 0)))
                    e.Graphics.FillRectangle(bg, (Width - size.Width) / 2 - 8, 12, size.Width + 16, size.Height + 8);
                e.Graphics.DrawString(hint, f, Brushes.White, (Width - size.Width) / 2, 16);
            }
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            if (e.Button == MouseButtons.Left) { _dragging = true; _start = e.Location; _selected = Rectangle.Empty; }
            else if (e.Button == MouseButtons.Right) { DialogResult = DialogResult.Cancel; Close(); }
        }
        protected override void OnMouseMove(MouseEventArgs e)
        {
            if (!_dragging) return;
            _selected = Rectangle.FromLTRB(Math.Min(_start.X, e.X), Math.Min(_start.Y, e.Y),
                                           Math.Max(_start.X, e.X), Math.Max(_start.Y, e.Y));
            Invalidate();
        }
        protected override void OnMouseUp(MouseEventArgs e)
        {
            if (!_dragging) return;
            _dragging = false;
            if (_selected.Width >= 8 && _selected.Height >= 8)
            {
                Result = new Rectangle(_selected.X + _bounds.X, _selected.Y + _bounds.Y, _selected.Width, _selected.Height);
                HasResult = true;
                ShowFloatingToolbar();
            }
        }
        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.KeyCode == Keys.Escape) { DialogResult = DialogResult.Cancel; Close(); }
            if (e.KeyCode == Keys.Enter && HasResult) Finish("edit");
        }
        private void Finish(string action)
        {
            Action = action;
            DialogResult = DialogResult.OK;
            Close();
        }
        private bool _videoMode;
        internal static string ToolbarPosition
        {
            get
            {
                try
                {
                    var f = System.IO.Path.Combine(
                        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                        "VDHSnap", "toolbar.txt");
                    var v = System.IO.File.Exists(f) ? System.IO.File.ReadAllText(f).Trim() : "top";
                    return v == "bottom" || v == "left" || v == "right" ? v : "top";
                }
                catch { return "top"; }
            }
            set
            {
                try
                {
                    var dir = System.IO.Path.Combine(
                        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VDHSnap");
                    System.IO.Directory.CreateDirectory(dir);
                    System.IO.File.WriteAllText(System.IO.Path.Combine(dir, "toolbar.txt"), value);
                }
                catch { }
            }
        }
        // Chỉ thanh công cụ bên trái. Mặc định ảnh; icon video chuyển công cụ video, bấm lại về ảnh.
        private void ShowFloatingToolbar()
        {
            if (_toolbar != null) { Controls.Remove(_toolbar); _toolbar = null; }
            if (_sideBar != null) Controls.Remove(_sideBar);
            string pos = ToolbarPosition;
            bool vertical = pos == "left" || pos == "right";
            _sideBar = new Panel
            {
                Width = vertical ? 52 : 700, Height = vertical ? 560 : 48,
                BackColor = Color.FromArgb(245, 246, 248),
                BorderStyle = BorderStyle.FixedSingle
            };
            int sx, sy;
            if (pos == "bottom")
            {
                sx = Math.Max(8, _selected.Left);
                sy = _selected.Bottom + 10;
                if (sy + _sideBar.Height > Height) sy = Math.Max(8, _selected.Top - _sideBar.Height - 10);
            }
            else if (pos == "left")
            {
                sx = _selected.Left - _sideBar.Width - 10;
                if (sx < 8) sx = Math.Min(Width - _sideBar.Width - 8, _selected.Right + 10);
                sy = Math.Max(8, Math.Min(Height - _sideBar.Height - 8, _selected.Top));
            }
            else if (pos == "right")
            {
                sx = _selected.Right + 10;
                if (sx + _sideBar.Width > Width) sx = Math.Max(8, _selected.Left - _sideBar.Width - 10);
                sy = Math.Max(8, Math.Min(Height - _sideBar.Height - 8, _selected.Top));
            }
            else
            {
                sx = Math.Max(8, _selected.Left);
                sy = _selected.Top - _sideBar.Height - 10;
                if (sy < 8) sy = Math.Min(Height - _sideBar.Height - 8, _selected.Bottom + 10);
            }
            _sideBar.Location = new Point(sx, sy);
            var tip = new ToolTip();
            // tay cầm kéo di chuyển thanh
            var grip = new Label
            {
                Text = "⠿", Width = vertical ? 48 : 24, Height = vertical ? 26 : 44, Left = 1, Top = 1,
                TextAlign = ContentAlignment.MiddleCenter,
                Cursor = Cursors.SizeAll, Font = new Font("Segoe UI", 13)
            };
            Point dragStart = Point.Empty; bool draggingBar = false;
            grip.MouseDown += (s2, e2) => { draggingBar = true; dragStart = e2.Location; };
            grip.MouseMove += (s2, e2) =>
            {
                if (!draggingBar) return;
                _sideBar.Left += e2.X - dragStart.X;
                _sideBar.Top += e2.Y - dragStart.Y;
            };
            grip.MouseUp += (s2, e2) =>
            {
                draggingBar = false;
                // Kéo thanh tới cạnh nào thì nhớ vị trí cạnh đó
                var center = new Point(_sideBar.Left + _sideBar.Width / 2,
                                       _sideBar.Top + _sideBar.Height / 2);
                int dTop = Math.Abs(center.Y - _selected.Top);
                int dBottom = Math.Abs(center.Y - _selected.Bottom);
                int dLeft = Math.Abs(center.X - _selected.Left);
                int dRight = Math.Abs(center.X - _selected.Right);
                int min = Math.Min(Math.Min(dTop, dBottom), Math.Min(dLeft, dRight));
                ToolbarPosition = min == dTop ? "top" : min == dBottom ? "bottom"
                    : min == dLeft ? "left" : "right";
                ShowFloatingToolbar();
            };
            tip.SetToolTip(grip, "Kéo để đổi vị trí thanh công cụ (trên/dưới/trái/phải)");
            _sideBar.Controls.Add(grip);

            var items = _videoMode
                ? new[]
                {
                    new KeyValuePair<string,string>("📷", "mode|Về công cụ ảnh"),
                    new KeyValuePair<string,string>("🎬", "record|Quay vùng này"),
                    new KeyValuePair<string,string>("🔍", "recordzoom|Quay + zoom theo chuột"),
                    new KeyValuePair<string,string>("🖍️", "recordhl|Quay + highlight con trỏ"),
                    new KeyValuePair<string,string>("🎞️", "editvideo|Chỉnh sửa video / blur"),
                    new KeyValuePair<string,string>("⚙️", "settings|Cài đặt"),
                    new KeyValuePair<string,string>("✕", "cancel|Đóng")
                }
                : new[]
                {
                    new KeyValuePair<string,string>("🎬", "mode|Công cụ video"),
                    new KeyValuePair<string,string>("↗️", "Arrow|Mũi tên"),
                    new KeyValuePair<string,string>("▭", "Rect|Khung"),
                    new KeyValuePair<string,string>("🔤", "Text|Chữ"),
                    new KeyValuePair<string,string>("🎨", "color|Màu"),
                    new KeyValuePair<string,string>("①", "Step|Số bước 1-2-3"),
                    new KeyValuePair<string,string>("🖍️", "Highlight|Highlight"),
                    new KeyValuePair<string,string>("🌫️", "Blur|Blur che"),
                    new KeyValuePair<string,string>("📋", "copy|Copy ảnh"),
                    new KeyValuePair<string,string>("💾", "save|Lưu PNG"),
                    new KeyValuePair<string,string>("🔎", "edit|OCR tự mờ thông tin"),
                    new KeyValuePair<string,string>("📌", "pin|Ghim lên trên"),
                    new KeyValuePair<string,string>("↩️", "undo|Hoàn tác / chọn lại vùng"),
                    new KeyValuePair<string,string>("⚙️", "settings|Cài đặt"),
                    new KeyValuePair<string,string>("✕", "cancel|Đóng")
                };
            int by = vertical ? 30 : 28;
            foreach (var item in items)
            {
                var parts = item.Value.Split('|');
                string act = parts[0];
                var b = new Button
                {
                    Text = item.Key, Width = vertical ? 44 : 40, Height = vertical ? 34 : 40,
                    Left = vertical ? 3 : by, Top = vertical ? by : 3,
                    FlatStyle = FlatStyle.Flat, Font = new Font("Segoe UI", 12),
                    BackColor = act == "mode" && _videoMode ? Color.LightSkyBlue : Color.Transparent
                };
                b.FlatAppearance.BorderSize = 0;
                tip.SetToolTip(b, parts[1]);
                b.Click += (s2, e2) =>
                {
                    if (act == "mode")
                    {
                        _videoMode = !_videoMode;
                        ShowFloatingToolbar();
                    }
                    else if (act == "cancel") { DialogResult = DialogResult.Cancel; Close(); }
                    else if (act == "undo")
                    {
                        _selected = Rectangle.Empty;
                        HasResult = false;
                        Controls.Remove(_sideBar); _sideBar = null;
                        Invalidate();
                    }
                    else if (act == "color")
                    {
                        using (var dlg = new ColorDialog())
                            if (dlg.ShowDialog() == DialogResult.OK)
                                InitialTool = "color:" + dlg.Color.ToArgb();
                        Finish("edit");
                    }
                    else if (act == "Arrow" || act == "Rect" || act == "Text" ||
                             act == "Step" || act == "Highlight" || act == "Blur")
                    {
                        InitialTool = act;
                        Finish("edit");
                    }
                    else Finish(act);
                };
                _sideBar.Controls.Add(b);
                by += vertical ? 35 : 41;
            }
            if (vertical) _sideBar.Height = by + 6; else _sideBar.Width = by + 6;
            Controls.Add(_sideBar);
            _sideBar.BringToFront();
            Invalidate();
        }
    }
    // ---------- Image editor ----------
    internal enum Tool { Pen, Arrow, Rect, Highlight, Blur, Text, Step, Attention, Pan }

    internal sealed class EditorForm : Form
    {
        private Bitmap _image;
        // Undo entries: Bitmap (image edit) or BlurLayer/List<BlurLayer> (blur added).
        private readonly Stack<object> _undo = new Stack<object>();
        private readonly List<BlurLayer> _blurLayers = new List<BlurLayer>();
        internal List<BlurLayer> BlurLayers { get { return _blurLayers; } }
        private Tool _tool = Tool.Arrow;
        private Color _color = Color.Red;
        private readonly Canvas _canvas;
        private readonly NumericUpDown _penSize, _arrowSize, _highlightSize, _blurSize, _fontSize;
        private readonly CheckBox _lensCheck;
        private readonly Label _zoomLabel;
        private readonly Dictionary<Tool, Button> _toolButtons = new Dictionary<Tool, Button>();
        private readonly List<SensitiveRegion> _proposals = new List<SensitiveRegion>();
        private CheckedListBox _proposalList;
        private Panel _proposalPanel;
        private bool _scanning;
        internal List<SensitiveRegion> Proposals { get { return _proposals; } }

        public EditorForm(Bitmap image) : this(image, null) { }
        public EditorForm(Bitmap image, string initialTool)
        {
            _image = image;
            Text = "Chỉnh ảnh — VDH Snap"; Icon = Program.AppIcon;
            Width = 1180; Height = 760;
            StartPosition = FormStartPosition.CenterScreen;
            KeyPreview = true;

            var bar = new FlowLayoutPanel { Dock = DockStyle.Top, AutoSize = true, Padding = new Padding(6), WrapContents = true };
            AddToolButton(bar, Tool.Pen, "✏️", "Bút");
            AddToolButton(bar, Tool.Arrow, "↗️", "Mũi tên");
            AddToolButton(bar, Tool.Rect, "▭", "Khung");
            AddToolButton(bar, Tool.Highlight, "🖍️", "Highlight");
            AddToolButton(bar, Tool.Blur, "🌫️", "Blur che");
            AddToolButton(bar, Tool.Text, "🔤", "Ghi chú chữ");
            AddToolButton(bar, Tool.Step, "①", "Bước 1-2-3");
            AddToolButton(bar, Tool.Attention, "▢", "Khung chú ý bo góc");
            AddToolButton(bar, Tool.Pan, "✋", "Di chuyển ảnh");

            bar.Controls.Add(MakeLabel("Màu:"));
            foreach (var c in new[] { Color.Red, Color.Orange, Color.Gold, Color.LimeGreen, Color.DeepSkyBlue, Color.Blue, Color.Magenta, Color.Black, Color.White })
            {
                var col = c;
                var b = new Button { BackColor = c, Width = 24, Height = 24, Margin = new Padding(1) };
                b.Click += (s, e) => _color = col;
                bar.Controls.Add(b);
            }
            _penSize = AddSize(bar, "Bút", 4, 1, 40);
            _arrowSize = AddSize(bar, "Mũi tên", 5, 1, 40);
            _highlightSize = AddSize(bar, "Highlight", 26, 4, 90);
            _blurSize = AddSize(bar, "Blur", 14, 4, 60);
            _fontSize = AddSize(bar, "Cỡ chữ", 24, 10, 96);

            var undoBtn = MakeButton("↩️", (s, e) => Undo()); _toolTip.SetToolTip(undoBtn, "Hoàn tác");
            bar.Controls.Add(undoBtn);
            _lensCheck = new CheckBox { Text = "🔍 Kính lúp theo chuột", AutoSize = true, Margin = new Padding(8, 6, 2, 2) };
            _lensCheck.CheckedChanged += (s, e) => _canvas.Invalidate();
            bar.Controls.Add(_lensCheck);
            var zin = MakeButton("➕", (s, e) => _canvas.ZoomBy(1.25f, null)); _toolTip.SetToolTip(zin, "Phóng to"); bar.Controls.Add(zin);
            var zout = MakeButton("➖", (s, e) => _canvas.ZoomBy(0.8f, null)); _toolTip.SetToolTip(zout, "Thu nhỏ"); bar.Controls.Add(zout);
            var fit = MakeButton("⛶", (s, e) => _canvas.Fit()); _toolTip.SetToolTip(fit, "Vừa màn hình"); bar.Controls.Add(fit);
            _zoomLabel = MakeLabel("100%");
            bar.Controls.Add(_zoomLabel);

            var bar2 = new FlowLayoutPanel { Dock = DockStyle.Bottom, AutoSize = true, Padding = new Padding(6) };
            var copyBtn = MakeButton("📋", (s, e) => CopyImage()); _toolTip.SetToolTip(copyBtn, "Copy ảnh");
            copyBtn.Font = new Font("Segoe UI", 12, FontStyle.Bold);
            copyBtn.BackColor = Color.FromArgb(0, 120, 215); copyBtn.ForeColor = Color.White;
            copyBtn.Padding = new Padding(14, 6, 14, 6);
            bar2.Controls.Add(copyBtn);
            var saveBtn = MakeButton("💾", (s, e) => SavePng()); _toolTip.SetToolTip(saveBtn, "Lưu PNG");
            saveBtn.Font = new Font("Segoe UI", 12, FontStyle.Bold);
            saveBtn.Padding = new Padding(14, 6, 14, 6);
            bar2.Controls.Add(saveBtn);
            var scanBtn = MakeButton("🔎", async (s2, e2) => await ScanSensitive(false)); _toolTip.SetToolTip(scanBtn, "Tự mờ thông tin nhạy cảm (OCR)");
            scanBtn.Font = new Font("Segoe UI", 11, FontStyle.Bold);
            scanBtn.BackColor = Color.FromArgb(255, 243, 205);
            scanBtn.Padding = new Padding(10, 6, 10, 6);
            bar2.Controls.Add(scanBtn);
            bar2.Controls.Add(MakeLabel("Cuộn chuột: chỉnh kích thước công cụ • Ctrl+cuộn: zoom • Ctrl+C: copy • Ctrl+S: lưu • Ctrl+Z: hoàn tác"));

            _canvas = new Canvas(this) { Dock = DockStyle.Fill };
            _proposalPanel = new Panel { Dock = DockStyle.Right, Width = 300, Visible = false, Padding = new Padding(8) };
            var pTitle = new Label { Text = "Vùng nhạy cảm đề xuất\nTích = sẽ làm mờ. Bỏ tích = giữ nguyên.", Dock = DockStyle.Top, Height = 42, Font = new Font("Segoe UI", 10, FontStyle.Bold) };
            _proposalList = new CheckedListBox { Dock = DockStyle.Fill, CheckOnClick = true };
            _proposalList.ItemCheck += (s2, e2) =>
            {
                if (e2.Index >= 0 && e2.Index < _proposals.Count)
                {
                    _proposals[e2.Index].Enabled = e2.NewValue == CheckState.Checked;
                    BeginInvoke((Action)(() => _canvas.Invalidate()));
                }
            };
            var applyBtn = MakeButton("🌫️ Áp dụng blur vùng đã tích", (s2, e2) => ApplyProposals());
            applyBtn.Dock = DockStyle.Bottom; applyBtn.Height = 40;
            applyBtn.Font = new Font("Segoe UI", 11, FontStyle.Bold);
            var clearBtn = MakeButton("Bỏ qua tất cả đề xuất", (s2, e2) => ClearProposals());
            clearBtn.Dock = DockStyle.Bottom; clearBtn.Height = 32;
            _proposalPanel.Controls.Add(_proposalList);
            _proposalPanel.Controls.Add(clearBtn);
            _proposalPanel.Controls.Add(applyBtn);
            _proposalPanel.Controls.Add(pTitle);
            Controls.Add(_canvas);
            Controls.Add(_proposalPanel);
            Controls.Add(bar);
            Controls.Add(bar2);
            Tool startTool = Tool.Arrow;
            if (!string.IsNullOrEmpty(initialTool))
            {
                if (initialTool.StartsWith("color:"))
                {
                    int argb;
                    if (int.TryParse(initialTool.Substring(6), out argb))
                        _color = Color.FromArgb(argb);
                }
                else
                {
                    Tool parsed;
                    if (Enum.TryParse(initialTool, out parsed)) startTool = parsed;
                }
            }
            SelectTool(startTool);
            Shown += async (s, e) => { _canvas.Fit(); await ScanSensitive(true); };
        }

        private static Label MakeLabel(string text)
        {
            return new Label { Text = text, AutoSize = true, Margin = new Padding(8, 7, 2, 2) };
        }
        private static Button MakeButton(string text, EventHandler click)
        {
            var b = new Button { Text = text, AutoSize = true, Padding = new Padding(6, 3, 6, 3), Margin = new Padding(2) };
            b.Click += click;
            return b;
        }
        private readonly ToolTip _toolTip = new ToolTip();
        private void AddToolButton(FlowLayoutPanel bar, Tool tool, string icon, string tip)
        {
            var b = MakeButton(icon, (s, e) => SelectTool(tool));
            b.Width = 40; b.Height = 32;
            b.Font = new Font("Segoe UI", 13);
            _toolTip.SetToolTip(b, tip);
            _toolButtons[tool] = b;
            bar.Controls.Add(b);
        }
        internal void AdjustToolSize(bool up)
        {
            NumericUpDown n;
            switch (_tool)
            {
                case Tool.Arrow: n = _arrowSize; break;
                case Tool.Highlight: n = _highlightSize; break;
                case Tool.Blur: n = _blurSize; break;
                case Tool.Text:
                case Tool.Step: n = _fontSize; break;
                default: n = _penSize; break;
            }
            decimal step = (n == _fontSize || n == _blurSize || n == _highlightSize) ? 2 : 1;
            n.Value = Math.Max(n.Minimum, Math.Min(n.Maximum, n.Value + (up ? step : -step)));
            _canvas.Invalidate();
        }
        private NumericUpDown AddSize(FlowLayoutPanel bar, string label, int value, int min, int max)
        {
            bar.Controls.Add(MakeLabel(label + ":"));
            var n = new NumericUpDown { Minimum = min, Maximum = max, Value = value, Width = 52, Margin = new Padding(1, 4, 4, 2) };
            bar.Controls.Add(n);
            return n;
        }
        private void SelectTool(Tool tool)
        {
            _tool = tool;
            foreach (var kv in _toolButtons)
                kv.Value.BackColor = kv.Key == tool ? Color.LightSkyBlue : SystemColors.Control;
            _canvas.Cursor = tool == Tool.Pan ? Cursors.Hand : Cursors.Cross;
        }

        internal Bitmap Image { get { return _image; } }
        internal Tool CurrentTool { get { return _tool; } }
        internal Color CurrentColor { get { return _color; } }
        internal int PenSize { get { return (int)_penSize.Value; } }
        internal int ArrowSize { get { return (int)_arrowSize.Value; } }
        internal int HighlightSize { get { return (int)_highlightSize.Value; } }
        internal int BlurSize { get { return (int)_blurSize.Value; } }
        internal int FontSize { get { return (int)_fontSize.Value; } }
        internal bool LensOn { get { return _lensCheck.Checked; } }
        internal void SetZoomLabel(float zoom) { _zoomLabel.Text = Math.Round(zoom * 100) + "%"; }

        internal void PushUndo()
        {
            _undo.Push((Bitmap)_image.Clone());
            // Cap undo memory (~256 MB): 20 full-res clones of a 4K/multi-
            // monitor capture would otherwise hold well over 500 MB.
            long bytesPerImage = Math.Max(1L, (long)_image.Width * _image.Height * 4);
            int maxUndo = (int)Math.Max(3, Math.Min(20, 256L * 1024 * 1024 / bytesPerImage));
            int bitmaps = 0;
            foreach (var entry in _undo) if (entry is Bitmap) bitmaps++;
            while (bitmaps > maxUndo)
            {
                var arr = _undo.ToArray(); // newest first
                _undo.Clear();
                bool dropped = false;
                for (int i = arr.Length - 1; i >= 0; i--)
                {
                    if (!dropped && arr[i] is Bitmap) { ((Bitmap)arr[i]).Dispose(); dropped = true; bitmaps--; continue; }
                    _undo.Push(arr[i]);
                }
            }
        }
        private void Undo()
        {
            if (_undo.Count == 0) return;
            object entry = _undo.Pop();
            var bmp = entry as Bitmap;
            if (bmp != null) { _image.Dispose(); _image = bmp; }
            else
            {
                var single = entry as BlurLayer;
                if (single != null) RemoveBlurLayer(single);
                var many = entry as List<BlurLayer>;
                if (many != null) foreach (var layer in many) RemoveBlurLayer(layer);
            }
            _canvas.Invalidate();
        }

        private void RemoveBlurLayer(BlurLayer layer)
        {
            _blurLayers.Remove(layer);
            layer.Patch.Dispose();
        }

        internal void ApplyText(Point at)
        {
            if (at.X < 0 || at.Y < 0 || at.X >= _image.Width || at.Y >= _image.Height) return;
            string text = InputDialog.Show("Ghi chú", "Nhập chữ ghi chú:", "");
            if (string.IsNullOrWhiteSpace(text)) return;
            PushUndo();
            using (var g = Graphics.FromImage(_image))
            using (var font = new Font("Segoe UI", FontSize, FontStyle.Bold, GraphicsUnit.Pixel))
            {
                var size = g.MeasureString(text, font);
                using (var bg = new SolidBrush(Color.FromArgb(215, 255, 255, 255)))
                    g.FillRectangle(bg, at.X - 4, at.Y - 2, size.Width + 8, size.Height + 4);
                using (var brush = new SolidBrush(_color))
                    g.DrawString(text, font, brush, at.X, at.Y);
            }
            _canvas.Invalidate();
        }

        // Blur is a toggleable layer, not baked into the image: the eye icon
        // on each blur box shows/hides it, and export follows the current
        // shown/hidden state of every box.
        internal sealed class BlurLayer
        {
            public Rectangle Rect;
            public Bitmap Patch;
            public bool Hidden = true;
            public string Label;
        }

        internal void ApplyBlur(Rectangle r)
        {
            var layer = MakeBlurLayer(r, "Blur tay");
            if (layer == null) return;
            _blurLayers.Add(layer);
            _undo.Push(layer);
            _canvas.Invalidate();
        }

        private int _stepCount;
        internal void ApplyStep(Point at)
        {
            PushUndo();
            _stepCount++;
            float r = Math.Max(14, FontSize * 0.72f);
            using (var g = Graphics.FromImage(_image))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                var circle = new RectangleF(at.X - r, at.Y - r, r * 2, r * 2);
                using (var brush = new SolidBrush(_color)) g.FillEllipse(brush, circle);
                using (var pen = new Pen(Color.White, Math.Max(2, r * 0.12f))) g.DrawEllipse(pen, circle);
                using (var font = new Font("Segoe UI", r * 1.05f, FontStyle.Bold, GraphicsUnit.Pixel))
                using (var brush = new SolidBrush(Color.White))
                {
                    string text = _stepCount.ToString();
                    var size = g.MeasureString(text, font);
                    g.DrawString(text, font, brush, at.X - size.Width / 2, at.Y - size.Height / 2);
                }
            }
            _canvas.Invalidate();
        }

        private BlurLayer MakeBlurLayer(Rectangle r, string label)
        {
            r.Intersect(new Rectangle(0, 0, _image.Width, _image.Height));
            if (r.Width < 4 || r.Height < 4) return null;
            int block = Math.Max(4, BlurSize);
            int sw = Math.Max(1, r.Width / block), sh = Math.Max(1, r.Height / block);
            var patch = new Bitmap(r.Width, r.Height);
            using (var small = new Bitmap(sw, sh))
            {
                using (var g = Graphics.FromImage(small))
                    g.DrawImage(_image, new Rectangle(0, 0, sw, sh), r, GraphicsUnit.Pixel);
                using (var g = Graphics.FromImage(patch))
                {
                    g.InterpolationMode = InterpolationMode.NearestNeighbor;
                    g.PixelOffsetMode = PixelOffsetMode.Half;
                    g.DrawImage(small, 0, 0, r.Width, r.Height);
                }
            }
            return new BlurLayer { Rect = r, Patch = patch, Hidden = true, Label = label };
        }

        // Export image = base image + patches of boxes currently hidden.
        internal Bitmap ComposeExport()
        {
            var result = (Bitmap)_image.Clone();
            using (var g = Graphics.FromImage(result))
                foreach (var layer in _blurLayers)
                    if (layer.Hidden) g.DrawImage(layer.Patch, layer.Rect.Location);
            return result;
        }

        private async System.Threading.Tasks.Task ScanSensitive(bool auto)
        {
            if (_scanning) return;
            _scanning = true;
            try
            {
                Cursor = Cursors.WaitCursor;
                var found = await OcrHelper.ScanAsync(_image);
                if (IsDisposed) return;
                _proposals.Clear();
                _proposals.AddRange(found);
                _proposalList.Items.Clear();
                foreach (var r in _proposals)
                    _proposalList.Items.Add(r.Label + ": " + MaskText(r.Text), true);
                _proposalPanel.Visible = _proposals.Count > 0;
                _canvas.Invalidate();
                if (auto && _proposals.Count > 0)
                {
                    ApplyProposals();
                    return;
                }
                if (_proposals.Count == 0)
                    MessageBox.Show("OCR không tìm thấy họ tên/ngày sinh/địa chỉ/số điện thoại/CCCD/email/mã BN/thẻ BHYT trong ảnh.\nVẫn nên tự kiểm tra và dùng Blur che tay nếu còn thông tin nhạy cảm.",
                        "Tự mờ thông tin nhạy cảm", MessageBoxButtons.OK, MessageBoxIcon.Information);
                else
                    MessageBox.Show("Tìm thấy " + _proposals.Count + " vùng nhạy cảm (khung đỏ).\nBỏ tích vùng nào không muốn mờ, rồi bấm 'Áp dụng blur vùng đã tích'.\nOCR chạy ngay trên máy, ảnh không gửi lên mạng.",
                        "Tự mờ thông tin nhạy cảm", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                if (auto) return;
                MessageBox.Show("OCR lỗi: " + ex.Message, "Tự mờ thông tin nhạy cảm", MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
            finally { _scanning = false; if (!IsDisposed) Cursor = Cursors.Default; }
        }

        private static string MaskText(string t)
        {
            if (t.Length <= 4) return t;
            return t.Substring(0, 2) + new string('•', Math.Min(8, t.Length - 4)) + t.Substring(t.Length - 2);
        }

        private bool ApplyProposals()
        {
            var selected = _proposals.FindAll(r => r.Enabled);
            if (selected.Count == 0) { MessageBox.Show("Chưa tích vùng nào."); return false; }
            var added = new List<BlurLayer>();
            foreach (var r in selected)
            {
                var layer = MakeBlurLayer(r.Rect, r.Label);
                if (layer != null) { _blurLayers.Add(layer); added.Add(layer); }
            }
            if (added.Count > 0) _undo.Push(added);
            ClearProposals();
            _canvas.Invalidate();
            MessageBox.Show("Đã làm mờ " + added.Count + " vùng. Mỗi ô blur có icon mắt ở góc phải trên: bấm để xem lại hoặc che lại. Xuất file theo trạng thái đang che/hiện.", "Blur");
            return true;
        }

        private void ClearProposals()
        {
            _proposals.Clear();
            _proposalList.Items.Clear();
            _proposalPanel.Visible = false;
            _canvas.Invalidate();
        }

        // Returns false if user cancels export.
        private bool GuardProposals()
        {
            if (_scanning)
            {
                MessageBox.Show("Đang quét OCR thông tin nhạy cảm, chờ quét xong rồi hãy copy/lưu.",
                    "Tự mờ thông tin nhạy cảm", MessageBoxButtons.OK, MessageBoxIcon.Warning);
                return false;
            }
            if (_proposals.Count == 0) return GuardOpenedBlur();
            var r = MessageBox.Show("Còn " + _proposals.Count + " vùng nhạy cảm chưa áp dụng blur.\n\nYes: áp dụng blur rồi xuất.\nNo: xuất nguyên trạng.\nCancel: quay lại kiểm tra.",
                "Chưa làm mờ thông tin nhạy cảm", MessageBoxButtons.YesNoCancel, MessageBoxIcon.Warning);
            if (r == DialogResult.Cancel) return false;
            if (r == DialogResult.Yes && !ApplyProposals()) return false; // cancel export if nothing was blurred
            if (r == DialogResult.No) ClearProposals();
            return GuardOpenedBlur();
        }

        private bool GuardOpenedBlur()
        {
            int opened = _blurLayers.FindAll(l => !l.Hidden).Count;
            if (opened == 0) return true;
            var r = MessageBox.Show("Còn " + opened + " ô blur đang mở mắt (thông tin đang hiện).\n\nYes: xuất đúng trạng thái hiện tại.\nNo: quay lại che (bấm icon mắt trên ô blur).",
                "Ô blur đang mở", MessageBoxButtons.YesNo, MessageBoxIcon.Warning);
            return r == DialogResult.Yes;
        }

        private void CopyImage()
        {
            if (!GuardProposals()) return;
            try
            {
                using (var export = ComposeExport()) Clipboard.SetImage(export);
                MessageBox.Show("Đã copy ảnh. Dán (Ctrl+V) vào Zalo/Word/Email để gửi.", "Copy ảnh",
                    MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex) { MessageBox.Show("Copy lỗi: " + ex.Message, "Lỗi"); }
        }

        private void SavePng()
        {
            if (!GuardProposals()) return;
            try
            {
                using (var dlg = new SaveFileDialog
                {
                    Filter = "Ảnh PNG|*.png",
                    FileName = "anh-" + DateTime.Now.ToString("yyyyMMdd-HHmmss") + ".png",
                    InitialDirectory = Program.OutputFolder
                })
                {
                    if (dlg.ShowDialog() == DialogResult.OK)
                    {
                        using (var export = ComposeExport()) export.Save(dlg.FileName, ImageFormat.Png);
                        MessageBox.Show("Đã lưu: " + dlg.FileName, "Lưu PNG");
                    }
                }
            }
            catch (Exception ex) { MessageBox.Show("Lưu PNG lỗi: " + ex.Message, "Lỗi"); }
        }

        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (e.Control && e.KeyCode == Keys.C) CopyImage();
            else if (e.Control && e.KeyCode == Keys.S) SavePng();
            else if (e.Control && e.KeyCode == Keys.Z) Undo();
            else if (ActiveControl is NumericUpDown || ActiveControl is TextBox) { /* typing a size */ }
            else if (e.KeyCode == Keys.Add || e.KeyCode == Keys.Oemplus) _canvas.ZoomBy(1.25f, null);
            else if (e.KeyCode == Keys.Subtract || e.KeyCode == Keys.OemMinus) _canvas.ZoomBy(0.8f, null);
            else if (e.KeyCode == Keys.D0) _canvas.Fit();
            base.OnKeyDown(e);
        }

        protected override void OnFormClosed(FormClosedEventArgs e)
        {
            while (_undo.Count > 0)
            {
                var bmp = _undo.Pop() as Bitmap;
                if (bmp != null) bmp.Dispose();
            }
            foreach (var layer in _blurLayers) layer.Patch.Dispose();
            _blurLayers.Clear();
            base.OnFormClosed(e);
        }
    }

    internal sealed class Canvas : Control
    {
        private readonly EditorForm _editor;
        private float _zoom = 1f;
        private PointF _offset = new PointF(0, 0);
        private Point _dragStartScreen;
        private Point _dragCurrentScreen;
        private Point _lastImagePoint;
        private bool _dragging;
        private Point _mouseScreen;
        private bool _mouseInside;

        public Canvas(EditorForm editor)
        {
            _editor = editor;
            DoubleBuffered = true;
            BackColor = Color.FromArgb(45, 45, 48);
        }

        public void Fit()
        {
            if (Width == 0 || Height == 0) return;
            float zx = (float)Width / _editor.Image.Width;
            float zy = (float)Height / _editor.Image.Height;
            _zoom = Math.Min(zx, zy);
            if (_zoom > 1f) _zoom = 1f;
            _offset = new PointF((Width - _editor.Image.Width * _zoom) / 2,
                                 (Height - _editor.Image.Height * _zoom) / 2);
            _editor.SetZoomLabel(_zoom);
            Invalidate();
        }

        public void ZoomBy(float factor, Point? centerScreen)
        {
            Point c = centerScreen ?? new Point(Width / 2, Height / 2);
            PointF before = ScreenToImage(c);
            _zoom = Math.Max(0.05f, Math.Min(12f, _zoom * factor));
            _offset = new PointF(c.X - before.X * _zoom, c.Y - before.Y * _zoom);
            _editor.SetZoomLabel(_zoom);
            Invalidate();
        }

        private PointF ScreenToImage(Point p)
        {
            return new PointF((p.X - _offset.X) / _zoom, (p.Y - _offset.Y) / _zoom);
        }
        private Point ToImagePoint(Point p)
        {
            var f = ScreenToImage(p);
            return new Point((int)Math.Round(f.X), (int)Math.Round(f.Y));
        }
        private PointF ImageToScreen(PointF p)
        {
            return new PointF(p.X * _zoom + _offset.X, p.Y * _zoom + _offset.Y);
        }

        protected override void OnMouseWheel(MouseEventArgs e)
        {
            if ((ModifierKeys & Keys.Control) != 0)
                ZoomBy(e.Delta > 0 ? 1.18f : 0.85f, e.Location);
            else
                _editor.AdjustToolSize(e.Delta > 0);
        }

        protected override void OnMouseEnter(EventArgs e) { _mouseInside = true; }
        protected override void OnMouseLeave(EventArgs e) { _mouseInside = false; Invalidate(); }

        private const int EyeSize = 28;

        private Rectangle EyeRect(EditorForm.BlurLayer layer)
        {
            var corner = ImageToScreen(new PointF(layer.Rect.Right, layer.Rect.Y));
            int x = (int)Math.Round(corner.X) - EyeSize / 2;
            int y = (int)Math.Round(corner.Y) - EyeSize / 2;
            x = Math.Max(2, Math.Min(Width - EyeSize - 2, x));
            y = Math.Max(2, Math.Min(Height - EyeSize - 2, y));
            return new Rectangle(x, y, EyeSize, EyeSize);
        }

        private EditorForm.BlurLayer EyeAt(Point screen)
        {
            for (int i = _editor.BlurLayers.Count - 1; i >= 0; i--)
                if (EyeRect(_editor.BlurLayers[i]).Contains(screen)) return _editor.BlurLayers[i];
            return null;
        }

        protected override void OnMouseDown(MouseEventArgs e)
        {
            Focus();
            if (e.Button == MouseButtons.Left)
            {
                var eye = EyeAt(e.Location);
                if (eye != null)
                {
                    eye.Hidden = !eye.Hidden;
                    Invalidate();
                    return;
                }
            }
            if (e.Button != MouseButtons.Left && e.Button != MouseButtons.Middle) return;
            _dragging = true;
            _dragStartScreen = e.Location;
            _dragCurrentScreen = e.Location;
            _lastImagePoint = ToImagePoint(e.Location);
            if (e.Button == MouseButtons.Left)
            {
                if (_editor.CurrentTool == Tool.Text)
                {
                    _dragging = false;
                    _editor.ApplyText(_lastImagePoint);
                    return;
                }
                if (_editor.CurrentTool == Tool.Step)
                {
                    _dragging = false;
                    _editor.ApplyStep(_lastImagePoint);
                    return;
                }
                if (_editor.CurrentTool == Tool.Pen || _editor.CurrentTool == Tool.Highlight)
                {
                    _editor.PushUndo();
                    DrawSegment(_lastImagePoint, _lastImagePoint);
                }
            }
        }

        protected override void OnMouseMove(MouseEventArgs e)
        {
            _mouseScreen = e.Location;
            if (!_dragging)
                Cursor = EyeAt(e.Location) != null ? Cursors.Hand
                    : (_editor.CurrentTool == Tool.Pan ? Cursors.Hand : Cursors.Cross);
            if (_dragging)
            {
                if (_editor.CurrentTool == Tool.Pan || e.Button == MouseButtons.Middle)
                {
                    _offset.X += e.X - _dragCurrentScreen.X;
                    _offset.Y += e.Y - _dragCurrentScreen.Y;
                }
                else if (_editor.CurrentTool == Tool.Pen || _editor.CurrentTool == Tool.Highlight)
                {
                    var p = ToImagePoint(e.Location);
                    DrawSegment(_lastImagePoint, p);
                    _lastImagePoint = p;
                }
                _dragCurrentScreen = e.Location;
            }
            Invalidate();
        }

        protected override void OnMouseUp(MouseEventArgs e)
        {
            if (!_dragging) return;
            _dragging = false;
            if (e.Button != MouseButtons.Left) { Invalidate(); return; }
            Point a = ToImagePoint(_dragStartScreen);
            Point b = ToImagePoint(e.Location);
            switch (_editor.CurrentTool)
            {
                case Tool.Arrow:
                    if (Distance(a, b) > 4) { _editor.PushUndo(); DrawArrow(a, b); }
                    break;
                case Tool.Rect:
                    var r = RectFromPoints(a, b);
                    if (r.Width > 3 && r.Height > 3) { _editor.PushUndo(); DrawRect(r); }
                    break;
                case Tool.Attention:
                    var ar = RectFromPoints(a, b);
                    if (ar.Width > 3 && ar.Height > 3) { _editor.PushUndo(); DrawAttention(ar); }
                    break;
                case Tool.Blur:
                    _editor.ApplyBlur(RectFromPoints(a, b));
                    break;
                case Tool.Highlight:
                    // click without drag = highlight stamp
                    if (Distance(a, b) <= 4) { /* already drawn on mouse down */ }
                    break;
            }
            Invalidate();
        }

        private static double Distance(Point a, Point b)
        {
            double dx = a.X - b.X, dy = a.Y - b.Y;
            return Math.Sqrt(dx * dx + dy * dy);
        }
        private static Rectangle RectFromPoints(Point a, Point b)
        {
            return Rectangle.FromLTRB(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y),
                                      Math.Max(a.X, b.X), Math.Max(a.Y, b.Y));
        }

        private void DrawSegment(Point a, Point b)
        {
            using (var g = Graphics.FromImage(_editor.Image))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                if (_editor.CurrentTool == Tool.Highlight)
                {
                    using (var pen = new Pen(Color.FromArgb(105, 255, 235, 0), _editor.HighlightSize)
                    { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
                        g.DrawLine(pen, a, b);
                }
                else
                {
                    using (var pen = new Pen(_editor.CurrentColor, _editor.PenSize)
                    { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round })
                        g.DrawLine(pen, a, b);
                }
            }
        }

        private void DrawArrow(Point a, Point b)
        {
            using (var g = Graphics.FromImage(_editor.Image))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                float w = _editor.ArrowSize;
                using (var pen = new Pen(_editor.CurrentColor, w)
                { StartCap = LineCap.Round, EndCap = LineCap.Round })
                using (var cap = new AdjustableArrowCap(Math.Max(3f, w * 1.1f), Math.Max(4f, w * 1.6f), true))
                {
                    pen.CustomEndCap = cap;
                    g.DrawLine(pen, a, b);
                }
            }
        }

        private void DrawAttention(Rectangle r)
        {
            using (var g = Graphics.FromImage(_editor.Image))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                float radius = Math.Min(22, Math.Min(r.Width, r.Height) / 4f);
                using (var path = RoundedRect(r, radius))
                {
                    using (var pen = new Pen(Color.FromArgb(90, _editor.CurrentColor), _editor.PenSize * 3.2f))
                        g.DrawPath(pen, path);
                    using (var pen = new Pen(_editor.CurrentColor, _editor.PenSize * 1.8f))
                        g.DrawPath(pen, path);
                }
            }
        }

        private static System.Drawing.Drawing2D.GraphicsPath RoundedRect(Rectangle r, float radius)
        {
            var path = new System.Drawing.Drawing2D.GraphicsPath();
            float d = radius * 2;
            path.AddArc(r.X, r.Y, d, d, 180, 90);
            path.AddArc(r.Right - d, r.Y, d, d, 270, 90);
            path.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
            path.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
            path.CloseFigure();
            return path;
        }

        private void DrawRect(Rectangle r)
        {
            using (var g = Graphics.FromImage(_editor.Image))
            using (var pen = new Pen(_editor.CurrentColor, Math.Max(2, _editor.PenSize)))
                g.DrawRectangle(pen, r);
        }

        protected override void OnPaint(PaintEventArgs e)
        {
            var g = e.Graphics;
            g.InterpolationMode = _zoom >= 1 ? InterpolationMode.NearestNeighbor : InterpolationMode.HighQualityBicubic;
            var img = _editor.Image;
            g.DrawImage(img, new RectangleF(_offset.X, _offset.Y, img.Width * _zoom, img.Height * _zoom));

            foreach (var layer in _editor.BlurLayers)
            {
                if (!layer.Hidden) continue;
                var tl = ImageToScreen(new PointF(layer.Rect.X, layer.Rect.Y));
                g.DrawImage(layer.Patch, new RectangleF(tl.X, tl.Y,
                    layer.Rect.Width * _zoom, layer.Rect.Height * _zoom));
            }

            if (_dragging && (_editor.CurrentTool == Tool.Arrow || _editor.CurrentTool == Tool.Rect || _editor.CurrentTool == Tool.Blur || _editor.CurrentTool == Tool.Attention))
            {
                var a = _dragStartScreen; var b = _dragCurrentScreen;
                using (var pen = new Pen(Color.DeepSkyBlue, 2) { DashStyle = DashStyle.Dash })
                {
                    if (_editor.CurrentTool == Tool.Arrow) g.DrawLine(pen, a, b);
                    else g.DrawRectangle(pen, RectFromPoints(a, b));
                }
            }

            foreach (var pr in _editor.Proposals)
            {
                var tl = ImageToScreen(new PointF(pr.Rect.X, pr.Rect.Y));
                var br = ImageToScreen(new PointF(pr.Rect.Right, pr.Rect.Bottom));
                var rr = RectangleF.FromLTRB(tl.X, tl.Y, br.X, br.Y);
                using (var pen = new Pen(pr.Enabled ? Color.Red : Color.Gray, 2) { DashStyle = DashStyle.Dash })
                    g.DrawRectangle(pen, rr.X, rr.Y, rr.Width, rr.Height);
                if (pr.Enabled)
                    using (var fill = new SolidBrush(Color.FromArgb(60, 255, 0, 0)))
                        g.FillRectangle(fill, rr);
            }

            foreach (var layer in _editor.BlurLayers)
                DrawEye(g, EyeRect(layer), layer.Hidden);

            if (_editor.LensOn && _mouseInside && !_dragging)
            {
                const int lensR = 110;
                const float lensZoom = 2.6f;
                var centerImg = ScreenToImage(_mouseScreen);
                float srcW = (lensR * 2) / (_zoom * lensZoom);
                float srcH = srcW;
                var src = new RectangleF(centerImg.X - srcW / 2, centerImg.Y - srcH / 2, srcW, srcH);
                var dest = new RectangleF(_mouseScreen.X - lensR, _mouseScreen.Y - lensR, lensR * 2, lensR * 2);
                var state = g.Save();
                using (var path = new GraphicsPath())
                {
                    path.AddEllipse(dest);
                    g.SetClip(path);
                    g.FillEllipse(Brushes.White, dest);
                    g.InterpolationMode = InterpolationMode.NearestNeighbor;
                    g.DrawImage(img, dest, src, GraphicsUnit.Pixel);
                    foreach (var layer in _editor.BlurLayers)
                    {
                        if (!layer.Hidden) continue;
                        var patchDest = new RectangleF(
                            dest.X + (layer.Rect.X - src.X) / src.Width * dest.Width,
                            dest.Y + (layer.Rect.Y - src.Y) / src.Height * dest.Height,
                            layer.Rect.Width / src.Width * dest.Width,
                            layer.Rect.Height / src.Height * dest.Height);
                        g.DrawImage(layer.Patch, patchDest);
                    }
                }
                g.Restore(state);
                using (var pen = new Pen(Color.DeepSkyBlue, 3))
                    g.DrawEllipse(pen, dest);
            }
        }

        private static void DrawEye(Graphics g, Rectangle r, bool hidden)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var bg = new SolidBrush(hidden ? Color.FromArgb(235, 30, 30, 30) : Color.FromArgb(235, 255, 255, 255)))
                g.FillEllipse(bg, r);
            using (var border = new Pen(hidden ? Color.White : Color.FromArgb(30, 30, 30), 1.6f))
                g.DrawEllipse(border, r.X + 1, r.Y + 1, r.Width - 2, r.Height - 2);
            var eye = new RectangleF(r.X + 5, r.Y + 9, r.Width - 10, r.Height - 18);
            using (var pen = new Pen(hidden ? Color.White : Color.FromArgb(30, 30, 30), 1.8f))
            {
                g.DrawArc(pen, eye, 200, 140);
                g.DrawArc(pen, eye, 20, 140);
                if (hidden)
                    g.DrawLine(pen, r.X + 6, r.Bottom - 6, r.Right - 6, r.Y + 6);
            }
            if (!hidden)
                using (var pupil = new SolidBrush(Color.FromArgb(30, 30, 30)))
                    g.FillEllipse(pupil, r.X + r.Width / 2f - 3, r.Y + r.Height / 2f - 3, 6, 6);
        }
    }

    internal static class InputDialog
    {
        public static string Show(string title, string prompt, string initial)
        {
            using (var form = new Form())
            {
                form.Text = title;
                form.Width = 440; form.Height = 170;
                form.StartPosition = FormStartPosition.CenterParent;
                form.FormBorderStyle = FormBorderStyle.FixedDialog;
                form.MaximizeBox = false; form.MinimizeBox = false;
                var label = new Label { Text = prompt, Left = 12, Top = 12, AutoSize = true };
                var box = new TextBox { Left = 12, Top = 40, Width = 400, Text = initial };
                var ok = new Button { Text = "OK", Left = 236, Top = 82, Width = 84, DialogResult = DialogResult.OK };
                var cancel = new Button { Text = "Hủy", Left = 328, Top = 82, Width = 84, DialogResult = DialogResult.Cancel };
                form.Controls.Add(label); form.Controls.Add(box);
                form.Controls.Add(ok); form.Controls.Add(cancel);
                form.AcceptButton = ok; form.CancelButton = cancel;
                box.SelectAll();
                return form.ShowDialog() == DialogResult.OK ? box.Text : null;
            }
        }
    }
    // ---------- Recording ----------
    internal sealed class GifFrame
    {
        public double TimeSeconds;
        public byte[] Jpeg;
    }

    internal sealed class Recorder
    {
        public Rectangle Region;
        public int Fps = 15;
        public volatile bool ZoomFollow;
        public volatile bool HighlightCursor = true;
        public double ZoomFactor = 2.0;
        public string Mp4Path;
        public List<GifFrame> Frames = new List<GifFrame>();
        public double DurationSeconds;
        public string Error;

        private volatile bool _stop;
        private Thread _thread;
        private PointF _zoomCenter;
        private bool _zoomInit;
        private DateTime _clickTime = DateTime.MinValue;
        private Point _clickPos;
        private bool _wasDown;

        public bool IsRecording { get { return _thread != null && _thread.IsAlive; } }
        public event Action<Recorder> Finished;

        public void Start()
        {
            Mp4Path = Program.TimestampName(".mp4");
            _stop = false;
            _thread = new Thread(Run) { IsBackground = true, Name = "Recorder" };
            _thread.Start();
        }
        public void Stop() { _stop = true; }
        public void Join(int milliseconds) { if (_thread != null) _thread.Join(milliseconds); }

        private void Run()
        {
            var sw = Stopwatch.StartNew();
            Mp4Writer writer = null;
            try
            {
                int outW = Region.Width, outH = Region.Height;
                // Cap both dimensions (portrait/stacked monitors can exceed
                // the H.264 encoder limit on height alone) and keep a
                // minimum size the encoder accepts for tiny regions.
                double scale = Math.Min(1.0, Math.Min(1920.0 / outW, 1080.0 / outH));
                outW = (int)(outW * scale); outH = (int)(outH * scale);
                outW -= outW % 2; outH -= outH % 2;
                if (outW < 64) outW = 64;
                if (outH < 64) outH = 64;
                writer = new Mp4Writer(Mp4Path, outW, outH, Fps);
                long frameDuration = 10000000L / Fps;
                long frameIndex = 0;
                long lastTimestamp = -1;
                double gifInterval = 1.0 / Fps;
                double nextGif = 0;
                while (!_stop)
                {
                    long targetMs = frameIndex * 1000 / Fps;
                    long elapsed = sw.ElapsedMilliseconds;
                    if (elapsed < targetMs) Thread.Sleep((int)Math.Min(targetMs - elapsed, 50));
                    double t = sw.Elapsed.TotalSeconds;

                    using (var shot = CaptureHelper.Capture(Region))
                    using (var frame = ComposeFrame(shot, outW, outH))
                    {
                        byte[] bgra = CaptureHelper.BitmapToBgra(frame);
                        byte[] nv12 = Mp4Writer.BgraToNv12(bgra, outW, outH);
                        // Real elapsed timestamp: if capture runs slower
                        // than Fps, index-based stamps would speed the
                        // video up instead of matching real time.
                        long timestamp = Math.Max(lastTimestamp + 1, (long)(t * 10000000));
                        lastTimestamp = timestamp;
                        writer.WriteFrame(nv12, timestamp, frameDuration);
                        if (t >= nextGif)
                        {
                            nextGif = t + gifInterval;
                            int gw = Math.Min(854, outW);
                            int gh = Math.Max(2, outH * gw / outW);
                            using (var small = CaptureHelper.Resize(frame, gw, gh))
                            {
                                Frames.Add(new GifFrame { TimeSeconds = t, Jpeg = CaptureHelper.ToJpeg(small, 72) });
                            }
                            // Keep at most last 75 seconds for GIF export.
                            while (Frames.Count > 0 && t - Frames[0].TimeSeconds > 75)
                                Frames.RemoveAt(0);
                        }
                    }
                    frameIndex++;
                }
                DurationSeconds = sw.Elapsed.TotalSeconds;
                writer.Finish();
            }
            catch (Exception ex)
            {
                Error = ex.Message;
                DurationSeconds = sw.Elapsed.TotalSeconds;
            }
            finally
            {
                if (writer != null) writer.Dispose();
                var handler = Finished;
                if (handler != null) handler(this);
            }
        }

        private Bitmap ComposeFrame(Bitmap shot, int outW, int outH)
        {
            var frame = new Bitmap(outW, outH, PixelFormat.Format32bppArgb);
            Point cursor = Cursor.Position;
            var cursorInRegion = new Point(cursor.X - Region.X, cursor.Y - Region.Y);
            using (var g = Graphics.FromImage(frame))
            {
                g.InterpolationMode = InterpolationMode.HighQualityBicubic;
                RectangleF src;
                PointF cursorInFrame;
                if (ZoomFollow)
                {
                    float cropW = Region.Width / (float)ZoomFactor;
                    float cropH = Region.Height / (float)ZoomFactor;
                    var target = new PointF(
                        Clamp(cursorInRegion.X, cropW / 2, Region.Width - cropW / 2),
                        Clamp(cursorInRegion.Y, cropH / 2, Region.Height - cropH / 2));
                    if (!_zoomInit) { _zoomCenter = target; _zoomInit = true; }
                    _zoomCenter = new PointF(
                        _zoomCenter.X + (target.X - _zoomCenter.X) * 0.18f,
                        _zoomCenter.Y + (target.Y - _zoomCenter.Y) * 0.18f);
                    src = new RectangleF(_zoomCenter.X - cropW / 2, _zoomCenter.Y - cropH / 2, cropW, cropH);
                    cursorInFrame = new PointF(
                        (cursorInRegion.X - src.X) / cropW * outW,
                        (cursorInRegion.Y - src.Y) / cropH * outH);
                }
                else
                {
                    _zoomInit = false;
                    src = new RectangleF(0, 0, Region.Width, Region.Height);
                    cursorInFrame = new PointF(
                        (float)cursorInRegion.X / Region.Width * outW,
                        (float)cursorInRegion.Y / Region.Height * outH);
                }
                g.DrawImage(shot, new RectangleF(0, 0, outW, outH), src, GraphicsUnit.Pixel);

                bool down = (Native.GetAsyncKeyState(0x01) & 0x8000) != 0;
                if (down && !_wasDown) { _clickTime = DateTime.Now; _clickPos = cursor; }
                _wasDown = down;

                if (HighlightCursor && cursorInFrame.X >= 0 && cursorInFrame.Y >= 0 &&
                    cursorInFrame.X <= outW && cursorInFrame.Y <= outH)
                {
                    float r = Math.Max(16, outW / 55f);
                    using (var fill = new SolidBrush(Color.FromArgb(70, 255, 220, 0)))
                        g.FillEllipse(fill, cursorInFrame.X - r, cursorInFrame.Y - r, r * 2, r * 2);
                    using (var pen = new Pen(Color.FromArgb(220, 255, 170, 0), 3))
                        g.DrawEllipse(pen, cursorInFrame.X - r, cursorInFrame.Y - r, r * 2, r * 2);
                    double sinceClick = (DateTime.Now - _clickTime).TotalSeconds;
                    if (sinceClick < 0.45)
                    {
                        float rr = r + (float)(sinceClick / 0.45) * r * 1.6f;
                        int alpha = (int)(220 * (1 - sinceClick / 0.45));
                        using (var pen = new Pen(Color.FromArgb(alpha, 255, 60, 60), 4))
                            g.DrawEllipse(pen, cursorInFrame.X - rr, cursorInFrame.Y - rr, rr * 2, rr * 2);
                    }
                }
                DrawCursor(g, cursorInFrame);
            }
            return frame;
        }

        private static float Clamp(float v, float min, float max)
        {
            if (max < min) return (min + max) / 2;
            return v < min ? min : v > max ? max : v;
        }

        private static void DrawCursor(Graphics g, PointF p)
        {
            var pts = new[]
            {
                p, new PointF(p.X, p.Y + 22), new PointF(p.X + 6, p.Y + 17),
                new PointF(p.X + 10, p.Y + 26), new PointF(p.X + 14, p.Y + 24),
                new PointF(p.X + 10, p.Y + 15), new PointF(p.X + 17, p.Y + 15)
            };
            using (var brush = new SolidBrush(Color.White))
                g.FillPolygon(brush, pts);
            using (var pen = new Pen(Color.Black, 1.5f))
                g.DrawPolygon(pen, pts);
        }
    }

    internal sealed class RecordBar : Form
    {
        private readonly Label _time = new Label();
        private readonly Recorder _recorder;
        private readonly System.Windows.Forms.Timer _timer = new System.Windows.Forms.Timer();
        private readonly DateTime _started = DateTime.Now;
        public event Action StopRequested;

        public RecordBar(Recorder recorder)
        {
            _recorder = recorder;
            FormBorderStyle = FormBorderStyle.None;
            TopMost = true;
            ShowInTaskbar = false;
            BackColor = Color.FromArgb(35, 35, 38);
            Width = 520; Height = 46;
            var screen = Screen.PrimaryScreen.WorkingArea;
            Location = new Point(screen.Right - Width - 16, screen.Top + 16);
            _time.ForeColor = Color.White;
            _time.Font = new Font("Segoe UI", 12, FontStyle.Bold);
            _time.AutoSize = true;
            _time.Location = new Point(10, 11);
            Controls.Add(_time);
            var zoomBtn = BarButton(_recorder.ZoomFollow ? "🔍 Zoom: BẬT" : "🔍 Zoom: TẮT", 130);
            zoomBtn.Click += (s, e) =>
            {
                _recorder.ZoomFollow = !_recorder.ZoomFollow;
                zoomBtn.Text = _recorder.ZoomFollow ? "🔍 Zoom: BẬT" : "🔍 Zoom: TẮT";
            };
            var hlBtn = BarButton(_recorder.HighlightCursor ? "🖍️ Highlight: BẬT" : "🖍️ Highlight: TẮT", 250);
            hlBtn.Click += (s, e) =>
            {
                _recorder.HighlightCursor = !_recorder.HighlightCursor;
                hlBtn.Text = _recorder.HighlightCursor ? "🖍️ Highlight: BẬT" : "🖍️ Highlight: TẮT";
            };
            var stopBtn = BarButton("⏹ DỪNG", 410);
            stopBtn.BackColor = Color.FromArgb(200, 40, 40);
            stopBtn.ForeColor = Color.White;
            stopBtn.Font = new Font("Segoe UI", 11, FontStyle.Bold);
            stopBtn.Click += (s, e) => { var h = StopRequested; if (h != null) h(); };
            _timer.Interval = 250;
            _timer.Tick += (s, e) =>
            {
                var t = DateTime.Now - _started;
                _time.Text = "🔴 " + t.ToString(@"mm\:ss");
            };
            _timer.Start();
            Shown += (s, e) =>
            {
                try { Native.SetWindowDisplayAffinity(Handle, 0x11); } catch { } // exclude from capture
            };
        }
        private Button BarButton(string text, int left)
        {
            var b = new Button { Text = text, Left = left, Top = 7, Width = 115, Height = 32, FlatStyle = FlatStyle.Flat, ForeColor = Color.White, BackColor = Color.FromArgb(60, 60, 64) };
            Controls.Add(b);
            return b;
        }
        protected override void OnFormClosed(FormClosedEventArgs e) { _timer.Stop(); base.OnFormClosed(e); }
    }
    // ---------- Result after recording: copy / save MP4, export GIF ----------
    internal sealed class ResultForm : Form
    {
        private readonly Recorder _rec;
        private string _gifPath;
        private readonly Button _copyGifBtn;
        private readonly NumericUpDown _gifStart, _gifEnd;
        private readonly ComboBox _gifFps, _gifWidth;
        private readonly Label _gifInfo;
        private readonly ProgressBar _progress;
        private Button _exportGifBtn;
        private bool _exportingGif;

        public ResultForm(Recorder rec)
        {
            _rec = rec;
            Text = "Quay xong — VDH Snap"; Icon = Program.AppIcon;
            Width = 560; Height = 560;
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedDialog;
            MaximizeBox = false;

            var layout = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, Padding = new Padding(14), WrapContents = false };
            Controls.Add(layout);
            long size = File.Exists(rec.Mp4Path) ? new FileInfo(rec.Mp4Path).Length : 0;
            layout.Controls.Add(new Label
            {
                Text = "🎬 Video MP4: " + Path.GetFileName(rec.Mp4Path) + "\nThời lượng: " +
                       rec.DurationSeconds.ToString("0.0") + " giây • Dung lượng: " + (size / 1024.0 / 1024).ToString("0.00") + " MB\n" + rec.Mp4Path,
                AutoSize = true, Font = new Font("Segoe UI", 10)
            });

            var copyMp4 = BigButton("📋  COPY FILE MP4 (dán để gửi)", Color.FromArgb(0, 120, 215), Color.White);
            copyMp4.Click += (s, e) => CopyFile(rec.Mp4Path, "MP4");
            layout.Controls.Add(copyMp4);
            var saveMp4 = BigButton("💾  Lưu MP4 ra chỗ khác…", SystemColors.Control, Color.Black);
            saveMp4.Click += (s, e) => SaveCopy(rec.Mp4Path, "Video MP4|*.mp4");
            layout.Controls.Add(saveMp4);
            var openFolder = BigButton("📂  Mở thư mục chứa file", SystemColors.Control, Color.Black);
            openFolder.Click += (s, e) =>
            {
                try { Process.Start("explorer.exe", "/select,\"" + rec.Mp4Path + "\""); }
                catch (Exception ex) { MessageBox.Show("Mở thư mục lỗi: " + ex.Message, "Lỗi"); }
            };
            layout.Controls.Add(openFolder);

            // Frames keep only the last 75 seconds, so the selectable range
            // must follow the retained frames, not start at 0: on a 120s
            // recording the retained segment is roughly second 45..120.
            double firstSec = rec.Frames.Count > 0 ? Math.Floor(rec.Frames[0].TimeSeconds) : 0;
            double lastSec = Math.Max(firstSec + 1, Math.Ceiling(rec.DurationSeconds));
            layout.Controls.Add(new Label { Text = "🎞 Xuất GIF (tối đa 30 giây, đoạn giữ lại: giây " + (int)firstSec + "–" + (int)lastSec + "):", AutoSize = true, Font = new Font("Segoe UI", 11, FontStyle.Bold), Margin = new Padding(0, 14, 0, 4) });
            _gifStart = new NumericUpDown { Minimum = (decimal)firstSec, Maximum = (decimal)lastSec, Value = (decimal)Math.Max(firstSec, Math.Min(lastSec - 1, lastSec - 30)), DecimalPlaces = 0, Width = 70 };
            _gifEnd = new NumericUpDown { Minimum = (decimal)firstSec, Maximum = (decimal)lastSec, Value = (decimal)lastSec, DecimalPlaces = 0, Width = 70 };
            _gifFps = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 90 };
            _gifFps.Items.AddRange(new object[] { "5 FPS", "10 FPS", "15 FPS" });
            _gifFps.SelectedIndex = 1;
            _gifWidth = new ComboBox { DropDownStyle = ComboBoxStyle.DropDownList, Width = 110 };
            _gifWidth.Items.AddRange(new object[] { "Rộng 480", "Rộng 640", "Rộng 854" });
            _gifWidth.SelectedIndex = 1;
            var gifRow = new FlowLayoutPanel { AutoSize = true };
            gifRow.Controls.Add(new Label { Text = "Từ giây", AutoSize = true, Margin = new Padding(0, 6, 2, 0) });
            gifRow.Controls.Add(_gifStart);
            gifRow.Controls.Add(new Label { Text = "đến giây", AutoSize = true, Margin = new Padding(6, 6, 2, 0) });
            gifRow.Controls.Add(_gifEnd);
            gifRow.Controls.Add(_gifFps);
            gifRow.Controls.Add(_gifWidth);
            layout.Controls.Add(gifRow);
            _gifInfo = new Label { AutoSize = true, ForeColor = Color.DimGray };
            layout.Controls.Add(_gifInfo);
            _gifStart.ValueChanged += (s, e) => UpdateGifInfo();
            _gifEnd.ValueChanged += (s, e) => UpdateGifInfo();
            _gifFps.SelectedIndexChanged += (s, e) => UpdateGifInfo();
            _gifWidth.SelectedIndexChanged += (s, e) => UpdateGifInfo();
            UpdateGifInfo();

            _exportGifBtn = BigButton("🎞  XUẤT GIF", Color.FromArgb(255, 140, 0), Color.White);
            _exportGifBtn.Click += async (s, e) => await ExportGif();
            layout.Controls.Add(_exportGifBtn);
            _progress = new ProgressBar { Width = 500, Height = 18, Visible = false };
            layout.Controls.Add(_progress);
            _copyGifBtn = BigButton("📋  COPY FILE GIF (dán để gửi)", Color.FromArgb(0, 150, 90), Color.White);
            _copyGifBtn.Enabled = false;
            _copyGifBtn.Click += (s, e) => { if (_gifPath != null) CopyFile(_gifPath, "GIF"); };
            layout.Controls.Add(_copyGifBtn);
        }

        private static Button BigButton(string text, Color back, Color fore)
        {
            return new Button
            {
                Text = text, Width = 500, Height = 46, Margin = new Padding(0, 4, 0, 4),
                Font = new Font("Segoe UI", 12, FontStyle.Bold), BackColor = back, ForeColor = fore
            };
        }

        private int GifFps { get { return new[] { 5, 10, 15 }[_gifFps.SelectedIndex]; } }
        private int GifWidth { get { return new[] { 480, 640, 854 }[_gifWidth.SelectedIndex]; } }

        private void UpdateGifInfo()
        {
            double seconds = Math.Max(0, (double)(_gifEnd.Value - _gifStart.Value));
            int frames = (int)(seconds * GifFps);
            double estMb = frames * GifWidth * (GifWidth * 9.0 / 16) * 0.22 / 1024 / 1024;
            _gifInfo.Text = "Đoạn GIF: " + seconds.ToString("0") + " giây • " + frames + " khung • ước lượng ~" +
                            estMb.ToString("0.0") + " MB" +
                            (seconds > 30 ? "  ⚠ Quá 30 giây, hãy rút ngắn đoạn." : "") +
                            (estMb > 15 ? "  ⚠ File lớn, nên giảm FPS/chiều rộng." : "");
        }

        private async System.Threading.Tasks.Task ExportGif()
        {
            if (_exportingGif) return;
            double start = (double)_gifStart.Value, end = (double)_gifEnd.Value;
            if (end - start <= 0) { MessageBox.Show("Giây kết thúc phải lớn hơn giây bắt đầu."); return; }
            if (end - start > 30) { MessageBox.Show("GIF tối đa 30 giây. Hãy rút ngắn đoạn hoặc giảm FPS."); return; }
            int fps = GifFps, width = GifWidth;
            var frames = _rec.Frames.FindAll(f => f.TimeSeconds >= start && f.TimeSeconds <= end);
            if (frames.Count == 0) { MessageBox.Show("Không có khung hình trong đoạn đã chọn."); return; }
            // Sample down to target FPS.
            var sampled = new List<GifFrame>();
            double step = 1.0 / fps, next = start;
            foreach (var f in frames)
                if (f.TimeSeconds >= next) { sampled.Add(f); next = f.TimeSeconds + step - 0.001; }
            _gifPath = Path.ChangeExtension(_rec.Mp4Path, ".gif");
            _exportingGif = true;
            _exportGifBtn.Enabled = false;
            _progress.Visible = true;
            _progress.Maximum = sampled.Count;
            _progress.Value = 0;
            string path = _gifPath;
            try
            {
                await System.Threading.Tasks.Task.Run(() =>
                {
                    int height = 0;
                    GifEncoder encoder = null;
                    FileStream fs = null;
                    try
                    {
                        for (int i = 0; i < sampled.Count; i++)
                        {
                            using (var ms = new MemoryStream(sampled[i].Jpeg))
                            using (var bmp = new Bitmap(ms))
                            {
                                if (encoder == null)
                                {
                                    height = Math.Max(2, bmp.Height * width / bmp.Width);
                                    // Tall/narrow region: cap height so the
                                    // resized bitmap cannot explode in size.
                                    if (height > 854)
                                    {
                                        width = Math.Max(2, width * 854 / height);
                                        height = 854;
                                    }
                                    fs = new FileStream(path, FileMode.Create, FileAccess.Write);
                                    encoder = new GifEncoder(fs, width, height);
                                }
                                using (var resized = CaptureHelper.Resize(bmp, width, height))
                                {
                                    byte[] bgra = CaptureHelper.BitmapToBgra(resized);
                                    var rgb = new byte[width * height * 3];
                                    for (int px = 0; px < width * height; px++)
                                    {
                                        rgb[px * 3] = bgra[px * 4 + 2];
                                        rgb[px * 3 + 1] = bgra[px * 4 + 1];
                                        rgb[px * 3 + 2] = bgra[px * 4];
                                    }
                                    encoder.WriteFrame(rgb, Math.Max(2, 100 / fps));
                                }
                            }
                            int done = i + 1;
                            try
                            {
                                if (!IsDisposed)
                                    BeginInvoke((Action)(() => { if (!IsDisposed) _progress.Value = Math.Min(done, _progress.Maximum); }));
                            }
                            catch { /* form closed during export */ }
                        }
                        if (encoder != null) encoder.Finish();
                    }
                    finally { if (fs != null) fs.Dispose(); }
                });
                long size = new FileInfo(path).Length;
                _copyGifBtn.Enabled = true;
                MessageBox.Show("Đã xuất GIF: " + path + "\nDung lượng: " + (size / 1024.0 / 1024).ToString("0.00") + " MB",
                    "Xuất GIF", MessageBoxButtons.OK, MessageBoxIcon.Information);
            }
            catch (Exception ex)
            {
                MessageBox.Show("Xuất GIF lỗi: " + ex.Message, "Lỗi");
            }
            finally
            {
                _exportingGif = false;
                if (!IsDisposed) { _progress.Visible = false; _exportGifBtn.Enabled = true; }
            }
        }

        private static void CopyFile(string path, string kind)
        {
            try
            {
                var list = new StringCollection { path };
                Clipboard.SetFileDropList(list);
                MessageBox.Show("Đã copy file " + kind + ". Dán (Ctrl+V) vào Zalo/Email/thư mục để gửi.", "Copy file");
            }
            catch (Exception ex) { MessageBox.Show("Copy lỗi: " + ex.Message, "Lỗi"); }
        }

        private static void SaveCopy(string source, string filter)
        {
            try
            {
                using (var dlg = new SaveFileDialog { Filter = filter, FileName = Path.GetFileName(source) })
                {
                    if (dlg.ShowDialog() == DialogResult.OK)
                    {
                        File.Copy(source, dlg.FileName, true);
                        MessageBox.Show("Đã lưu: " + dlg.FileName);
                    }
                }
            }
            catch (Exception ex) { MessageBox.Show("Lưu file lỗi: " + ex.Message, "Lỗi"); }
        }
    }
    // ---------- Main window ----------
    internal sealed class MainForm : Form
    {
        private Recorder _recorder;
        private RecordBar _bar;
        private readonly CheckBox _zoomCheck, _highlightCheck;
        private readonly Label _status;
        private NotifyIcon _tray;
        private bool _busyCapture;
        private bool _exiting;
        private int _recordingHotKey;
        private readonly Dictionary<int, Button> _hotKeyButtons = new Dictionary<int, Button>();
        private static string HotKeyFile
        {
            get
            {
                var dir = System.IO.Path.Combine(
                    Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VDHSnap");
                System.IO.Directory.CreateDirectory(dir);
                return System.IO.Path.Combine(dir, "hotkeys.txt");
            }
        }
        private Dictionary<int, Keys> LoadHotKeys()
        {
            var map = new Dictionary<int, Keys>
            {
                { 1, Keys.Control | Keys.Shift | Keys.D1 },
                { 2, Keys.Control | Keys.Shift | Keys.D2 },
                { 3, Keys.Control | Keys.Shift | Keys.D3 },
                { 4, Keys.Control | Keys.Shift | Keys.D4 },
                { 5, Keys.PrintScreen }
            };
            try
            {
                foreach (var line in System.IO.File.ReadAllLines(HotKeyFile))
                {
                    var parts = line.Split('=');
                    int id; int val;
                    if (parts.Length == 2 && int.TryParse(parts[0], out id) && int.TryParse(parts[1], out val))
                        map[id] = (Keys)val;
                }
            }
            catch { }
            return map;
        }
        private void SaveHotKey(int id, Keys combo)
        {
            var map = LoadHotKeys(); map[id] = combo;
            var lines = new List<string>();
            foreach (var kv in map) lines.Add(kv.Key + "=" + (int)kv.Value);
            try { System.IO.File.WriteAllLines(HotKeyFile, lines.ToArray()); } catch { }
        }
        private string HotKeyName(int id)
        {
            return LoadHotKeys()[id].ToString().Replace(", ", "+");
        }
        private void RegisterAllHotKeys()
        {
            var map = LoadHotKeys();
            foreach (var kv in map)
            {
                try { Native.UnregisterHotKey(Handle, kv.Key); } catch { }
                uint mods = 0;
                if ((kv.Value & Keys.Control) != 0) mods |= Native.MOD_CONTROL;
                if ((kv.Value & Keys.Shift) != 0) mods |= Native.MOD_SHIFT;
                if ((kv.Value & Keys.Alt) != 0) mods |= 0x0001;
                var key = kv.Value & Keys.KeyCode;
                try { Native.RegisterHotKey(Handle, kv.Key, mods, (uint)key); } catch { }
            }
        }
        protected override void OnKeyDown(KeyEventArgs e)
        {
            if (_recordingHotKey > 0 && e.KeyCode != Keys.ControlKey &&
                e.KeyCode != Keys.ShiftKey && e.KeyCode != Keys.Menu)
            {
                var combo = e.KeyData;
                SaveHotKey(_recordingHotKey, combo);
                _hotKeyButtons[_recordingHotKey].Text = HotKeyName(_recordingHotKey);
                _recordingHotKey = 0;
                RegisterAllHotKeys();
                e.Handled = true;
                return;
            }
            base.OnKeyDown(e);
        }

        public MainForm()
        {
            Text = "VDH Snap 0.8-test"; Icon = Program.AppIcon;
            Width = 460; Height = 820; KeyPreview = true;
            StartPosition = FormStartPosition.CenterScreen;
            FormBorderStyle = FormBorderStyle.FixedSingle;
            MaximizeBox = false;

            var layout = new FlowLayoutPanel { Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown, Padding = new Padding(16), WrapContents = false };
            Controls.Add(layout);
            layout.Controls.Add(new Label { Text = "VDH Snap", Font = new Font("Segoe UI", 16, FontStyle.Bold), AutoSize = true });
            layout.Controls.Add(new Label { Text = "Nhẹ • Tiếng Việt • Không gửi dữ liệu lên mạng", AutoSize = true, ForeColor = Color.DimGray, Margin = new Padding(0, 0, 0, 10) });

            layout.Controls.Add(BigBtn("📷  Chụp toàn màn hình   (Ctrl+Shift+1)", (s, e) => CaptureFull()));
            layout.Controls.Add(BigBtn("✂️  Chụp vùng chọn   (Ctrl+Shift+2)", (s, e) => CaptureRegion()));
            layout.Controls.Add(BigBtn("🎬  Quay toàn màn hình MP4   (Ctrl+Shift+3)", (s, e) => StartRecord(CaptureHelper.VirtualScreen)));
            layout.Controls.Add(BigBtn("🎬  Quay vùng chọn MP4", (s, e) => RecordRegion()));

            _zoomCheck = new CheckBox { Text = "🔍 Zoom theo chuột khi quay (2x)", AutoSize = true, Margin = new Padding(2, 10, 0, 2) };
            layout.Controls.Add(_zoomCheck);
            _highlightCheck = new CheckBox { Text = "🖍️ Highlight con trỏ chuột khi quay", AutoSize = true, Checked = true, Margin = new Padding(2, 2, 0, 2) };
            layout.Controls.Add(_highlightCheck);
            layout.Controls.Add(new Label
            {
                Text = "Phím tắt: Ctrl+Shift+1 chụp toàn màn • Ctrl+Shift+2 chụp vùng\nCtrl+Shift+3 quay/dừng quay • Ctrl+Shift+4 bật/tắt Zoom khi quay\n\nChụp xong: bút, mũi tên, khung, Highlight, Blur che,\nghi chú chữ, kính lúp theo chuột, Copy ảnh / Lưu PNG,\n🔎 tự mờ họ tên/ngày sinh/địa chỉ/SĐT/CCCD/email/mã BN/thẻ BHYT bằng OCR trên máy.\n\nQuay xong: Copy file MP4, xuất GIF (tối đa 30 giây),\nCopy file GIF để dán gửi.",
                AutoSize = true, Margin = new Padding(2, 12, 0, 0), ForeColor = Color.FromArgb(60, 60, 60)
            });
            layout.Controls.Add(new Label { Text = "Phím tắt — bấm nút rồi bấm tổ hợp phím mới", Font = new Font("Segoe UI", 11, FontStyle.Bold), AutoSize = true, Margin = new Padding(2, 14, 0, 4) });
            foreach (var pair in new[] {
                new KeyValuePair<int,string>(1, "Chụp toàn màn"),
                new KeyValuePair<int,string>(2, "Chụp vùng"),
                new KeyValuePair<int,string>(3, "Quay / dừng quay"),
                new KeyValuePair<int,string>(5, "Chụp/Quay (PrintScreen)") })
            {
                int id = pair.Key;
                var row = new FlowLayoutPanel { AutoSize = true, WrapContents = false };
                row.Controls.Add(new Label { Text = pair.Value, Width = 190, AutoSize = false, Margin = new Padding(2, 8, 0, 0) });
                var hb = new Button { Text = HotKeyName(id), Width = 180, Height = 32 };
                hb.Click += (s2, e2) => { _recordingHotKey = id; hb.Text = "Bấm tổ hợp phím…"; Focus(); };
                _hotKeyButtons[id] = hb;
                row.Controls.Add(hb);
                layout.Controls.Add(row);
            }
            _status = new Label { Text = "", AutoSize = true, ForeColor = Color.DarkGreen, Margin = new Padding(2, 10, 0, 0) };
            layout.Controls.Add(_status);

            _tray = new NotifyIcon { Text = "VDH Snap", Icon = Program.AppIcon, Visible = true };
            var menu = new ContextMenuStrip();
            menu.Items.Add("Mở app", null, (s, e) => { Show(); WindowState = FormWindowState.Normal; Activate(); });
            menu.Items.Add("Chụp vùng chọn", null, (s, e) => CaptureRegion());
            menu.Items.Add("Quay/Dừng quay", null, (s, e) => ToggleRecord());
            menu.Items.Add("Thoát", null, (s, e) => { _tray.Visible = false; Application.Exit(); });
            _tray.ContextMenuStrip = menu;
            _tray.DoubleClick += (s, e) => { Show(); Activate(); };
            _tray.MouseClick += (s, e) =>
            {
                if (e.Button == MouseButtons.Left) TogglePopup();
            };

            var failedKeys = new List<string>();
            RegisterAllHotKeys();
            if (failedKeys.Count > 0)
            {
                _status.ForeColor = Color.DarkRed;
                _status.Text = "⚠ Phím tắt " + string.Join(", ", failedKeys.ToArray()) +
                               " có thể đã bị app khác dùng, hãy bấm nút trong app.";
            }
        }

        private Button BigBtn(string text, EventHandler click)
        {
            var b = new Button { Text = text, Width = 400, Height = 48, Margin = new Padding(0, 4, 0, 4), Font = new Font("Segoe UI", 12, FontStyle.Bold), TextAlign = ContentAlignment.MiddleLeft, Padding = new Padding(10, 0, 0, 0) };
            b.Click += click;
            return b;
        }

        private bool RegisterHotKeySafe(int id, Keys key)
        {
            try { return Native.RegisterHotKey(Handle, id, Native.MOD_CONTROL | Native.MOD_SHIFT, (uint)key); }
            catch { return false; }
        }

        protected override void WndProc(ref Message m)
        {
            if (m.Msg == Native.WM_HOTKEY)
            {
                int id = m.WParam.ToInt32();
                if (id == 1) CaptureFull();
                else if (id == 2) CaptureRegion();
                else if (id == 3) ToggleRecord();
                else if (id == 5) CaptureOrRecord();
                else if (id == 4 && _recorder != null && _recorder.IsRecording)
                {
                    _recorder.ZoomFollow = !_recorder.ZoomFollow;
                    _status.Text = "Zoom theo chuột: " + (_recorder.ZoomFollow ? "BẬT" : "TẮT");
                }
            }
            base.WndProc(ref m);
        }

        private Form _popup;
        private IntPtr _lastForeground;
        private string ThemeSetting
        {
            get
            {
                try
                {
                    var f = System.IO.Path.Combine(
                        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
                        "VDHSnap", "theme.txt");
                    return System.IO.File.Exists(f) ? System.IO.File.ReadAllText(f).Trim() : "auto";
                }
                catch { return "auto"; }
            }
            set
            {
                try
                {
                    var dir = System.IO.Path.Combine(
                        Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "VDHSnap");
                    System.IO.Directory.CreateDirectory(dir);
                    System.IO.File.WriteAllText(System.IO.Path.Combine(dir, "theme.txt"), value);
                }
                catch { }
            }
        }
        private bool DarkTheme
        {
            get
            {
                if (ThemeSetting == "dark") return true;
                if (ThemeSetting == "light") return false;
                try
                {
                    using (var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(
                        @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize"))
                        return key != null && (int)key.GetValue("AppsUseLightTheme", 1) == 0;
                }
                catch { return false; }
            }
        }
        private void TogglePopup()
        {
            if (_popup != null && _popup.Visible) { _popup.Hide(); return; }
            _lastForeground = Native.GetForegroundWindow();
            if (_popup == null) BuildPopup();
            ApplyPopupTheme();
            var area = Screen.PrimaryScreen.WorkingArea;
            _popup.Location = new Point(area.Right - _popup.Width - 12, area.Bottom - _popup.Height - 12);
            _popup.Show();
            _popup.Activate();
        }
        private void BuildPopup()
        {
            _popup = new Form
            {
                Width = 300, Height = 620, FormBorderStyle = FormBorderStyle.None,
                ShowInTaskbar = false, TopMost = true, Opacity = 0.97, KeyPreview = true
            };
            _popup.Deactivate += (s, e) => _popup.Hide();
            _popup.KeyDown += (s, e) => { if (e.KeyCode == Keys.Escape) _popup.Hide(); };
            var layout = new FlowLayoutPanel
            {
                Dock = DockStyle.Fill, FlowDirection = FlowDirection.TopDown,
                Padding = new Padding(14), WrapContents = false, AutoScroll = true
            };
            _popup.Controls.Add(layout);
            layout.Controls.Add(new Label { Text = "VDH Snap", Font = new Font("Segoe UI", 16, FontStyle.Bold), AutoSize = true });
            layout.Controls.Add(new Label { Text = "Chụp · Quay · Blur · OCR", AutoSize = true, Margin = new Padding(0, 0, 0, 10) });
            // 3 icon nhỏ góc trên phải: Tự động / Sáng / Tối
            var themeRow = new FlowLayoutPanel
            {
                AutoSize = true, WrapContents = false,
                FlowDirection = FlowDirection.LeftToRight,
                Margin = new Padding(120, 0, 0, 0)
            };
            var tip = new ToolTip();
            foreach (var t in new[] { "auto", "light", "dark" })
            {
                string theme = t;
                var tb = new Button
                {
                    Text = theme == "auto" ? "◐" : theme == "light" ? "☀" : "🌙",
                    Width = 34, Height = 30, FlatStyle = FlatStyle.Flat,
                    Font = new Font("Segoe UI", 12), Margin = new Padding(1)
                };
                tb.FlatAppearance.BorderSize = 0;
                tip.SetToolTip(tb, theme == "auto" ? "Tự động" : theme == "light" ? "Sáng" : "Tối");
                tb.Click += (s, e) => { ThemeSetting = theme; ApplyPopupTheme(); };
                themeRow.Controls.Add(tb);
            }
            layout.Controls.Add(themeRow);
            Action<string, Action> add = (text, act) =>
            {
                var b = new Button
                {
                    Text = text, Width = 256, Height = 40, FlatStyle = FlatStyle.Flat,
                    TextAlign = ContentAlignment.MiddleLeft, Font = new Font("Segoe UI", 11),
                    Margin = new Padding(0, 2, 0, 2)
                };
                b.FlatAppearance.BorderSize = 0;
                b.Click += (s, e) => { _popup.Hide(); act(); };
                layout.Controls.Add(b);
            };
            add("✂️  Chụp vùng chọn", CaptureRegion);
            add("📷  Chụp toàn màn hình", CaptureFull);
            add("🪟  Chụp cửa sổ", CaptureWindow);
            add("⏱️  Chụp hẹn giờ 3 giây", CaptureTimer);
            add("🎬  Quay vùng chọn", RecordRegion);
            add("🖍️  Chỉnh ảnh có sẵn", OpenImageEditor);
            add("🔎  OCR tự mờ thông tin", OpenImageEditor);
            add("🗂️  Thư viện ảnh/video", OpenLibrary);
            add("💧  Dấu chìm / Phím tắt / Thiết lập", () => { Show(); Activate(); });

        }
        private void ApplyPopupTheme()
        {
            if (_popup == null) return;
            bool dark = DarkTheme;
            _popup.BackColor = dark ? Color.FromArgb(32, 32, 36) : Color.FromArgb(245, 246, 248);
            foreach (Control c in _popup.Controls)
                ApplyThemeRecursive(c, dark);
        }
        private void ApplyThemeRecursive(Control c, bool dark)
        {
            c.ForeColor = dark ? Color.White : Color.FromArgb(30, 30, 30);
            if (c is Button) c.BackColor = dark ? Color.FromArgb(45, 45, 52) : Color.White;
            foreach (Control child in c.Controls) ApplyThemeRecursive(child, dark);
        }
        private void CaptureWindow()
        {
            Native.RECT r;
            if (_lastForeground == IntPtr.Zero || !Native.GetWindowRect(_lastForeground, out r))
            {
                CaptureFull(); return;
            }
            var rect = new Rectangle(r.Left, r.Top, r.Right - r.Left, r.Bottom - r.Top);
            rect.Intersect(CaptureHelper.VirtualScreen);
            if (rect.Width < 10 || rect.Height < 10) { CaptureFull(); return; }
            Hide(); Thread.Sleep(250);
            var bmp = CaptureHelper.Capture(rect);
            new EditorForm(bmp).Show();
        }
        private void CaptureTimer()
        {
            var timer = new System.Windows.Forms.Timer { Interval = 3000 };
            timer.Tick += (s, e) => { timer.Stop(); timer.Dispose(); CaptureFull(); };
            timer.Start();
            _tray.ShowBalloonTip(2500, "VDH Snap", "Chụp sau 3 giây…", ToolTipIcon.Info);
        }
        private void OpenImageEditor()
        {
            using (var dlg = new OpenFileDialog { Filter = "Ảnh|*.png;*.jpg;*.jpeg;*.bmp" })
            {
                if (dlg.ShowDialog() == DialogResult.OK)
                    new EditorForm(new Bitmap(dlg.FileName)).Show();
            }
        }
        private void OpenVideoEditor()
        {
            using (var dlg = new OpenFileDialog { Filter = "Video MP4|*.mp4" })
            {
                if (dlg.ShowDialog() == DialogResult.OK)
                    System.Diagnostics.Process.Start(dlg.FileName);
            }
        }
        private void OpenLibrary()
        {
            System.IO.Directory.CreateDirectory(Program.OutputFolder);
            System.Diagnostics.Process.Start("explorer.exe", Program.OutputFolder);
        }

        private void CaptureFull()
        {
            if (_busyCapture) return;
            _busyCapture = true;
            try
            {
                Hide();
                Thread.Sleep(250);
                var bmp = CaptureHelper.Capture(CaptureHelper.VirtualScreen);
                Show();
                new EditorForm(bmp).Show();
            }
            catch (Exception ex) { Show(); MessageBox.Show("Chụp lỗi: " + ex.Message); }
            finally { _busyCapture = false; }
        }

        // Returns the selected screen rectangle and, when a region was
        // chosen, a crop of the frozen screenshot. Cropping the frozen
        // image avoids re-capturing after this window is shown again
        // (which put the VDH Snap window itself into region captures).
        private string _regionAction;
        private string _regionTool;
        private Rectangle? SelectRegion(out Bitmap cropped)
        {
            cropped = null;
            _regionAction = null;
            if (_busyCapture) return null;
            _busyCapture = true;
            try
            {
                Hide();
                Thread.Sleep(250);
                var bounds = CaptureHelper.VirtualScreen;
                using (var frozen = CaptureHelper.Capture(bounds))
                using (var form = new RegionSelectForm(frozen, bounds))
                {
                    var result = form.ShowDialog();
                    if (result == DialogResult.OK && form.HasResult)
                    {
                        _regionAction = form.Action;
                        _regionTool = form.InitialTool;
                        var r = form.Result;
                        var cropRect = new Rectangle(r.X - bounds.X, r.Y - bounds.Y, r.Width, r.Height);
                        cropped = frozen.Clone(cropRect, System.Drawing.Imaging.PixelFormat.Format32bppArgb);
                        return r;
                    }
                    return null;
                }
            }
            catch (Exception ex)
            {
                MessageBox.Show("Chụp lỗi: " + ex.Message);
                return null;
            }
            finally
            {
                _busyCapture = false;
                Show();
            }
        }

        // PrintScreen: keo vung xong popup chon Chup anh hay Quay video
        private void CaptureOrRecord()
        {
            Bitmap cropped;
            var region = SelectRegion(out cropped);
            if (region == null || cropped == null) return;
            if (_regionAction != null) { HandleRegionAction(region.Value, cropped); return; }
            using (var dlg = new Form
            {
                Text = "VDH Snap", Width = 360, Height = 150,
                StartPosition = FormStartPosition.CenterScreen,
                FormBorderStyle = FormBorderStyle.FixedDialog,
                MaximizeBox = false, MinimizeBox = false
            })
            {
                var shot = new Button { Text = "📷 Chụp ảnh", Width = 150, Height = 56, Left = 16, Top = 32, Font = new Font("Segoe UI", 12, FontStyle.Bold) };
                var rec = new Button { Text = "🎬 Quay video", Width = 150, Height = 56, Left = 182, Top = 32, Font = new Font("Segoe UI", 12, FontStyle.Bold) };
                shot.Click += (s2, e2) => { dlg.DialogResult = DialogResult.OK; dlg.Close(); };
                rec.Click += (s2, e2) => { dlg.DialogResult = DialogResult.Yes; dlg.Close(); };
                dlg.Controls.Add(shot); dlg.Controls.Add(rec);
                var choice = dlg.ShowDialog();
                if (choice == DialogResult.OK) new EditorForm(cropped).Show();
                else if (choice == DialogResult.Yes) { cropped.Dispose(); StartRecord(region.Value); }
                else cropped.Dispose();
            }
        }

        private void CaptureRegion()
        {
            Bitmap cropped;
            var region = SelectRegion(out cropped);
            if (region == null || cropped == null) return;
            HandleRegionAction(region.Value, cropped);
        }
        private void HandleRegionAction(Rectangle region, Bitmap cropped)
        {
            switch (_regionAction)
            {
                case "copy":
                    Clipboard.SetImage(cropped);
                    cropped.Dispose();
                    _tray.ShowBalloonTip(2000, "VDH Snap", "Đã copy ảnh", ToolTipIcon.Info);
                    break;
                case "save":
                    System.IO.Directory.CreateDirectory(Program.OutputFolder);
                    cropped.Save(Program.TimestampName(".png"),
                        System.Drawing.Imaging.ImageFormat.Png);
                    cropped.Dispose();
                    _tray.ShowBalloonTip(2000, "VDH Snap", "Đã lưu PNG vào thư viện", ToolTipIcon.Info);
                    break;
                case "record":
                case "recordzoom":
                case "recordhl":
                    cropped.Dispose();
                    if (_regionAction == "recordzoom") _zoomCheck.Checked = true;
                    if (_regionAction == "recordhl") _highlightCheck.Checked = true;
                    StartRecord(region);
                    break;
                case "editvideo":
                    cropped.Dispose();
                    OpenVideoEditor();
                    break;
                case "pin":
                    var pin = new Form
                    {
                        Text = "VDH Snap — Ghim", TopMost = true,
                        Width = Math.Min(900, cropped.Width + 16),
                        Height = Math.Min(700, cropped.Height + 40)
                    };
                    pin.Controls.Add(new PictureBox
                    {
                        Dock = DockStyle.Fill, Image = cropped,
                        SizeMode = PictureBoxSizeMode.Zoom
                    });
                    pin.Show();
                    break;
                case "settings":
                    cropped.Dispose();
                    Show(); Activate();
                    break;
                default:
                    new EditorForm(cropped, _regionTool).Show();
                    break;
            }
        }

        private void RecordRegion()
        {
            Bitmap cropped;
            var region = SelectRegion(out cropped);
            if (cropped != null) cropped.Dispose();
            if (region != null) StartRecord(region.Value);
        }

        private void ToggleRecord()
        {
            if (_recorder != null && _recorder.IsRecording) StopRecord();
            else StartRecord(CaptureHelper.VirtualScreen);
        }

        private void StartRecord(Rectangle region)
        {
            if (_recorder != null && _recorder.IsRecording) return;
            _recorder = new Recorder
            {
                Region = region,
                ZoomFollow = _zoomCheck.Checked,
                HighlightCursor = _highlightCheck.Checked
            };
            _recorder.Finished += OnRecordFinished;
            try
            {
                Hide();
                Thread.Sleep(250);
                _recorder.Start();
                _bar = new RecordBar(_recorder);
                _bar.StopRequested += StopRecord;
                _bar.Show();
                _status.Text = "Đang quay… Ctrl+Shift+3 để dừng.";
            }
            catch (Exception ex)
            {
                Show();
                MessageBox.Show("Không bắt đầu quay được: " + ex.Message, "Lỗi quay video");
            }
        }

        private void StopRecord()
        {
            if (_recorder != null) _recorder.Stop();
            if (_bar != null) { _bar.Close(); _bar = null; }
        }

        private void OnRecordFinished(Recorder rec)
        {
            try
            {
                if (IsDisposed) return;
                BeginInvoke((Action)(() =>
                {
                if (_exiting || IsDisposed) return;
                Show();
                Activate();
                if (rec.Error != null)
                {
                    MessageBox.Show("Quay lỗi: " + rec.Error, "Lỗi quay video", MessageBoxButtons.OK, MessageBoxIcon.Error);
                    _status.Text = "Quay lỗi.";
                    return;
                }
                _status.Text = "Đã quay xong: " + rec.Mp4Path;
                new ResultForm(rec).Show();
                }));
            }
            catch { /* form already closed while finalizing */ }
        }

        protected override void OnFormClosing(FormClosingEventArgs e)
        {
            if (_recorder != null && _recorder.IsRecording)
            {
                var r = MessageBox.Show("Đang quay video. Dừng quay và thoát?", "VDH Snap",
                    MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                if (r != DialogResult.Yes) { e.Cancel = true; return; }
                _exiting = true;
                _recorder.Stop();
                if (_bar != null) { _bar.Close(); _bar = null; }
                _recorder.Join(10000); // let the MP4 finalize before exit
            }
            else
            {
                bool hasOpenWork = false;
                foreach (Form f in Application.OpenForms)
                    if (f != this && (f is EditorForm || f is ResultForm)) hasOpenWork = true;
                if (hasOpenWork)
                {
                    var r = MessageBox.Show("Đang có màn hình chỉnh ảnh/kết quả quay chưa đóng. Thoát VDH Snap?",
                        "VDH Snap", MessageBoxButtons.YesNo, MessageBoxIcon.Question);
                    if (r != DialogResult.Yes) { e.Cancel = true; return; }
                }
                _exiting = true;
            }
            for (int i = 1; i <= 5; i++) try { Native.UnregisterHotKey(Handle, i); } catch { }
            if (_tray != null) _tray.Visible = false;
            base.OnFormClosing(e);
        }
    }
}
