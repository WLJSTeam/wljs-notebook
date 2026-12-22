"""Process entry point. Only control messages travel through the pipe."""
import ctypes as c
import os
from pathlib import Path
import signal
import sys
import traceback

from interpreter import CellDisplayError, dispatch
from wxf import Reader, Writer


class RequestInterrupted(KeyboardInterrupt):
    """Uncaught host interrupts have their own response envelope."""


def watch_interrupts(event):
    # The Windows worker runs without a console. An inherited auto-reset
    # event wakes a listener which schedules SIGINT on Python's main thread.
    import _thread
    import threading

    kernel = c.WinDLL("kernel32", use_last_error=True)
    kernel.SetHandleInformation(c.c_void_p(event), 1, 0)
    wait = kernel.WaitForSingleObject
    wait.argtypes = [c.c_void_p, c.c_uint32]
    wait.restype = c.c_uint32

    def listen():
        while wait(event, 0xffffffff) == 0:
            _thread.interrupt_main()

    threading.Thread(target=listen, daemon=True, name="pyInterrupt").start()


def connect():
    if os.name == "nt":
        system, suffix = "Windows-x86-64", ".dll"
        pipe, source, target, size, event = map(int, sys.argv[1:])
        watch_interrupts(event)
    else:
        mac = sys.platform == "darwin"
        system = ("MacOSX" if mac else "Linux") + (
            "-ARM64" if os.uname().machine in ("arm64", "aarch64") else "-x86-64")
        suffix = ".dylib" if mac else ".so"
        pipe = source = target = 0
        size = int(sys.argv[1])

    path = Path(__file__).resolve().parents[1] / "LibraryResources" / system
    lib = c.CDLL(str(path / ("bridge" + suffix)))
    ptr = c.c_void_p
    lib.connect_worker.argtypes = [c.POINTER(ptr), c.POINTER(ptr), c.c_uint64,
                                   c.c_size_t, c.c_size_t, c.c_size_t]
    lib.connect_worker.restype = lib.receive_request.restype = c.c_uint64
    lib.send_result.argtypes = [c.c_uint64]
    src, dst = ptr(), ptr()
    capacity = lib.connect_worker(c.byref(src), c.byref(dst), size, pipe, source, target)
    if not capacity:
        raise RuntimeError("Cannot map shared buffers")
    view = c.pythonapi.PyMemoryView_FromMemory
    view.argtypes = [ptr, c.c_ssize_t, c.c_int]
    view.restype = c.py_object
    # CPython PyBUF_READ and PyBUF_WRITE. These mappings live until process exit.
    return lib, view(src, capacity, 0x100), view(dst, capacity, 0x200)


def respond(source, target):
    reader = Reader(source)
    writer = Writer(target, reader.views)
    try:
        result = dispatch(reader.read())
        return writer.write(["ok", result])
    except RequestInterrupted:
        raise
    except BaseException as exc:
        try:
            if isinstance(exc, CellDisplayError):
                cause = exc.__cause__
                message = "".join(traceback.format_exception(type(cause), cause, cause.__traceback__))
                return writer.write(["error", message, exc.args[0]])
            return writer.write(["error", traceback.format_exc()])
        except BufferError:
            return writer.write(["error", "Result or traceback exceeds BufferSize"])


def main():
    lib, source, target = connect()
    sys.argv[:] = ["<pyExec>"]
    active = False

    def interrupt(signum, frame):
        nonlocal active
        if active and lib.interrupt_pending():
            active = False
            raise RequestInterrupted()

    signal.signal(signal.SIGINT, interrupt)
    if lib.send_result(0):
        return
    while (length := lib.receive_request()):
        # A signal can arrive before receive_request returns, or after the
        # reply has been sent. Check the shared ID on entry as well as wakeup.
        try:
            active = True
            interrupt(None, None)
            size = respond(source[:length], target)
            active = False
        except RequestInterrupted:
            active = False
            size = Writer(target).write(["interrupted", None])
        if lib.send_result(size):
            return


if __name__ == "__main__":
    main()
