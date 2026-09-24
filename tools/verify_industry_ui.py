"""M4 normal-entry defense acceptance, using OS input and read-only SQL.

Start normal_entry_sandbox, claim/register/build/configure via normal menus,
then leave the owner in management mode scrolled to the production controls.
No inventory, life, event or player position is written by this runner.
"""
import argparse
import ctypes
from ctypes import wintypes
import json
from pathlib import Path
import subprocess
import sys
import time

from PIL import ImageGrab
from tools.go_backend import ROOT
from tools.native_game_input import windows
from tools.verify_construction_ui import assert_conserved


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runtime', required=True, type=Path)
    parser.add_argument('--output', required=True, type=Path)
    parser.add_argument('--start', type=int, nargs=2, default=[740, 358])
    args = parser.parse_args()
    runtime = json.loads(args.runtime.read_text())
    if not runtime['admission'].startswith('bsc-normal-') or not runtime['network'].startswith('bsc-normal-'):
        raise ValueError('Only isolated normal-entry sandboxes are supported')
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    owner, observer = runtime['clients'][:2]
    checks = []

    def state(label):
        raw = subprocess.check_output(['docker', 'exec', runtime['admission'], '/app/bsc-backend',
            'inspect', '--database', '/state/blocks/domain.sqlite3', '--query', 'SELECT state FROM colonies'], text=True, timeout=10)
        result = json.loads(json.loads(raw)[0][0])
        assert_conserved(result, 187526)
        (output / (label + '.json')).write_text(json.dumps(result, indent=2))
        return result

    def ui(pid, label, *options):
        subprocess.run([sys.executable, '-m', 'tools.native_game_input', '--pid', str(pid),
            '--screenshot', str(output / (label + '.png')), *map(str, options)], check=True, cwd=ROOT)

    before = state('before')
    assert before['inventory'].get('alloy', 0) >= 1 and before['industry']['defense']['status'] == 'ready'
    api = ctypes.WinDLL('user32')
    api.SetThreadDpiAwarenessContext.argtypes = [ctypes.c_void_p]
    api.SetThreadDpiAwarenessContext(ctypes.c_void_p(-4))
    api.GetClientRect.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.RECT)]
    api.ClientToScreen.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.POINT)]
    api.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
    api.GetForegroundWindow.restype = wintypes.HWND
    api.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
    hwnd = next(handle for handle, pid, _ in windows() if pid == owner)

    def screenshot(label):
        rect, origin = wintypes.RECT(), wintypes.POINT(0, 0)
        api.GetClientRect(hwnd, ctypes.byref(rect))
        api.ClientToScreen(hwnd, ctypes.byref(origin))
        image = ImageGrab.grab(bbox=(origin.x, origin.y, origin.x + rect.right, origin.y + rect.bottom), all_screens=True)
        image.save(output / (label + '.png'))
        return image.convert('RGB'), origin

    try:
        ui(owner, 'started', '--click', *args.start)
        ui(owner, 'action', '--move', 500, 450, '--key', 49)
        # Wider action camera exposes the approach lane before melee range.
        ui(owner, 'zoomed', '--move', 500, 450, '--wheel', -6)
        deadline, index = time.monotonic() + 25, 0
        while time.monotonic() < deadline:
            current = state(f'shot-{index}')
            if current['industry']['defense']['status'] != 'active': break
            foreground = wintypes.DWORD()
            api.GetWindowThreadProcessId(api.GetForegroundWindow(), ctypes.byref(foreground))
            if foreground.value != owner: raise RuntimeError('Owner is not foreground; refusing to click')
            image, origin = screenshot(f'aim-{index}')
            # Only the red enemy placeholder; exclude toolbar and health text.
            points = [(x, y) for y in range(185, image.height - 105) for x in range(310, image.width - 15)
                      if (lambda c: c[0] > 180 and c[1] < 150 and c[2] < 140)(image.getpixel((x, y)))]
            if points:
                x = round(sum(p[0] for p in points) / len(points))
                y = round(sum(p[1] for p in points) / len(points))
                api.SetCursorPos(origin.x + x, origin.y + y)
                packed = y << 16 | x
                api.PostMessageW(hwnd, 0x0200, 0, packed)
                time.sleep(.05)
                api.PostMessageW(hwnd, 0x0201, 1, packed)
                time.sleep(.05)
                api.PostMessageW(hwnd, 0x0202, 0, packed)
            index += 1
            time.sleep(1.05)
        final = state('result')
        assert final['industry']['defense']['status'] == 'won', 'Enemy was not defeated'
        checks.append('normal action input defeated the authoritative enemy')
        assert final['industry']['defense']['health'] == 0
        checks.append('enemy health reaches exactly zero; resource total conserved in every sample')
        ui(owner, 'owner-won')
        ui(observer, 'observer-won', '--move', 500, 450, '--key', 49)
        initial_alloy = final['inventory'].get('alloy', 0)
        deadline = time.monotonic() + 120
        while time.monotonic() < deadline:
            resumed = state('resumed-latest')
            if resumed['inventory'].get('alloy', 0) > initial_alloy: break
            time.sleep(1)
        else: raise TimeoutError('Production did not resume after defense')
        checks.append('resident production automatically resumes and delivers another product')
        result = {'passed': True, 'checks': checks, 'runtime': str(args.runtime)}
    except Exception as exc:
        result = {'passed': False, 'checks': checks, 'error': str(exc), 'runtime': str(args.runtime)}
        raise
    finally:
        (output / 'summary.json').write_text(json.dumps(result, indent=2))


if __name__ == '__main__':
    main()
