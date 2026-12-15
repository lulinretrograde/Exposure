# Exposure for Windows

The Windows port of Exposure: a screenshot tool in the notification area with capture modes, after-capture tasks, uploaders (S3 and ShareX-compatible `.sxcu`), a quick editor with annotation and redaction tools, and history.

## Build and run

Needs the .NET 11 SDK on Windows 10 (19041) or later.

```sh
dotnet build windows/anwendung                 # debug build of the app and the core
dotnet run --project windows/anwendung         # start it; the camera icon appears in the notification area
dotnet run --project windows/pruefungen        # core checks (the Windows counterpart of ExposureSelfTest)
dotnet run --project windows/pruefungen stitch # only checks whose name contains "stitch"
dotnet publish windows/anwendung -c Release -r win-x64 --self-contained false -o build/windows
```

## Layout

- `kern/`: the C# port of `ExposureCore`. Pure logic, no UI, same behaviour as the Swift code.
- `pruefungen/`: the self test over the core.
- `anwendung/`: the WPF app. Skia renders sessions (editor canvas and every export), WPF provides windows and controls with the Fluent theme.

## Differences from the Mac app

- Ctrl replaces Cmd and Alt replaces Option. Default shortcuts are Ctrl+Shift+1/2/7/8/9 and Ctrl+Shift+Alt+O.
- Screens are captured with GDI, windows with `PrintWindow`. Exposure's own floating windows are excluded from captures.
- Text recognition uses `Windows.Media.Ocr` with the installed language packs.
- The S3 secret lives in the Windows Credential Manager. Settings, history and uploaders are kept under `%LOCALAPPDATA%\Exposure`.
- At every start Exposure registers `exposure://`, `.sxcu` files and "Open with" for images for the current user (no admin rights needed).
