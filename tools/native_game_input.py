"""Windows mouse/key automation for an explicitly identified standalone Godot window."""
import argparse
import ctypes
from ctypes import wintypes
import time
from PIL import ImageGrab


def windows():
    api = ctypes.WinDLL('user32', use_last_error=True)
    callback = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    api.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
    api.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    api.IsWindowVisible.argtypes = [wintypes.HWND]
    api.EnumWindows.argtypes = [callback, wintypes.LPARAM]
    result = []
    @callback
    def visit(hwnd, _):
        text = ctypes.create_unicode_buffer(512)
        api.GetWindowTextW(hwnd, text, 512)
        pid = wintypes.DWORD()
        api.GetWindowThreadProcessId(hwnd, ctypes.byref(pid))
        if api.IsWindowVisible(hwnd) and 'BlueStarChronicles' in text.value:
            result.append((int(hwnd), pid.value, text.value))
        return True
    api.EnumWindows(visit, 0)
    return result


def main():
    api = ctypes.WinDLL('user32')
    api.SetThreadDpiAwarenessContext.argtypes = [ctypes.c_void_p]
    api.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pid', type=int)
    parser.add_argument('--click', type=int, nargs=2)
    parser.add_argument('--key', type=int)
    parser.add_argument('--native-events', action='store_true', help='Send OS input to the foreground window, including native popups')
    parser.add_argument('--hold-seconds', type=float, default=.05, help='Hold a key before releasing (0.01–10 seconds)')
    parser.add_argument('--move', type=int, nargs=2, help='Move the real pointer within this client before input')
    parser.add_argument('--wheel', type=int, help='Signed wheel notches at the current pointer')
    parser.add_argument('--repeat', type=int, default=1)
    parser.add_argument('--text', help='Replace the focused edit field using foreground OS keyboard input (ASCII only)')
    parser.add_argument('--screenshot')
    args = parser.parse_args()
    if not .01 <= args.hold_seconds <= 10: parser.error('--hold-seconds must be 0.01..10')
    if args.key is not None and not 0 <= args.key <= 255: parser.error('--key must be a Windows virtual key')
    found = windows()
    if args.pid is None:
        print(found)
        return
    matches = [hwnd for hwnd, pid, _ in found if pid == args.pid]
    if len(matches) != 1: raise RuntimeError(f'Expected one visible window for PID {args.pid}')
    hwnd = matches[0]
    api = ctypes.WinDLL('user32', use_last_error=True)
    api.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
    api.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
    api.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.POINT)]
    api.SetForegroundWindow.argtypes = [wintypes.HWND]
    api.GetForegroundWindow.restype = wintypes.HWND
    api.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    api.AttachThreadInput.argtypes = [wintypes.DWORD, wintypes.DWORD, wintypes.BOOL]
    def target_is_foreground():
        foreground_pid = wintypes.DWORD()
        api.GetWindowThreadProcessId(api.GetForegroundWindow(), ctypes.byref(foreground_pid))
        return foreground_pid.value == args.pid

    foreground = api.GetForegroundWindow()
    foreground_thread = api.GetWindowThreadProcessId(foreground, None)
    current_thread = ctypes.WinDLL('kernel32').GetCurrentThreadId()
    attached = False
    if foreground_thread and foreground_thread != current_thread:
        attached = bool(api.AttachThreadInput(current_thread, foreground_thread, True))
    try:
        api.SetForegroundWindow(hwnd)
    finally:
        if attached: api.AttachThreadInput(current_thread, foreground_thread, False)
    time.sleep(.2)
    if not target_is_foreground():
        # Activate via the named client's title bar, never by sending keys to
        # whichever application happens to be foreground.
        api.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]
        api.GetWindowRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
        rect = wintypes.RECT()
        api.GetWindowRect(hwnd, ctypes.byref(rect))
        api.SetWindowPos(hwnd, -1, 0, 0, 0, 0, 0x0013)
        try:
            # Consecutive activation fallbacks must not become a title-bar
            # double click (which maximizes the window and invalidates input).
            time.sleep(api.GetDoubleClickTime() / 1000.0 + .05)
            api.SetCursorPos(rect.left + 120, rect.top + 12)
            api.mouse_event(0x0002, 0, 0, 0, 0)
            time.sleep(.05)
            api.mouse_event(0x0004, 0, 0, 0, 0)
            time.sleep(.2)
        finally:
            api.SetWindowPos(hwnd, -2, 0, 0, 0, 0, 0x0013)
    if not target_is_foreground():
        raise RuntimeError('Windows denied foreground activation; refusing input to an unfocused client')
    if args.move or args.click:
        x, y = args.click or args.move
        pointer = wintypes.POINT(x, y)
        api.ClientToScreen(hwnd, ctypes.byref(pointer))
        api.SetCursorPos(pointer.x, pointer.y)
        api.PostMessageW(hwnd, 0x0200, 0, (y << 16) | x)
        time.sleep(.1)
    for _ in range(args.repeat):
        if args.click:
            x, y = args.click
            packed = (y << 16) | x
            api.PostMessageW(hwnd, 0x0200, 0, packed)
            if args.native_events:
                api.mouse_event(0x0002, 0, 0, 0, 0)
                time.sleep(.05)
                api.mouse_event(0x0004, 0, 0, 0, 0)
            else:
                api.PostMessageW(hwnd, 0x0201, 1, packed)
                time.sleep(.05)
                api.PostMessageW(hwnd, 0x0202, 0, packed)
        if args.key is not None:
            scan = api.MapVirtualKeyW(args.key, 0)
            bits = 1 | (scan << 16)
            if args.native_events: api.keybd_event(args.key, scan, 0, 0)
            else: api.PostMessageW(hwnd, 0x0100, args.key, bits)
            try:
                time.sleep(args.hold_seconds)
            finally:
                if args.native_events: api.keybd_event(args.key, scan, 2, 0)
                else: api.PostMessageW(hwnd, 0x0101, args.key, bits | (1 << 30) | (1 << 31))
        if args.wheel:
            pointer = wintypes.POINT()
            api.GetCursorPos(ctypes.byref(pointer))
            api.PostMessageW(hwnd, 0x020A, ((args.wheel * 120) & 0xffff) << 16,
                             ((pointer.y & 0xffff) << 16) | (pointer.x & 0xffff))
        time.sleep(.2)
    if args.text is not None:
        if not args.text.isascii(): raise ValueError('Only ASCII field input is supported')
        if not target_is_foreground(): raise RuntimeError('Focus changed before typing')
        api.keybd_event(0x11, 0, 0, 0)
        api.keybd_event(0x41, 0, 0, 0)
        api.keybd_event(0x41, 0, 2, 0)
        api.keybd_event(0x11, 0, 2, 0)
        time.sleep(.1)
        for char in args.text:
            if not target_is_foreground(): raise RuntimeError('Focus changed while typing')
            code = api.VkKeyScanW(ord(char))
            if code == -1: raise ValueError('Unsupported keyboard character')
            if code & 0x100: api.keybd_event(0x10, 0, 0, 0)
            api.keybd_event(code & 255, 0, 0, 0)
            api.keybd_event(code & 255, 0, 2, 0)
            if code & 0x100: api.keybd_event(0x10, 0, 2, 0)
            time.sleep(.04)
    if args.screenshot:
        # Foreground activation may be denied by Windows; raise only this window
        # during capture so another test process cannot occlude the evidence.
        api.SetWindowPos.argtypes = [wintypes.HWND, wintypes.HWND, ctypes.c_int, ctypes.c_int, ctypes.c_int, ctypes.c_int, wintypes.UINT]
        api.SetWindowPos(hwnd, -1, 0, 0, 0, 0, 0x0013)
        time.sleep(.3)
        rect = wintypes.RECT()
        api.GetClientRect(hwnd, ctypes.byref(rect))
        origin = wintypes.POINT(0, 0)
        api.ClientToScreen(hwnd, ctypes.byref(origin))
        try:
            ImageGrab.grab(bbox=(origin.x, origin.y, origin.x + rect.right, origin.y + rect.bottom), all_screens=True).save(args.screenshot)
        finally:
            api.SetWindowPos(hwnd, -2, 0, 0, 0, 0, 0x0013)


if __name__ == '__main__':
    main()
