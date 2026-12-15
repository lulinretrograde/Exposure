using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices.WindowsRuntime;
using System.Threading.Tasks;
using Exposure.Core;
using SkiaSharp;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using ZXing;
using ZXing.Common;

namespace Exposure;

/// On-device OCR (Windows.Media.Ocr, uses the installed language packs) and QR detection (ZXing).
static class TextRecognition
{
    public abstract record Outcome
    {
        public sealed record Qr(string Payload) : Outcome;
        public sealed record Text(string Value) : Outcome;
        public sealed record Nothing : Outcome;
    }

    static string? DecodeQr(SKImage image)
    {
        var info = new SKImageInfo(image.Width, image.Height, SKColorType.Bgra8888, SKAlphaType.Premul);
        var data = new byte[info.BytesSize];
        unsafe { fixed (byte* p = data) image.ReadPixels(info, (IntPtr)p, info.RowBytes, 0, 0); }
        var reader = new BarcodeReaderGeneric
        {
            AutoRotate = true,
            Options = new DecodingOptions { PossibleFormats = [BarcodeFormat.QR_CODE], TryHarder = true },
        };
        return reader.Decode(new RGBLuminanceSource(data, image.Width, image.Height, RGBLuminanceSource.BitmapFormat.BGRA32))?.Text;
    }

    static OcrEngine? Engine() => OcrEngine.TryCreateFromUserProfileLanguages() ?? OcrEngine.TryCreateFromLanguage(new Windows.Globalization.Language("en-US"));

    /// Lines with boxes in image pixels. Small images are upscaled first: the engine misses text under ~10 px.
    static async Task<List<TextFragment>> Lines(SKImage image)
    {
        var engine = Engine();
        if (engine == null) return [];
        double factor = Math.Min(image.Height, image.Width) < 400 || image.Height < 900 ? 2 : 1;
        uint max = OcrEngine.MaxImageDimension;
        factor = Math.Min(factor, Math.Min((double)max / image.Width, (double)max / image.Height));
        using var scaled = factor == 1 ? null : ImageUtil.Scaled(image, Math.Max(1, (int)(image.Width * factor)), Math.Max(1, (int)(image.Height * factor)));
        var src = scaled ?? image;
        var info = new SKImageInfo(src.Width, src.Height, SKColorType.Bgra8888, SKAlphaType.Premul);
        var data = new byte[info.BytesSize];
        unsafe { fixed (byte* p = data) src.ReadPixels(info, (IntPtr)p, info.RowBytes, 0, 0); }
        using var bmp = SoftwareBitmap.CreateCopyFromBuffer(data.AsBuffer(), BitmapPixelFormat.Bgra8, src.Width, src.Height, BitmapAlphaMode.Premultiplied);
        var result = await engine.RecognizeAsync(bmp);
        var o = new List<TextFragment>();
        foreach (var line in result.Lines)
        {
            var r = RectD.Null;
            foreach (var w in line.Words) r = r.Union(new RectD(w.BoundingRect.X, w.BoundingRect.Y, w.BoundingRect.Width, w.BoundingRect.Height));
            if (r.IsNull) continue;
            o.Add(new TextFragment(line.Text, new RectD(r.X / factor, r.Y / factor, r.Width / factor, r.Height / factor)));
        }
        return o;
    }

    public static async Task<Outcome> Recognize(SKImage image)
    {
        try
        {
            if (await Task.Run(() => DecodeQr(image)) is { } qr) return new Outcome.Qr(qr);
            var s = TextLayout.Compose(await Lines(image));
            return s.Length == 0 ? new Outcome.Nothing() : new Outcome.Text(s);
        }
        catch { return new Outcome.Nothing(); }
    }

    /// Word boxes (image pixels) inside `region`, for the "text only" pixelate and erase.
    public static async Task<List<IntRect>> TextRects(SKImage image, IntRect region)
    {
        var engine = Engine();
        if (engine == null) return [];
        using var crop = ImageUtil.Crop(image, region).ToRasterImage(true);
        var info = new SKImageInfo(crop.Width, crop.Height, SKColorType.Bgra8888, SKAlphaType.Premul);
        var data = new byte[info.BytesSize];
        unsafe { fixed (byte* p = data) crop.ReadPixels(info, (IntPtr)p, info.RowBytes, 0, 0); }
        try
        {
            using var bmp = SoftwareBitmap.CreateCopyFromBuffer(data.AsBuffer(), BitmapPixelFormat.Bgra8, crop.Width, crop.Height, BitmapAlphaMode.Premultiplied);
            var result = await engine.RecognizeAsync(bmp);
            return result.Lines.SelectMany(l => l.Words).Select(w => IntRect.From(new RectD(
                region.X + w.BoundingRect.X - 2, region.Y + w.BoundingRect.Y - 2, w.BoundingRect.Width + 4, w.BoundingRect.Height + 4))).ToList();
        }
        catch { return []; }
    }

    /// Runs OCR and puts the result on the clipboard, with a toast that offers the other line-break variant.
    public static async Task CopyText(SKImage image)
    {
        switch (await Recognize(image))
        {
            case Outcome.Qr q:
                Output.CopyString(q.Payload);
                Toast.Show("QR code copied", q.Payload);
                break;
            case Outcome.Text t:
                var raw = t.Value;
                var joined = TextLayout.RemoveLineBreaks(raw);
                bool remove = Prefs.OcrRemoveBreaks;
                var first = remove ? joined : raw;
                Output.CopyString(first);
                Toast.Show("Text copied", first.Length > 160 ? first[..160] : first, (remove ? "Keep line breaks" : "Remove line breaks", () =>
                {
                    Output.CopyString(remove ? raw : joined);
                    Toast.Show("Text copied");
                }));
                break;
            default:
                Toast.Show("No text found", Engine() == null ? "Install an OCR language in Windows Settings, Time and language." : null);
                break;
        }
    }
}
