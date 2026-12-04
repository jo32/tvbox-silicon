"""Python spiders as iPhone, iPad and Apple TV run them (Runtime/AppleRuntime/Native/ApplePython.c): one interpreter
imports host.py and calls `host.handle(json)` per request; it never runs `host.py --serve`. What the iOS build lacks
is taken away here first: the cryptography and cffi wheels, and starting processes (no fork/exec on iOS).
Protocol: one JSON request per stdin line; one JSON answer per stdout line, prefixed with "\\x02" so spider prints
on stdout never mix with answers."""
import builtins
import importlib.abc
import json
import os
import sys
import threading

MISSING = {'cryptography', 'cffi', '_cffi_backend'}


class _MissingOnIOS(importlib.abc.MetaPathFinder):
    def find_spec(self, name, path=None, target=None):
        if name.split('.')[0] in MISSING:
            raise ModuleNotFoundError(f"No module named '{name}' (not in Yingxia's iOS Python)", name=name)
        return None


sys.meta_path.insert(0, _MissingOnIOS())


def _refuse(*args, **kwargs):
    raise OSError(45, 'Operation not supported on iOS: apps cannot start processes')


for name in ('fork', 'forkpty', 'system', 'popen', 'execv', 'execve', 'execl', 'execle', 'execlp', 'execlpe', 'execvp', 'execvpe',
             'spawnl', 'spawnle', 'spawnlp', 'spawnlpe', 'spawnv', 'spawnve', 'spawnvp', 'spawnvpe', 'posix_spawn', 'posix_spawnp'):
    if hasattr(os, name):
        setattr(os, name, _refuse)
import subprocess  # noqa: E402

subprocess.Popen.__init__ = lambda self, *a, **k: _refuse()
subprocess._can_fork_exec = False
try:
    import multiprocessing.process  # noqa: E402
    multiprocessing.process.BaseProcess.start = lambda self: _refuse()
except Exception:
    pass

HOST = sys.argv[1]
sys.path[:0] = [HOST, os.path.join(HOST, 'site-packages')]
sys.dont_write_bytecode = True
real_stdout = sys.stdout
sys.stdout = sys.stderr  # the app's interpreter logs prints; they must not reach the answer channel
import host  # noqa: E402

lock = threading.Lock()


def answer(line):
    response = host.handle(line)
    with lock:
        real_stdout.write('\x02' + response.replace('\n', ' ') + '\n')
        real_stdout.flush()


for line in sys.stdin:
    if line.strip():
        threading.Thread(target=answer, args=(line,), daemon=True).start()
