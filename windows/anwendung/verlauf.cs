using System;
using System.Collections.Generic;
using System.Collections.ObjectModel;
using System.IO;
using System.Linq;
using System.Text.Json;
using Exposure.Core;
using SkiaSharp;

namespace Exposure;

sealed record HistoryEntry
{
    public Guid Id { get; init; }
    public DateTime Date { get; init; }
    public string Mode { get; init; } = "";
    public string App { get; init; } = "";
    public int Width { get; init; }
    public int Height { get; init; }
    public string? SavedPath { get; init; }
    public string? UploadURL { get; init; }
}

/// Every shot is kept on disk as its document plus base pixels, so annotations stay editable when reopened.
/// Ring buffer: the oldest entries go once the count limit is reached.
sealed class HistoryStore
{
    public static readonly HistoryStore Shared = new();
    public const int Limit = 100;

    public readonly ObservableCollection<HistoryEntry> Entries = [];
    public readonly string Root = Path.Combine(Prefs.Folder, "History");
    string IndexPath => Path.Combine(Root, "index.json");

    HistoryStore()
    {
        Directory.CreateDirectory(Root);
        try { foreach (var e in JsonSerializer.Deserialize<List<HistoryEntry>>(File.ReadAllText(IndexPath)) ?? []) Entries.Add(e); } catch { }
    }

    public string Folder(Guid id) => Path.Combine(Root, id.ToString());
    public string ThumbnailPath(Guid id) => Path.Combine(Folder(id), "thumb.png");

    void SaveIndex()
    {
        var tmp = IndexPath + ".tmp";
        File.WriteAllText(tmp, JsonSerializer.Serialize(Entries.ToList()));
        File.Move(tmp, IndexPath, true);
    }

    static void WriteAtomic(string path, byte[] data)
    {
        var tmp = path + ".tmp";
        File.WriteAllBytes(tmp, data);
        File.Move(tmp, path, true);
    }

    /// Writes (or rewrites) the session. Cheap enough to call after every copy, save or upload.
    public void Store(ShotSession s)
    {
        try
        {
            var id = s.Document.Id;
            var dir = Folder(id);
            Directory.CreateDirectory(Path.Combine(dir, "overlays"));
            File.WriteAllText(Path.Combine(dir, "document.json"), s.Document.ToJson());
            WriteAtomic(Path.Combine(dir, "base.png"), ImageUtil.Png(s.Base));
            foreach (var (oid, img) in s.Overlays)
            {
                var p = Path.Combine(dir, "overlays", oid + ".png");
                if (!File.Exists(p)) WriteAtomic(p, ImageUtil.Png(img));
            }
            using (var full = Renderer.Render(s))
            {
                double scale = Math.Min(1, 320.0 / full.Width);
                using var t = ImageUtil.Scaled(full, Math.Max(1, (int)(full.Width * scale)), Math.Max(1, (int)(full.Height * scale)));
                WriteAtomic(ThumbnailPath(id), ImageUtil.Png(t));
            }
            var e = Entry(id) ?? new HistoryEntry { Id = id, Date = s.Document.Created, Mode = s.Document.Mode, App = s.Document.SourceApp };
            e = e with { Width = s.Base.Width, Height = s.Base.Height };
            int i = IndexOf(id);
            if (i >= 0) Entries[i] = e; else Entries.Insert(0, e);
            while (Entries.Count > Limit)
            {
                var last = Entries[^1];
                Entries.RemoveAt(Entries.Count - 1);
                try { Directory.Delete(Folder(last.Id), true); } catch { }
            }
            SaveIndex();
        }
        catch (IOException) { }
    }

    int IndexOf(Guid id)
    {
        for (int i = 0; i < Entries.Count; i++) if (Entries[i].Id == id) return i;
        return -1;
    }

    public HistoryEntry? Entry(Guid id) => Entries.FirstOrDefault(e => e.Id == id);

    public void Update(Guid id, Func<HistoryEntry, HistoryEntry> body)
    {
        int i = IndexOf(id);
        if (i < 0) return;
        Entries[i] = body(Entries[i]);
        SaveIndex();
    }

    public ShotSession? Load(Guid id)
    {
        var dir = Folder(id);
        try
        {
            var doc = ShotDocument.FromJson(File.ReadAllText(Path.Combine(dir, "document.json")));
            var img = SKImage.FromEncodedData(Path.Combine(dir, "base.png"));
            if (doc == null || img == null) return null;
            var overlays = new Dictionary<Guid, SKImage>();
            foreach (var a in doc.Annotations)
                if (a.Kind is OverlayKind o && SKImage.FromEncodedData(Path.Combine(dir, "overlays", o.ImageID + ".png")) is { } oi)
                    overlays[o.ImageID] = oi;
            return new ShotSession(doc, img, overlays);
        }
        catch { return null; }
    }

    public void Remove(Guid id)
    {
        int i = IndexOf(id);
        if (i >= 0) Entries.RemoveAt(i);
        try { Directory.Delete(Folder(id), true); } catch { }
        SaveIndex();
    }

    public void Clear()
    {
        foreach (var e in Entries) try { Directory.Delete(Folder(e.Id), true); } catch { }
        Entries.Clear();
        SaveIndex();
    }

    /// Steps through history from the newest entry: -1 = previous (older), +1 = next (newer).
    public ShotSession? Step(int dir, Guid? current)
    {
        if (Entries.Count == 0) return null;
        int i = current is { } c ? IndexOf(c) : -1;
        int next = i >= 0 ? i - dir : dir < 0 ? 0 : Entries.Count - 1;
        if (next < 0 || next >= Entries.Count) return null;
        return Load(Entries[next].Id);
    }
}
