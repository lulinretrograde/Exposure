using System;
using System.Collections.Generic;
using System.Linq;
using Exposure.Core;
using SkiaSharp;

namespace Exposure;

/// A raw capture plus the metadata the editor needs (scale for px/DIP, origin for repeat).
sealed class Capture
{
    public required SKImage Image;
    public double Scale = 1;
    public string Monitor = "";
    /// Captured rect in monitor-local physical pixels.
    public IntRect Rect;
    public string Mode = "area";
    public string SourceApp = "";
    public string SourceWindow = "";
}

/// One open shot: the document (annotations, backdrop) plus the pixels it refers to, with undo.
/// Tools change only this object; every output re-renders it at full resolution.
sealed class ShotSession
{
    public sealed record State(ShotDocument Document, SKImage Base, Dictionary<Guid, SKImage> Overlays);

    public ShotDocument Document;
    public SKImage Base { get; private set; }
    public Dictionary<Guid, SKImage> Overlays = [];
    PixelBuffer? pixelCache;
    readonly List<State> undoStack = [];
    readonly List<State> redoStack = [];
    public Action? OnChange;

    public ShotSession(SKImage image, double scale, string mode = "area", string app = "")
    {
        Base = image;
        Document = new ShotDocument(scale, image.Width, image.Height) { Mode = mode, SourceApp = app };
    }

    public ShotSession(Capture c) : this(c.Image, c.Scale, c.Mode, c.SourceApp)
    {
        Document.SourceWindow = c.SourceWindow;
    }

    public ShotSession(ShotDocument document, SKImage image, Dictionary<Guid, SKImage> overlays)
    {
        Document = document;
        Base = image;
        Overlays = overlays;
    }

    /// Pixels of the base image (lazy; invalidated by raster ops).
    public PixelBuffer Pixels => pixelCache ??= ImageUtil.ToPixels(Base);

    public (int w, int h) ImageSize => (Base.Width, Base.Height);

    // Undo

    State Snapshot() => new(Document.Clone(), Base, new Dictionary<Guid, SKImage>(Overlays));

    /// Records the current state, then applies `change`.
    public void Edit(Action<ShotSession> change)
    {
        var before = Snapshot();
        change(this);
        undoStack.Add(before);
        if (undoStack.Count > 200) undoStack.RemoveAt(0);
        redoStack.Clear();
        OnChange?.Invoke();
    }

    /// For drags: call at mouse-down, mutate freely, nothing else needed.
    public void Checkpoint()
    {
        undoStack.Add(Snapshot());
        redoStack.Clear();
    }

    /// Drops the last checkpoint when a gesture changed nothing.
    public void DiscardCheckpointIfUnchanged()
    {
        if (undoStack.Count == 0) return;
        var last = undoStack[^1];
        if (ReferenceEquals(last.Base, Base) && last.Document.Annotations.SequenceEqual(Document.Annotations) && last.Document.Backdrop == Document.Backdrop)
            undoStack.RemoveAt(undoStack.Count - 1);
    }

    public bool CanUndo => undoStack.Count > 0;
    public bool CanRedo => redoStack.Count > 0;

    public void Undo()
    {
        if (undoStack.Count == 0) return;
        var s = undoStack[^1];
        undoStack.RemoveAt(undoStack.Count - 1);
        redoStack.Add(Snapshot());
        Restore(s);
    }

    public void Redo()
    {
        if (redoStack.Count == 0) return;
        var s = redoStack[^1];
        redoStack.RemoveAt(redoStack.Count - 1);
        undoStack.Add(Snapshot());
        Restore(s);
    }

    void Restore(State s)
    {
        bool baseChanged = !ReferenceEquals(s.Base, Base);
        Document = s.Document.Clone();
        Base = s.Base;
        Overlays = new Dictionary<Guid, SKImage>(s.Overlays);
        if (baseChanged) pixelCache = null;
        OnChange?.Invoke();
    }

    // Annotation helpers

    public int IndexOf(Guid id) => Document.Annotations.FindIndex(a => a.Id == id);
    public Annotation? Find(Guid? id) => id is { } i ? Document.Annotations.Find(a => a.Id == i) : null;

    public void Replace(Guid id, Func<Annotation, Annotation> body)
    {
        int i = IndexOf(id);
        if (i >= 0) Document.Annotations[i] = body(Document.Annotations[i]);
    }

    // Raster operations (destructive on purpose: hidden content must not survive in the file)

    public void SetBase(SKImage image)
    {
        Base = image;
        Document.ImageWidth = image.Width;
        Document.ImageHeight = image.Height;
        pixelCache = null;
    }

    public void ApplyPixels(Action<PixelBuffer> body)
    {
        var p = Pixels.Clone();
        body(p);
        Base = ImageUtil.FromPixels(p);
        pixelCache = p;
    }

    public void Crop(IntRect r)
    {
        var rr = r.Clamped(Base.Width, Base.Height);
        if (rr.IsEmpty) return;
        SetBase(ImageUtil.Crop(Base, rr));
        var list = Document.Annotations;
        for (int i = 0; i < list.Count; i++) list[i] = list[i].Translate(-rr.X, -rr.Y);
    }

    public void Rotate(bool clockwise)
    {
        double w = Base.Width, h = Base.Height;
        // y-down image coordinates: clockwise (x, y) -> (h - y, x); counter-clockwise (x, y) -> (y, w - x).
        var t = clockwise ? new Affine(0, 1, -1, 0, h, 0) : new Affine(0, -1, 1, 0, 0, w);
        SetBase(ImageUtil.Rotated(Base, clockwise));
        var list = Document.Annotations;
        for (int i = 0; i < list.Count; i++) list[i] = list[i].Apply(t) with { StrokeWidth = list[i].StrokeWidth };
    }

    public void Resize(int width, int height)
    {
        if (width < 1 || height < 1) return;
        double sx = (double)width / Base.Width, sy = (double)height / Base.Height;
        SetBase(ImageUtil.Scaled(Base, width, height));
        var list = Document.Annotations;
        for (int i = 0; i < list.Count; i++) list[i] = list[i].Apply(Affine.Scale(sx, sy));
    }

    /// Merges overlays and annotations into the base image (the content rect becomes the new image).
    public void Rasterize()
    {
        var img = Renderer.Render(this, includeBackdrop: false);
        SetBase(img);
        Document.Annotations.Clear();
        Overlays.Clear();
    }

    /// Adds `image` below the current picture as an overlay object (Add Capture).
    public void Append(SKImage image, double scale)
    {
        var id = Guid.NewGuid();
        Overlays[id] = image;
        double factor = Document.PixelsPerPoint / Math.Max(scale, 0.01);
        double top = Document.ContentRect.MaxY + 16;
        var frame = new RectD(0, top, image.Width * factor, image.Height * factor);
        Document.Annotations.Add(Annotation.Make(new OverlayKind(id, frame, 1), RGBAColor.Palette[6], 0));
    }

    public bool HasOverlays => Document.Annotations.Any(a => a.Kind is OverlayKind);
}
