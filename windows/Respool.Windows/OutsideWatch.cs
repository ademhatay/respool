using System;
using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Interop;

namespace Respool.Windows;

/// <summary>
/// Watches clicks and Escape anywhere while the panel is shown, for the times the panel is not
/// the active window: a click outside its windows, and Escape with the pointer over it. Uses
/// low-level hooks, which Windows allows without asking; they run only while the panel is shown.
/// </summary>
public sealed class OutsideWatch : IDisposable
{
    private delegate IntPtr HookProc(int code, IntPtr message, IntPtr data);

    private const int MouseHookId = 14;     // WH_MOUSE_LL
    private const int KeyboardHookId = 13;  // WH_KEYBOARD_LL
    private const int LeftButtonDown = 0x0201;
    private const int RightButtonDown = 0x0204;
    private const int KeyDown = 0x0100;
    private const int Escape = 0x1B;

    private readonly Window[] _windows;
    private readonly Action _clickedOutside;
    private readonly Action _escapeOver;
    // Kept as fields so the collector cannot take them while Windows still calls them.
    private readonly HookProc _mouse;
    private readonly HookProc _keyboard;
    private IntPtr _mouseHook;
    private IntPtr _keyboardHook;

    /// <param name="windows">The windows that count as inside: the panel first, then its detail card.</param>
    public OutsideWatch(Window[] windows, Action clickedOutside, Action escapeOver)
    {
        _windows = windows;
        _clickedOutside = clickedOutside;
        _escapeOver = escapeOver;
        _mouse = OnMouse;
        _keyboard = OnKeyboard;
    }

    public void Start()
    {
        if (_mouseHook != IntPtr.Zero) return;
        var module = GetModuleHandle(null);
        _mouseHook = SetWindowsHookEx(MouseHookId, _mouse, module, 0);
        _keyboardHook = SetWindowsHookEx(KeyboardHookId, _keyboard, module, 0);
    }

    public void Stop()
    {
        if (_mouseHook != IntPtr.Zero) UnhookWindowsHookEx(_mouseHook);
        if (_keyboardHook != IntPtr.Zero) UnhookWindowsHookEx(_keyboardHook);
        _mouseHook = IntPtr.Zero;
        _keyboardHook = IntPtr.Zero;
    }

    public void Dispose() => Stop();

    private IntPtr OnMouse(int code, IntPtr message, IntPtr data)
    {
        var kind = message.ToInt32();
        if (code >= 0 && (kind == LeftButtonDown || kind == RightButtonDown))
        {
            // MSLLHOOKSTRUCT starts with the point, in screen pixels.
            var point = Marshal.PtrToStructure<Point32>(data);
            if (!IsInside(point, all: true)) _windows[0].Dispatcher.BeginInvoke(_clickedOutside);
        }
        return CallNextHookEx(IntPtr.Zero, code, message, data);
    }

    private IntPtr OnKeyboard(int code, IntPtr message, IntPtr data)
    {
        // KBDLLHOOKSTRUCT starts with the virtual key code. The active panel handles its own keys.
        if (code >= 0 && message.ToInt32() == KeyDown && Marshal.ReadInt32(data) == Escape
            && !_windows[0].IsActive && GetCursorPos(out var point) && IsInside(point, all: false))
        {
            _windows[0].Dispatcher.BeginInvoke(_escapeOver);
        }
        return CallNextHookEx(IntPtr.Zero, code, message, data);
    }

    /// <summary>Whether a screen point is over the panel, or, with <paramref name="all"/>, over any of its windows.</summary>
    private bool IsInside(Point32 point, bool all)
    {
        foreach (var window in all ? _windows : _windows[..1])
        {
            var handle = new WindowInteropHelper(window).Handle;
            if (handle == IntPtr.Zero || !window.IsVisible || !GetWindowRect(handle, out var rect)) continue;
            if (point.X >= rect.Left && point.X < rect.Right && point.Y >= rect.Top && point.Y < rect.Bottom) return true;
        }
        return false;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Point32 { public int X; public int Y; }

    [StructLayout(LayoutKind.Sequential)]
    private struct Rect32 { public int Left; public int Top; public int Right; public int Bottom; }

    [DllImport("user32.dll", SetLastError = true)]
    private static extern IntPtr SetWindowsHookEx(int id, HookProc callback, IntPtr module, uint thread);

    [DllImport("user32.dll", SetLastError = true)]
    private static extern bool UnhookWindowsHookEx(IntPtr hook);

    [DllImport("user32.dll")]
    private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);

    [DllImport("user32.dll")]
    private static extern bool GetCursorPos(out Point32 point);

    [DllImport("user32.dll")]
    private static extern bool GetWindowRect(IntPtr window, out Rect32 rect);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr GetModuleHandle(string? name);
}
