using System.Text;
using Exposure.Core;

// Minimal check runner. Optional argument: a substring to run only matching checks.

int failures = 0, ran = 0;
string? filter = args.FirstOrDefault();

void Check(string name, Action body)
{
    if (filter != null && !name.Contains(filter, StringComparison.OrdinalIgnoreCase)) return;
    ran++;
    try { body(); Console.WriteLine($"ok   {name}"); }
    catch (Exception e) { failures++; Console.WriteLine($"FAIL {name}: {e.Message}"); }
}

void Expect(bool cond, string msg = "", [System.Runtime.CompilerServices.CallerLineNumber] int line = 0)
{
    if (!cond) throw new Exception($"line {line}: {msg}");
}

bool Near(double a, double b, double eps) => Math.Abs(a - b) <= eps;

// Colour

Check("OKLCH of pure red matches CSS reference", () =>
{
    var c = ColorMath.Oklch(new RGB8(255, 0, 0));
    Expect(c.Css == "oklch(62.8% 0.258 29.2)", c.Css);
});
Check("WCAG black on white is 21:1", () => Expect(Near(ColorMath.WcagContrast(new(0, 0, 0), new(255, 255, 255)), 21, 0.01)));
Check("WCAG #777 on white ~4.48", () =>
{
    var v = ColorMath.WcagContrast(new(0x77, 0x77, 0x77), new(255, 255, 255));
    Expect(Near(v, 4.48, 0.02), $"{v}");
});
Check("APCA black on white ~106, white on black ~-108", () =>
{
    var a = ColorMath.ApcaContrast(new(0, 0, 0), new(255, 255, 255));
    var b = ColorMath.ApcaContrast(new(255, 255, 255), new(0, 0, 0));
    Expect(Near(a, 106.04, 0.1), $"{a}");
    Expect(Near(b, -107.88, 0.1), $"{b}");
});
Check("APCA #888 on white ~63", () =>
{
    var a = ColorMath.ApcaContrast(new(0x88, 0x88, 0x88), new(255, 255, 255));
    Expect(Near(a, 63.06, 0.2), $"{a}");
});
Check("hex round trip", () =>
{
    Expect(ColorMath.Hex(new(18, 52, 86)) == "#123456");
    Expect(ColorMath.ParseHex("#123456") == new RGB8(18, 52, 86));
});
Check("text colour choice", () =>
{
    Expect(ColorMath.PrefersDarkText(new(255, 220, 0)));
    Expect(!ColorMath.PrefersDarkText(new(20, 60, 200)));
});

// Image analysis

// White canvas with a red "button" at (40,30)-(80,50) containing white "text" pixels.
PixelBuffer ButtonImage()
{
    var b = new PixelBuffer(120, 90);
    b.FillRect(new IntRect(40, 30, 40, 20), new RGB8(220, 30, 30));
    b.FillRect(new IntRect(50, 38, 10, 3), new RGB8(255, 255, 255));
    return b;
}

Check("auto-adjust shrinks a loose selection onto the button", () =>
{
    var r = ImageAnalysis.AutoAdjust(ButtonImage(), new IntRect(20, 10, 90, 70));
    Expect(r == new IntRect(40, 30, 40, 20), $"{r}");
});
Check("auto-adjust grows a selection that cuts through the button", () =>
{
    var r = ImageAnalysis.AutoAdjust(ButtonImage(), new IntRect(30, 35, 30, 30));
    Expect(r == new IntRect(40, 30, 40, 20), $"{r}");
});
Check("auto-adjust inside a flat area trims onto the content there", () =>
{
    var r = ImageAnalysis.AutoAdjust(ButtonImage(), new IntRect(45, 35, 20, 8));
    Expect(r == new IntRect(50, 38, 10, 3), $"{r}");
});
Check("single-edge adjust touches only that edge", () =>
{
    var r = ImageAnalysis.AdjustEdge(ButtonImage(), new IntRect(20, 10, 90, 70), Edge.Top);
    Expect(r == new IntRect(20, 30, 90, 50), $"{r}");
});
Check("auto-adjust at the bottom image edge does not crash", () =>
{
    var b = new PixelBuffer(50, 40);
    b.FillRect(new IntRect(10, 20, 20, 20), new RGB8(0, 0, 0));
    var r = ImageAnalysis.AutoAdjust(b, new IntRect(0, 25, 50, 15));
    Expect(r.MaxY <= 40, $"{r}");
});
Check("balanced selection centres the content", () =>
{
    var r = ImageAnalysis.Balanced(ButtonImage(), new IntRect(30, 25, 60, 35));
    Expect(r == new IntRect(30, 20, 60, 40), $"{r}");
});
Check("ctrl-click picks the button", () =>
{
    var r = ImageAnalysis.ObjectBounds(ButtonImage(), 42, 32);
    Expect(r == new IntRect(40, 30, 40, 20), $"{r}");
});
Check("ruler measures the button height and outer distance", () =>
{
    var m = ImageAnalysis.Measure(ButtonImage(), 45, 40, Axis.Vertical, 8);
    Expect(m?.Length == 20 && m?.Start == 30, $"{m}");
    var w = ImageAnalysis.Measure(ButtonImage(), 45, 40, Axis.Horizontal, 8);
    Expect(w == new ImageAnalysis.Measurement(40, 50), $"{w}");
    var o = ImageAnalysis.Measure(ButtonImage(), 55, 39, Axis.Vertical, 8, outer: true);
    Expect(o == new ImageAnalysis.Measurement(30, 50), $"{o}");
});
Check("pipette: darkest pixel and linear average", () =>
{
    var b = new PixelBuffer(20, 20);
    b.SetPixel(11, 9, new RGB8(10, 10, 10));
    Expect(ImageAnalysis.DarkestNear(b, 10, 10) == new RGB8(10, 10, 10));
    var half = new PixelBuffer(2, 1);
    half.SetPixel(0, 0, new RGB8(0, 0, 0));
    // Linear-light mean of black and white is ~#BCBCBC, not #808080.
    Expect(ImageAnalysis.AverageColor(half, new IntRect(0, 0, 2, 1)) == new RGB8(188, 188, 188));
});
Check("contrast pair finds text on background", () =>
{
    var b = new PixelBuffer(40, 20);
    b.FillRect(new IntRect(5, 5, 6, 2), new RGB8(30, 30, 30));
    var p = ImageAnalysis.ContrastPair(b, new IntRect(0, 0, 40, 20));
    Expect(p?.text == new RGB8(30, 30, 30) && p?.background == new RGB8(255, 255, 255));
});

// Redaction

Check("erase on uniform background removes content", () =>
{
    var b = ButtonImage();
    Redaction.Erase(b, new IntRect(38, 28, 44, 24));
    Expect(ImageAnalysis.IsUniform(b, new IntRect(0, 0, 120, 90), 0));
});
Check("erase on a gradient interpolates", () =>
{
    var b = new PixelBuffer(100, 10);
    for (int x = 0; x < 100; x++) for (int y = 0; y < 10; y++) b.SetPixel(x, y, new RGB8((byte)(x * 2), 0, 0));
    b.FillRect(new IntRect(40, 2, 20, 6), new RGB8(0, 255, 0));
    Redaction.Erase(b, new IntRect(40, 2, 20, 6));
    Expect(b.Pixel(50, 5).DistanceTo(new RGB8(100, 0, 0)) <= 2, $"{b.Pixel(50, 5)}");
});
Check("erase on a busy background inpaints without leftovers", () =>
{
    var b = new PixelBuffer(60, 60);
    for (int x = 0; x < 60; x++) for (int y = 0; y < 60; y++) b.SetPixel(x, y, (x / 3 + y / 3) % 2 == 0 ? new RGB8(0, 0, 0) : new RGB8(255, 255, 255));
    b.FillRect(new IntRect(20, 20, 10, 10), new RGB8(0, 255, 0));
    Redaction.Erase(b, new IntRect(20, 20, 10, 10));
    bool clean = true;
    for (int x = 20; x < 30; x++) for (int y = 20; y < 30; y++) if (!(b.Pixel(x, y).G < 255 || b.Pixel(x, y).R > 0)) clean = false;
    Expect(clean);
});
Check("pixelate changes the region into blocks", () =>
{
    var b = ButtonImage();
    Redaction.Pixelate(b, new IntRect(40, 30, 40, 20), block: 10);
    Expect(b.Pixel(50, 38) == b.Pixel(51, 39), "block not uniform");
    Expect(b.Pixel(5, 5) == new RGB8(255, 255, 255), "outside changed");
});

// Stitching

// A synthetic "web page": rows with distinct patterns, sticky header (20 rows) and footer (10 rows).
PixelBuffer Page(int height)
{
    var b = new PixelBuffer(64, height);
    for (int y = 0; y < height; y++)
        for (int x = 0; x < 64; x++)
        {
            int v = (x * 7 + y * 13 + (y / 9) * 31 + (x / 5) * (y % 17)) % 251;
            b.SetPixel(x, y, new RGB8((byte)v, (byte)(v * 3 % 256), (byte)(y % 256)));
        }
    return b;
}
PixelBuffer Viewport(PixelBuffer p, int scroll, int h)
{
    var v = p.Rows(scroll, scroll + h);
    v.FillRect(new IntRect(0, 0, 64, 20), new RGB8(40, 40, 200));
    for (int x = 0; x < 64; x += 9) v.SetPixel(x, 5, new RGB8(255, 255, 255));
    v.FillRect(new IntRect(0, h - 10, 64, 10), new RGB8(10, 120, 10));
    return v;
}

Check("offset finder recovers scroll distance and sticky zones", () =>
{
    var p = Page(600);
    var off = Stitcher.FindOffset(new GrayFrame(Viewport(p, 0, 200)), new GrayFrame(Viewport(p, 87, 200)), expected: 90);
    Expect(off?.Dy == 87, $"{off}");
    Expect(off?.StaticTop == 20 && off?.StaticBottom == 10, $"{off}");
});
Check("offset finder reports 0 at end of page", () =>
{
    var a = Viewport(Page(300), 100, 200);
    Expect(Stitcher.FindOffset(new GrayFrame(a), new GrayFrame(a))?.Dy == 0);
});
Check("accumulator rebuilds the page with header once and footer once", () =>
{
    var p = Page(500);
    const int h = 200;
    var acc = new StitchAccumulator();
    var prev = Viewport(p, 0, h);
    acc.Start(prev);
    foreach (var s in new[] { 70, 140, 210, 280, 300 })
    {
        var f = Viewport(p, s, h);
        if (Stitcher.FindOffset(new GrayFrame(prev), new GrayFrame(f), expected: 70) is not { Dy: > 0 } off) continue;
        acc.Append(f, off);
        prev = f;
    }
    var o = acc.Assemble()!;
    Expect(o.Height == 20 + (490 - 20) + 10, $"height {o.Height}");
    Expect(o.Pixel(30, 250) == p.Pixel(30, 250), "content mismatch");
});
Check("upward stitching prepends", () =>
{
    var p = Page(500);
    const int h = 200;
    var acc = new StitchAccumulator(StitchAccumulator.Direction.Up);
    var prev = Viewport(p, 300, h);
    acc.Start(prev);
    foreach (var s in new[] { 230, 160 })
    {
        var f = Viewport(p, s, h);
        var off = Stitcher.FindOffset(new GrayFrame(f), new GrayFrame(prev), expected: 70)!.Value;
        acc.Append(f, off);
        prev = f;
    }
    var o = acc.Assemble()!;
    Expect(o.Height == 200 + 140, $"height {o.Height}");
    Expect(o.Pixel(30, 100) == p.Pixel(30, 160 + 100), "content mismatch");
});

// OCR layout

Check("OCR layout keeps lines, indentation and paragraphs", () =>
{
    var s = TextLayout.Compose([
        new("func", new RectD(0, 0, 40, 20)),
        new("a()", new RectD(50, 1, 30, 20)),
        new("return", new RectD(40, 25, 60, 20)),
        new("end", new RectD(0, 100, 30, 20)),
    ]);
    Expect(s == "func a()\n    return\n\nend", s);
});
Check("remove line breaks joins paragraphs and hyphenation", () =>
{
    var s = TextLayout.RemoveLineBreaks("Ein Bei-\nspiel mit\nUmbruch\n\nNeuer Absatz");
    Expect(s == "Ein Beispiel mit Umbruch\n\nNeuer Absatz", s);
});

// Naming, URL, S3

Check("timecode is fixed-length alphabetic and sortable", () =>
{
    var d0 = DateTimeOffset.FromUnixTimeSeconds(0).UtcDateTime;
    Expect(FileNaming.Timecode(d0) == "aaa");
    string a = FileNaming.Timecode(DateTimeOffset.FromUnixTimeSeconds(3718).UtcDateTime);
    string b = FileNaming.Timecode(DateTimeOffset.FromUnixTimeSeconds(86_399).UtcDateTime);
    Expect(a.Length == 3 && b == "zzz" && string.CompareOrdinal(a, b) < 0, $"{a} {b}");
});
Check("filename template", () =>
{
    var c = new FileNaming.Context { Date = DateTimeOffset.FromUnixTimeSeconds(1_658_102_400).UtcDateTime, Width = 10, Height = 20, App = "Safari/Web" };
    var n = FileNaming.Name("{app}-{date}-{timecode}-{width}x{height}", c);
    Expect(n == "Safari-Web-20220718-aaa-10x20", n);
});
Check("URL commands parse", () =>
{
    Expect(URLCommand.Parse("exposure://grab/fullscreen?then=save,pin") == new URLCommand.Grab(CaptureMode.Fullscreen, null, [AfterAction.Save, AfterAction.Pin]));
    Expect(URLCommand.Parse("exposure://grab/delayed=10") == new URLCommand.Grab(CaptureMode.Delayed, 10, []));
    Expect(URLCommand.Parse("exposure://grab/delayed") == new URLCommand.Grab(CaptureMode.Delayed, 3, []));
    Expect(URLCommand.Parse("exposure://grab/scrolling/reverse") == new URLCommand.Grab(CaptureMode.ScrollingReverse, null, []));
    Expect(URLCommand.Parse("exposure://load/clipboard") is URLCommand.LoadClipboard);
    Expect(URLCommand.Parse("other://grab/area") == null);
});
Check("SigV4 matches the AWS get-vanilla test vector", () =>
{
    var req = new PreparedRequest(new Uri("https://example.amazonaws.com/")) { Method = "GET" };
    SigV4.Sign(req, "AKIDEXAMPLE", "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY", "us-east-1", "service",
               DateTimeOffset.FromUnixTimeSeconds(1_440_938_160).UtcDateTime, includeContentHash: false);
    var auth = req.Headers["Authorization"];
    Expect(auth.EndsWith("Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31"), auth);
});
Check("S3 dotted bucket forces path style", () =>
{
    var c = new S3Config { Bucket = "shots.example.com", Endpoint = "https://s3.eu-central-1.amazonaws.com" };
    var u = c.ObjectURL("a b.png")?.AbsoluteUri;
    Expect(u == "https://s3.eu-central-1.amazonaws.com/shots.example.com/a%20b.png", u ?? "");
});

// Custom uploaders

Check("sxcu import and template functions", () =>
{
    const string json = """
    {"Version":"17.0.0","Name":"Example","DestinationType":"ImageUploader, FileUploader","RequestMethod":"POST",
     "RequestURL":"https://example.com/upload.php","Parameters":{"key":"abc"},"Headers":{"Authorization":"Basic {base64:user:pw}"},
     "Body":"MultipartFormData","Arguments":{"name":"{filename}"},"FileFormName":"file",
     "URL":"{json:files[0].url}","DeletionURL":"https://example.com/d/{json:files[0].id}","ErrorMessage":"{json:error}"}
    """;
    var u = CustomUploader.LoadSXCU(Encoding.UTF8.GetBytes(json));
    Expect(u.DisplayName == "Example" && u.Body == CustomUploader.BodyType.MultipartFormData);
    var req = u.MakeRequest([1, 2, 3], "shot.png", "image/png");
    Expect(req.Url.AbsoluteUri == "https://example.com/upload.php?key=abc", req.Url.AbsoluteUri);
    Expect(req.Headers["Authorization"] == "Basic dXNlcjpwdw==");
    var body = Encoding.UTF8.GetString(req.Body);
    Expect(body.Contains("name=\"name\"\r\n\r\nshot.png") && body.Contains("filename=\"shot.png\""), body);
    var r = u.Parse(Encoding.UTF8.GetBytes("""{"files":[{"url":"https://x.io/a.png","id":"q1"}]}"""), 200, new Dictionary<string, string>(), null, "shot.png");
    Expect(r == new CustomUploader.Result("https://x.io/a.png", null, "https://example.com/d/q1"), $"{r}");
    try
    {
        u.Parse(Encoding.UTF8.GetBytes("""{"error":"Too big"}"""), 413, new Dictionary<string, string>(), null, "a");
        throw new Exception("no error");
    }
    catch (CustomUploader.UploadException e) { Expect(e.Message == "Too big", e.Message); }
    var back = CustomUploader.LoadSXCU(u.ExportSXCU());
    Expect(back.Url == u.Url && back.Headers!["Authorization"] == u.Headers!["Authorization"], "export round trip");
});
Check("template: escapes, regex groups, headers, plain response", () =>
{
    var ctx = new TemplateContext { Response = """<a href="https://h.io/x">x</a>""", ResponseHeaders = new() { ["location"] = "https://loc.io/1" } };
    Expect(UploaderTemplate.Expand("""{regex:href="(.+)"|1}""", ctx) == "https://h.io/x");
    Expect(UploaderTemplate.Expand("""{regex:href="(?<url>[^"]+)"|url}""", ctx) == "https://h.io/x");
    Expect(UploaderTemplate.Expand("{header:Location}", ctx) == "https://loc.io/1");
    Expect(UploaderTemplate.Expand("""a\{b\}c""", ctx) == "a{b}c");
    Expect(UploaderTemplate.JsonValue("""{"data":{"link":"L","n":3}}""", "data.n") == "3");
    Expect(UploaderTemplate.XmlValue("<files><file><url>U</url></file></files>", "/files/file[1]/url") == "U");
    var r = CustomUploader.Presets[0].Parse(Encoding.UTF8.GetBytes("https://files.catbox.moe/abc.png\n"), 200, new Dictionary<string, string>(), null, "a");
    Expect(r.Url == "https://files.catbox.moe/abc.png");
});

// Model

Check("annotation rotation keeps geometry consistent", () =>
{
    var a = Annotation.Make(new RectKind(new RectD(10, 20, 30, 40)), RGBAColor.Palette[0], 4);
    // Rotate 90 degrees clockwise in a 100 x 200 image: (x, y) -> (H - y, x)
    a = a.Apply(new Affine(0, 1, -1, 0, 200, 0));
    Expect(a.Kind is RectKind { Rect: var r } && r == new RectD(140, 10, 40, 30), $"{a.Kind}");
});
Check("document JSON round trip", () =>
{
    var d = new ShotDocument(2, 100, 50)
    {
        Annotations = [Annotation.Make(new CounterKind(new PointD(5, 5), 3, null), RGBAColor.Palette[1], 3)],
        Backdrop = Backdrop.Presets[0],
    };
    var back = ShotDocument.FromJson(d.ToJson())!;
    Expect(back.ToJson() == d.ToJson() && back.Annotations[0] == d.Annotations[0] && back.Backdrop == d.Backdrop);
});
Check("content rect grows with annotations, capped", () =>
{
    var d = new ShotDocument(1, 100, 100) { Annotations = [Annotation.Make(new LineKind(PointD.Zero, new PointD(200, 50)), RGBAColor.Palette[0], 2)] };
    Expect(d.ContentRect.MaxX > 200);
    d.Annotations = [Annotation.Make(new LineKind(PointD.Zero, new PointD(99_999, 50)), RGBAColor.Palette[0], 2)];
    Expect(d.ContentRect.MaxX <= 100 + 6000);
});
Check("RDP simplification keeps corners", () =>
{
    var pts = Enumerable.Range(0, 11).Select(i => new PointD(i, 0)).Concat(Enumerable.Range(1, 10).Select(i => new PointD(10, i))).ToList();
    Expect(Geometry.Simplify(pts, 0.5).SequenceEqual([new PointD(0, 0), new PointD(10, 0), new PointD(10, 10)]));
});

Console.WriteLine(failures == 0 ? $"\nAll {ran} checks passed." : $"\n{failures} of {ran} checks FAILED.");
return failures == 0 ? 0 : 1;
