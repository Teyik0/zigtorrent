import errno
import json
import os
from pathlib import Path
import signal
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import patch

import capture_validation as capture


class FailingWriter:
    def __init__(self, stream):
        self.stream = stream
        self.partial_written = False

    def write(self, data):
        if self.partial_written:
            raise OSError(errno.ENOSPC, "Injected disk full")
        self.partial_written = True
        return self.stream.write(data[:3])

    def close(self):
        self.stream.close()

    def fileno(self):
        return self.stream.fileno()


def running(pid):
    result = subprocess.run(["ps", "-p", str(pid), "-o", "stat="],
                            capture_output=True, text=True)
    return result.returncode == 0 and not result.stdout.strip().startswith("Z")


class CaptureTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="zt-capture-test-")
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.prefix = self.root / "capture"

    def run_python(self, source, timeout=3):
        return capture.capture(self.root, self.prefix,
                               [sys.executable, "-c", source], timeout)

    def status(self):
        return json.loads(Path(str(self.prefix) + "-status.json").read_text())

    def test_exact_logs_and_terminal_success(self):
        result = self.run_python("import os;os.write(1,b'out');os.write(2,b'err')")
        self.assertEqual(result["exit_code"], 0)
        self.assertTrue(result["logs_complete"])
        self.assertEqual(Path(str(self.prefix) + ".stdout.log").read_bytes(), b"out")
        self.assertEqual(Path(str(self.prefix) + ".stderr.log").read_bytes(), b"err")
        combined = Path(str(self.prefix) + ".log").read_bytes()
        self.assertIn(b"out", combined)
        self.assertIn(b"err", combined)
        self.assertEqual(self.status(), result)
        self.assertFalse(Path(str(self.prefix) + "-status.reserve").exists())
        self.assertFalse(Path(str(self.prefix) + "-status.pending.json").exists())

    def test_failed_test_retains_child_exit_separately(self):
        result = self.run_python("import sys;sys.exit(7)")
        self.assertEqual(result["exit_code"], 7)
        self.assertEqual(result["child_exit_code"], 7)
        self.assertTrue(result["logs_complete"])
        self.assertIsNone(result["capture_error"])

    def test_disk_full_preserves_partial_log_stops_child_and_records_failure(self):
        real_open = capture.open_log
        pidfile = self.root / "child.pid"
        source = ("import os,time;from pathlib import Path;"
                  f"Path({str(pidfile)!r}).write_text(str(os.getpid()));"
                  "os.write(1,b'original-output');time.sleep(30)")

        def open_log(path):
            stream = real_open(path)
            return FailingWriter(stream) if str(path).endswith(".stdout.log") else stream

        with patch.object(capture, "open_log", open_log):
            result = self.run_python(source)
        self.assertEqual(result["exit_code"], 74)
        self.assertEqual(result["capture_error"]["errno"], errno.ENOSPC)
        self.assertFalse(result["logs_complete"])
        self.assertNotEqual(result["child_exit_code"], 0)
        self.assertFalse(running(int(pidfile.read_text())))
        self.assertEqual(Path(str(self.prefix) + ".stdout.log").read_bytes(), b"ori")
        self.assertEqual(self.status(), result)

    def test_existing_failure_artifacts_are_never_overwritten(self):
        path = Path(str(self.prefix) + ".stdout.log")
        path.write_bytes(b"retained failure")
        with patch.object(capture.subprocess, "Popen") as spawn:
            with self.assertRaises(FileExistsError):
                self.run_python("print('new')")
            spawn.assert_not_called()
        self.assertEqual(path.read_bytes(), b"retained failure")

    def test_status_write_failure_cannot_report_success(self):
        with patch.object(capture, "terminal_status", side_effect=OSError(errno.ENOSPC, "full")):
            result = self.run_python("print('complete')")
        self.assertEqual(result["child_exit_code"], 0)
        self.assertEqual(result["exit_code"], 74)
        self.assertEqual(result["status_write_error"]["errno"], errno.ENOSPC)
        self.assertFalse(Path(str(self.prefix) + "-status.json").exists())

    def test_timeout_stops_descendant_even_if_it_ignores_termination(self):
        pidfile = self.root / "descendant.pid"
        descendant = "import signal,time;signal.signal(signal.SIGTERM,signal.SIG_IGN);time.sleep(30)"
        source = ("import subprocess,sys,time;from pathlib import Path;"
                  f"child=subprocess.Popen([sys.executable,'-c',{descendant!r}]);"
                  f"Path({str(pidfile)!r}).write_text(str(child.pid));time.sleep(30)")
        result = self.run_python(source, timeout=1)
        self.assertEqual(result["exit_code"], 124)
        self.assertTrue(result["timed_out"])
        self.assertFalse(result["logs_complete"])
        pid = int(pidfile.read_text())
        for _ in range(20):
            if not running(pid):
                break
            time.sleep(0.02)
        self.assertFalse(running(pid))
        self.assertEqual(self.status(), result)

    def test_failed_status_sync_never_publishes_canonical_success(self):
        with patch.object(capture.os, "fsync", side_effect=OSError(errno.ENOSPC, "full")):
            with self.assertRaises(OSError):
                capture.terminal_status(self.prefix, {"exit_code": 0})
        self.assertFalse(Path(str(self.prefix) + "-status.json").exists())
        self.assertTrue(Path(str(self.prefix) + "-status.pending.json").exists())

    @unittest.skipUnless(sys.platform == "darwin", "caffeinate is a macOS wrapper")
    def test_timeout_stops_child_through_the_real_caffeinate_wrapper(self):
        pidfile = self.root / "child.pid"
        source = ("import os,time;from pathlib import Path;"
                  f"Path({str(pidfile)!r}).write_text(str(os.getpid()));time.sleep(30)")
        command = ["caffeinate", "-i", sys.executable, "-c", source]
        result = capture.capture(self.root, self.prefix, command, 1)
        self.assertEqual(result["exit_code"], 124)
        self.assertFalse(running(int(pidfile.read_text())))
        self.assertEqual(self.status(), result)

    def test_termination_of_collector_stops_and_reaps_child(self):
        pidfile = self.root / "child.pid"
        source = ("import os,time;from pathlib import Path;"
                  f"Path({str(pidfile)!r}).write_text(str(os.getpid()));time.sleep(30)")
        program = Path(capture.__file__).resolve()
        command = [sys.executable, str(program), "--timeout-seconds", "30",
                   str(self.root), str(self.prefix), sys.executable, "-c", source]
        process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                                   start_new_session=True)
        try:
            for _ in range(100):
                if pidfile.exists() and pidfile.stat().st_size:
                    break
                self.assertIsNone(process.poll())
                time.sleep(0.02)
            self.assertTrue(pidfile.exists())
            os.kill(process.pid, signal.SIGTERM)
            output, error = process.communicate(timeout=5)
            self.assertEqual(process.returncode, 143, error)
            result = json.loads(output)
            self.assertEqual(result["interrupted_signal"], signal.SIGTERM)
            self.assertFalse(result["logs_complete"])
            self.assertFalse(running(int(pidfile.read_text())))
            self.assertEqual(self.status(), result)
        finally:
            if process.poll() is None:
                os.killpg(process.pid, signal.SIGKILL)
            process.communicate()
            if pidfile.exists() and pidfile.stat().st_size:
                pid = int(pidfile.read_text())
                if running(pid):
                    os.killpg(pid, signal.SIGKILL)


if __name__ == "__main__":
    unittest.main()
