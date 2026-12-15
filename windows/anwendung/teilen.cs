using System;
using System.Windows;
using System.Windows.Interop;
using Windows.ApplicationModel.DataTransfer;
using Windows.Foundation;
using Windows.Storage;

namespace Exposure;

/// The Windows share sheet for a desktop window (DataTransferManager through its interop interface).
static class ShareSheet
{
    public static bool Show(Window owner, string file)
    {
        try
        {
            var hwnd = new WindowInteropHelper(owner).Handle;
            var dtm = DataTransferManagerInterop.GetForWindow(hwnd);
            TypedEventHandler<DataTransferManager, DataRequestedEventArgs>? handler = null;
            handler = async (sender, args) =>
            {
                sender.DataRequested -= handler;
                var deferral = args.Request.GetDeferral();
                try
                {
                    var f = await StorageFile.GetFileFromPathAsync(file);
                    args.Request.Data.Properties.Title = System.IO.Path.GetFileNameWithoutExtension(file);
                    args.Request.Data.SetStorageItems([f]);
                    args.Request.Data.SetBitmap(Windows.Storage.Streams.RandomAccessStreamReference.CreateFromFile(f));
                }
                finally { deferral.Complete(); }
            };
            dtm.DataRequested += handler;
            DataTransferManagerInterop.ShowShareUIForWindow(hwnd);
            return true;
        }
        catch { return false; }
    }
}
