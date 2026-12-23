using System;
using System.Runtime.InteropServices;

namespace ChupQuay
{
    // MP4 (H.264) writer using Windows Media Foundation Sink Writer - no external codec needed.
    // Input frames: NV12 bytes (Y plane + interleaved UV), even width/height.
    public sealed class Mp4Writer : IDisposable
    {
        [DllImport("mfplat.dll", ExactSpelling = true)]
        private static extern int MFStartup(int version, int flags);
        [DllImport("mfplat.dll", ExactSpelling = true)]
        private static extern int MFShutdown();
        [DllImport("mfplat.dll", ExactSpelling = true)]
        private static extern int MFCreateMediaType(out IntPtr mediaType);
        [DllImport("mfplat.dll", ExactSpelling = true)]
        private static extern int MFCreateSample(out IntPtr sample);
        [DllImport("mfplat.dll", ExactSpelling = true)]
        private static extern int MFCreateMemoryBuffer(int maxLength, out IntPtr buffer);
        [DllImport("mfreadwrite.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int MFCreateSinkWriterFromURL(string url, IntPtr byteStream, IntPtr attributes, out IntPtr sinkWriter);
        [DllImport("ole32.dll")]
        private static extern int CoInitializeEx(IntPtr reserved, int coInit);
        [DllImport("ole32.dll")]
        private static extern void CoUninitialize();

        private static readonly Guid MF_MT_MAJOR_TYPE = new Guid("48eba18e-f8c9-4687-bf11-0a74c9f96a8f");
        private static readonly Guid MFMediaType_Video = new Guid("73646976-0000-0010-8000-00aa00389b71");
        private static readonly Guid MF_MT_SUBTYPE = new Guid("f7e34c9a-42e8-4714-b74b-cb29d72c35e5");
        private static readonly Guid MFVideoFormat_H264 = new Guid("34363248-0000-0010-8000-00aa00389b71");
        private static readonly Guid MFVideoFormat_NV12 = new Guid("3231564e-0000-0010-8000-00aa00389b71");
        private static readonly Guid MF_MT_AVG_BITRATE = new Guid("20332624-fb0d-4d9e-bd3d-174b1be9d7b5");
        private static readonly Guid MF_MT_FRAME_RATE = new Guid("c459a2e8-3d2c-4e44-b132-fe14265af65f");
        private static readonly Guid MF_MT_FRAME_SIZE = new Guid("1652c33d-d6b2-4012-b034-720372a366dd");
        private static readonly Guid MF_MT_INTERLACE_MODE = new Guid("e2724bb8-e676-4800-b4b2-a8d61ec7b10e");
        private static readonly Guid MF_MT_PIXEL_ASPECT_RATIO = new Guid("c17bb8b6-d5c1-4b67-8f11-4e5c4a85c1a8");

        // IMFAttributes vtable slots (after IUnknown): SetUINT32=18, SetUINT64=19, SetGUID=21
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetGuidDelegate(IntPtr self, ref Guid key, ref Guid value);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetUInt32Delegate(IntPtr self, ref Guid key, uint value);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetUInt64Delegate(IntPtr self, ref Guid key, ulong value);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int AddStreamDelegate(IntPtr self, IntPtr mediaType, out uint streamIndex);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SetInputMediaTypeDelegate(IntPtr self, uint streamIndex, IntPtr mediaType, IntPtr encodingParams);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int NoArgDelegate(IntPtr self);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int WriteSampleDelegate(IntPtr self, uint streamIndex, IntPtr sample);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int SampleTimeDelegate(IntPtr self, long value);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int AddBufferDelegate(IntPtr self, IntPtr buffer);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int BufferLockDelegate(IntPtr self, out IntPtr data, out int maxLength, out int currentLength);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int BufferUnlockDelegate(IntPtr self);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int BufferSetLengthDelegate(IntPtr self, int length);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate uint ReleaseDelegate(IntPtr self);

        private static IntPtr VMethod(IntPtr obj, int slot)
        {
            IntPtr vtable = Marshal.ReadIntPtr(obj);
            return Marshal.ReadIntPtr(vtable, slot * IntPtr.Size);
        }
        private static T Fn<T>(IntPtr obj, int slot) where T : class
        {
            return Marshal.GetDelegateForFunctionPointer(VMethod(obj, slot), typeof(T)) as T;
        }
        private static void ReleaseCom(ref IntPtr obj)
        {
            if (obj != IntPtr.Zero) { Fn<ReleaseDelegate>(obj, 2)(obj); obj = IntPtr.Zero; }
        }
        private static void Check(int hr, string what)
        {
            if (hr < 0) throw new InvalidOperationException(what + " lỗi Media Foundation 0x" + hr.ToString("X8"));
        }
        private static void SetGuid(IntPtr type, Guid key, Guid value)
        {
            Check(Fn<SetGuidDelegate>(type, 3 + 21)(type, ref key, ref value), "SetGUID");
        }
        private static void SetUInt32(IntPtr type, Guid key, uint value)
        {
            Check(Fn<SetUInt32Delegate>(type, 3 + 18)(type, ref key, value), "SetUINT32");
        }
        private static void SetUInt64(IntPtr type, Guid key, ulong value)
        {
            Check(Fn<SetUInt64Delegate>(type, 3 + 19)(type, ref key, value), "SetUINT64");
        }
        private static ulong Ratio(uint num, uint den) { return ((ulong)num << 32) | den; }

        private IntPtr _writer;
        private uint _streamIndex;
        private bool _begun;
        private bool _comInit;
        private bool _mfStarted;
        public int Width { get; private set; }
        public int Height { get; private set; }
        public int Fps { get; private set; }

        public Mp4Writer(string path, int width, int height, int fps)
        {
            Width = width; Height = height; Fps = fps;
            int coHr = CoInitializeEx(IntPtr.Zero, 0); // COINIT_MULTITHREADED
            if (coHr < 0) throw new InvalidOperationException("CoInitializeEx lỗi 0x" + coHr.ToString("X8"));
            _comInit = true;
            IntPtr outType = IntPtr.Zero, inType = IntPtr.Zero;
            try
            {
                Check(MFStartup(0x00020070, 0), "MFStartup");
                _mfStarted = true;
                Check(MFCreateSinkWriterFromURL(path, IntPtr.Zero, IntPtr.Zero, out _writer), "Tạo file MP4");
                Check(MFCreateMediaType(out outType), "MFCreateMediaType");
                SetGuid(outType, MF_MT_MAJOR_TYPE, MFMediaType_Video);
                SetGuid(outType, MF_MT_SUBTYPE, MFVideoFormat_H264);
                long bitrate = (long)width * height * fps / 10;
                if (bitrate < 1000000) bitrate = 1000000;
                if (bitrate > 12000000) bitrate = 12000000;
                SetUInt32(outType, MF_MT_AVG_BITRATE, (uint)bitrate);
                SetUInt32(outType, MF_MT_INTERLACE_MODE, 2); // progressive
                SetUInt64(outType, MF_MT_FRAME_SIZE, Ratio((uint)width, (uint)height));
                SetUInt64(outType, MF_MT_FRAME_RATE, Ratio((uint)fps, 1));
                SetUInt64(outType, MF_MT_PIXEL_ASPECT_RATIO, Ratio(1, 1));
                Check(Fn<AddStreamDelegate>(_writer, 3)(_writer, outType, out _streamIndex), "AddStream");

                Check(MFCreateMediaType(out inType), "MFCreateMediaType");
                SetGuid(inType, MF_MT_MAJOR_TYPE, MFMediaType_Video);
                SetGuid(inType, MF_MT_SUBTYPE, MFVideoFormat_NV12);
                SetUInt32(inType, MF_MT_INTERLACE_MODE, 2);
                SetUInt64(inType, MF_MT_FRAME_SIZE, Ratio((uint)width, (uint)height));
                SetUInt64(inType, MF_MT_FRAME_RATE, Ratio((uint)fps, 1));
                SetUInt64(inType, MF_MT_PIXEL_ASPECT_RATIO, Ratio(1, 1));
                Check(Fn<SetInputMediaTypeDelegate>(_writer, 4)(_writer, _streamIndex, inType, IntPtr.Zero), "SetInputMediaType");
                Check(Fn<NoArgDelegate>(_writer, 5)(_writer), "BeginWriting"); // BeginWriting
                _begun = true;
            }
            catch
            {
                // Constructor failed: caller never gets an object to Dispose,
                // so release writer/MF/COM here instead of leaking them.
                Dispose();
                throw;
            }
            finally
            {
                ReleaseCom(ref outType);
                ReleaseCom(ref inType);
            }
        }

        // nv12 length must be Width*Height*3/2. time100ns/duration100ns in 100-nanosecond units.
        public void WriteFrame(byte[] nv12, long time100ns, long duration100ns)
        {
            IntPtr sample = IntPtr.Zero, buffer = IntPtr.Zero;
            try
            {
                Check(MFCreateMemoryBuffer(nv12.Length, out buffer), "MFCreateMemoryBuffer");
                IntPtr data; int maxLen, curLen;
                Check(Fn<BufferLockDelegate>(buffer, 3)(buffer, out data, out maxLen, out curLen), "Buffer Lock");
                Marshal.Copy(nv12, 0, data, nv12.Length);
                Check(Fn<BufferUnlockDelegate>(buffer, 4)(buffer), "Buffer Unlock");
                Check(Fn<BufferSetLengthDelegate>(buffer, 6)(buffer, nv12.Length), "SetCurrentLength");
                Check(MFCreateSample(out sample), "MFCreateSample");
                // IMFSample inherits IMFAttributes (30 methods), so its own
                // methods start at slot 3 (IUnknown) + 30 = 33:
                // GetSampleFlags 33, SetSampleFlags 34, GetSampleTime 35,
                // SetSampleTime 36, GetSampleDuration 37, SetSampleDuration 38,
                // GetBufferCount 39, GetBufferByIndex 40,
                // ConvertToContiguousBuffer 41, AddBuffer 42.
                Check(Fn<AddBufferDelegate>(sample, 42)(sample, buffer), "AddBuffer");
                Check(Fn<SampleTimeDelegate>(sample, 36)(sample, time100ns), "SetSampleTime");
                Check(Fn<SampleTimeDelegate>(sample, 38)(sample, duration100ns), "SetSampleDuration");
                Check(Fn<WriteSampleDelegate>(_writer, 6)(_writer, _streamIndex, sample), "WriteSample");
            }
            finally
            {
                ReleaseCom(ref sample);
                ReleaseCom(ref buffer);
            }
        }

        public void Finish()
        {
            if (_writer != IntPtr.Zero && _begun)
            {
                Check(Fn<NoArgDelegate>(_writer, 11)(_writer), "Finalize"); // Finalize
                _begun = false;
            }
        }

        public void Dispose()
        {
            try { Finish(); } catch { }
            ReleaseCom(ref _writer);
            if (_mfStarted) { try { MFShutdown(); } catch { } _mfStarted = false; }
            if (_comInit) { CoUninitialize(); _comInit = false; }
        }

        // Convert packed BGRA (top-down, stride = width*4) to NV12 (BT.601 limited range).
        public static byte[] BgraToNv12(byte[] bgra, int width, int height)
        {
            var nv12 = new byte[width * height * 3 / 2];
            int ySize = width * height;
            for (int y = 0; y < height; y++)
            {
                int row = y * width * 4;
                int yRow = y * width;
                for (int x = 0; x < width; x++)
                {
                    int i = row + x * 4;
                    int b = bgra[i], g = bgra[i + 1], r = bgra[i + 2];
                    int yy = ((66 * r + 129 * g + 25 * b + 128) >> 8) + 16;
                    nv12[yRow + x] = (byte)(yy < 16 ? 16 : yy > 235 ? 235 : yy);
                }
            }
            for (int y = 0; y < height / 2; y++)
            {
                int uvRow = ySize + y * width;
                int srcRow = (y * 2) * width * 4;
                for (int x = 0; x < width / 2; x++)
                {
                    int i = srcRow + x * 8;
                    int b = bgra[i], g = bgra[i + 1], r = bgra[i + 2];
                    int u = ((-38 * r - 74 * g + 112 * b + 128) >> 8) + 128;
                    int v = ((112 * r - 94 * g - 18 * b + 128) >> 8) + 128;
                    nv12[uvRow + x * 2] = (byte)(u < 16 ? 16 : u > 240 ? 240 : u);
                    nv12[uvRow + x * 2 + 1] = (byte)(v < 16 ? 16 : v > 240 ? 240 : v);
                }
            }
            return nv12;
        }
    }
}
