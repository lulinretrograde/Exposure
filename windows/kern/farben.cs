using System.Globalization;

namespace Exposure.Core;

public readonly record struct OKLCH(double L, double C, double H)
{
    /// CSS notation, e.g. `oklch(62.8% 0.258 29.2)`.
    public string Css => string.Format(CultureInfo.InvariantCulture, "oklch({0:0.0}% {1:0.000} {2:0.0})", L * 100, C, H);
}

public enum ContrastMode { Wcag, Apca }

public static class ColorMath
{
    public static double SrgbToLinear(double c) => c <= 0.04045 ? c / 12.92 : Math.Pow((c + 0.055) / 1.055, 2.4);

    public static double LinearToSrgb(double c)
    {
        double v = c <= 0.0031308 ? c * 12.92 : 1.055 * Math.Pow(c, 1 / 2.4) - 0.055;
        return Math.Clamp(v, 0, 1);
    }

    public static (double r, double g, double b) Linear(RGB8 c) =>
        (SrgbToLinear(c.R / 255.0), SrgbToLinear(c.G / 255.0), SrgbToLinear(c.B / 255.0));

    /// WCAG relative luminance.
    public static double RelativeLuminance(RGB8 c)
    {
        var (r, g, b) = Linear(c);
        return 0.2126 * r + 0.7152 * g + 0.0722 * b;
    }

    /// WCAG 2.0 contrast ratio, 1 to 21.
    public static double WcagContrast(RGB8 a, RGB8 b)
    {
        double la = RelativeLuminance(a), lb = RelativeLuminance(b);
        return (Math.Max(la, lb) + 0.05) / (Math.Min(la, lb) + 0.05);
    }

    /// APCA lightness contrast Lc (APCA-W3 0.1.9 constants). Positive for dark text on light background.
    public static double ApcaContrast(RGB8 text, RGB8 background)
    {
        static double Y(RGB8 c) => 0.2126729 * Math.Pow(c.R / 255.0, 2.4) + 0.7151522 * Math.Pow(c.G / 255.0, 2.4)
                                   + 0.0721750 * Math.Pow(c.B / 255.0, 2.4);
        const double blkThrs = 0.022, blkClmp = 1.414;
        static double ClampBlack(double v) => v > blkThrs ? v : v + Math.Pow(blkThrs - v, blkClmp);
        double txt = ClampBlack(Y(text)), bg = ClampBlack(Y(background));
        if (Math.Abs(bg - txt) < 0.0005) return 0;
        double o;
        if (bg > txt)
        {
            double s = (Math.Pow(bg, 0.56) - Math.Pow(txt, 0.57)) * 1.14;
            o = s < 0.1 ? 0 : s - 0.027;
        }
        else
        {
            double s = (Math.Pow(bg, 0.65) - Math.Pow(txt, 0.62)) * 1.14;
            o = s > -0.1 ? 0 : s + 0.027;
        }
        return o * 100;
    }

    public static string ContrastLabel(RGB8 text, RGB8 background, ContrastMode mode)
    {
        var inv = CultureInfo.InvariantCulture;
        if (mode == ContrastMode.Wcag)
        {
            double cr = WcagContrast(text, background);
            string grade = cr >= 7 ? "AAA" : cr >= 4.5 ? "AA" : cr >= 3 ? "AA large" : "fail";
            return string.Format(inv, "{0:0.0}:1 {1}", cr, grade);
        }
        return string.Format(inv, "Lc {0:0}", ApcaContrast(text, background));
    }

    public static (double l, double a, double b) Oklab(RGB8 c)
    {
        var (r, g, b) = Linear(c);
        double l = Math.Cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
        double m = Math.Cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
        double s = Math.Cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
        return (0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s);
    }

    public static OKLCH Oklch(RGB8 c)
    {
        var lab = Oklab(c);
        double chroma = Math.Sqrt(lab.a * lab.a + lab.b * lab.b);
        double h = Math.Atan2(lab.b, lab.a) * 180 / Math.PI;
        if (h < 0) h += 360;
        return new OKLCH(lab.l, chroma, chroma < 1e-4 ? 0 : h);
    }

    public static string Hex(RGB8 c) => $"#{c.R:X2}{c.G:X2}{c.B:X2}";

    public static RGB8? ParseHex(string s)
    {
        var t = s.Trim();
        if (t.StartsWith('#')) t = t[1..];
        if (t.Length != 6 || !uint.TryParse(t, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var v)) return null;
        return RGB8.FromPacked(v);
    }

    /// True if black text reads better than white on `background` (OKLab lightness threshold).
    public static bool PrefersDarkText(RGB8 background) => Oklab(background).l > 0.62;
}
