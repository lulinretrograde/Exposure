using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using Exposure.Core;
using SkiaSharp;

namespace Exposure;

/// Conversions between Skia images (the app's pixel currency), WPF bitmaps and the core's PixelBuffer.
static class ImageUtil
{
    public static readonly SKSamplingOptions Nearest = new(SKFilterMode.Nearest, SKMipmapMode.None);
    public static readonly SKSamplingOptions Smooth = new(SKFilterMode.Linear, SKMipmapMode.Linear);
    public static readonly SKSamplingOptions Best = new(SKCubicResampler.Mitchell);

    public static SKImage FromBgra(byte[] bgra, int width, int height, bool opaque = true)
    {
        var info = new SKImageInfo(width, height, SKColorType.Bgra8888, opaque ? SKAlphaType.Opaque : SKAlphaType.Premul);
        var h = GCHandle.Alloc(bgra, GCHandleType.Pinned);
        try { return SKImage.FromPixelCopy(info, h.AddrOfPinnedObject(), width * 4); }
        finally { h.Free(); }
    }

    public static PixelBuffer ToPixels(SKImage image)
    {
        var data = new byte[image.Width * image.Height * 4];
        var info = new SKImageInfo(image.Width, image.Height, SKColorType.Rgba8888, SKAlphaType.Premul);
        var h = GCHandle.Alloc(data, GCHandleType.Pinned);
        try { image.ReadPixels(info, h.AddrOfPinnedObject(), image.Width * 4, 0, 0); }
        finally { h.Free(); }
        return new PixelBuffer(image.Width, image.Height, data);
    }

    public static SKImage FromPixels(PixelBuffer p)
    {
        var info = new SKImageInfo(p.Width, p.Height, SKColorType.Rgba8888, SKAlphaType.Premul);
        var h = GCHandle.Alloc(p.Data, GCHandleType.Pinned);
        try { return SKImage.FromPixelCopy(info, h.AddrOfPinnedObject(), p.Width * 4); }
        finally { h.Free(); }
    }

    public static BitmapSource ToBitmapSource(SKImage image, double dpi = 96)
    {
        var info = new SKImageInfo(image.Width, image.Height, SKColorType.Bgra8888, SKAlphaType.Premul);
        var data = new byte[info.BytesSize];
        var h = GCHandle.Alloc(data, GCHandleType.Pinned);
        try { image.ReadPixels(info, h.AddrOfPinnedObject(), info.RowBytes, 0, 0); }
        finally { h.Free(); }
        var bmp = BitmapSource.Create(image.Width, image.Height, dpi, dpi, PixelFormats.Pbgra32, null, data, info.RowBytes);
        bmp.Freeze();
        return bmp;
    }

    public static SKImage FromBitmapSource(BitmapSource src)
    {
        var conv = src.Format == PixelFormats.Pbgra32 ? src : new FormatConvertedBitmap(src, PixelFormats.Pbgra32, null, 0);
        int w = conv.PixelWidth, hgt = conv.PixelHeight;
        var data = new byte[w * hgt * 4];
        conv.CopyPixels(data, w * 4, 0);
        var info = new SKImageInfo(w, hgt, SKColorType.Bgra8888, SKAlphaType.Premul);
        var h = GCHandle.Alloc(data, GCHandleType.Pinned);
        try { return SKImage.FromPixelCopy(info, h.AddrOfPinnedObject(), w * 4); }
        finally { h.Free(); }
    }

    /// Decodes PNG, JPEG, WebP, GIF and BMP with Skia; anything else (TIFF, HEIC with the codec installed) through WIC.
    public static (SKImage image, double dpiScale)? Load(byte[] bytes)
    {
        var img = SKImage.FromEncodedData(bytes);
        if (img != null) return (img, 1);
        try
        {
            var dec = BitmapDecoder.Create(new MemoryStream(bytes), BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
            var f = dec.Frames[0];
            return (FromBitmapSource(f), Math.Max(1, Math.Round(f.DpiX / 96)));
        }
        catch { return null; }
    }

    public static byte[] Png(SKImage image) => image.Encode(SKEncodedImageFormat.Png, 100).ToArray();
    public static byte[] Jpeg(SKImage image, int quality = 90)
    {
        // JPEG has no alpha: flatten onto white first so transparent window captures do not turn black.
        using var surface = SKSurface.Create(new SKImageInfo(image.Width, image.Height, SKColorType.Bgra8888, SKAlphaType.Premul));
        surface.Canvas.Clear(SKColors.White);
        surface.Canvas.DrawImage(image, 0, 0);
        using var flat = surface.Snapshot();
        return flat.Encode(SKEncodedImageFormat.Jpeg, quality).ToArray();
    }

    public static SKImage Crop(SKImage image, IntRect r)
    {
        var c = r.Clamped(image.Width, image.Height);
        return image.Subset(new SKRectI(c.MinX, c.MinY, c.MaxX, c.MaxY)) ?? image;
    }

    public static SKSurface NewSurface(int width, int height) =>
        SKSurface.Create(new SKImageInfo(Math.Max(1, width), Math.Max(1, height), SKColorType.Bgra8888, SKAlphaType.Premul));

    public static SKImage Scaled(SKImage image, int width, int height)
    {
        using var s = NewSurface(width, height);
        s.Canvas.DrawImage(image, new SKRect(0, 0, width, height), Best);
        return s.Snapshot();
    }

    /// Rotates by 90 degree steps; clockwise when `clockwise`.
    public static SKImage Rotated(SKImage image, bool clockwise)
    {
        int w = image.Width, h = image.Height;
        using var s = NewSurface(h, w);
        var c = s.Canvas;
        if (clockwise) { c.Translate(h, 0); c.RotateDegrees(90); }
        else { c.Translate(0, w); c.RotateDegrees(-90); }
        c.DrawImage(image, 0, 0);
        return s.Snapshot();
    }

    public static SKColor Sk(RGBAColor c) =>
        new((byte)Math.Round(c.R * 255), (byte)Math.Round(c.G * 255), (byte)Math.Round(c.B * 255), (byte)Math.Round(c.A * 255));

    public static Color Wpf(RGBAColor c) =>
        Color.FromArgb((byte)Math.Round(c.A * 255), (byte)Math.Round(c.R * 255), (byte)Math.Round(c.G * 255), (byte)Math.Round(c.B * 255));

    public static RGBAColor FromWpf(Color c) => new(c.R / 255.0, c.G / 255.0, c.B / 255.0, c.A / 255.0);
}

/// Minimal animated GIF writer: one shared palette for all frames, so before and after line up exactly.
static class GifWriter
{
    public static void Write(string path, IReadOnlyList<SKImage> frames, int delayCentiseconds)
    {
        var pixels = new List<PixelBuffer>();
        foreach (var f in frames) pixels.Add(ImageUtil.ToPixels(f));
        int w = pixels[0].Width, h = pixels[0].Height;
        var palette = BuildPalette(pixels);
        var cache = new Dictionary<uint, byte>();

        using var o = new BinaryWriter(File.Create(path));
        o.Write("GIF89a"u8);
        o.Write((ushort)w); o.Write((ushort)h);
        o.Write((byte)0xF7); o.Write((byte)0); o.Write((byte)0);   // global table of 256 entries
        for (int i = 0; i < 256; i++)
        {
            var c = i < palette.Count ? palette[i] : new RGB8(0, 0, 0);
            o.Write(c.R); o.Write(c.G); o.Write(c.B);
        }
        // Loop forever (NETSCAPE2.0 application extension).
        o.Write((byte)0x21); o.Write((byte)0xFF); o.Write((byte)11); o.Write("NETSCAPE2.0"u8);
        o.Write((byte)3); o.Write((byte)1); o.Write((ushort)0); o.Write((byte)0);

        foreach (var p in pixels)
        {
            o.Write((byte)0x21); o.Write((byte)0xF9); o.Write((byte)4); o.Write((byte)0);
            o.Write((ushort)delayCentiseconds); o.Write((byte)0); o.Write((byte)0);
            o.Write((byte)0x2C); o.Write((ushort)0); o.Write((ushort)0); o.Write((ushort)w); o.Write((ushort)h); o.Write((byte)0);
            var indices = new byte[w * h];
            for (int i = 0; i < indices.Length; i++)
            {
                var c = new RGB8(p.Data[i * 4], p.Data[i * 4 + 1], p.Data[i * 4 + 2]);
                uint k = c.Packed;
                if (!cache.TryGetValue(k, out var idx)) { idx = Nearest(palette, c); cache[k] = idx; }
                indices[i] = idx;
            }
            o.Write((byte)8);
            var lzw = Lzw(indices);
            for (int i = 0; i < lzw.Length; i += 255)
            {
                int n = Math.Min(255, lzw.Length - i);
                o.Write((byte)n);
                o.Write(lzw, i, n);
            }
            o.Write((byte)0);
        }
        o.Write((byte)0x3B);
    }

    /// The most frequent colours (5 bits per channel buckets), which suits screenshots with flat areas.
    static List<RGB8> BuildPalette(List<PixelBuffer> frames)
    {
        var counts = new Dictionary<uint, (int n, long r, long g, long b)>();
        foreach (var p in frames)
        {
            int step = Math.Max(1, p.Data.Length / 4 / 2_000_000);
            for (int i = 0; i < p.Data.Length / 4; i += step)
            {
                byte r = p.Data[i * 4], g = p.Data[i * 4 + 1], b = p.Data[i * 4 + 2];
                uint k = (uint)(r >> 3) << 10 | (uint)(g >> 3) << 5 | (uint)(b >> 3);
                var e = counts.GetValueOrDefault(k);
                counts[k] = (e.n + 1, e.r + r, e.g + g, e.b + b);
            }
        }
        var list = new List<(int n, RGB8 c)>();
        foreach (var e in counts.Values) list.Add((e.n, new RGB8((byte)(e.r / e.n), (byte)(e.g / e.n), (byte)(e.b / e.n))));
        list.Sort((a, b) => b.n.CompareTo(a.n));
        var o = new List<RGB8>();
        for (int i = 0; i < Math.Min(256, list.Count); i++) o.Add(list[i].c);
        return o;
    }

    static byte Nearest(List<RGB8> palette, RGB8 c)
    {
        int best = 0, bestD = int.MaxValue;
        for (int i = 0; i < palette.Count; i++)
        {
            var p = palette[i];
            int d = (p.R - c.R) * (p.R - c.R) * 2 + (p.G - c.G) * (p.G - c.G) * 4 + (p.B - c.B) * (p.B - c.B) * 3;
            if (d < bestD) { bestD = d; best = i; }
        }
        return (byte)best;
    }

    static byte[] Lzw(byte[] data)
    {
        const int minCode = 8, clear = 256, end = 257;
        var o = new MemoryStream();
        int bitBuf = 0, bitCount = 0, codeSize = minCode + 1;
        void Emit(int code)
        {
            bitBuf |= code << bitCount;
            bitCount += codeSize;
            while (bitCount >= 8) { o.WriteByte((byte)bitBuf); bitBuf >>= 8; bitCount -= 8; }
        }
        var dict = new Dictionary<int, int>();
        int next = end + 1;
        Emit(clear);
        int prefix = data.Length > 0 ? data[0] : 0;
        for (int i = 1; i < data.Length; i++)
        {
            int k = data[i];
            int key = prefix << 8 | k;
            if (dict.TryGetValue(key, out var code)) { prefix = code; continue; }
            Emit(prefix);
            if (next < 4096)
            {
                dict[key] = next++;
                if (next > (1 << codeSize) && codeSize < 12) codeSize++;
            }
            else
            {
                Emit(clear);
                dict.Clear();
                next = end + 1;
                codeSize = minCode + 1;
            }
            prefix = k;
        }
        Emit(prefix);
        Emit(end);
        if (bitCount > 0) o.WriteByte((byte)bitBuf);
        return o.ToArray();
    }
}
