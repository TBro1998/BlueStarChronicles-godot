"""Conservation assertions and OS working-set sampling for resident endurance tests."""
import ctypes
from ctypes import wintypes
import os


def assert_conserved(state, initial_total, residents):
    field = state['field']
    snapshot = field['snapshot']
    units = snapshot['units']
    assert field['online'], 'Field went offline while observers remained'
    assert set(state['residents']) == set(units) == set(residents), 'Resident roster changed'
    held = sum(u['cargo'] + int(u['reserved']) for u in units.values())
    escrow = snapshot['stock'] + snapshot['dropped'] + held
    assert escrow + snapshot['delivered'] == field['budget'], 'Escrow not conserved'
    assert state['inventory']['scrap'] == snapshot['delivered'], 'Committed delivery duplicated or lost'
    assert state['resources']['scrap'] + escrow + state['inventory']['scrap'] == initial_total, 'World resource total changed'
    return {'inventory': state['inventory']['scrap'], 'resources': state['resources']['scrap'],
            'budget': field['budget'], 'escrow': escrow, 'revision': field['revision'],
            'task_revision': field['task_revision'], 'cargo': held}


def working_set(pid):
    if os.name != 'nt':
        raise RuntimeError('Native working-set sampling currently requires Windows')

    class Counters(ctypes.Structure):
        _fields_ = [('cb', wintypes.DWORD), ('PageFaultCount', wintypes.DWORD)] + [
            (name, ctypes.c_size_t) for name in ['PeakWorkingSetSize', 'WorkingSetSize',
                'QuotaPeakPagedPoolUsage', 'QuotaPagedPoolUsage', 'QuotaPeakNonPagedPoolUsage',
                'QuotaNonPagedPoolUsage', 'PagefileUsage', 'PeakPagefileUsage']]

    kernel = ctypes.WinDLL('kernel32', use_last_error=True)
    psapi = ctypes.WinDLL('psapi', use_last_error=True)
    kernel.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.CloseHandle.argtypes = [wintypes.HANDLE]
    psapi.GetProcessMemoryInfo.argtypes = [wintypes.HANDLE, ctypes.POINTER(Counters), wintypes.DWORD]
    handle = kernel.OpenProcess(0x0400 | 0x0010, False, pid)
    if not handle: raise ctypes.WinError(ctypes.get_last_error())
    try:
        counters = Counters()
        counters.cb = ctypes.sizeof(counters)
        if not psapi.GetProcessMemoryInfo(handle, ctypes.byref(counters), counters.cb):
            raise ctypes.WinError(ctypes.get_last_error())
        return counters.WorkingSetSize
    finally:
        kernel.CloseHandle(handle)
