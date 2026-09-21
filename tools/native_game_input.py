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
    parser.add_argument('--repeat', type=int, default=1)
    parser.add_argument('--screenshot')
    args = parser.parse_args()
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
    api.SetForegroundWindow(hwnd)
    time.sleep(.2)
    for _ in range(args.repeat):
        if args.click:
            x, y = args.click
            packed = (y << 16) | x
            api.PostMessageW(hwnd, 0x0200, 0, packed)
            api.PostMessageW(hwnd, 0x0201, 1, packed)
            time.sleep(.05)
            api.PostMessageW(hwnd, 0x0202, 0, packed)
        if args.key is not None:
            api.PostMessageW(hwnd, 0x0100, args.key, 0)
            time.sleep(.05)
            api.PostMessageW(hwnd, 0x0101, args.key, 0)
        time.sleep(.2)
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
