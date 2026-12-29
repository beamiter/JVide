#!/usr/bin/env python3
"""Exercise the real launcher with isolated argv probes and Vim."""
import base64
import hashlib
import json
import os
import pty
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
HOSTS = ("forge", "anvil", "ember", "frost", "aether")
PROFILE_INIT = "execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)"


def match_record(*lines):
    text = "\n".join(lines) + "\n"
    return f"{len(lines):06x}" + hashlib.sha256(text.encode()).hexdigest()[:16]


class Launcher(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="jvide-launch-")
        self.addCleanup(self.temp.cleanup)
        top = Path(self.temp.name)
        self.checkout = top / "JVide | # 空格"
        self.bin = top / "bin"
        self.home = top / "home"
        self.cwd = top / "my workspace"
        for directory in (self.bin, self.home, self.cwd, self.checkout / "utils"):
            directory.mkdir(parents=True)
        self.profile = self.checkout / ".vimrc"
        self.profile.touch()
        cli = self.checkout / "utils/jvide"
        shutil.copy2(ROOT / "utils/jvide", cli)
        self.link = self.bin / "jvide"
        self.link.symlink_to(cli)
        self.source = self.cwd / "测试 | $(touch BAD) #.py"
        self.source.write_text("one\n中文 x\n")
        self.env = {"HOME": str(self.home), "DISPLAY": ":fixture", "LANG": "C.UTF-8",
                    "PATH": f"{self.bin}:{Path(sys.executable).parent}:/usr/bin:/bin"}
        for name in (*HOSTS, "vim"):
            self.probe(self.bin / name)

    def probe(self, path):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("""#!/usr/bin/env python3
import os, sys, json
env = {k:os.getenv(k) for k in ('JTERM_VIM9_VIMRC','VIMINIT','JVIDE_OPEN_AT')}
env.update((k,v) for k,v in os.environ.items() if k.startswith(('JTERM_VIM9_', 'JTERM_JVIDE_', 'JVIDE_')))
result = [sys.argv, os.getcwd(), env]
if '+call JVideOpenDiagnostics()' in sys.argv:
    import hashlib
    ttys = [os.isatty(fd) for fd in range(3)]
    result.extend([ttys, None if ttys[0] else hashlib.sha256(sys.stdin.buffer.read()).hexdigest()])
print(json.dumps(result))
""")
        path.chmod(0o700)

    def invoke(self, *args, ok=True):
        proc = subprocess.run([self.link, *args], env=self.env, cwd=self.cwd,
                              text=True, capture_output=True, timeout=10, check=False)
        self.assertFalse((self.cwd / "BAD").exists())
        self.assertEqual(proc.returncode == 0, ok, proc.stderr)
        return json.loads(proc.stdout) if ok else proc.stderr

    def tty(self, *args, stdin=True, stdout=True, payload=None, status=0):
        # Exercise isatty() on both descriptors. Each probe writes a single
        # short line, small enough to fit in the PTY until the child exits.
        master, slave = pty.openpty()
        try:
            source = slave if stdin else subprocess.DEVNULL
            proc = subprocess.run([self.link, *args], env=self.env, cwd=self.cwd,
                                  stdin=source if payload is None else None, input=payload,
                                  stdout=slave if stdout else subprocess.PIPE,
                                  stderr=subprocess.PIPE, timeout=12, check=False)
            self.assertEqual(proc.returncode, status, proc.stderr)
            self.assertFalse((self.cwd / "BAD").exists())
            if status:
                return proc.stderr
            os.set_blocking(master, False)
            return os.read(master, 4096) if stdout else proc.stdout
        finally:
            os.close(slave)
            os.close(master)

    def test_plain_shell_keeps_vim_here_with_a_display_on_all_five_hosts(self):
        self.env.update(JTERM_VIM9_AUTO_GUI="0", WAYLAND_DISPLAY="wayland-fixture")
        for host in HOSTS:
            for suffix in ("", "-kitty"):
                with self.subTest(host=host, suffix=suffix):
                    self.env["TERM_PROGRAM"] = host.upper() + suffix
                    argv, cwd, env = json.loads(self.tty(self.source.name + ":2:4"))
                    self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                                            "+call cursor(2, 4)", "+normal! zvzz", "--", str(self.source)])
                    self.assertEqual(cwd, str(self.cwd))
                    self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
                    self.assertIsNone(env["JVIDE_OPEN_AT"])
        for streams in ({"stdin": False}, {"stdout": False}):
            self.assertEqual(json.loads(self.tty(".", **streams))[0][1], "--ide")
        self.assertEqual(json.loads(self.tty("--host", "anvil"))[0][1], "--ide")
        self.assertEqual(json.loads(self.tty("--workspace"))[0], [str(self.bin / "aether"), str(self.cwd)])
        self.env["JVIDE_HOST"] = "frost"
        self.assertEqual(json.loads(self.tty("."))[0][:2], [str(self.bin / "frost"), "--ide"])

    def test_local_desktop_offer_preserves_user_routing_and_stays_child_local(self):
        self.env.update(JTERM_JVIDE_TUI="title-v1", JTERM_JVIDE_BACKGROUND="light")
        for host in HOSTS:
            self.env["TERM_PROGRAM"] = host + "-kitty"
            argv, _, env = json.loads(self.tty(self.source.name))
            self.assertEqual(argv[0], str(self.bin / "vim"))
            self.assertEqual(env["JTERM_JVIDE_TUI"], "title-v1")
            self.assertEqual(env["JTERM_JVIDE_BACKGROUND"], "light")
        self.assertIn(b"Current shell aether", self.tty("--doctor"))
        self.assertIn(b"Shell background light", self.tty("--doctor"))
        for mode in (["--terminal"], ["--workspace"], ["--host", "forge"]):
            env = json.loads(self.tty(*mode))[2]
            self.assertNotIn("JTERM_JVIDE_TUI", env)
            self.assertNotIn("JTERM_JVIDE_BACKGROUND", env)
        for key in ("TMUX", "STY", "ZELLIJ", "SSH_CLIENT", "VIM_TERMINAL", "JTERM_VIM9_AUTO_GUI"):
            self.env[key] = "1"
            self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
            del self.env[key]
        self.env["JTERM_JVIDE_TUI"] = "title-v2"
        self.assertNotIn(b"Shell background", self.tty("--doctor"))
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        self.env.update(JTERM_JVIDE_TUI="title-v1", JTERM_VIM9_HOST_SOCKET="s",
                        JTERM_VIM9_HOST_TOKEN="test", JTERM_VIM9_FRONTEND="f", JTERM_VIM9_SHIM_DIR="dir")
        self.assertIn("JTERM_VIM9_HOST_SOCKET", json.loads(self.tty("."))[2])
        self.assertNotIn("JTERM_VIM9_HOST_SOCKET", json.loads(self.tty("--tui"))[2])

    def test_plain_shell_needs_an_explicit_terminal_signal_or_tui(self):
        self.env.update(TERM_PROGRAM="anvil", JTERM_VIM9_AUTO_GUI="1")
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        self.env.pop("JTERM_VIM9_AUTO_GUI")
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        for flag in ("false", "off"):
            self.env["JTERM_VIM9_AUTO_GUI"] = flag
            self.assertEqual(json.loads(self.tty("."))[0][0], str(self.bin / "vim"))
        self.env["TERM_PROGRAM"] = "other"
        self.assertEqual(json.loads(self.tty("."))[0][1], "--ide")
        self.env.update(JTERM_VIM9_HOST_SOCKET="fixture", JTERM_VIM9_HOST_TOKEN="private-test",
                        JTERM_VIM9_SHIM_DIR="shim", JTERM_VIM9_FRONTEND="host", JTERM_VIM9_AUTO_GUI="1")
        for args in ((), ("--here",)):
            argv, _, env = json.loads(self.tty(*args))
            self.assertEqual(argv[0], str(self.bin / "vim"))
            self.assertEqual(env["JTERM_VIM9_FRONTEND"], "host")
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "1")
        self.env["JVIDE_HOST"] = "frost"
        argv, _, env = json.loads(self.tty("--tui", "--literal", "--", "--terminal"))
        self.assertEqual(argv[-2:], ["--", str(self.cwd / "--terminal")])
        self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
        self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)

    def test_view_hands_off_only_a_literal_file_and_position_to_a_fresh_pty(self):
        self.env.update(JTERM_VIM9_HOST_SOCKET="old", JTERM_VIM9_ROOT="old", JVIDE_OPEN_AT="old",
                        JTERM_VIM9_TOKEN="old", JTERM_JVIDE_TUI="title-v1", JTERM_JVIDE_BACKGROUND="dark")
        file = self.cwd / "-x ' $(touch BAD) #.py:9:3"
        file.write_text("a\n中文 x\n")
        for host in HOSTS:
            argv, cwd, env = self.invoke("--host", host, "--view", "--at", "2:4", "--", file.name)
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(argv, [str(self.bin / host), "--no-restore", "--working-directory", cwd,
                                    "--execute", str(self.bin / "vim"), "-N", "-u", str(self.profile),
                                    "-R", "-n", "-i", "NONE", "--cmd", "let g:jvide_terminal_view = 1",
                                    "+setlocal readonly nomodifiable noswapfile",
                                    "+call cursor(2, 4)", "+normal! zvzz", "--", str(file)])
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
            self.assertIsNone(env["JVIDE_OPEN_AT"])
            self.assertFalse(any("old" in (value or "") for value in env.values()))
            self.assertNotIn("JTERM_JVIDE_TUI", env)
            self.assertNotIn("JTERM_JVIDE_BACKGROUND", env)
        argv, _, _ = self.invoke("--view", self.source.name + ":2:7")
        self.assertEqual(argv[-4:], ["+call cursor(2, 7)", "+normal! zvzz", "--", str(self.source)])
        for args in (["."], ["missing"], ["--terminal"], ["--tui"], ["--split", "a", "b"],
                     ["--at", "2:0", self.source.name], [self.source.name, self.source.name]):
            self.invoke("--view", *args, ok=False)

    def test_terminal_window_uses_a_literal_directory_and_drops_native_bootstrap(self):
        directory = self.cwd / "-项目 | # :2"
        directory.mkdir()
        self.env.update(JTERM_VIM9_VIMRC="old", VIMINIT=PROFILE_INIT, JVIDE_OPEN_AT="stale",
                        JTERM_VIM9_ROOT="old", JTERM_VIM9_ADDR="old", JTERM_VIM9_TOKEN="private-test",
                        JTERM_VIM9_HOST_SOCKET="old", JTERM_VIM9_HOST_TOKEN="private-test",
                        JTERM_VIM9_CONFIG="old", JTERM_VIM9_FRONTEND="old", JTERM_VIM9_SHIM_DIR="old")
        for host in HOSTS:
            argv, cwd, env = self.invoke("--host", host, "--terminal", "--", directory.name)
            self.assertEqual(argv, [str(self.bin / host), "--terminal", "--", str(directory)])
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(env, {"JTERM_VIM9_VIMRC": None, "VIMINIT": None, "JVIDE_OPEN_AT": None,
                                   "JTERM_VIM9_AUTO_GUI": "0"})
        self.env["VIMINIT"] = "personal setting"
        self.env["JVIDE_HOST"] = "ember"
        local = self.checkout / "target/terminals/ember/current/ember"
        self.probe(local)
        argv, _, env = self.invoke("--terminal")
        self.assertEqual(argv, [str(local), "--terminal", "--", str(self.cwd)])
        self.assertEqual(env["VIMINIT"], "personal setting")
        self.assertIsNone(env["JTERM_VIM9_VIMRC"])
        for path in ("", self.source.name, self.source.name + ":2", "no-such-directory"):
            self.invoke("--terminal", path, ok=False)
        for modes in (("--terminal", "--workspace"), ("--terminal", "--here"), ("--terminal", "--tui"),
                      ("--tui", "--workspace"), ("--tui", "--here"), ("--tui", "--host", "forge"),
                      ("--here", "--host", "frost"), ("--tui", "--setup-debug"), ("--terminal", "--setup-debug")):
            self.invoke(*modes, ok=False)

    def test_tui_resolves_a_relative_vim_before_entering_the_project(self):
        self.env["PATH"] = os.path.relpath(self.bin, self.cwd) + ":" + self.env["PATH"]
        project = self.cwd / "项目:15"
        project.mkdir()
        argv, cwd, _ = self.invoke("--tui", project.name)
        self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile)])
        self.assertEqual(cwd, str(project))

    def test_layout_flags_force_tui_and_keep_each_path_literal(self):
        self.env.update(JVIDE_HOST="frost", JTERM_VIM9_HOST_TOKEN="private-test",
                        JTERM_VIM9_FRONTEND="host", JTERM_VIM9_AUTO_GUI="1", JVIDE_OPEN_AT="old")
        for flag, option in (("--vsplit", "-O"), ("--split", "-o"), ("--tabs", "-p")):
            argv, _, env = self.invoke(flag, "--", self.source.name + ":2:4", "-n", "+quit")
            self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile), option,
                                    "+call JVideOpenLayout([[2, 4], [0, 0], [0, 0]])", "--",
                                    str(self.source), str(self.cwd / "-n"), str(self.cwd / "+quit")])
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
            self.assertIsNone(env["JVIDE_OPEN_AT"])
            self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)
        literal = self.source.name + ":2:4"
        args = ("--tui", "--split", "--literal", "--", literal, "--host")
        expected = ["-o", "+call JVideOpenLayout([[0, 0], [0, 0]])", "--",
                    str(self.cwd / literal), str(self.cwd / "--host")]
        self.assertEqual(self.invoke(*args)[0][4:], expected)
        (self.cwd / literal).touch()
        self.assertEqual(self.invoke(*[a for a in args if a != "--literal"])[0][4:], expected)
        for bad in (("--split",), ("--tabs", "a"), ("a", "b"), ("--vsplit", "a", "."),
                    ("--split", "a", self.source.name + ":0"), ("--split", "--tabs", "a", "b"),
                    ("--host", "forge", "--vsplit", "a", "b")):
            self.invoke(*bad, ok=False)
        for flag in ("--terminal", "--here", "--workspace", "--setup-debug"):
            self.invoke(flag, "--split", "a", "b", ok=False)

    def test_tui_file_arguments_and_automatic_routing(self):
        self.env.update(JTERM_VIM9_AUTO_GUI="0", JTERM_VIM9_HOST_TOKEN="old", JVIDE_OPEN_AT="old")
        args = ("--", "-n", "+quit", self.source.name + ":2:4")
        expected = [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                    '+call JVideOpenArguments({"2": [2, 4]})', "--",
                    str(self.cwd / "-n"), str(self.cwd / "+quit"), str(self.source)]
        self.assertEqual(self.invoke("--tui", *args)[0], expected)
        for host in HOSTS:
            with self.subTest(host=host):
                self.env["TERM_PROGRAM"] = host + "-kitty"
                argv, cwd, env = json.loads(self.tty(*args))
                self.assertEqual(argv, expected)
                self.assertEqual(cwd, str(self.cwd))
                self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
                self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)
                self.assertIsNone(env["JVIDE_OPEN_AT"])
        literal = self.source.name + ":2:4"
        self.assertEqual(self.invoke("--tui", "--literal", *args)[0][4:],
                         ["--", str(self.cwd / "-n"), str(self.cwd / "+quit"), str(self.cwd / literal)])
        for mode in (("--here",), ("--host", "frost"), ("--terminal",), ("--workspace",)):
            self.invoke(*mode, "a", "b", ok=False)
        for bad in (("a", "."), (".", "a"), ("a", self.source.name + ":0"), ("a", "b\n")):
            self.invoke("--tui", *bad, ok=False)

    def diagnostics(self, data, *args, payload=None):
        argv, cwd, env, ttys, digest = json.loads(self.tty(*args, payload=payload))
        self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                                "--cmd", "let g:jvide_diagnostic_cwd = getcwd()",
                                "+call JVideOpenDiagnostics()", "-"])
        self.assertEqual(cwd, str(self.cwd))
        # Vim reads the log from stdin and uses stderr for the keyboard.
        self.assertEqual(ttys, [False, True, True])
        self.assertEqual(digest, hashlib.sha256(data).hexdigest())
        return env

    def test_diagnostics_stays_in_each_terminal_and_isolates_the_log(self):
        self.env.update(JVIDE_HOST="frost", JTERM_JVIDE_TUI="title-v1", JTERM_JVIDE_BACKGROUND="light",
                        JTERM_VIM9_AUTO_GUI="1", JTERM_VIM9_VIMRC="old", VIMINIT=PROFILE_INIT,
                        JTERM_VIM9_ROOT="old", JTERM_VIM9_ADDR="old", JTERM_VIM9_TOKEN="private-test",
                        JTERM_VIM9_CONFIG="old", JTERM_VIM9_FRONTEND="old", JTERM_VIM9_SHIM_DIR="old",
                        JTERM_VIM9_HOST_SOCKET="old", JTERM_VIM9_HOST_TOKEN="private-test",
                        JVIDE_OPEN_AT="old", JVIDE_MATCH_LENGTHS="old", JVIDE_MATCH_RANGES="old",
                        JVIDE_HUNK_DIGESTS="old")
        # Both a source and a log with a location-like suffix exist.
        log = self.cwd / (self.source.name + ":2:4")
        data = f"\x1b[31m{self.source.name}:2:4: error: 私有信息\x1b[0m\r\n:!touch BAD".encode()
        log.write_bytes(data)
        for host in HOSTS:
            self.env["TERM_PROGRAM"] = host + "-kitty"
            for source, payload in ((log.name, None), ("-", data)):
                with self.subTest(host=host, source=source):
                    env = self.diagnostics(data, "--diagnostics", source, payload=payload)
                    self.assertEqual(env, {"JTERM_VIM9_VIMRC": None, "VIMINIT": None, "JVIDE_OPEN_AT": None,
                                           "JTERM_VIM9_AUTO_GUI": "0", "JVIDE_HOST": "frost",
                                           "JTERM_JVIDE_TUI": "title-v1", "JTERM_JVIDE_BACKGROUND": "light"})

    def test_diagnostics_distinguishes_literal_names_from_stdin(self):
        self.env["VIMINIT"] = "personal setting"
        for path in ("-", "--terminal"):
            (self.cwd / path).write_bytes(b"log on disk")
        for args in (("--diagnostics", "./-"), ("--diagnostics=--terminal",)):
            env = self.diagnostics(b"log on disk", "--tui", *args, payload=b"unrelated stdin")
            self.assertEqual(env["VIMINIT"], "personal setting")
        self.diagnostics(b"piped log", "--diagnostics", "-", payload=b"piped log")

    def test_diagnostics_enforces_byte_and_line_limits_on_files_and_stdin(self):
        limit = 2 * 1024 * 1024
        log = self.cwd / "build.log"
        cases = [(b"x" * limit, None), (b"x" * (limit + 1), b"2 MiB"),
                 (b"", b"non-empty"), (b" \t\r\n", b"non-empty"),
                 (b"x\0y", b"plain text"), (b"VimCrypt~03!test", b"plain text"),
                 (b"\xef\xbb\xbfVimCrypt~03!test", b"plain text")]
        for eol in (b"\n", b"\r\n", b"\r"):
            line = b"x" + eol
            cases.extend([(line * 2000, None), (line * 1999 + b"x", None),
                          (line * 2000 + eol, b"2000 lines"), (line * 2000 + b"x", b"2000 lines")])
        for data, reason in cases:
            log.write_bytes(data)
            for source, payload in ((log.name, None), ("-", data)):
                with self.subTest(source=source, size=len(data), ending=data[-4:]):
                    if reason is None:
                        self.diagnostics(data, "--diagnostics", source, payload=payload)
                    else:
                        error = self.tty("--diagnostics", source, payload=payload, status=2)
                        self.assertIn(reason, error)

    def test_diagnostics_requires_a_terminal_and_a_regular_log_or_pipe(self):
        (self.cwd / "link").symlink_to(self.source)
        os.mkfifo(self.cwd / "fifo")
        for source in ("link", "fifo", ".", "missing"):
            with self.subTest(source=source):
                self.tty("--diagnostics", source, status=2)
        self.assertIn(b"Pipe build output", self.tty("--diagnostics", "-", status=2))
        self.assertIn(b"interactive terminal", self.exported("--diagnostics", "-", payload=b"x", status=2))
        self.assertIn(b"interactive terminal", self.exported("--diagnostics", self.source, status=2))

    def test_diagnostics_rejects_conflicting_inputs_and_modes(self):
        self.tty("--diagnostics", status=2)
        for extra in (("--here",), ("--workspace",), ("--terminal",), ("--host", "anvil"), ("--literal",),
                      ("--split",), ("--at", "1:2"), ("--doctor",), ("--setup-debug",), ("--session", "test"),
                      ("--last-session",), ("--version",), ("--completion", "bash"), ("--files-from", "-"),
                      ("--locations-from", "-"), ("--review-from", "-"), ("--rg-json", "-"), ("--grep", "x"),
                      ("--git-changes",), ("--print-paths",), ("--null",), (self.source.name,)):
            with self.subTest(extra=extra):
                self.tty("--diagnostics", self.source, *extra, status=2)

    def test_file_list_keeps_order_spaces_locations_and_literal_names(self):
        self.env.update(JVIDE_HOST="frost", JTERM_VIM9_HOST_TOKEN="old", JVIDE_OPEN_AT="old")
        paths = self.home / "file list.txt"
        point = self.source.name + ":2:4"
        paths.write_bytes(f"\r\n{point}\r\n space \n--host\n+quit\n\n{point}".encode())
        argv, cwd, env = self.invoke("--files-from", paths)
        self.assertEqual(cwd, str(self.cwd))
        self.assertEqual(argv, [str(self.bin / "vim"), "-N", "-u", str(self.profile),
                                '+call JVideOpenArguments({"0": [2, 4], "4": [2, 4]})', "--",
                                str(self.source), str(self.cwd / " space "), str(self.cwd / "--host"),
                                str(self.cwd / "+quit"), str(self.source)])
        self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
        self.assertNotIn("JTERM_VIM9_HOST_TOKEN", env)
        self.assertIsNone(env["JVIDE_OPEN_AT"])
        paths.write_bytes(f"{point}\0\0{self.source}\0".encode())
        argv, _, _ = self.invoke("--tui", "--vsplit", "--null", "--files-from", paths, "--literal")
        self.assertEqual(argv[4:], ["-O", "+call JVideOpenLayout([[0, 0], [0, 0]])", "--",
                                    str(self.cwd / point), str(self.source)])

    def test_file_list_rejects_invalid_records_and_conflicting_options(self):
        paths = self.cwd / "files"
        self.invoke("--files-from", paths, ok=False)
        for data, reason in ((b"", "non-empty"), (b"\r\n\n", "non-empty"), (b".", "directories"),
                             (b"a\n.", "Path 2"), (b"a\0b", "--null for NUL"),
                             (f"a\n{self.source}:0".encode(), "Path 2")):
            with self.subTest(data=data):
                paths.write_bytes(data)
                self.assertIn(reason, self.invoke("--files-from", paths, ok=False))
        with paths.open("wb") as stream:
            stream.truncate(os.sysconf("SC_ARG_MAX") + 1)
        self.assertIn("too large", self.invoke("--files-from", paths, ok=False))
        paths.write_text(self.source.name)
        for flags in (("--host", "anvil"), ("--here",), ("--terminal",), ("--workspace",),
                      ("--doctor",), ("--setup-debug",), ("--at", "1:1"), ("--tabs",), (".",)):
            with self.subTest(flags=flags):
                self.invoke("--files-from", paths, *flags, ok=False)
        self.invoke("--null", self.source.name, ok=False)
        paths.write_text("a\nb\0")
        self.invoke("--files-from", paths, "-0", ok=False)

    def printed(self, *args, payload=b"", status=0):
        return self.exported("--print-paths", *args, payload=payload, status=status)

    def locations(self, *args, payload=b"", status=0):
        return self.exported("--print-locations", *args, payload=payload, status=status)

    def exported(self, *args, payload=b"", status=0):
        result = subprocess.run([self.link, *args], env=self.env, cwd=self.cwd,
                                input=payload, capture_output=True, timeout=15)
        self.assertEqual(result.returncode, status, result.stderr)
        self.assertFalse((self.cwd / "BAD").exists())
        if status == 2:
            self.assertEqual(result.stdout, b"")
            return result.stderr
        self.assertEqual(result.stderr, b"")
        return result.stdout

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_search_roundtrip_preserves_ranges_and_checks_even_unmatched_lines(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.source.write_bytes("文 hit hit\r\nBEGIN\r\nEND\r\ntail secret".encode())
        flags = ("--grep", "hit|BEGIN\\r?\\nEND", "--multiline", "--lines", "1:3")
        data = self.exported("--print-review", *flags)
        self.assertNotIn(b"secret", data)
        self.assertNotIn(b"BEGIN", data)
        document = json.loads(data)
        self.assertEqual(document["kind"], "search")
        self.assertEqual(document["files"], [[self.source.name, hashlib.sha256(self.source.read_bytes()).hexdigest()]])
        self.assertEqual([row[:5] for row in document["items"]],
                         [[0, 1, 5, 1, 3], [0, 1, 9, 1, 3], [0, 2, 1, 2, 0]])
        direct = self.invoke(*flags)
        reopened = json.loads(self.tty("--review-from", "-", payload=data))
        self.assertEqual(reopened, direct)
        saved = self.home / "review.json"
        saved.write_bytes(data)
        self.assertEqual(self.invoke("--review-from", saved, "--tabs"), self.invoke(*flags, "--tabs"))
        self.assertEqual(self.invoke("--review-from", saved, "--lines", "1:2", "--skip-per-file", "1"),
                         self.invoke(*flags, "--exclude-lines", "3", "--skip-per-file", "1"))
        self.assertIn("no locations", self.invoke("--review-from", saved, "--lines", "2", ok=False))
        self.source.write_bytes(self.source.read_bytes().replace(b"tail", b"edit"))
        self.assertIn("stale", self.invoke("--review-from", saved, ok=False))
        self.assertEqual(self.exported("--print-review", "--grep", "absent", status=1), b"")
        # rg ignores the leading BOM but counts a final bare CR as text.
        self.source.write_bytes("\ufeff中文 hit hit\r".encode())
        data = self.exported("--print-review", "--grep", "hit")
        self.assertEqual([r[2] for r in json.loads(data)["items"]], [8, 12])
        saved.write_bytes(data)
        self.assertEqual(self.invoke("--review-from", saved), self.invoke("--grep", "hit"))
        self.source.write_bytes(b"hello\r\n")
        for search in [("--grep", "$"), ("--grep", r"\n", "--multiline")]:
            saved.write_bytes(self.exported("--print-review", *search))
            self.assertEqual(json.loads(saved.read_bytes())["items"][0][2:5], [7, 1, 0])
            self.assertEqual(self.invoke("--review-from", saved), self.invoke(*search))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_summary_counts_covered_lines_without_disclosing_source_text(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.source.write_bytes("文 hit hit\r\nBEGIN\r\nEND\r\nsecret".encode())
        flags = ("--grep", "hit|BEGIN\\r?\\nEND", "--multiline")
        original = self.exported("--print-review", *flags)
        summary = self.exported("--print-summary", *flags)
        counts = dict(items=3, positions=3, start_lines=2, repeated_lines=1, covered_lines=3, deletion_anchors=0)
        self.assertEqual(json.loads(summary), dict(format="jvide-summary-1", kind="search",
                                                  totals=dict(files=1, **counts),
                                                  files=[dict(path=self.source.name, **counts)]))
        self.assertEqual(summary, self.exported("--review-from", "-", "--print-summary", payload=original))
        self.assertIn(b"review", self.exported("--review-from", "-", "--print-summary", payload=summary, status=2))
        self.assertEqual(self.exported("--print-summary", "--grep", "absent", status=1), b"")
        self.source.write_bytes(self.source.read_bytes().replace(b"secret", b"edited"))
        self.assertIn(b"stale", self.exported("--print-summary", "--review-from", "-", "--items", "1",
                                              payload=original, status=2))

    def test_review_summary_uses_the_final_order_and_verifies_excluded_paths(self):
        other = self.cwd / os.fsdecode(b"a:\xff")
        other.write_text("one\n")
        a = self.match_event(self.source, 1, 0, 1)
        b = self.match_event(self.source, 1, 0, 3)
        c = self.match_event(self.source, 2, 3, 6)
        event = json.loads(self.match_event(other, 1, 1, 2))
        event["data"]["path"] = {"bytes": base64.b64encode(os.fsencode(other.name)).decode("ascii")}
        d = json.dumps(event).encode("ascii") + b"\n"
        data = b"".join([a, d, b, c, d])
        direct = self.exported("--print-summary", "--rg-json", "-", payload=data)
        original = self.exported("--print-review", "--rg-json", "-", payload=data)
        self.assertEqual(direct, self.exported("--print-summary", "--review-from", "-", payload=original))
        value = json.loads(direct)
        self.assertEqual([row["path"] for row in value["files"]], [self.source.name, other.name])
        self.assertEqual(value["totals"], dict(files=2, items=5, positions=3, start_lines=3,
                                               repeated_lines=2, covered_lines=3, deletion_anchors=0))
        saved = self.home / "review"
        saved.write_bytes(original)
        pair = ("--review-from", saved, "--review-from", "-", "--review-op", "intersect")
        args = (*pair, "--unique-items", "--sort-review", "asc", "--slice-by", "file", "--slice=-2:",
                "--limit-per-file", "1")
        result = json.loads(self.exported("--print-summary", *args, payload=original))
        self.assertEqual([row["path"] for row in result["files"]], [other.name, self.source.name])
        self.assertEqual(result["totals"], dict(files=2, items=2, positions=2, start_lines=2,
                                                repeated_lines=0, covered_lines=2, deletion_anchors=0))
        self.assertEqual(self.exported("--print-summary", "--review-from", saved, "--slice", "6", status=1), b"")
        other.write_text("stale\n")
        self.assertIn(b"stale", self.exported("--print-summary", "--review-from", saved, "--items", "1", status=2))

    def test_review_summary_excludes_editor_options_and_other_exports(self):
        for extra in ((), ("--git-changes", "--print-locations"), ("--rg-json", "-", "--print-review"),
                      ("--git-changes", "--print-paths"), ("--grep", "x", "--tui"),
                      ("--review-from", "snapshot.json", "--doctor"), ("--git-changes", "--tabs")):
            self.assertIn(b"--print-summary", self.exported("--print-summary", *extra, status=2))
        self.assertIn(b"--null", self.exported("--print-summary", "--grep", "hit", "-0", status=2))

    def test_review_merge_remaps_files_and_exports_only_selected_items(self):
        second = self.cwd / " 文件:3"
        second.write_text("one\n")

        def event(path, length):
            row = {"path": {"text": path.name}, "lines": {"text": "one\n"}, "line_number": 1,
                   "submatches": [{"start": 0, "end": length, "match": {"text": "one"[:length]}}]}
            return json.dumps({"type": "match", "data": row}).encode() + b"\n"

        first = event(self.source, 3)
        other = event(second, 3)
        short = event(self.source, 1)
        export = ("--print-review", "--rg-json", "-")
        left = self.home / "left"
        right = self.home / "right"
        left.write_bytes(self.exported(*export, payload=first + other))
        right.write_bytes(self.exported(*export, payload=other + short + first))
        pair = ("--review-from", left, "--review-from", right)
        combined = first + other + other + short + first
        self.assertEqual(self.exported("--print-review", *pair), self.exported(*export, payload=combined))
        self.assertEqual(self.invoke(*pair), json.loads(self.tty("--rg-json", "-", payload=combined)))
        args = ("--review-from", left, "--review-from", "-", "--unique-items")
        self.assertEqual(self.exported("--print-review", *args, payload=right.read_bytes()),
                         self.exported(*export, payload=first + other + short))
        self.assertEqual(self.printed(*pair, "--items", "2:", "-0"),
                         os.fsencode(second.name + "\0" + self.source.name + "\0"))
        self.assertEqual(self.locations(*pair, "--items", "2:3", "--items", "3:4", "--exclude-items", "4", "-0"),
                         os.fsencode(second.name + ":1:1\0") * 2)
        # Numbers address the full input before filtering. After removing
        # duplicates, per-file paging sees each distinct range exactly once.
        filters = ("--items", "2:", "--glob", "*.py", "--unique-items", "--skip-per-file", "1")
        self.assertEqual(self.exported("--print-review", *pair, *filters), self.exported(*export, payload=first))
        self.assertEqual(self.invoke(*pair, "--unique-items", "--skip-per-file", "1"),
                         json.loads(self.tty("--rg-json", "-", payload=short)))
        subset = self.home / "subset"
        subset.write_bytes(self.exported("--print-review", *pair, "--items", "2"))
        self.assertEqual(subset.read_bytes(), self.exported(*export, payload=other))
        self.source.write_text("outdated\n")
        self.assertEqual(self.locations("--review-from", subset), os.fsencode(second.name + ":1:1\n"))
        for option in ("--print-review", "--print-paths", "--print-locations"):
            self.assertEqual(self.exported(option, "--review-from", subset, "--exclude-items", ":1", status=1), b"")
            self.assertIn(b"stale", self.exported(option, *pair, "--items", "2", status=2))

    @staticmethod
    def match_event(path, line, start, end):
        text = path.read_text().splitlines(keepends=True)[line - 1]
        match = text.encode()[start:end].decode()
        row = {"path": {"text": path.name}, "lines": {"text": text}, "line_number": line,
               "submatches": [{"start": start, "end": end, "match": {"text": match}}]}
        return json.dumps({"type": "match", "data": row}).encode() + b"\n"

    def test_review_grouping_and_stable_order_before_paging(self):
        second = self.cwd / "a:01"
        second.write_text("one\n")

        later = self.match_event(self.source, 2, 3, 6)
        early = self.match_event(self.source, 2, 0, 3)
        first = self.match_event(self.source, 1, 0, 3)
        short = self.match_event(self.source, 1, 0, 1)
        other = self.match_event(second, 1, 0, 1)

        def review(data):
            return self.exported("--print-review", "--rg-json", "-", payload=data)

        saved = self.home / "saved"
        saved.write_bytes(review(later + first + other))
        right = review(early + other + short + first)
        args = ("--review-from", saved, "--review-from", "-")
        for flags, expected in (
                (("--unique-by", "file"), later + other),
                (("--unique-by", "file", "--keep-last"), other + first),
                (("--unique-by", "line", "--items", "2:", "--exclude-items", "2"), other + early + short),
                (("--unique-by", "line", "--sort-review", "asc"), other + first + later),
                (("--unique-by", "position", "--keep-last"), later + early + other + first),
                (("--unique-items", "--keep-last"), later + early + other + short + first),
                (("--unique-by", "item", "--sort-review", "desc"), later + early + first + short + other),
                (("--sort-review", "asc", "--skip-per-file", "1", "--limit-per-file", "1"), other + short)):
            with self.subTest(flags=flags):
                self.assertEqual(self.exported("--print-review", *args, *flags, payload=right), review(expected))
        self.assertEqual(self.tty(*args, "--unique-by", "line", "--keep-last", "--sort-review", "asc",
                                  payload=right), self.tty("--rg-json", "-", payload=other + first + early))
        for flags in (("--unique-by", "file", "--unique-items"), ("--keep-last",),
                      ("--unique-by", "path"), ("--sort-review", "reverse")):
            self.invoke("--review-from", saved, *flags, ok=False)
        self.source.write_text("changed\n")
        self.assertIn(b"stale", self.exported("--print-review", *args, "--items", "3", "--unique-by", "file",
                                              "--sort-review", "desc", payload=right, status=2))

    def test_review_compare_tracks_membership_separately_from_row_counts(self):
        second = self.cwd / "a:01"
        second.write_text("one\n")

        short = self.match_event(self.source, 1, 0, 1)
        long = self.match_event(self.source, 1, 0, 3)
        early = self.match_event(self.source, 2, 0, 3)
        late = self.match_event(self.source, 2, 3, 6)
        other = self.match_event(second, 1, 0, 1)

        def review(data):
            return self.exported("--print-review", "--rg-json", "-", payload=data)

        left, right = self.home / "left", self.home / "right"
        left.write_bytes(review(short + early + early + other))
        right.write_bytes(review(other + long + late))
        pair = ("--review-from", left, "--review-from", right)
        third = review(other + short)
        triple = (*pair, "--review-from", "-")
        for inputs, flags, expected in (
                (pair, ("--review-op", "intersect"), other + other),
                (pair, ("--review-op", "subtract"), short + early + early),
                (pair, ("--review-op", "xor", "--compare-by", "position"), early + early + late),
                (pair, ("--review-op", "intersect", "--compare-by", "line", "--unique-by", "line",
                        "--keep-last", "--sort-review", "desc"), late + long + other),
                (pair, ("--repeated-by", "item", "--unique-items"), early + other),
                (pair, ("--single-by", "position"), late),
                (pair, ("--repeated-by", "file", "--items", "2:6", "--exclude-items", "4"), early + early + long),
                (triple, ("--review-op", "xor"), early + early + other + other + long + late + other),
                (triple, ("--review-op", "intersect", "--compare-by", "position", "--single-by", "item"), long),
                (triple, ("--review-op", "subtract", "--repeated-by", "line", "--skip-per-file", "1"), early),
                (triple, ("--review-op", "intersect", "--compare-by", "file", "--items", "1:8"), other + other + other)):
            with self.subTest(flags=flags):
                data = self.exported("--print-review", *inputs, *flags, payload=third if inputs == triple else b"")
                self.assertEqual(data, review(expected))
        self.assertEqual(self.invoke(*pair, "--review-op", "subtract", "--compare-by", "position"),
                         json.loads(self.tty("--rg-json", "-", payload=early + early)))
        self.assertEqual(self.locations(*pair, "--single-by", "position", "-0"), os.fsencode(self.source.name + ":2:4\0"))
        for option in ("--print-review", "--print-locations", "--print-paths"):
            self.assertEqual(self.exported(option, *triple, "--review-op", "intersect", "--items", ":7",
                                           payload=third, status=1), b"")
        # An excluded input still needs to pass all worktree checks.
        second.write_text("outdated\n")
        self.assertIn(b"stale", self.exported("--print-review", *pair, "--review-op", "subtract",
                                              "--items", "1:3", status=2))

    def test_review_group_size_retains_whole_groups_in_input_order(self):
        other = self.cwd / "a:01"
        other.write_text("one\n")
        a = self.match_event(self.source, 1, 0, 1)
        b = self.match_event(self.source, 1, 0, 3)
        c = self.match_event(self.source, 2, 0, 3)
        d = self.match_event(self.source, 2, 3, 6)
        x = self.match_event(other, 1, 0, 1)

        def review(data):
            return self.exported("--print-review", "--rg-json", "-", payload=data)

        saved = self.home / "saved"
        saved.write_bytes(review(a + x + c + b))
        pair = ("--review-from", saved, "--review-from", "-")
        right = review(d + a)
        for flags, expected in (
                (("--group-size", "3"), a + b + a),
                (("--group-size", ":2"), x + c + d),
                (("--exclude-group-size", "1:02"), a + b + a),
                (("--group-by", "file", "--group-size", "5:"), a + c + b + d + a),
                (("--group-by", "position", "--group-size", "2:3"), a + b + a),
                (("--group-by", "item", "--group-size", "2:"), a + a),
                (("--group-size", "2", "--exclude-items", "1"), c + b + d + a),
                (("--review-op", "intersect", "--group-size", "2"), a + a),
                (("--group-size", "2:", "--unique-by", "line", "--keep-last", "--slice", "1"), d),
                (("--group-size", "3", "--skip-per-file", "1", "--limit-per-file", "1"), b),
                (("--group-size", "1:9223372036854775807"), a + x + c + b + d + a)):
            with self.subTest(flags=flags):
                result = self.exported("--print-review", *pair, *flags, payload=right)
                self.assertEqual(result, review(expected))
        self.assertEqual(self.tty(*pair, "--group-size", "2", payload=right),
                         self.tty("--rg-json", "-", payload=c + d))
        for option in ("--print-review", "--print-paths", "--print-summary", "--print-locations"):
            self.assertEqual(self.exported(option, *pair, "--group-size", "4:", payload=right, status=1), b"")
        other.write_text("changed\n")
        self.assertIn(b"stale", self.exported("--print-paths", *pair, "--group-size", "2:",
                                              payload=right, status=2))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_direct_group_size_before_paging_matches_reopened_review(self):
        self.init_changed_search("old\nskip\nold\n")
        self.source.write_text("中 hit hit\nskip\nhit\n")
        search = ("--grep", "hit", "--changed-lines")
        saved = self.home / "hits.json"
        saved.write_bytes(self.exported(*search, "--print-review"))
        group = ("--group-by", "file", "--group-size", "3:", "--skip-per-file", "1", "--limit-per-file", "1")
        for export in ("--print-review", "--print-locations", "--print-summary", "--print-paths"):
            direct = self.exported(*search, *group, export)
            self.assertEqual(direct, self.exported("--review-from", saved, *group, export))
        self.assertEqual(self.invoke(*search, *group), self.invoke("--review-from", saved, *group))
        self.assertEqual(self.exported(*search, "--group-size", "2", "--print-locations", "-0"),
                         b"".join(os.fsencode(f"{self.source.name}:1:{col}\0") for col in (5, 9)))
        self.assertEqual(self.exported(*search, "--lines", "1", *group, "--print-paths", status=1), b"")
        self.assertEqual(self.exported("--grep", "missing", "--group-size", "1", "--print-summary", status=1), b"")
        self.assertIn("selected no locations", self.invoke(*search, "--group-size", "4", ok=False))

    def test_direct_group_size_verifies_excluded_rows_and_mixed_paths(self):
        first = self.match_event(self.source, 1, 0, 1)
        second = self.match_event(self.source, 2, 0, 3)
        other = self.cwd / "other.txt"
        other.write_text("abc\n")
        third = self.match_event(other, 1, 0, 3)
        data = first + third + second + first
        args = ("--rg-json", "-", "--group-by", "file", "--exclude-group-size", "1")
        saved = self.exported("--rg-json", "-", "--print-review", payload=data)
        self.assertEqual(self.exported(*args, "--print-paths", "-0", payload=data),
                         os.fsencode(self.source.name) + b"\0")
        self.assertEqual(self.tty(*args, payload=data), self.tty("--rg-json", "-", payload=first + second + first))
        other.write_text("xyz\n")
        self.assertIn(b"stale", self.exported(*args, "--print-locations", payload=data, status=2))
        # Direct input checks candidates after path filtering. A saved
        # review always verifies every original file before filtering.
        skip = ("--exclude-path", other.name, "--print-paths")
        self.assertEqual(self.exported(*args, *skip, payload=data), os.fsencode(self.source.name + "\n"))
        self.assertIn(b"stale", self.exported("--review-from", "-", *args[2:], *skip, payload=saved, status=2))
        self.assertIn(b"5000", self.exported(*args, "--print-paths", payload=first * 5001, status=2))

    def test_review_group_size_validation_precedes_io(self):
        for spec in ("", "0", "0:", ":0", ":", "1:0", "1::", "1:2:3", "-1", "+1", "2:1", "1.2",
                     "odd", " 2", "1\n", "２", "9223372036854775808", "9" * 5000):
            error = self.invoke("--review-from", "missing", "--group-size=" + spec, ok=False)
            self.assertIn("argument --group-size:", error)
        for flags in (("--group-by", "file"), ("--group-size", "2", "--group-by", "path"),
                      ("--group-size", "2", "--single-by", "item"),
                      ("--exclude-group-size", "2:", "--repeated-by", "file"),
                      ("--group-size", "2", "--exclude-group-size", "3")):
            self.assertIn("--group", self.invoke("--review-from", "missing", *flags, ok=False))
        for flags in (("--group-size", "1"), ("--group-by", "line"), ("--exclude-group-size", "2:"),
                      ("--last-session", "--group-size", "1")):
            self.assertIn("require --review-from", self.invoke(*flags, ok=False))

    def test_review_slice_in_presentation_order_before_per_file_paging(self):
        second = self.cwd / "a:01"
        second.write_text("one\n")
        a = self.match_event(self.source, 1, 0, 1)
        b = self.match_event(self.source, 1, 0, 3)
        c = self.match_event(self.source, 2, 0, 3)
        d = self.match_event(self.source, 2, 3, 6)
        x = self.match_event(second, 1, 0, 1)
        y = self.match_event(second, 1, 1, 2)

        def review(data):
            return self.exported("--print-review", "--rg-json", "-", payload=data)

        left = self.home / "left"
        left.write_bytes(review(d + x + a + y))
        right = review(a + c + x + b)
        pair = ("--review-from", left, "--review-from", "-")
        for flags, expected in (
                (("--slice", "odd"), d + a + a + x),
                (("--exclude-slice", "even", "--slice-by", "all"), d + a + a + x),
                (("--slice", "+02:-1:3"), x + a + b),
                (("--slice-by", "file", "--slice=-2:"), y + c + x + b),
                (("--slice-by", "file", "--exclude-slice=-1"), d + x + a + y + a + c),
                (("--slice-by", "line", "--slice", "2"), y + a + c),
                (("--slice-by", "position", "--slice", "2:"), a + x + b),
                (("--slice-by", "item", "--slice", "2"), a + x),
                (("--slice-by", "file", "--slice=-9:-1:2"), d + x + a + x + b),
                (("--review-op", "intersect", "--single-by", "line", "--slice", "1"), None),
                (("--items", "2:", "--exclude-items", "3", "--unique-items", "--sort-review", "asc",
                  "--slice-by", "file", "--slice", "odd", "--skip-per-file", "1"), c),
                (("--review-op", "intersect", "--repeated-by", "file", "--sort-review", "desc",
                  "--slice", "2:3"), a + x),
                (("--slice=-9223372036854775808::9223372036854775807",), d),
                (("--slice=-9",), None)):
            with self.subTest(flags=flags):
                data = self.exported("--print-review", *pair, *flags, payload=right, status=1 if expected is None else 0)
                self.assertEqual(data, b"" if expected is None else review(expected))
        choice = (*pair, "--slice-by", "line", "--slice=-1")
        self.assertEqual(self.tty(*choice, payload=right), self.tty("--rg-json", "-", payload=c + x + b))
        self.assertEqual(self.exported("--print-locations", *choice, "-0", payload=right),
                         self.exported("--print-locations", "--rg-json", "-", "-0", payload=c + x + b))
        for flag in ("--print-locations", "--print-paths", "--print-review"):
            self.assertEqual(self.exported(flag, *pair, "--exclude-slice", ":", payload=right, status=1), b"")
        second.write_text("changed\n")
        self.assertIn(b"stale", self.exported("--print-paths", *pair, "--slice", "1", payload=right, status=2))

    def test_review_slice_rejects_invalid_ranges_before_opening_inputs(self):
        for spec in ("", "ODD", "0", "+0", "-0", "1:0", "2:1", "-1:-2", "1:2:", "1::0",
                     "1::-2", "2:3:4:5", "1_0", "３", "1\n", "9223372036854775808",
                     "-9223372036854775809", "1::" + "9" * 5000):
            error = self.invoke("--review-from", "missing", "--slice=" + spec, ok=False)
            self.assertIn("argument --slice:", error)
        for flags in (("--slice-by", "file"), ("--slice-by", "path", "--slice", "2"),
                      ("--slice", "2", "--exclude-slice", "3")):
            self.assertNotIn("No such file", self.invoke("--review-from", "missing", *flags, ok=False))
        for flags in (("--slice", "1"), ("--exclude-slice", "1"), ("--slice-by", "item")):
            self.assertIn("require --review-from", self.invoke("--git-changes", *flags, ok=False))

    def test_review_comparison_requires_compatible_inputs(self):
        for flags in (("--compare-by", "line"), ("--review-op", "xor"), ("--review-op", "intersect"),
                      ("--repeated-by", "file", "--single-by", "file"), ("--repeated-by", "unknown")):
            error = self.invoke("--review-from", "unused", *flags, ok=False)
            self.assertNotIn("No such file", error)
        for flag in ("--compare-by", "--single-by", "--repeated-by"):
            self.assertIn("require --review-from", self.invoke("--git-changes", flag, "file", ok=False))

    def test_review_merge_rejects_conflicts_corrupt_tables_and_combined_overflow(self):
        self.git("init", "-q")
        self.git("add", "--all")
        original = self.exported("--git-changes", "--staged", "--print-review")
        saved = self.home / "review"
        saved.write_bytes(original)
        args = ("--review-from", saved, "--review-from", "-", "--print-review")
        self.assertEqual(self.exported(*args, "--unique-items", payload=original), original)
        for flags in (("--items", "1"), ("--exclude-items", "1"), ("--unique-items",),
                      ("--unique-by", "line"), ("--keep-last",), ("--sort-review", "asc")):
            self.assertIn("require --review-from", self.invoke(*flags, "--git-changes", ok=False))
        for value in ("0", ":", "2:1", "1:3:2", "-1"):
            self.invoke("--review-from", saved, "--items", value, ok=False)
        for extra in (("--review-from", "-"), ("--paths-from", "-")):
            self.assertIn(b"stdin", self.exported(*args, *extra, status=2))
        for edit in ("kind", "conflict", "unused", "duplicate", "reference", "overflow"):
            doc = json.loads(original)
            if edit == "kind":
                doc["kind"] = "search"
            elif edit == "conflict":
                doc["files"][0][1] = "0" * 64
            elif edit == "unused":
                doc["files"].append(["absent", "0" * 64])
                doc["items"] *= 2
            elif edit == "duplicate":
                doc["files"] *= 2
                doc["items"].append([1, *doc["items"][0][1:]])
            elif edit == "reference":
                doc["items"][0][0] = 1
            else:
                doc["items"] *= 5000
            with self.subTest(edit=edit):
                self.assertIn(b"--review-from", self.exported(*args, "--items", "1", "--unique-items",
                                                             payload=json.dumps(doc).encode(), status=2))
        self.assertIn(b"8 MiB", self.exported(*args, payload=original.ljust(8 * 1024 * 1024), status=2))

    def test_review_saved_search_verifies_all_files_before_export_and_reopen(self):
        other = self.cwd / " -# | 中:7"
        other.write_text("word\n")
        def event(name, text):
            return json.dumps({"type": "match", "data": {
                "path": {"text": str(name)}, "lines": {"text": text}, "line_number": 1, "submatches": []}})
        first = event(self.source, "one\n")
        saved = self.home / "matches"
        saved.write_text("\n".join((first, event(other.name, "word\n"), first)))
        args = ("--rg-json", saved)
        data = self.exported("--print-review", *args)
        review = self.home / "review"
        review.write_bytes(data)
        self.assertEqual(self.invoke("--review-from", review), self.invoke(*args))
        self.assertEqual(len(json.loads(data)["files"]), 2)
        filters = ("--glob", "*.py", "--limit-per-file", "1")
        self.assertEqual(self.invoke("--review-from", review, *filters), self.invoke(*args, *filters))
        other.write_text("changed\n")
        self.assertIn(b"stale", self.exported("--print-review", *args, status=2))
        self.assertIn("stale", self.invoke("--review-from", review, ok=False))
        self.assertIn("stale", self.invoke("--review-from", review, *filters, ok=False))
        self.assertEqual(len(json.loads(self.exported("--print-review", *args, "--exclude-path", other))["items"]), 2)
        renamed = self.home / "other"
        other.rename(renamed)
        renamed.write_text("word\n")
        other.symlink_to(renamed)
        self.assertIn("symlinks", self.invoke("--review-from", review, ok=False))
        self.assertIn(b"symlinks", self.exported("--print-review", *args, status=2))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_sparse_matches_check_skipped_prefixes_and_tail(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        original = b"x\n" * 25000 + b"hit\r\n" + b"\n" * 12000 + b"hit\ntail"
        self.source.write_bytes(original)
        saved = self.home / "review"
        saved.write_bytes(self.exported("--print-review", "--grep", "hit"))
        self.assertEqual(self.invoke("--review-from", saved), self.invoke("--grep", "hit"))
        for start in (0, 51000, len(original) - 1):
            self.source.write_bytes(original[:start] + b"!" + original[start + 1:])
            self.assertIn("stale", self.invoke("--review-from", saved, "--lines", "25001", ok=False))

    def test_review_validates_structure_bounds_and_utf8_columns(self):
        review = self.home / "review"
        saved = self.home / "rg"
        saved.write_text(json.dumps({"type": "match", "data": {
            "path": {"text": self.source.name}, "lines": {"text": "中文 x\n"}, "line_number": 2,
            "submatches": [{"start": 0, "end": 3, "match": {"text": "中"}}]}}))
        data = self.exported("--print-review", "--rg-json", saved)
        for raw in (b"", b"[]", b"\xff", b"[]\n" + data, b"[" * 1200, b"x" * (8 * 1024 * 1024 + 1),
                    b'{"kind":"search",' + data[1:]):
            review.write_bytes(raw)
            self.assertIn("--review-from", self.invoke("--review-from", review, ok=False))
        alias = json.loads(data)
        (self.cwd / "中").write_bytes(self.source.read_bytes())
        alias["files"][0][0] = "\udce4\udcb8\udcad"
        review.write_text(json.dumps(alias))
        self.assertIn("normalized relative path", self.invoke("--review-from", review, ok=False))
        for key, value in (("format", 1), ("files", []), ("kind", {}), ("items", [True]),
                           ("items", [[0] * 6] * 5001), ("files", [[str(self.source), "0" * 64]])):
            review.write_text(json.dumps(dict(json.loads(data), **{key: value})))
            self.invoke("--review-from", review, ok=False)
        for field, value in [(0, -1), (0, 1), (1, True), (1, 0), (2, 2), (2, 1000),
                             (3, 0), (3, 1 << 24), (4, 1), (4, -1), (5, "0" * 16), (5, 12)]:
            doc = json.loads(data)
            doc["items"][0][field] = value
            review.write_text(json.dumps(doc))
            with self.subTest(field=field, value=value):
                self.invoke("--review-from", review, ok=False)
        review.write_bytes(data)
        for extra in (("--literal",), ("-0",), ("--doctor",), ("--changed-lines",),
                      ("--locations-from", "-"), ("--grep", "one"), ("--host", "forge")):
            self.invoke("--review-from", review, *extra, ok=False)
        for extra in ((), ("--grep", "x", "--tui"), ("--git-changes", "--print-locations")):
            self.assertIn(b"--print-review", self.exported("--print-review", *extra, status=2))

    def test_review_git_same_position_distinguishes_ranges_and_deletion(self):
        # Three bases give the same worktree a two-line change, a single
        # changed line and a leading deletion, all anchored at (1, 1).
        self.git("init", "-q")
        for text in ("old\nend\n", "old\ntwo\nend\n", "gone\none\ntwo\nend\n"):
            self.source.write_text(text)
            self.git("add", "--all")
            self.git("commit", "-qm", "base")
        self.source.write_text("one\ntwo\nend\n")
        wide, short, deleted = reviews = [self.home / ref for ref in ("HEAD~2", "HEAD~1", "HEAD")]
        for path, count in zip(reviews, (2, 1, 0)):
            path.write_bytes(self.exported("--print-review", "--git-changes", "--base", path.name))
            self.assertEqual([row[:5] for row in json.loads(path.read_bytes())["items"]], [[0, 1, 1, count, 0]])

        args = ("--review-from", wide, "--review-from", short, "--review-from", wide, "--review-from", deleted)
        summary = json.loads(self.exported("--print-summary", *args))
        self.assertEqual(summary["kind"], "git")
        self.assertEqual(summary["totals"], dict(files=1, items=4, positions=1, start_lines=1,
                                                 repeated_lines=1, covered_lines=2, deletion_anchors=1))
        anchor = self.exported("--print-summary", "--git-changes", "--base", deleted.name)
        self.assertEqual(anchor, self.exported("--print-summary", *args, "--slice=-1"))
        self.assertEqual(json.loads(anchor)["totals"]["covered_lines"], 0)
        self.assertEqual(self.exported("--print-review", *args, "--slice-by", "position", "--slice=-1"),
                         deleted.read_bytes())
        self.assertEqual(self.exported("--print-review", *args, "--slice-by", "item", "--slice", "2"),
                         wide.read_bytes())
        self.assertEqual(self.exported("--print-review", *args, "--review-op", "intersect", status=1), b"")
        matched = (*args, "--review-op", "intersect", "--compare-by", "position", "--unique-by", "line",
                   "--keep-last")
        self.assertEqual(self.exported("--print-review", *matched), deleted.read_bytes())
        self.assertEqual(self.invoke(*matched), self.invoke("--git-changes", "--base", deleted.name))
        self.assertEqual(self.exported("--print-review", *args, "--repeated-by", "item", "--unique-items"),
                         wide.read_bytes())
        for extra, winner, counts in (((), wide, [2, 1, 0]), (("--keep-last",), deleted, [1, 2, 0])):
            data = self.exported("--print-review", *args, "--unique-by", "item", *extra)
            self.assertEqual([row[3] for row in json.loads(data)["items"]], counts)
            position = (*args, "--unique-by", "position", *extra)
            self.assertEqual(self.exported("--print-review", *position), winner.read_bytes())
            self.assertEqual(self.invoke(*position), self.invoke("--git-changes", "--base", winner.name))

    def test_review_git_deletions_and_staged_hunks_roundtrip_without_git(self):
        self.git("init", "-q")
        self.source.write_text("old\nkeep\nremove\nlast\n")
        (self.cwd / "empty").write_text("gone\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        self.assertEqual(self.exported("--print-review", "--git-changes", status=1), b"")
        self.assertEqual(self.exported("--print-summary", "--git-changes", status=1), b"")
        self.source.write_text("edit\nkeep\nlast\n")
        (self.cwd / "empty").write_text("")
        self.git("add", "--update")
        self.source.write_text("prefix\nedit\nkeep\nlast\n")
        flags = ("--git-changes", "--staged")
        index = self.cwd / ".git/index"
        before = index.read_bytes()
        direct = self.invoke(*flags)
        page = self.invoke(*flags, "--lines", "1:2", "--limit-per-file", "1")
        data = self.exported("--print-review", *flags)
        group = ("--group-by", "file", "--group-size", "2", "--skip-per-file", "1")
        one = self.exported(*flags, *group, "--print-review")
        self.assertEqual(one, self.exported("--review-from", "-", *group, "--print-review", payload=data))
        self.assertEqual(json.loads(one)["items"][0][3], 0)
        self.assertEqual(self.exported(*flags, *group, "--print-paths", "-0"), os.fsencode(self.source.name) + b"\0")
        self.assertEqual(index.read_bytes(), before)
        self.assertEqual(json.loads(data)["kind"], "git")
        self.assertEqual(sorted(item[3] for item in json.loads(data)["items"]), [0, 0, 1])
        saved = self.home / "review"
        saved.write_bytes(data)
        (self.cwd / ".git").rename(self.home / "detached")
        self.assertEqual(self.invoke("--review-from", saved), direct)
        self.assertEqual(self.invoke("--review-from", saved, "--lines", "1:2", "--limit-per-file", "1"), page)
        repeated = ("--review-from", saved, "--review-from", saved)
        self.assertEqual(self.exported("--print-review", *repeated, "--unique-items"), data)
        self.assertEqual(self.invoke(*repeated, "--items", "4:"), direct)
        self.assertEqual(self.invoke(*repeated, "--items", ":3", "--lines", "1:2", "--limit-per-file", "1"), page)
        (self.cwd / "empty").write_text("changed\n")
        self.assertIn("stale", self.invoke("--review-from", saved, ok=False))

    def test_locations_keep_order_and_duplicate_points_even_with_literal_name_collisions(self):
        name = "- [项目] :3"
        for item in [name, name + ":2", name + ":2:5"]:
            (self.cwd / item).write_text("one\n文 xx\n")
        def row(path):
            return json.dumps({"type": "match", "data": {"path": {"text": str(path)}, "line_number": 2,
                "lines": {"text": "文 xx\n"}, "submatches": [
                    {"match": {"text": "x"}, "start": start, "end": start + 1} for start in (4, 5)]}})
        data = "\n".join(row(p) for p in (name, self.source, self.cwd / name)).encode()
        args = ("--rg-json", "-", "--lines", "2", "--limit-per-file", "3")
        wanted = [(name, 5), (name, 6), (self.source.name, 5), (self.source.name, 6), (name, 5)]
        records = [os.fsencode(f"{p}:2:{c}") for p, c in wanted]
        self.assertEqual(self.locations(*args, payload=data), b"\n".join(records) + b"\n")
        points = self.locations(*args, "-0", payload=data)
        self.assertEqual(points, b"\0".join(records) + b"\0")
        self.env.update(JVIDE_MATCH_LENGTHS="000001" * 5, JVIDE_MATCH_RANGES="0" * 110, JVIDE_HUNK_DIGESTS="0" * 80)
        argv, _, env = json.loads(self.tty("--locations-from", "-", "-0", payload=points))
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[2,5],[2,6],[2,5],[2,6],[2,5]], 0)",
                                    "--", *[str(self.cwd / p) for p, _ in wanted]])
        for field in ("JVIDE_MATCH_LENGTHS", "JVIDE_MATCH_RANGES", "JVIDE_HUNK_DIGESTS"):
            self.assertNotIn(field, env)
        saved = self.home / "review"
        saved.write_bytes(b"\r\n" + b"\r\n\r\n".join(records[:2]))
        self.assertEqual(self.invoke("--tabs", "--locations-from", saved)[0][4:],
                         ["-p", "+call JVideOpenMatches([[2,5],[2,6]], 1)", "--", str(self.cwd / name), str(self.cwd / name)])
        self.assertIn(b"line 4", self.locations(*args, payload=data + b"\n{", status=2))
        self.assertEqual(self.locations(*args, "--exclude-lines", "2", payload=data, status=1), b"")

    def test_locations_reject_malformed_and_oversized_lists_before_launch(self):
        saved = self.home / "review"
        (self.cwd / "file").touch()
        (self.cwd / "file:0:2").touch()
        for bad in ("file", "file:2", "file:0:2", "file:1:-1", "file:2:１", "file:2:2147483648",
                    "missing:1:1", ".:2:3", "file/:1:1", "file/.:1:1", ":1:2", "a\tb:3:2", "x" * 4097 + ":1:1"):
            saved.write_text("file:1:1\n" + bad)
            with self.subTest(bad=bad[:30]):
                self.assertIn("record 2", self.invoke("--locations-from", saved, ok=False))
        for data, reason in [(b"\n", "non-empty"), (b"file:2:3\0", "NUL"),
                             (b"file:1:1\n" * 5001, "5000"), (b"\n" * (8 * 1024 * 1024 + 1), "8 MiB")]:
            saved.write_bytes(data)
            self.assertIn(reason, self.invoke("--locations-from", saved, ok=False))
        saved.write_text("file:1:2\n")
        for flags in (("--literal",), ("--at", "2:1"), ("--files-from", "-"), ("--rg-json", "-"),
                      ("--grep", "x"), ("--host", "anvil"), ("--doctor",), ("--tabs",), ("file",)):
            self.invoke("--locations-from", saved, *flags, ok=False)
        for flags in ((), ("--git-changes", "--print-paths"), ("--grep", "x", "--tui"),
                      ("--rg-json", "-", "--vsplit"), ("--locations-from", saved)):
            self.assertIn(b"--print-locations", self.locations(*flags, status=2))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_locations_filter_multiline_and_validate_git_before_export(self):
        self.init_changed_search("line\nold\nold\ntail\n")
        self.assertEqual(self.locations("--git-changes", status=1), b"")
        self.source.write_text("line\n文 hit\nextra hit\ntail\n")
        self.git("add", "--", self.source)
        self.source.write_text("prefix\n" + self.source.read_text())
        name = os.fsencode(self.source.name)
        self.assertEqual(self.locations("--git-changes", "--staged"), name + b":3:1\n")
        args = ("--grep", "hit\nextra|hit", "--multiline", "--changed-lines", "--staged")
        self.assertEqual(self.locations(*args, "-0"), name + b":3:5\0" + name + b":4:7\0")
        self.assertEqual(self.locations(*args, "--lines", "4"), name + b":4:7\n")
        self.assertEqual(self.locations(*args, "--lines", "3", status=1), b"")
        self.source.write_text(self.source.read_text().replace("extra", "overlap"))
        self.assertIn(b"cannot map", self.locations("--git-changes", "--staged", status=2))

    def test_line_filters_validate_ranges_before_opening_inputs(self):
        for flag in ("--lines", "--exclude-lines"):
            for span in ("", ":", "1::2", "0", "3:2", "1:0", "1+2", " 1", "１", "2147483648:", ":2147483648"):
                with self.subTest(flag=flag, span=span):
                    error = self.invoke("--rg-json", "missing", flag, span, ok=False)
                    self.assertIn("FIRST:LAST", error)
                    self.assertNotIn("No such file", error)
            for source in ((), ("--doctor",), ("--files-from", "-"), (self.source.name,)):
                self.assertIn("require --grep", self.invoke(*source, flag, "5", ok=False))

    def test_line_filters_boundaries_union_and_malformed_hidden_events(self):
        def inverted(row, text):
            return json.dumps({"type": "match", "data": {
                "path": {"text": self.source.name}, "line_number": row,
                "lines": {"text": text}, "submatches": []}})

        data = "\n".join([inverted(1, "first\n"), inverted(3, "a\nb\nc\n"), inverted(6, "six\n"),
                          inverted(2147483647, "last")])
        saved = self.home / "hits"
        saved.write_text(data)
        flags = ("--rg-json", saved, "--lines", "5:6", "--lines", ":3", "--lines", "3:4",
                 "--lines", "2147483647:", "--exclude-lines", "2", "--exclude-lines", "6:10")
        argv, _, env = self.invoke(*flags)
        self.assertEqual(argv[4], "+call JVideOpenMatches([[1,1],[3,1],[2147483647,1]], 0)")
        self.assertEqual(env["JVIDE_MATCH_RANGES"],
                         match_record("first") + match_record("a", "b", "c") + match_record("last"))
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000000" * 3)
        # Excluding a middle line rejects the whole block. Separate
        # inclusions cannot bridge a missing line even with both ends in.
        self.assertEqual(self.invoke(*flags, "--exclude-lines", "4")[0][4],
                         "+call JVideOpenMatches([[1,1],[2147483647,1]], 0)")
        for extra in [("--lines", "3", "--lines", "5"), ("--exclude-lines", ":6", "--exclude-lines", "7:")]:
            self.assertEqual(self.printed("--rg-json", saved, *extra, status=1), b"")
        saved.write_text(data + "\n" + inverted(2147483647, "a\nb\n"))
        self.assertIn(b"line 5", self.printed("--rg-json", saved, "--lines", "1", status=2))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_line_filters_multiline_and_trailing_lf_match_saved_search_before_paging(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.source.write_bytes("文 hit hit\r\nBEGIN\r\nEND\r\nhit\r\nhit\r\nhit".encode())
        pattern = r"BEGIN\r?\nEND|hit"
        saved = self.home / "saved"
        saved.write_bytes(subprocess.check_output(["rg", "--no-config", "--json", "-U", pattern, self.source.name],
                                                  cwd=self.cwd, env=self.env))
        for source in [("--grep", pattern, "--multiline"), ("--rg-json", saved)]:
            flags = (*source, "--lines", "1:2", "--lines", "3:", "--exclude-lines", "5",
                     "--skip-per-file", "2")
            argv, _, env = self.invoke(*flags)
            self.assertEqual(argv[4:], ["+call JVideOpenMatches([[2,1],[4,1],[6,1]], 0)",
                                         "--", *([str(self.source)] * 3)])
            self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("BEGIN", "END") + match_record("hit") * 2)
            self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000000000003000003")
            self.assertEqual(self.printed(*source, "--lines", "2", status=1), b"")
            self.assertEqual(self.printed(*source, "--lines", "2:3", "--exclude-lines", "3", status=1), b"")
            self.assertEqual(self.printed(*source, "--lines", "2:3", "-0"), os.fsencode(self.source.name) + b"\0")
        argv, _, env = self.invoke("--grep", r"hit\r?\n", "--multiline", "--lines", "1")
        self.assertEqual(argv[4], "+call JVideOpenMatches([[1,9]], 0)")
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("文 hit hit"))

    def test_per_file_options_validate_sources_and_bounds(self):
        for flag in ("--skip-per-file", "--limit-per-file"):
            for source in [(), ("--doctor",), ("--files-from", "-"), (self.source.name,)]:
                self.assertIn("require --grep", self.invoke(*source, flag, "1", ok=False))
            for value in ("-1", "2147483648", "bad"):
                self.assertIn(flag, self.invoke("--grep", "one", flag, value, ok=False))
        self.assertIn("expects 1", self.invoke("--git-changes", "--limit-per-file", "0", ok=False))

    def test_per_file_interleaved_json_counts_ranges_and_still_checks_later_events(self):
        other = self.cwd / "hit:1"
        other.touch()
        saved = self.home / "saved"

        def row(name, line, text, starts):
            return json.dumps({"type": "match", "data": {
                "path": {"text": str(name)}, "line_number": line, "lines": {"text": text},
                "submatches": [{"match": {"text": "x"}, "start": i, "end": i + 1} for i in starts]}})

        # Inverted records count as one. The first file reappears using
        # relative and absolute names. Output stays in original event order.
        records = [row(self.source.name, 1, "x", [0]), row(other, 2, "absent", []),
                   row("./hit:1", 3, "中xx", [3, 4]), row(self.source, 4, "x\nxx", [0, 2, 3]),
                   row(self.source.name, 6, "x", [0])]
        saved.write_text("\n".join(records))
        flags = ("--rg-json", saved, "--skip-per-file", "1", "--limit-per-file", "2")
        argv, _, env = self.invoke(*flags)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[3,4],[3,5],[4,1],[5,1]], 0)", "--",
                                     str(other), str(other), str(self.source), str(self.source)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中xx") * 2 + match_record("x") + match_record("xx"))
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000001" * 4)
        self.assertEqual(self.printed(*flags, "-0"), b"hit:1\0" + os.fsencode(self.source.name) + b"\0")
        self.assertEqual(self.printed("--rg-json", saved, "--skip-per-file", "3"),
                         os.fsencode(self.source.name) + b"\n")
        self.assertEqual(self.printed("--rg-json", saved, "--skip-per-file", "2147483647", status=1), b"")
        saved.write_text("\n".join([*records, row(other, 8, "x", [9])]))
        self.assertIn(b"line 6", self.printed(*flags, status=2))
        self.assertIn("line 6", self.invoke(*flags, ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_per_file_counts_only_eligible_matches_after_change_and_context_filters(self):
        self.init_changed_search("hit early\nhit before\nold\nhit after\nspacer\nold2\n")
        self.source.write_text("hit early\nhit before\n中 hit hit\nhit after\nspacer\nhit new\n")
        self.git("add", "--", self.source)
        self.source.write_text("unrelated\n" + self.source.read_text())
        saved = self.home / "saved"
        saved.write_bytes(subprocess.check_output(["rg", "--no-config", "--json", "hit", self.source.name],
                                                  cwd=self.cwd, env=self.env))
        for source in [("--grep", "hit"), ("--rg-json", saved)]:
            flags = (*source, "--staged", "--skip-per-file", "1", "--limit-per-file", "2")
            for scope, points in [(("--changed-lines",), "[[4,9],[7,1]]"),
                                  (("--changed-lines", "--change-context", "1"), "[[4,5],[4,9]]"),
                                  (("--changed-files",), "[[3,1],[4,5]]")]:
                with self.subTest(source=source, scope=scope):
                    argv, _, env = self.invoke(*flags, *scope)
                    self.assertEqual(argv[4:], [f"+call JVideOpenMatches({points}, 0)", "--",
                                                 str(self.source), str(self.source)])
                    self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000003" * 2)
            self.assertEqual(self.printed(*source, "--changed-lines", "--skip-per-file", "3",
                                          "--staged", status=1), b"")
            selected = self.invoke(*source, "--changed-lines", "--change-context", "1", "--staged",
                                   "--lines", "4:7", "--exclude-lines", "5", "--skip-per-file", "1")
            self.assertEqual(selected[0][4], "+call JVideOpenMatches([[4,9],[7,1]], 0)")
            self.assertEqual(self.invoke(*source, "--changed-lines", "--change-context", "1", "--staged",
                                         "--lines", "3")[0][4], "+call JVideOpenMatches([[3,1]], 0)")
        self.source.write_text(self.source.read_text().replace("hit new", "hit changed"))
        self.assertIn(b"stale", self.printed("--rg-json", saved, "--changed-lines", "--skip-per-file", "2",
                                            "--limit-per-file", "1", status=2))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_per_file_selects_small_pages_beyond_vim_location_limit(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        names = ["first.txt", "second.txt"]
        for name in names:
            (self.cwd / name).write_text("中 hit hit\n" * 3000)
        flags = ("--grep", "hit", "--glob", "*.txt")
        argv, _, env = self.invoke(*flags, "--skip-per-file", "5999", "--limit-per-file", "1")
        self.assertEqual(argv[4], "+call JVideOpenMatches([[3000,9],[3000,9]], 0)")
        self.assertCountEqual(argv[6:], [str(self.cwd / name) for name in names])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中 hit hit") * 2)
        self.assertIn("5000", self.invoke(*flags, "--limit-per-file", "2501", ok=False))
        self.assertIn(b"5000", self.locations(*flags, "--limit-per-file", "2501", status=2))
        self.assertIn("no matches", self.invoke(*flags, "--skip-per-file", "6000", ok=False))

    def test_print_paths_round_trips_in_first_hit_order_without_starting_vim(self):
        names = ["-一:3", self.source.name, " [a] ", "-", "omit"]
        for name in names:
            (self.cwd / name).touch()
        events = [json.dumps({"type": "match", "data": {
            "path": {"text": name}, "lines": {"text": "one\n"}, "line_number": 1, "submatches": []}})
            for name in [names[0], "./" + names[1], names[4], str(self.cwd / names[0]), *names[2:4]]]
        data = "\n".join(events).encode()
        args = ("--rg-json", "-", "--exclude-path", "omit")
        expected = [os.fsencode(name) for name in names[:4]]
        self.assertEqual(self.printed(*args, payload=data), b"\n".join(expected) + b"\n")
        paths = self.printed(*args, "--null", payload=data)
        self.assertEqual(paths, b"\0".join(expected) + b"\0")
        argv, _, _ = json.loads(self.tty("--files-from", "-", "-0", "--literal", payload=paths))
        self.assertEqual(argv[5:], [str(self.cwd / name) for name in names[:4]])
        self.assertIn(b"--rg-json line 7", self.printed(*args, payload=data + b"\n{", status=2))
        self.assertEqual(self.printed(*args, "--path", "missing", payload=data, status=1), b"")

    def test_print_paths_refuses_editor_actions_and_ambiguous_parent_traversal(self):
        for args in [(), ("--files-from", "-"), ("--git-changes", "--tabs"), ("--grep", "x", "--tui"),
                     ("--rg-json", "-", "--doctor"), ("--grep", "x", "--host", "forge")]:
            with self.subTest(args=args):
                self.assertIn(b"--print-paths", self.printed(*args, status=2))
        (self.cwd / "sub").symlink_to(self.home)
        (self.home.parent / self.source.name).touch()
        event = json.dumps({"type": "match", "data": {
            "path": {"text": "sub/../" + self.source.name}, "lines": {"text": "one\n"},
            "line_number": 1, "submatches": []}})
        self.assertIn(b"symlink", self.printed("--rg-json", "-", payload=event.encode(), status=2))
        # The second hit resolves to a different file, even though a
        # lexical relpath() would charge both hits to the same counter.
        data = (event.replace("sub/../", "") + "\n" + event).encode()
        for flag in ("--skip-per-file", "--limit-per-file"):
            error = self.printed("--rg-json", "-", flag, "1", payload=data, status=2)
            self.assertIn(b"symlink", error)
        saved = self.home / "saved"
        saved.write_bytes(data)
        self.assertIn("symlink", self.invoke("--rg-json", saved, "--limit-per-file", "1", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_print_paths_verifies_all_matches_past_the_vim_limit(self):
        self.init_changed_search("TODO\nold\n")
        self.assertEqual(self.printed("--git-changes", status=1), b"")
        self.source.write_text("TODO\n" * 5003)
        self.git("add", "--", self.source)
        name = os.fsencode(self.source.name)
        args = ("--grep", "TODO", "--changed-lines", "--staged", "--glob", "*.py")
        self.assertEqual(self.printed(*args, "-0", "--paths-from", "-", payload=name + b"\0"), name + b"\0")
        self.assertEqual(self.printed("--grep", "TODO", "--changed-lines", "--unstaged", status=1), b"")
        self.assertEqual(self.printed("--grep", "missing", status=1), b"")
        saved = subprocess.check_output(["rg", "--json", "TODO", self.source.name],
                                        cwd=self.cwd, env=self.env)
        self.assertEqual(self.printed("--rg-json", "-", "--changed-files", payload=saved), name + b"\n")
        self.source.write_text("TODO\n" * 5002 + "gone\n")
        for option in ("--changed-lines", "--changed-files"):
            error = self.printed("--rg-json", "-", option, payload=saved, status=2)
            self.assertIn(b"stale matches", error)

    def test_print_paths_git_hunks_relative_to_subdirectory_with_untracked_files(self):
        self.git("init", "-q")
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        self.source.write_text("changed\n中文 x\nnew\n")
        self.cwd /= "nested"
        self.cwd.mkdir()
        (self.cwd / "new file").write_text("new\n")
        name = os.fsencode("../" + self.source.name)
        args = ("--git-changes", "--include-untracked")
        self.assertEqual(self.printed(*args), name + b"\nnew file\n")
        self.assertEqual(self.locations(*args), name + b":1:1\n" + name + b":3:1\nnew file:1:1\n")
        self.assertEqual(self.printed(*args, "--skip-per-file", "1"), name + b"\n")
        first, _, meta = self.invoke(*args, "--limit-per-file", "1")
        self.assertEqual(first[4:], ["+call JVideOpenMatches([[1,1],[1,1]], 0, [1,1])",
                                     "--", str(self.source), str(self.cwd / "new file")])
        self.assertEqual(meta["JVIDE_HUNK_DIGESTS"], "".join(
            hashlib.sha256(text).hexdigest()[:16] for text in (b"changed\n", b"new\n")))
        self.assertEqual(self.printed(*args, "-0", "--paths-from", "-", payload=name + b"\0"), name + b"\0")
        self.assertEqual(self.printed(*args, "--exclude-glob", "*.py"), b"new file\n")

    def test_path_lists_reject_empty_oversized_and_ambiguous_inputs_before_search(self):
        include, exclude = self.home / "include", self.home / "exclude"
        include.write_text("src\n")
        for flag in ("--paths-from", "--exclude-paths-from"):
            for extra in (("--files-from", include), ("--doctor",), ("--tui", ".")):
                self.assertIn("require --git-changes", self.invoke(flag, include, *extra, ok=False))
            for source in (("--rg-json", "-"), ("--grep", "x", "--paths-from", "-"),
                           ("--git-changes", "--exclude-paths-from", "-")):
                self.assertIn("stdin", self.invoke(*source, flag, "-", ok=False))
            for data, options, reason in ((b"\n\r\n", [], "non-empty"), (b"\0\0", ["-0"], "non-empty"),
                                          (b"a\0b", [], "--null"), (b"a\nb\0", ["-0"], "one line")):
                exclude.write_bytes(data)
                self.assertIn(reason, self.invoke("--grep", "x", "--paths-from", include, flag, exclude,
                                                  *options, ok=False))
        flags = ("--git-changes", "--paths-from", include, "--exclude-paths-from", exclude)
        exclude.write_bytes(b"ok\n" + b"x/" * 2049)
        self.assertIn("path 2 exceeds 4096", self.invoke(*flags, ok=False))
        exclude.write_bytes(b"a\n" * 50000)
        self.assertIn("50000", self.invoke(*flags, ok=False))
        with exclude.open("wb") as stream:
            stream.truncate(8 * 1024 * 1024)
        self.assertIn("8 MiB", self.invoke(*flags, ok=False))

    def test_path_lists_match_components_and_preserve_json_order_and_positions(self):
        names = ["src2/x", "src/other", "src/drop/sub/x", "src/file:2", "nested", "--host", " src ", "c"]
        payload = []
        for name in names:
            path = self.cwd / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("中文 x\n")
            payload.append(json.dumps({"type": "match", "data": {
                "path": {"text": name}, "line_number": 1, "lines": {"text": "中文 x\n"},
                "submatches": [{"match": {"text": "x"}, "start": 7, "end": 8}]}}))
        results, first, second, omit = (self.home / n for n in ("hits", "first", "second", "omit"))
        results.write_text("\n".join([*payload, payload[3]]))
        # Exercise the binary search with disjoint prefixes, duplicates and
        # child prefixes that sort between a parent and later descendants.
        first.write_bytes(b"src\r\nsrc/file:2\r\nsrc/drop/sub\r\nsrc/../src\r\n\r\n src ")
        second.write_text("\n".join(["--host", str(self.cwd / "nested"), *(f"p{i}" for i in range(5000))]))
        omit.write_text("\n".join(["src/drop", "nested", *(f"q{i}" for i in range(32))]))
        args = ("--paths-from", first, "--paths-from", second, "--exclude-paths-from", omit,
                "--exclude-path", "src/other", "--path", "c")
        argv, _, env = self.invoke("--rg-json", results, *args)
        self.assertEqual(argv[6:], [str(self.cwd / names[i]) for i in (3, 5, 6, 7, 3)])
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000001" * 5)
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中文 x") * 5)
        self.assertEqual(json.loads(self.tty("--rg-json", "-", *args, payload=results.read_bytes()))[0], argv)
        selected = self.tty("--rg-json", results, "--paths-from", "-", "-0", payload=b"src/file:2\0--host\0")
        self.assertEqual(json.loads(selected)[0][6:], [str(self.cwd / names[i]) for i in (3, 5, 3)])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_path_lists_intersect_ignore_globs_and_git_modes_before_reading_contents(self):
        self.init_changed_search("old\n")
        self.source.write_text("TODO outside\n")
        (self.cwd / ".gitignore").write_text("ignored.py\n")
        folder = self.cwd / "src"
        folder.mkdir()
        for name in ("good.py", "ignored.py", "skip.py", ".hide.py", "other.rs"):
            (folder / name).write_text("中文 TODO TODO\n")
        self.git("add", "--all")
        include, exclude = self.home / "include", self.home / "exclude"
        include.write_bytes(b"src\0src/good.py\0")
        exclude.write_bytes(b"src/skip.py\0")
        args = ("-0", "--paths-from", include, "--exclude-paths-from", exclude, "--glob", "*.py")
        expected = self.invoke("--grep", "TODO", "--path", "src/good.py")
        for mode in ((), ("--changed-files",), ("--changed-lines", "--staged")):
            self.assertEqual(self.invoke("--grep", "TODO", *mode, *args), expected)
        include.write_bytes(b"src/good.py\0src/skip.py\0")
        git = self.invoke("--git-changes", "--path", "src/good.py")
        self.assertEqual(self.invoke("--git-changes", *args), git)
        self.assertEqual(json.loads(self.tty("--git-changes", "--paths-from", "-", "--exclude-paths-from",
                                           exclude, "-0", payload=include.read_bytes())), git)
        # Redundant path filters must still obey worktree containment.
        (folder / "alias").symlink_to(self.home)
        include.write_bytes(b"src\0src/alias\0")
        self.assertIn("working tree", self.invoke("--git-changes", *args, ok=False))
        include.write_bytes(b"src\0")
        exclude.write_bytes(b"../escape\0")
        self.assertIn("working tree", self.invoke("--grep", "TODO", "--changed-files", *args, ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_grep_handles_literal_patterns_ignores_and_filtering(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.git("init", "-q")
        config = self.home / "rg.conf"
        config.write_text("--no-ignore\n--hidden\n--no-line-number\n")
        self.env.update(RIPGREP_CONFIG_PATH=str(config), JVIDE_HUNK_DIGESTS="old")
        (self.cwd / ".gitignore").write_text("ignored\n")
        pattern = "--hidden.$(touch BAD) ["
        flags = ("--grep=" + pattern, "--fixed-strings")
        line = "中文 " + pattern.upper() + " " + pattern
        literal = self.cwd / "src/新 [1]*:3"
        generated = self.cwd / "src/generated/out"
        sibling = self.cwd / "src2/other"
        for file in (literal, generated, sibling, self.cwd / ".hidden", self.cwd / "ignored"):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text(line + "\n")
        argv, _, _ = self.invoke(*flags)
        self.assertCountEqual(argv[6:], [str(literal), str(generated), str(sibling)])
        self.assertIn("no matches", self.invoke(*flags, "--path", "ignored", ok=False))
        self.assertIn("no matches", self.invoke(*flags, "--path", "src/*", ok=False))
        argv, _, env = self.invoke(*flags, "--ignore-case", "--tabs", "--path", "src",
                                   "--path", literal, "--exclude-path", "src/generated")
        last = len(line[:line.rindex(pattern)].encode()) + 1
        self.assertEqual(argv[4:], ["-p", f"+call JVideOpenMatches([[1,8],[1,{last}]], 1)",
                                    "--", str(literal), str(literal)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record(line) * 2)
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], f"{len(pattern.encode()):06x}" * 2)
        self.assertNotIn("JVIDE_HUNK_DIGESTS", env)
        self.assertIn("no matches", self.invoke("--grep", "nonexistent", ok=False))
        self.assertIn("--grep failed", self.invoke("--grep", "[", ok=False))
        self.source.write_text("x" * 5001)
        self.assertIn("5000", self.invoke("--grep", "x", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_grep_combines_patterns_in_file_order_with_shared_word_boundaries(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        line = "测 a.b a-b TODOx xTODO TODO_ TODO中 TODO todo"
        self.source.write_text(line + "\n")
        # Adjacent punctuation, Unicode letters, duplicates and overlapping
        # patterns must follow one ripgrep invocation in source order.
        query = ("--grep", "TODO", "--ignore-case", "--grep", "a.b", "--word-regexp",
                 "--grep", "TODO", "--fixed-strings")
        argv, _, env = self.invoke(*query)
        pos = len(line[:line.index("TODO todo")].encode()) + 1
        self.assertEqual(argv[4:], [f"+call JVideOpenMatches([[1,5],[1,{pos}],[1,{pos + 5}]], 0)",
                                    "--", *([str(self.source)] * 3)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record(line) * 3)
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000003000004000004")
        self.assertIn("--grep failed", self.invoke("--grep", "TODO", "--grep", "[", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_grep_limits_traversal_before_applying_result_filters(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.git("init", "-q")
        (self.cwd / ".gitignore").write_text("ignored/\n*.skip.py\n")
        paths = ["top.py", "b.rs", "c.log", "目录/a.rs", "目录/nested/d.py", ".tool/c.py",
                 "ignored/e.py", "ignored/.other.py", "top.skip.py", ".hidden.rs",
                 ".git/config.py", "目录/.git/internal.py", ".hg/data.py", ".svn/info.py"]
        for name in paths:
            file = self.cwd / name
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("中文 Needle\n")

        def check(expected, *options):
            argv, _, env = self.invoke("--grep", "Needle", *options)
            self.assertCountEqual(argv[6:], [str(self.cwd / name) for name in expected])
            self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000006" * len(expected))
            self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中文 Needle") * len(expected))

        check(paths[:3], "--max-depth", "1")
        check(["top.py", "b.rs", "目录/a.rs"], "--type", "py", "--type", "rust", "--max-depth", "2")
        check(["top.py", "目录/nested/d.py", ".tool/c.py"], "--type-not", "rust", "--hidden",
              "--type-not", "log")
        check(["b.rs", ".hidden.rs"], "--hidden", "--type", "rust", "--exclude-path", "目录")
        check(["目录/a.rs"], "--hidden", "--type", "rust", "--path", "目录")
        self.assertIn("no matches", self.invoke("--grep", "Needle", "--max-depth", "1",
                                               "--path", "目录", ok=False))
        self.assertIn("--grep failed", self.invoke("--grep", "Needle", "--type=--no-ignore", ok=False))

    def test_scan_options_apply_only_to_direct_search(self):
        for option in ("--hidden", "--type=py", "--type-not=rust", "--max-depth=1"):
            for source in (("--rg-json", "-"), ("--git-changes",), (self.source.name,)):
                with self.subTest(option=option, source=source):
                    self.assertIn("require --grep", self.invoke(*source, option, ok=False))
        for option in ("--type=", "--type-not="):
            self.assertIn("non-empty", self.invoke("--grep", "x", option, ok=False))
        for depth in ("0", "-1", "deep"):
            self.assertIn("--max-depth", self.invoke("--grep", "x", "--max-depth", depth, ok=False))
        for option in ("--glob=*.py", "--exclude-glob=tmp/**"):
            for source in (("--files-from", "-"), (self.source.name,)):
                self.assertIn("require --git-changes", self.invoke(*source, option, ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_globs_intersect_walk_rules_and_match_whole_path_components(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.git("init", "-q")
        (self.cwd / ".gitignore").write_text("generated/\n*.skip.py\n")
        names = ["root.py", "src/a.py", "src/sub/b.py", "src/sub/中 文.py", "src/a.rs",
                 "src/deep/sub/c.py", "src/sub/nested/b.py", "src2/b.py", "src/.secret.py",
                 "generated/a.py", "src/a.skip.py", "metadata/.git/b.py", "Src/A.py", "-"]
        for name in names:
            path = self.cwd / name
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("文 API\n")

        def check(indexes, *options):
            argv, _, env = self.invoke("--grep", "API", *options)
            self.assertCountEqual(argv[6:], [str(self.cwd / names[i]) for i in indexes])
            self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("文 API") * len(indexes))
            self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000003" * len(indexes))

        check([0], "--glob", "./*.py")
        check([1, 2, 5, 6], "--glob", "src/**/[a-c].py")
        check([1, 2, 6, 7], "--glob", "[ab].py")
        check([2, 3, 5, 6], "--glob", "src/**/sub/**/*.py")
        check([2, 3], "--glob", "src/*/*.py", "--type", "py")
        check([3, 4], "--glob", "src/**/? 文.py", "--glob", "*.rs")
        check([0, 7, 12], "--exclude-glob", "src/**", "--glob", "*.py", "--glob", "*root*")
        check([1, 8], "--hidden", "--glob", "src/*.py", "--type", "py")
        check([1, 2, 6, 7], "--hidden", "--glob", "**/[ab].py")
        check([1, 2], "--path", "src", "--max-depth", "3", "--glob", "?.py",
              "--exclude-glob", "c.py")
        check([13], "--glob=-")
        check([4], "--path", str(self.cwd / "src"), "--exclude-path", "./src/sub",
              "--glob", "src/**", "--type-not", "py")
        self.assertIn("no matches", self.invoke("--grep", "API", "--glob", "src/*.rs",
                                               "--type", "py", ok=False))
        for bad in ("", "!*.py", "/", "src//file", "src/../top", "src/", "x" * 4097):
            self.assertIn("glob", self.invoke("--grep", "API", "--glob=" + bad, ok=False).lower())
        self.assertIn("256", self.invoke("--grep", "API", *(["--glob=*"] * 257), ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_glob_batches_share_the_location_limit_and_keep_local_match_order(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        # More than 128 KiB of filenames. No individual batch contains
        # 5000 matches, but all 720 files together do.
        directory = self.cwd / ("src-" + "p" * 200)
        directory.mkdir()
        targets = [directory / f"part-{n:03d}.txt" for n in range(720)]
        for target in targets:
            target.write_text("XX YYYYYYY\n")
        argv, _, env = self.invoke("--grep", "X", "--glob", "*.txt")
        self.assertCountEqual(argv[6::2], [str(path) for path in targets])
        self.assertEqual(argv[6::2], argv[7::2])
        self.assertEqual(argv[4], "+call JVideOpenMatches([" + ",".join(["[1,1],[1,2]"] * 720) + "], 0)")
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000001" * 1440)
        self.assertIn("5000", self.invoke("--grep", "Y", "--glob", "*.txt", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_scoped_grep_ignores_binary_matches_even_if_the_nul_follows_the_hit(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        for index, raw in enumerate([b"\0one\n", b"one\n\0binary\n", b"\xff\0one\n",
                                     b"\0one" + b"x" * (1024 * 1024),
                                     b"one\n" + b"x\n" * 32768 + b"\0\n"]):
            (self.cwd / f"binary-{index}.py").write_bytes(raw)
        plain = self.invoke("--grep", "one")
        self.assertEqual(plain[0][6:], [str(self.source)])
        for scope in [("--path", "."), ("--glob", "*.py"), ("--exclude-glob", "*.rs")]:
            self.assertEqual(self.invoke("--grep", "one", *scope), plain)
        self.assertIn("no matches", self.invoke("--grep", "one", "--glob", "binary-*", ok=False))
        self.assertEqual(self.printed("--grep", "one"), os.fsencode(self.source.name) + b"\n")
        self.assertEqual(self.printed("--grep", "one", "--path", "binary-4.py", status=1), b"")

    @unittest.skipUnless(sys.platform.startswith("linux"), "Linux treats // as /")
    def test_print_paths_normalizes_double_root_before_git_and_list_filters(self):
        self.git("init", "-q")
        self.git("add", "--", self.source)
        event = json.dumps({"type": "match", "data": {
            "path": {"text": "/" + str(self.source)}, "lines": {"text": "one\n"},
            "line_number": 1, "submatches": []}}).encode()
        names = self.printed("--rg-json", "-", payload=event)
        self.assertEqual(names, os.fsencode(self.source.name) + b"\n")
        saved = self.home / "matches"
        saved.write_bytes(event)
        self.assertEqual(self.printed("--rg-json", saved, "--changed-lines", "--staged",
                                      "--paths-from", "-", payload=names), names)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_scoped_grep_skips_oversized_records_before_reading_any_content(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        (self.cwd / "output").mkdir()
        (self.cwd / "output" / "huge.py").write_text("one" + "x" * (1024 * 1024))
        self.assertIn("1 MiB", self.invoke("--grep", "one", ok=False))
        self.assertIn("1 MiB", self.invoke("--grep", "one", "--glob", "*.py", ok=False))
        for options in [("--path", self.source.name), ("--exclude-path", "output"),
                        ("--glob", "./*.py"), ("--exclude-glob", "**/huge.py")]:
            self.assertEqual(self.invoke("--grep", "one", *options)[0][6:], [str(self.source)])

    def test_globs_reject_partial_and_malformed_walks_without_a_fallback_scan(self):
        rg = self.bin / "rg"
        for output, status in [(b"./a.py", 0), (b"../unsafe.py\0", 0), (b"a.py\0", 1), (b"b.py\0", 2)]:
            rg.write_text("#!/usr/bin/env python3\nimport sys\n"
                          "assert '--files' in sys.argv\n"
                          f"sys.stdout.buffer.write({output!r})\nraise SystemExit({status})\n")
            rg.chmod(0o700)
            self.assertIn("--grep", self.invoke("--grep", "one", "--glob", "*.py", ok=False))

    def test_grep_rejects_partial_searches_and_stops_invalid_producers(self):
        rg = self.bin / "rg"
        record = json.dumps({"type": "match", "data": {
            "path": {"text": self.source.name}, "line_number": 1,
            "lines": {"text": "one\n"}, "submatches": []}})
        rg.write_text(f"#!/usr/bin/env python3\nprint({record!r})\nraise SystemExit(2)\n")
        rg.chmod(0o700)
        self.assertIn("--grep failed", self.invoke("--grep", "one", ok=False))
        # Parsing must stop the producer before waiting for it to exit.
        rg.write_text("#!/usr/bin/env python3\nimport time\nprint('{', flush=True)\ntime.sleep(30)\n")
        self.assertIn("--grep line 1", self.invoke("--grep", "one", ok=False))

    def test_grep_requires_ripgrep_and_compatible_options(self):
        for flags in (("--git-changes",), ("--rg-json", "-"), ("--files-from", "-"), ("--here",),
                      ("--at", "1:2"), ("--literal",), ("--doctor",), ("--host", "frost"), ("--null",),
                      ("--staged",), (self.source.name,)):
            with self.subTest(flags=flags):
                self.invoke("--grep", "one", *flags, ok=False)
        for flag in ("--fixed-strings", "--ignore-case", "--word-regexp", "--multiline"):
            self.assertIn("require --grep", self.invoke("--rg-json", "-", flag, ok=False))
        self.assertIn("non-empty", self.invoke("--grep", "", ok=False))
        self.assertIn("non-empty", self.invoke("--grep", "ok", "--grep=", ok=False))
        (self.bin / "python3").symlink_to(sys.executable)
        self.env["PATH"] = str(self.bin)
        self.assertIn("needs ripgrep", self.invoke("--grep", "one", ok=False))

    def test_rg_json_preserves_order_literal_names_and_inverted_lines(self):
        self.env.update(JVIDE_HUNK_DIGESTS="stale", JVIDE_MATCH_RANGES="stale", JVIDE_MATCH_LENGTHS="old")
        paths = self.home / "matches.jsonl"
        literal = self.cwd / "+quit:2"
        literal.write_text("中文 x\n")
        (self.cwd / "+quit:2:1:8").touch()
        match = {"path": {"text": literal.name}, "line_number": 1, "lines": {"text": "中文 x\n"},
                 "submatches": [{"match": {"text": "x"}, "start": 7, "end": 8}]}
        inverted = {"path": {"bytes": base64.b64encode(os.fsencode(self.source.name)).decode()},
                    "lines": {"text": "one\n"}, "line_number": 1, "submatches": []}
        paths.write_text(json.dumps({"type": "match", "data": match}))
        self.assertEqual(self.invoke("--rg-json", paths)[0][4:],
                         ["+call JVideOpenMatches([[1,8]], 0)", "--", str(literal)])
        paths.write_text("\r\n".join(json.dumps({"type": "match", "data": row})
                                     for row in (match, inverted, match)))
        self.env.update(JVIDE_HOST="frost", JTERM_VIM9_ADDR="old")
        argv, _, env = self.invoke("--rg-json", paths, "--tabs")
        self.assertNotIn("JVIDE_HUNK_DIGESTS", env)
        self.assertEqual(env["JVIDE_MATCH_RANGES"],
                         match_record("中文 x") + match_record("one") + match_record("中文 x"))
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000001000000000001")
        self.assertEqual(argv[4:], ["-p", "+call JVideOpenMatches([[1,8],[1,1],[1,8]], 1)", "--",
                                    str(literal), str(self.source), str(literal)])
        self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
        self.assertNotIn("JTERM_VIM9_ADDR", env)
        for flags in (("--files-from", paths), ("--null",), ("--here",), ("--host", "ember"),
                      ("--doctor",), ("--at", "1:1"), ("more",)):
            with self.subTest(flags=flags):
                self.invoke("--rg-json", paths, *flags, ok=False)

    def test_rg_json_only_complete_single_line_matches_have_selection_lengths(self):
        paths = self.home / "matches.jsonl"
        text = "甲🌐ABC\r\nBB\nCD\r\n文"
        self.source.write_bytes(text.encode())
        # One multiline event with a 10-byte match, a zero-width hit, CR,
        # LF, a match across lines, a trailing CRLF and a partial UTF-8 byte.
        parts = ["甲🌐ABC".encode(), b"", b"\r", b"\n", b"BB\nC", b"D\r\n", "文".encode()[:1]]
        spans = []
        offset = 0
        for part in parts:
            spans.append({"start": offset, "end": offset + len(part),
                          "match": {"bytes": base64.b64encode(part).decode()}})
            offset += len(part)
        data = {"path": {"text": self.source.name}, "line_number": 1, "lines": {"text": text},
                "submatches": spans}
        paths.write_text(json.dumps({"type": "match", "data": data}))
        argv, _, env = self.invoke("--rg-json", paths)
        self.assertEqual(argv[4], "+call JVideOpenMatches([[1,1],[1,11],[1,11],[1,12],[2,1],[3,2],[4,1]], 0)")
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "00000a" + "000000" * 6)
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("甲🌐ABC") * 4 + match_record("BB", "CD")
                         + match_record("CD") + match_record("文"))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_grep_preserves_complete_flags_and_spacing_marks_but_rejects_fragments(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        self.source.write_text("🇨🇳🇬🇧🇯🇵 நி நி\n")
        argv, _, env = self.invoke("--grep", "🇨|🇳|🇬🇧|🇯🇵|ந|ி")
        self.assertEqual(argv[4], "+call JVideOpenMatches([[1,1],[1,5],[1,9],[1,17],[1,26],[1,29],[1,33],[1,36]], 0)")
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000000" * 2 + "000008" * 2 + "000000" * 4)
        _, _, whole = self.invoke("--grep", "நி", "--grep", "🇨🇳")
        self.assertEqual(whole["JVIDE_MATCH_LENGTHS"], "000008000006000006")

    def test_rg_json_carries_ranges_for_5000_hits_on_one_unterminated_line(self):
        paths = self.home / "matches.jsonl"
        line = "x" * 5000
        self.source.write_text(line)
        data = {"path": {"text": self.source.name}, "line_number": 1, "lines": {"text": line},
                "submatches": [{"start": i, "end": i + 1, "match": {"text": "x"}} for i in range(5000)]}
        paths.write_text(json.dumps({"type": "match", "data": data}))
        argv, _, env = self.invoke("--rg-json", paths)
        self.assertEqual(len(argv[6:]), 5000)
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record(line) * 5000)
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000001" * 5000)
        points = self.home / "points"
        points.write_bytes(self.locations("--rg-json", paths))
        self.assertEqual(self.invoke("--locations-from", points)[0], argv)

    def test_rg_json_filters_literal_names_and_aliases_from_the_search_directory(self):
        paths = self.home / "matches.jsonl"
        src = self.cwd / "src"
        literal = src / "新 [1]*:3"
        generated = src / "generated/file"
        sibling = self.cwd / "src2/other"
        outside = self.home / "external"
        alias = self.cwd / "-alias"
        for file in (literal, generated, sibling, outside):
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("one\n")
        alias.symlink_to(literal)
        names = [str(sibling), "./src/" + literal.name, "src/generated/file",
                 alias.name, str(literal), str(outside)]
        with paths.open("w") as stream:
            for name in names:
                data = {"path": {"bytes": base64.b64encode(os.fsencode(name)).decode()},
                        "line_number": 1, "lines": {"text": "one\n"}, "submatches": []}
                print(json.dumps({"type": "match", "data": data}), file=stream)
        flags = ("--rg-json", paths)
        argv, cwd, env = self.invoke(*flags, "--path", "../home", "--path", "src", "--path", literal,
                                     "--path", generated, "--exclude-path", src / "generated",
                                     "--exclude-path", "absent", "--tabs")
        self.assertEqual(cwd, str(self.cwd))
        self.assertEqual(argv[4:], ["-p", "+call JVideOpenMatches([[1,1],[1,1],[1,1]], 1)",
                                    "--", str(literal), str(literal), str(outside)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("one") * 3)
        self.assertEqual(self.invoke(*flags, "--path", ".", "--exclude-path", "src")[0][6:],
                         [str(sibling), str(alias)])
        self.assertEqual(self.invoke(*flags, "--path=-alias", "--exclude-path", literal)[0][6:], [str(alias)])
        self.assertEqual(self.invoke(*flags, "--path", "src/generated/../" + literal.name)[0][6:],
                         [str(literal), str(literal)])
        self.assertEqual(self.invoke(*flags, "--glob", "src/**", "--exclude-glob", "generated*",
                                     "--exclude-glob", "**/generated/**")[0][6:], [str(literal)] * 2)
        self.assertEqual(self.invoke(*flags, "--glob", "external", "--glob", "./-alias")[0][6:],
                         [str(alias), str(outside)])
        self.assertIn("no matches", self.invoke(*flags, "--glob", "**/external", ok=False))
        for name in ("src/*", "missing", "src/新 1*:3"):
            self.assertIn("no matches", self.invoke(*flags, "--path", name, ok=False))

    def test_rg_json_filters_before_stat_and_location_limit_but_validates_the_input(self):
        paths = self.home / "matches.jsonl"
        flags = ("--rg-json", paths)
        span = {"start": 0, "end": 3, "match": {"text": "one"}}
        data = {"path": {"text": self.source.name}, "line_number": 1, "lines": {"text": "one\n"},
                "submatches": [span]}
        good = json.dumps({"type": "match", "data": data}) + "\n"
        gone = dict(data, path={"text": "generated/missing"})
        dropped = json.dumps({"type": "match", "data": gone}) + "\n"
        paths.write_text(dropped * 5001 + good)
        self.assertIn("existing file", self.invoke(*flags, ok=False))
        argv, _, env = self.invoke(*flags, "--exclude-path", "generated")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1]], 0)", "--", str(self.source)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("one"))
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000003")
        self.assertEqual(self.invoke(*flags, "--path", self.source)[0], argv)
        self.assertEqual(self.invoke(*flags, "--glob", "./*.py")[0], argv)
        # Excluded matches still consume the original input budget.
        event = dropped.encode().rjust(1024 * 1024)
        with paths.open("wb") as output:
            for _ in range(64):
                output.write(event)
            output.write(good.encode())
        self.assertIn("64 MiB", self.invoke(*flags, "--path", self.source, ok=False))
        for invalid in ("{", json.dumps({"type": "match", "data": dict(gone, line_number=0)}),
                        json.dumps({"type": "match", "data": dict(gone, submatches=[dict(span, end=8)])})):
            paths.write_text(good + invalid)
            self.assertIn("line 2", self.invoke(*flags, "--exclude-path", "generated", ok=False))
            self.assertIn("line 2", self.invoke(*flags, "--exclude-glob", "generated/**", ok=False))
        for option in ("--path", "--exclude-path"):
            for value in ("", "bad\nname"):
                self.assertIn("path", self.invoke(*flags, option, value, ok=False))
        for extra in (("--unstaged",), ("--include-untracked",), ("--base", "HEAD"), ("--merge-base",)):
            self.assertIn("require --git-changes", self.invoke(*flags, "--path", ".", *extra, ok=False))

    def test_rg_json_checks_every_event_before_launching(self):
        paths = self.cwd / "matches.jsonl"
        paths.write_text('{"type":"summary","data":{}}\n')
        self.assertIn("no matches", self.invoke("--rg-json", paths, ok=False))
        span = {"start": 0, "end": 3, "match": {"text": "one"}}
        data = {"path": {"text": self.source.name}, "line_number": 1, "lines": {"text": "one\n"},
                "submatches": [span]}
        good = json.dumps({"type": "match", "data": data}) + "\n"
        for invalid in ({"line_number": None}, {"line_number": True}, {"line_number": 2147483648},
                        {"line_number": 2147483647, "lines": {"text": "one\ntwo\n"}, "submatches": []},
                        {"path": {"text": "gone"}}, {"path": {"text": "."}}, {"path": {"text": "a\nb"}},
                        {"lines": {"bytes": "!!!!"}}, {"submatches": None}, {"submatches": [None]},
                        {"submatches": [dict(span, start=-1)]}, {"submatches": [dict(span, end=9)]},
                        {"submatches": [span, span]}, {"lines": {"bytes": "/w=="}},
                        {"lines": {"text": "中"}, "submatches": [{"start": 1, "end": 1, "match": {"text": ""}}]},
                        {"submatches": [dict(span, start=False)]}, {"submatches": [dict(span, end=1)]}):
            with self.subTest(invalid=invalid):
                paths.write_text(good + json.dumps({"type": "match", "data": {**data, **invalid}}))
                self.assertIn("line 2", self.invoke("--rg-json", paths, ok=False))
        paths.write_text(good + '{"type":"match"')
        self.assertIn("line 2", self.invoke("--rg-json", paths, ok=False))
        paths.write_text(good * 5001)
        self.assertIn("5000", self.invoke("--rg-json", paths, ok=False))
        paths.write_bytes(b" " * (1024 * 1024 + 1))
        self.assertIn("1 MiB", self.invoke("--rg-json", paths, ok=False))

    def git(self, *args):
        result = subprocess.run(["git", "-c", "user.name=Fixture", "-c", "user.email=test@example.com", *args],
                                cwd=self.cwd, env=self.env, check=True, capture_output=True, timeout=10)
        return result.stdout.strip()

    def init_changed_search(self, text):
        self.git("init", "-q")
        self.source.write_bytes(text.encode())
        self.git("add", "--", self.source.name)
        self.git("commit", "-qm", "initial")
        (self.bin / "rg").symlink_to(shutil.which("rg"))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_files_ignores_timestamps_without_refreshing_the_index(self):
        self.init_changed_search("TODO\n")
        touched = self.cwd / "touched.py"
        touched.write_text("TODO\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "tracked file")
        index = self.cwd / ".git/index"
        before = index.read_bytes()
        os.utime(touched, (10000, 10000))
        flags = ("--grep", "TODO", "--changed-files")
        self.assertEqual(self.printed(*flags, "--unstaged", status=1), b"")
        self.source.write_text("TODO edit\n")
        for mode in ((), ("--unstaged",)):
            self.assertEqual(self.printed(*flags, *mode), os.fsencode(self.source.name) + b"\n")
        self.assertEqual(index.read_bytes(), before)
        self.assertFalse((self.cwd / ".git/index.lock").exists())

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_files_search_worktree_text_including_unchanged_lines_and_renames(self):
        self.init_changed_search("中文 TODO TODO\nnot changed\nremove\n")
        unchanged = self.cwd / "unchanged.py"
        unchanged.write_text("TODO\n" * 5001)
        self.git("add", "--", unchanged)
        self.git("commit", "-qm", "unrelated")
        dest = self.cwd / "src" / '-改名 "x":1.py'
        dest.parent.mkdir()
        self.git("mv", "--", self.source, dest)
        flags = ("--grep", "TODO", "--changed-files", "--type", "py")
        argv, _, env = self.invoke(*flags, "--staged")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,8],[1,13]], 0)", "--", str(dest), str(dest)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中文 TODO TODO") * 2)
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000004000004")
        self.assertIn("no matches", self.invoke(*flags, "--unstaged", ok=False))
        self.assertIn("no matches", self.invoke("--grep", "TODO", "--changed-lines", ok=False))
        # The index selects the name. It need not agree with worktree contents.
        dest.write_text("TODO worktree\n")
        self.assertEqual(self.invoke(*flags, "--staged")[2]["JVIDE_MATCH_RANGES"], match_record("TODO worktree"))
        self.git("commit", "-qm", "rename")
        dest.write_text("中文 TODO TODO\nnot changed\n")
        self.assertEqual(self.invoke(*flags, "--unstaged")[0], argv)
        self.assertIn("no matches", self.invoke("--grep", "TODO", "--changed-lines", ok=False))
        self.git("restore", "--", dest)
        self.assertIn("no matches", self.invoke(*flags, ok=False))
        self.assertEqual(self.invoke(*flags, "--base", "HEAD~1", "--merge-base")[0], argv)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_files_walk_from_subdirectory_and_filter_untracked_files(self):
        self.init_changed_search("old\n")
        self.source.write_text("TODO\n")
        self.cwd /= "src"
        self.cwd.mkdir()
        (self.cwd / ".gitignore").write_text("ignored.py\n")
        (self.cwd / ".ignore").write_text("skip.py\n")
        for name in ("ok.py", "test.py", "ignored.py", "skip.py", ".private.py", "other.rs", "sub/x.py"):
            file = self.cwd / name
            file.parent.mkdir(exist_ok=True)
            file.write_text("TODO\n")
        (self.cwd / "link.py").symlink_to(self.source)
        flags = ("--grep", "TODO", "--changed-files", "--include-untracked", "--type", "py",
                 "--exclude-glob", "test*", "--max-depth", "1", "--path", "..")
        self.assertEqual(self.invoke(*flags)[0][6:], [str(self.cwd / "ok.py")])
        self.assertEqual(self.invoke(*flags, "--exclude-path", "ok.py", "--hidden")[0][6:],
                         [str(self.cwd / ".private.py")])
        self.assertIn("no matches", self.invoke(*flags, "--glob", "sub/**", ok=False))
        self.assertIn("no matches", self.invoke(*flags, "--glob", "ignored.py", ok=False))
        self.assertIn("working tree", self.invoke(*flags, "--path", "../../", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_changed_files_import_verifies_multiline_hits_and_does_not_need_rg(self):
        self.init_changed_search("first\nlast\n")
        self.source.write_bytes("first\r\n中 last\r\n".encode())
        saved = self.home / "hits.jsonl"
        saved.write_bytes(subprocess.check_output(
            ["rg", "--json", "-U", r"first\r?\n中", self.source.name], cwd=self.cwd))
        (self.bin / "rg").unlink()
        flags = ("--changed-files", "--glob", "*.py")
        argv, _, env = self.invoke("--rg-json", saved, *flags)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1]], 0)", "--", str(self.source)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("first", "中 last"))
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000000")
        self.assertEqual(json.loads(self.tty("--rg-json", "-", *flags, payload=saved.read_bytes()))[0], argv)
        self.source.write_text("first\n中 changed\n")
        self.assertIn("stale matches", self.invoke("--rg-json", saved, *flags, ok=False))
        self.assertIn("no matches", self.invoke("--rg-json", saved, *flags, "--exclude-glob", "*.py", ok=False))

    def test_changed_files_requires_exactly_one_git_search_mode(self):
        for flags in (("--git-changes",), ("--doctor",), (self.source.name,), ("--files-from", "-")):
            self.assertIn("requires --grep", self.invoke("--changed-files", *flags, ok=False))
        for flags in (("--changed-lines",), ("--staged", "--include-untracked"), ("--unstaged", "--base", "HEAD")):
            self.assertIn("error:", self.invoke("--grep", "one", "--changed-files", *flags, ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_git_search_only_requires_single_line_names_for_actual_results(self):
        self.init_changed_search("old\n")
        self.source.write_text("TODO\n")
        other = self.cwd / "unrelated\tfile.txt"
        other.write_text("TODO\n")
        self.git("add", "--all")
        saved = self.home / "matches.jsonl"
        saved.write_bytes(subprocess.check_output(
            ["rg", "--json", "TODO", self.source.name], cwd=self.cwd))
        for mode in ("--changed-files", "--changed-lines"):
            flags = (mode, "--staged")
            expected = self.invoke("--rg-json", saved, *flags)[0]
            self.assertEqual(expected[6:], [str(self.source)])
            self.assertEqual(self.invoke("--grep", "TODO", "--type", "py", *flags)[0], expected)
            self.assertIn("one line", self.invoke("--grep", "TODO", *flags, ok=False))
        self.source.unlink()
        self.source.symlink_to(other)
        self.assertIn("no matches", self.invoke("--rg-json", saved, "--changed-files", "--staged", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_lines_keep_only_complete_matches_and_original_byte_columns(self):
        self.init_changed_search("old\r\nTODO same\r\nold two\r\nend\r\nTODO neighbor\r\nremove\r\n")
        self.source.write_bytes("\ufeff中文 TODO TODO\r\nTODO same\r\nbegin\r\nfinish\r\nend\r\nTODO neighbor\r\n".encode())
        # The first changed run starts with a BOM. The second is two
        # lines. Neither unchanged context nor the deletion anchor counts.
        argv, _, env = self.invoke("--grep", "TODO", "--grep", r"begin\r?\nfinish",
                                   "--changed-lines", "--multiline", "--type", "py")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,8],[1,13],[3,1]], 0)",
                                    "--", *([str(self.source)] * 3)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中文 TODO TODO") * 2 + match_record("begin", "finish"))
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000004000004000000")
        self.assertNotIn("JVIDE_HUNK_DIGESTS", env)
        for pattern in (r"finish\r?\nend", r"same\r?\nbegin", "neighbor"):
            self.assertIn("no matches", self.invoke("--grep", pattern, "--multiline", "--changed-lines", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_lines_map_staged_hits_and_refuse_overlaps(self):
        self.init_changed_search("first\nsecond\nthird\nold\nlast\n")
        staged = "first\nsecond\nthird\nTODO staged\nlast\n"
        self.source.write_text(staged)
        self.git("add", "--", self.source.name)
        self.source.write_text("TODO new\n" + staged)
        flags = ("--grep", "TODO", "--changed-lines")
        self.assertEqual(self.invoke(*flags, "--staged")[0][4], "+call JVideOpenMatches([[5,1]], 0)")
        self.assertEqual(self.invoke(*flags, "--unstaged")[0][4], "+call JVideOpenMatches([[1,1]], 0)")
        self.assertEqual(self.invoke(*flags)[0][4], "+call JVideOpenMatches([[1,1],[5,1]], 0)")
        self.git("commit", "-qm", "staged edit")
        self.assertEqual(self.invoke(*flags, "--base", "HEAD~1", "--merge-base")[0][4],
                         "+call JVideOpenMatches([[1,1],[5,1]], 0)")
        self.source.write_text(staged.replace("staged", "conflict"))
        self.assertIn("cannot map", self.invoke(*flags, "--base", "HEAD~1", "--staged", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_lines_respect_rg_walk_subdirectories_and_untracked_scope(self):
        self.init_changed_search("old\n")
        root = self.cwd
        inner = root / "inner"
        inner.mkdir()
        for name in ("ignored.py", ".dot.py", "keep.py", "sub/skip.py", "other.rs"):
            file = inner / name
            file.parent.mkdir(exist_ok=True)
            file.write_text("TODO\n")
        self.git("add", "--", "inner/ignored.py", "inner/keep.py")
        (inner / ".ignore").write_text("ignored.py\n")
        self.source.write_text("TODO\n")
        self.cwd = inner
        flags = ("--changed-lines", "--grep", "TODO", "--word-regexp", "--type", "py")
        self.assertEqual(self.invoke(*flags)[0][6:], [str(inner / "keep.py")])
        argv, _, _ = self.invoke(*flags, "--include-untracked", "--hidden", "--max-depth", "1")
        self.assertCountEqual(argv[6:], [str(inner / name) for name in (".dot.py", "keep.py")])
        self.assertEqual(self.invoke(*flags, "--include-untracked", "--path", ".", "--exclude-path",
                                     "keep.py")[0][6:], [str(inner / "sub/skip.py")])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_changed_lines_filter_before_staged_verification_and_untracked_reads(self):
        self.init_changed_search("old\n")
        self.source.write_bytes(b"TODO\r")
        skipped = ["ignored.py", ".hidden.py", "src/nested.py", "other.rs"]
        for name in skipped:
            path = self.cwd / name
            path.parent.mkdir(exist_ok=True)
            path.write_text("stage\n")
        self.git("add", "--", self.source.name, *skipped)
        for name in skipped:
            (self.cwd / name).write_text("conflict\n")
        (self.cwd / ".ignore").write_text("ignored.py\n")
        flags = ("--changed-lines", "--grep", "TODO", "--type", "py", "--max-depth", "1")
        argv, _, env = self.invoke(*flags, "--staged")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1]], 0)", "--", str(self.source)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("TODO\r"))
        self.assertIn("cannot map", self.invoke(*flags, "--staged", "--hidden", ok=False))
        by_glob = ("--changed-lines", "--grep", "TODO", "--staged", "--hidden", "--glob", "./*.py")
        self.assertEqual(self.invoke(*by_glob, "--exclude-glob", ".*")[0], argv)
        self.assertIn("cannot map", self.invoke(*by_glob, ok=False))
        self.assertEqual(self.invoke("--git-changes", "--staged", "--glob", "./*.py",
                                     "--exclude-glob", ".*", "--exclude-path", "ignored.py")[0][6:],
                         [str(self.source)])
        skipped_file = self.cwd / "other.rs"
        skipped_file.unlink()
        self.assertEqual(self.invoke(*flags, "--staged")[0], argv)
        skipped_file.symlink_to(self.source)
        self.assertEqual(self.invoke(*flags, "--staged")[0], argv)
        self.assertIn("cannot map", self.invoke("--git-changes", "--staged", "--path", "other.rs", ok=False))
        saved = self.home / "selected.jsonl"
        saved.write_bytes(subprocess.check_output(
            ["rg", "--no-config", "--json", "--", "TODO", self.source.name], cwd=self.cwd))
        imported = ("--rg-json", saved, "--changed-lines", "--staged")
        self.assertEqual(self.invoke(*imported)[0], argv)
        piped = self.tty("--rg-json", "-", "--changed-lines", "--staged", payload=saved.read_bytes())
        self.assertEqual(json.loads(piped)[0], argv)
        (self.cwd / "other.txt").write_bytes(b"\xff\xfe")
        self.assertEqual(self.invoke(*flags, "--include-untracked")[0], argv)
        with (self.cwd / "large.txt").open("wb") as large:
            large.truncate(64 * 1024 * 1024 + 1)
        self.assertEqual(self.invoke("--rg-json", saved, "--changed-lines", "--include-untracked")[0], argv)
        self.source.write_text("overlap\n")
        self.assertIn("cannot map", self.invoke(*imported, ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_changed_lines_verify_saved_results_and_do_not_count_unchanged_hits(self):
        self.init_changed_search("TODO\n" * 5001 + "old\n")
        self.source.write_text("TODO\n" * 5001 + "TODO now\n")
        saved = self.home / "results.jsonl"
        saved.write_bytes(subprocess.check_output(
            ["rg", "--no-config", "--json", "--", "TODO", self.source.name], cwd=self.cwd))
        argv, _, env = self.invoke("--rg-json", saved, "--changed-lines")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[5002,1]], 0)", "--", str(self.source)])
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("TODO now"))
        self.assertEqual(self.invoke("--grep", "TODO", "--changed-lines")[0], argv)
        self.source.write_text("TODO\n" * 5001 + "changed since search\n")
        self.assertIn("stale matches", self.invoke("--rg-json", saved, "--changed-lines", ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_changed_lines_require_saved_paths_to_refer_to_the_git_file(self):
        self.init_changed_search("old\n")
        self.source.write_text("TODO\n")
        saved = self.home / "results.jsonl"
        events = subprocess.check_output(["rg", "--no-config", "--json", "--", "TODO", self.source.name],
                                         cwd=self.cwd).splitlines()
        hit = next(e for e in map(json.loads, events) if e["type"] == "match")
        (self.cwd / "dir").mkdir()
        (self.cwd / "alias").symlink_to(self.cwd / "dir")
        (self.cwd / "dir" / "sub").mkdir()
        (self.cwd / "redirect").symlink_to(self.cwd / "dir" / "sub")
        (self.cwd / "dir" / self.source.name).write_text("TODO\n")
        for prefix in ("missing", "redirect", "alias"):
            hit["data"]["path"] = {"text": f"{prefix}/../{self.source.name}"}
            saved.write_text(json.dumps(hit))
            if prefix == "alias":
                self.assertEqual(self.invoke("--rg-json", saved, "--changed-lines")[0][-1], str(self.source))
            else:
                self.assertIn("same file", self.invoke("--rg-json", saved, "--changed-lines", ok=False))

    def test_change_context_requires_changed_lines_and_a_valid_distance(self):
        for options in (("--grep", "x"), ("--git-changes",), ("--rg-json", "-", "--changed-files")):
            self.assertIn("requires --changed-lines", self.invoke(*options, "--change-context", "0", ok=False))
        for n in ("-1", "1.5", "2147483648"):
            self.assertIn("--change-context", self.invoke("--grep", "x", "--changed-lines",
                                                         "--change-context", n, ok=False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_change_context_merges_nearby_runs_and_keeps_only_complete_matches(self):
        self.init_changed_search("far\n中文 TODO TODO\nold\nbetween\nnear\nold2\ntail\naway\nremove\nend\n")
        self.source.write_text("far\n中文 TODO TODO\nnew\nbetween\nnear\nnew2\ntail\naway\nend\n")
        flags = ("--changed-lines", "--change-context", "1")
        argv, _, env = self.invoke("--grep", "TODO|away|end", *flags)
        self.assertEqual(argv[4], "+call JVideOpenMatches([[2,8],[2,13]], 0)")
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("中文 TODO TODO") * 2)
        self.assertEqual(env["JVIDE_MATCH_LENGTHS"], "000004" * 2)
        # Adjacent 2..4 and 5..7 windows can contain one multiline hit.
        pattern = r"new\nbetween\nnear\nnew2\ntail"
        argv, _, env = self.invoke("--grep", pattern, "--multiline", *flags)
        self.assertEqual(argv[4], "+call JVideOpenMatches([[3,1]], 0)")
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("new", "between", "near", "new2", "tail"))
        for over in (pattern + r"\naway", r"far\n中文", r"away\nend"):
            self.assertIn("no matches", self.invoke("--grep", over, "--multiline", *flags, ok=False))
        # Overlapping windows cannot duplicate hits. Zero is the original exact mode.
        self.assertEqual(self.invoke("--grep", "near", "--changed-lines", "--change-context=2")[0][4],
                         "+call JVideOpenMatches([[5,1]], 0)")
        exact = ("--grep", "TODO|new", "--changed-lines")
        self.assertEqual(self.invoke(*exact), self.invoke(*exact, "--change-context=0"))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for the fixture")
    def test_change_context_follows_mapped_worktree_coordinates_and_checks_saved_text(self):
        self.init_changed_search("hit far\nhead\nold\nhit below\nhit last\n")
        staged = "hit far\nhead\nnew\nhit below\nhit last\n"
        self.source.write_text(staged)
        self.git("add", "--", self.source.name)
        disk = "hit first\n" + staged.replace("head", "head\nhit inserted")
        self.source.write_text(disk)
        flags = ("--changed-lines", "--staged", "--change-context", "1", "--glob", "*.py")
        expected = self.invoke("--grep", "hit", *flags)
        self.assertEqual(expected[0][4], "+call JVideOpenMatches([[4,1],[6,1]], 0)")
        saved = self.home / "saved.jsonl"
        saved.write_bytes(subprocess.check_output(
            ["rg", "--no-config", "--json", "hit", self.source.name], cwd=self.cwd))
        self.assertEqual(self.invoke("--rg-json", saved, *flags), expected)
        piped = self.tty("--rg-json", "-", *flags, payload=saved.read_bytes())
        self.assertEqual(json.loads(piped), expected)
        self.source.write_text(disk.replace("inserted", "modified"))
        self.assertIn("stale matches", self.invoke("--rg-json", saved, *flags, ok=False))
        self.assertEqual(self.git("show", ":" + self.source.name), staged.strip().encode())

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_change_context_zero_preserves_separate_runs_after_an_unstaged_deletion(self):
        self.init_changed_search("first\ngap\nlast\n")
        self.source.write_text("start\ngap\nfinish\n")
        self.git("add", "--", self.source.name)
        self.source.write_text("start\nfinish\n")
        flags = ("--grep", r"start\nfinish", "--multiline", "--changed-lines", "--staged")
        for context in ((), ("--change-context", "0")):
            self.assertIn("no matches", self.invoke(*flags, *context, ok=False))
        argv, _, env = self.invoke(*flags, "--change-context", "1")
        self.assertEqual(argv[4], "+call JVideOpenMatches([[1,1]], 0)")
        self.assertEqual(env["JVIDE_MATCH_RANGES"], match_record("start", "finish"))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_change_context_rechecks_each_contributing_run_after_search(self):
        self.init_changed_search("old\nhit\nold2\n")
        self.source.write_text("new\nhit\nnew2\n")
        # The hit and first anchor are still correct, but the second run
        # was edited between obtaining the Git patch and reading the hit.
        rg = self.bin / "rg"
        rg.unlink()
        rg.write_text(f"""#!/usr/bin/env python3
import os, sys
from pathlib import Path
if '--json' in sys.argv:
    Path({str(self.source)!r}).write_text('new\\nhit\\nlater\\n')
os.execv({shutil.which('rg')!r}, sys.argv)
""")
        rg.chmod(0o700)
        self.assertIn("stale matches", self.invoke("--grep", "hit", "--changed-lines", "--change-context", "1",
                                                   ok=False))

    def test_changed_lines_require_a_search_and_a_git_comparison(self):
        for flags in (("--git-changes",), ("--files-from", "-"), ("--doctor",), (self.source.name,)):
            self.assertIn("requires --grep", self.invoke("--changed-lines", *flags, ok=False))
        self.assertIn("working tree", self.invoke("--changed-lines", "--rg-json", "-", ok=False))

    def test_git_changes_from_subdirectory_preserves_renames_and_ignores_fake_headers(self):
        root = self.cwd
        self.git("init", "-q")
        lines = [f"unchanged {i}\n" for i in range(30)]
        self.source.write_text("".join(lines))
        self.git("add", "--", self.source.name)
        self.git("commit", "-qm", "initial")
        renamed = root / "-改名 \\ \" ' | $(touch BAD) #.txt:21"
        self.git("mv", "--", self.source.name, renamed.name)
        lines[1:1] = ["++ another.txt\n", "@@ -1 +999 @@\n", "diff --git a/fake b/fake\n"]
        renamed.write_text("".join(lines))
        self.git("add", "--", renamed.name)
        lines[16] = "unstaged change\n"
        renamed.write_text("".join(lines))
        (root / "another.txt").touch()

        # Neither a configured diff program nor a text conversion may run.
        hook = self.bin / "external"
        hook.write_text("#!/bin/sh\ntouch BAD\nexit 1\n")
        hook.chmod(0o700)
        (root / ".gitattributes").write_text("* diff=fixture\n")
        for key, value in (("diff.fixture.textconv", "external"), ("diff.relative", "true"),
                           ("diff.srcPrefix", "source/"), ("diff.dstPrefix", "custom/"),
                           ("diff.interHunkContext", "99"), ("color.ui", "always")):
            self.git("config", key, value)
        self.env.update(JVIDE_HOST="frost", GIT_EXTERNAL_DIFF="external", GIT_DIFF_OPTS="--unified=8")
        self.cwd = root / "sub directory"
        self.cwd.mkdir()
        for quote in ("true", "false"):
            self.git("config", "core.quotePath", quote)
            argv, cwd, env = self.invoke("--git-changes", "--tabs")
            self.assertEqual(argv[4:], ["-p", "+call JVideOpenMatches([[2,1],[17,1]], 1, [3,1])",
                                         "--", str(renamed), str(renamed)])
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(env["JTERM_VIM9_AUTO_GUI"], "0")
            self.assertFalse((root / "BAD").exists())
        # Relative Git environment variables are interpreted from the caller,
        # even when the diff spans files outside the current directory.
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        self.assertEqual(self.invoke("--git-changes", "--tabs")[0], argv)
        self.assertEqual(self.invoke("--git-changes", "--tabs", "--path", "../" + renamed.name)[0], argv)
        self.assertIn("no tracked text", self.invoke("--git-changes", "--path", self.source, ok=False))
        self.assertEqual(self.invoke("--git-changes", "--tabs", "--exclude-path", self.source)[0], argv)
        self.assertIn("no tracked text", self.invoke("--git-changes", "--exclude-path", renamed, ok=False))
        argv, _, _ = self.invoke("--git-changes", "--unstaged", "--exclude-path", self.source)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[17,1]], 0, [1])", "--", str(renamed)])
        argv, _, env = self.invoke("--git-changes", "--staged", "--path", renamed, "--exclude-path", self.source)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[2,1]], 0, [3])", "--", str(renamed)])
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], hashlib.sha256("".join(lines[1:4]).encode()).hexdigest()[:16])
        self.assertFalse((root / "BAD").exists())

    def test_git_changes_deletion_anchors_and_non_text_changes(self):
        self.git("init", "-q")
        source = self.cwd / " a file "
        source.write_text("1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n")
        binary = self.cwd / "binary"
        binary.write_bytes(b"\x00old")
        link = self.cwd / "link"
        link.symlink_to(source.name)
        empty = self.cwd / "empty"
        empty.write_text("to remove\n")
        (self.cwd / "renamed").write_text("same\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        self.source.unlink()
        binary.write_bytes(b"\x00new")
        link.unlink()
        link.symlink_to(binary.name)
        self.git("mv", "renamed", "new name")
        (self.cwd / "untracked").write_text("ignore\n")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        source.write_text("2\n3\n4\n6\n7\n8\n9\n")
        empty.write_text("")
        argv, _, env = self.invoke("--git-changes")
        self.assertEqual(argv[4:], [
            "+call JVideOpenMatches([[1,1],[3,1],[7,1],[1,1]], 0, [0,0,0,0])", "--",
            str(source), str(source), str(source), str(empty)])
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], hashlib.sha256(b"").hexdigest()[:16] * 4)
        anchors, _, meta = self.invoke("--git-changes", "--lines", "1")
        self.assertEqual(self.locations("--git-changes", "--lines", "1"),
                         os.fsencode(f"{source.name}:1:1\n{empty.name}:1:1\n"))
        self.assertEqual(anchors[4:], ["+call JVideOpenMatches([[1,1],[1,1]], 0, [0,0])",
                                      "--", str(source), str(empty)])
        self.assertEqual(meta["JVIDE_HUNK_DIGESTS"], hashlib.sha256(b"").hexdigest()[:16] * 2)
        self.git("add", "--update")
        self.assertEqual(self.invoke("--git-changes", "--staged")[0], argv)

    def test_git_staged_review_does_not_refresh_or_lock_index_on_mapping_failure(self):
        self.git("init", "-q")
        other = self.cwd / "touched"
        other.write_text("original\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        other.write_text("staged\n")
        self.source.write_text("staged\n")
        self.git("add", "--update")
        index = self.cwd / ".git/index"
        before = index.read_bytes()
        os.utime(other, (10000, 10000))
        flags = ("--git-changes", "--staged", "--print-review")
        self.assertEqual(len(json.loads(self.exported(*flags))["items"]), 2)
        self.assertEqual(index.read_bytes(), before)
        self.source.write_text("conflicting\n")
        self.assertIn(b"cannot map", self.exported(*flags, status=2))
        self.assertFalse((self.cwd / ".git/index.lock").exists())
        self.assertEqual(index.read_bytes(), before)

    def test_git_staged_moves_untouched_runs_and_deletion_boundaries_without_writing_the_index(self):
        self.git("init", "-q")
        lines = [f"line {n}\n" for n in range(1, 21)]
        self.source.write_text("".join(lines))
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        lines[2:4] = ["stage A\n", "stage B\n"]
        lines[9] = "stage C\n"
        lines[17] = "stage D\n"
        del lines[14]
        self.source.write_text("".join(lines))
        self.git("add", "--all")
        index = self.cwd / ".git/index"
        before = index.read_bytes()
        # A replacement between two staged ranges, two insertions, and a
        # deletion shift each run by a different amount.
        lines[15:15] = ["new\n"]
        del lines[10:12]
        lines[6:7] = ["extra 1\n", "extra 2\n", "extra 3\n"]
        lines.insert(2, "prefix\n")
        self.source.write_text("".join(lines))
        flags = ("--git-changes", "--staged", "--path", ".")
        argv, _, env = self.invoke(*flags)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[4,1],[13,1],[15,1],[19,1]], 0, [2,1,0,1])",
                                     "--", *([str(self.source)] * 4)])
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], "".join(
            hashlib.sha256(x).hexdigest()[:16] for x in (b"stage A\nstage B\n", b"stage C\n", b"", b"stage D\n")))
        self.assertEqual(self.invoke(*flags, "--base", "HEAD", "--merge-base")[0], argv)
        page, _, meta = self.invoke(*flags, "--skip-per-file", "1", "--limit-per-file", "2")
        self.assertEqual(page[4:], ["+call JVideOpenMatches([[13,1],[15,1]], 0, [1,0])",
                                     "--", str(self.source), str(self.source)])
        self.assertEqual(meta["JVIDE_HUNK_DIGESTS"], env["JVIDE_HUNK_DIGESTS"][16:48])
        self.assertEqual(self.invoke(*flags, "--lines", "4:15", "--exclude-lines", "5")[0], page)
        self.assertEqual(self.printed(*flags, "--lines", "3:4", status=1), b"")
        self.assertEqual(self.invoke(*flags, "--lines", "4:15", "--skip-per-file", "1")[0], page)
        self.assertEqual(index.read_bytes(), before)
        lines.insert(15, "line 15\n")  # Restore the staged deletion only on disk.
        self.source.write_text("".join(lines))
        self.assertIn("cannot map", self.invoke(*flags, ok=False))
        self.assertIn("cannot map", self.invoke(*flags, "--limit-per-file", "1", ok=False))
        self.assertIn("cannot map", self.invoke(*flags, "--lines", "4:5", ok=False))
        self.assertEqual(index.read_bytes(), before)

    def test_git_staged_before_first_commit_rejects_overlaps_and_respects_path_filters(self):
        self.git("init", "-q")
        other = self.cwd / "mapped"
        other.write_bytes("\ufeff新增\r\ntext".encode())
        self.git("add", "--all")
        flags = ("--git-changes", "--staged")
        for extra in (("--unstaged",), ("--include-untracked",)):
            self.assertIn("--staged", self.invoke(*flags, *extra, ok=False))
        self.assertIn("require --git-changes", self.invoke("--staged", ok=False))
        self.assertEqual(self.invoke(*flags)[0][4:], [
            "+call JVideOpenMatches([[1,1],[1,1]], 0, [2,2])", "--", str(other), str(self.source)])
        for text in ("one\n插入\n中文 x\n", "one\n", "one\n替换\n", ""):
            self.source.write_text(text)
            self.assertIn("cannot map", self.invoke(*flags, ok=False))
            argv, _, env = self.invoke(*flags, "--exclude-path", self.source)
            self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1]], 0, [2])", "--", str(other)])
            self.assertEqual(env["JVIDE_HUNK_DIGESTS"], hashlib.sha256("新增\ntext\n".encode()).hexdigest()[:16])
        self.source.unlink()
        self.assertIn("cannot map", self.invoke(*flags, ok=False))
        self.source.symlink_to(other)
        self.assertIn("cannot map", self.invoke(*flags, ok=False))

    def test_git_staged_checks_disk_even_when_git_hides_local_edits(self):
        self.git("init", "-q")
        self.source.write_text("first\nsecond\ndeleted\nlast\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        index = "first\nsecond\nlast\n"
        self.source.write_text(index)
        self.git("add", "--all")
        flags = ("--git-changes", "--staged")
        # A pure deletion has no new text to check, and the repeated prefix
        # would also make its anchor look right at the old line number.
        for flag in ("assume-unchanged", "skip-worktree"):
            self.git("update-index", "--" + flag, "--", self.source.name)
            self.source.write_text("first\nsecond\n" + index)
            self.assertEqual(self.git("diff"), b"")
            self.assertIn("cannot map", self.invoke(*flags, ok=False))
            self.source.write_text(index)
            self.assertIn("[[2,1]]", self.invoke(*flags)[0][4])
            self.git("update-index", "--no-" + flag, "--", self.source.name)
        self.source.write_bytes(index.encode() + b"\0")
        self.assertIn("cannot map", self.invoke(*flags, ok=False))

    def test_git_staged_checks_sha256_and_eol_conversion_including_split_crlf(self):
        self.git("init", "-q", "--object-format=sha256")
        self.git("config", "core.autocrlf", "true")
        self.source.write_bytes(b"a" * 65535 + b"\r\nstaged\r\nend")
        self.source.chmod(0o755)
        self.git("add", "--all")
        self.source.chmod(0o644)
        self.assertNotIn(b"\r", self.git("show", ":" + self.source.name))
        flags = ("--git-changes", "--staged")
        self.assertIn("[[1,1]]", self.invoke(*flags)[0][4])
        self.source.write_bytes(b"before\r\n" + self.source.read_bytes())
        self.assertIn("[[2,1]]", self.invoke(*flags)[0][4])

    def test_git_changes_requires_git_and_accepts_unborn_worktrees(self):
        self.env["GIT_CEILING_DIRECTORIES"] = str(self.cwd.parent)
        self.assertIn("Git working tree", self.invoke("--git-changes", ok=False))
        self.git("init", "-q")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        self.git("add", "--", self.source.name)
        (self.cwd / "untracked").write_text("ignore me\n")
        self.assertIn("no tracked text", self.invoke("--git-changes", "--unstaged", ok=False))
        self.source.write_text("")
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        self.assertEqual(self.invoke("--git-changes", "--unstaged")[0][4:], [
            "+call JVideOpenMatches([[1,1]], 0, [0])", "--", str(self.source)])
        self.source.write_text("worktree\n")
        self.assertEqual(self.invoke("--git-changes", "--tui")[0][4:], [
            "+call JVideOpenMatches([[1,1]], 0, [1])", "--", str(self.source)])
        for flags in (("--files-from", self.source), ("--rg-json", "-"), ("--null",), ("--here",),
                      ("--host", "ember"), ("--doctor",), ("--setup-debug",), ("--workspace",),
                      ("--terminal",), ("--at", "1:1"), ("--split",), ("more",)):
            with self.subTest(flags=flags):
                self.invoke("--git-changes", *flags, ok=False)
        (self.bin / "python3").symlink_to(sys.executable)
        self.env["PATH"] = str(self.bin)
        self.assertIn("Git on PATH", self.invoke("--git-changes", ok=False))

    def test_git_include_untracked_appends_only_nonignored_regular_text(self):
        root = self.cwd.rename(self.cwd.with_name("root [1]*"))
        self.cwd = root
        self.source = root / self.source.name
        self.git("init", "-q")
        (root / ".gitignore").write_text("*.log\ngenerated/\n")
        (root / ".git/info/exclude").write_text("local.txt\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        self.source.write_text("one\ntracked\n")
        self.cwd = root / "sub dir"
        self.cwd.mkdir()
        (self.cwd / "generated").mkdir()
        for name in ("skip.log", "generated/file", "local.txt"):
            (self.cwd / name).write_text("ignored\n")
        (self.cwd / "binary").write_bytes(b"looks like text\n" * 5000 + b"\0")
        (self.cwd / "invalid").write_bytes(b"partial UTF-8 \xe4")
        (self.cwd / "link").symlink_to(self.source)
        (self.cwd / "empty").touch()
        os.mkfifo(self.cwd / "pipe")
        flags = ("--git-changes", "--include-untracked")
        self.assertIn("no text changes", self.invoke(*flags, "--path", ".", ok=False))
        new = self.cwd / '-新 "file" \\ | $(touch BAD) # [1]:20'
        new.write_bytes("\ufeff中文\r\n\r\n\ufeff终".encode())
        first = root / "+quit"
        first.write_text("\n")
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        before = self.git("ls-files", "--stage", "--", str(root))
        digests = "".join(hashlib.sha256(text.encode()).hexdigest()[:16]
                          for text in ("tracked\n", "\n", "中文\n\n\ufeff终\n"))
        for extra in ((), ("--unstaged",), ("--base", "HEAD", "--merge-base")):
            with self.subTest(extra=extra):
                argv, cwd, env = self.invoke(*flags, *extra)
                self.assertEqual(cwd, str(self.cwd))
                self.assertEqual(argv[4:], ["+call JVideOpenMatches([[2,1],[1,1],[1,1]], 0, [1,1,3])",
                                            "--", str(self.source), str(first), str(new)])
                self.assertEqual(env["JVIDE_HUNK_DIGESTS"], digests)
        self.assertEqual(self.git("ls-files", "--stage", "--", str(root)), before)
        self.git("config", "core.quotePath", "false")
        argv, _, _ = self.invoke(*flags, "--path", first, "--path", ".", "--path=" + new.name,
                                 "--exclude-path", first)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1]], 0, [3])", "--", str(new)])
        self.assertIn("no text changes", self.invoke(*flags, "--path", new, "--exclude-path", ".", ok=False))

    def test_git_include_untracked_streams_utf8_and_crlf_across_blocks_before_first_commit(self):
        self.git("init", "-q")
        flags = ("--git-changes", "--include-untracked")
        # A CR/LF pair and a UTF-8 character each straddle a read boundary.
        content = b"x" * 65535 + b"\r\n" + b"y" * 65535 + "终\n".encode()
        self.source.write_bytes(content)
        self.assertIn("no tracked text", self.invoke("--git-changes", ok=False))
        argv, _, env = self.invoke(*flags)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1]], 0, [2])", "--", str(self.source)])
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], hashlib.sha256(content.replace(b"\r\n", b"\n")).hexdigest()[:16])
        (self.cwd / "bad\nname").write_text("cannot open")
        self.assertIn("one line", self.invoke(*flags, ok=False))
        self.assertEqual(self.invoke(*flags, "--path", self.source)[0], argv)

    def test_git_include_untracked_read_limit_applies_across_selected_files(self):
        self.git("init", "-q")
        large = self.cwd / "large"
        with large.open("wb") as stream:
            block = b"x" * 1024 * 1024
            for _ in range(32):
                stream.write(block)
        os.link(large, self.cwd / "other")
        flags = ("--git-changes", "--include-untracked")
        self.assertIn("64 MiB", self.invoke(*flags, ok=False))
        self.assertEqual(self.invoke(*flags, "--exclude-path", self.source)[0][5:],
                         ["--", str(large), str(self.cwd / "other")])
        self.assertEqual(self.invoke(*flags, "--path", self.source)[0][5:], ["--", str(self.source)])
        self.assertEqual(self.invoke(*flags, "--glob", "*.py")[0][5:], ["--", str(self.source)])

    def test_git_unstaged_skips_unmerged_paths_even_with_a_stage_two_patch(self):
        root = self.cwd.rename(self.cwd.with_name("work tree [1]:*"))
        self.cwd = root
        self.source = root / self.source.name
        self.git("init", "-q")
        deleted = self.cwd / '冲突 "deleted"'
        deleted.write_text("base\n")
        both = self.cwd / "both"
        both.write_text("first\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "base")
        self.git("checkout", "-qb", "theirs")
        deleted.unlink()
        both.write_text("theirs\n")
        self.git("commit", "-qam", "theirs")
        self.git("checkout", "-qb", "ours", "HEAD~1")
        deleted.write_text("ours\n")
        both.write_text("ours\n")
        self.git("commit", "-qam", "ours")
        with self.assertRaises(subprocess.CalledProcessError) as conflict:
            self.git("merge", "--no-edit", "theirs")
        self.assertEqual(conflict.exception.returncode, 1)
        self.assertEqual(len(self.git("ls-files", "-u").splitlines()), 5)
        # Git emits both a combined diff with a fake +++ path and a
        # regular stage-2 diff for the manually edited modify/delete case.
        both.write_text("+ ../fake\n")
        deleted.write_text("manual resolution\n")
        self.cwd /= "subdirectory"
        self.cwd.mkdir()
        self.assertIn("no tracked text", self.invoke("--git-changes", "--unstaged", ok=False))
        self.assertIn("no tracked text", self.invoke("--git-changes", "--staged", ok=False))
        self.source.write_text("one\nnormal edit\n")
        argv, _, _ = self.invoke("--git-changes", "--unstaged")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[2,1]], 0, [1])", "--", str(self.source)])
        self.git("add", "--", str(self.source))
        self.assertEqual(self.invoke("--git-changes", "--staged")[0], argv)
        self.git("reset", "-q", "HEAD", "--", str(self.source))
        # From outside the worktree Git interprets pathspecs at its root.
        # The unresolved files must still be skipped alongside a normal edit.
        self.cwd = root.parent
        self.env.update(GIT_DIR=f"{root.name}/.git", GIT_WORK_TREE=root.name)
        self.assertEqual(self.invoke("--git-changes", "--unstaged")[0], argv)
        self.env["GIT_LITERAL_PATHSPECS"] = "1"
        self.assertIn("no tracked text", self.invoke("--git-changes", "--unstaged",
                                                   "--path", deleted, ok=False))

    def test_git_changes_refuses_partial_lists(self):
        self.git("init", "-q")
        many = self.cwd / "a"
        many.write_text("".join(f"{i}\n" for i in range(10002)))
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        many.write_text("".join(f"{i}{' changed' if i % 2 else ''}\n" for i in range(10002)))
        self.assertIn("5000", self.invoke("--git-changes", ok=False))
        self.git("add", "--", many.name)
        self.assertIn("5000", self.invoke("--git-changes", "--staged", ok=False))
        self.assertEqual(self.printed("--git-changes", "--staged"), b"a\n")
        argv, _, _ = self.invoke("--git-changes", "--skip-per-file", "5000", "--limit-per-file", "1")
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[10002,1]], 0, [1])", "--", str(many)])
        self.assertEqual(self.printed("--git-changes", "--skip-per-file", "5001", status=1), b"")
        self.assertEqual(self.invoke("--git-changes", "--lines", "10002:")[0], argv)
        many.write_text(many.read_text().removesuffix(" changed\n") + "\n")
        (self.cwd / "new").write_text("one more\n")
        self.assertIn("5000", self.invoke("--git-changes", "--include-untracked", ok=False))
        self.source.write_text("one\nonly this\n")
        self.assertEqual(self.invoke("--git-changes", "--path", self.source)[0][5:], ["--", str(self.source)])
        self.assertEqual(self.invoke("--git-changes", "--exclude-path", many)[0][5:], ["--", str(self.source)])
        many.write_text("a valid hunk\n")
        (self.cwd / "z\ninvalid").write_text("also changed\n")
        self.git("add", "--all")
        self.assertIn("one line", self.invoke("--git-changes", ok=False))
        self.assertEqual(self.invoke("--git-changes", "--path", many)[0][5:], ["--", str(many)])

    def test_git_paths_are_literal_relative_to_the_caller_and_keep_git_order(self):
        root = self.cwd
        self.git("init", "-q")
        names = ["keeper", "x[1]", "x1", "*", ":(glob)*", "--staged", ":!keeper", "子目录/文 件:2"]
        files = [root / "src" / name for name in names]
        sibling = root / "src2/other"
        for file in [*files, sibling]:
            file.parent.mkdir(parents=True, exist_ok=True)
            file.write_text("old\n")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        for file in [*files, sibling]:
            file.write_text("changed\n")
        self.git("config", "diff.relative", "true")
        self.cwd = root / "src"
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        for name in names:
            with self.subTest(name=name):
                argv, cwd, _ = self.invoke("--git-changes", "--path=" + name)
                self.assertEqual(argv[5:], ["--", str(self.cwd / name)])
                self.assertEqual(cwd, str(self.cwd))
        # Duplicates, nested scopes and argument order must not multiply hunks.
        argv, _, _ = self.invoke("--git-changes", "--path", "../src2", "--path", files[-1],
                                 "--path", "子目录", "--path", "keeper", "--path", sibling)
        self.assertEqual(argv[5:], ["--", str(files[0]), str(files[-1]), str(sibling)])
        self.assertEqual(self.invoke("--git-changes", "--path", ".")[0][6:], sorted(map(str, files)))
        self.assertEqual(self.invoke("--git-changes", "--path", root)[0], self.invoke("--git-changes")[0])
        self.assertIn("no tracked text", self.invoke("--git-changes", "--path", "*.txt", ok=False))
        argv, _, _ = self.invoke("--git-changes", "--exclude-path", ".")
        self.assertEqual(argv[5:], ["--", str(sibling)])
        argv, _, _ = self.invoke("--git-changes", "--unstaged", "--exclude-path", "*", "--path", ".",
                                 "--exclude-path", ":(glob)*", "--exclude-path", "x[1]", "--path", "x[1]",
                                 "--exclude-path=--staged", "--exclude-path", "子目录", "--exclude-path", files[-1])
        self.assertEqual(argv[6:], sorted(str(self.cwd / name) for name in ("keeper", "x1", ":!keeper")))
        self.assertIn("no tracked text", self.invoke("--git-changes", "--exclude-path", root, ok=False))

    def test_git_paths_reject_escapes_and_other_launch_modes(self):
        self.git("init", "-q")
        self.git("add", "--all")
        (self.cwd / "outside").symlink_to(self.home)
        for option in ("--path", "--exclude-path"):
            for value in ("", "../sibling", self.home, "outside", "outside/file", "line\nbreak"):
                with self.subTest(option=option, value=value):
                    self.invoke("--git-changes", "--path", ".", option, value, ok=False)
        self.env.update(JVIDE_HUNK_DIGESTS="stale", JVIDE_MATCH_RANGES="stale", JVIDE_MATCH_LENGTHS="old")
        for flags in (("--tui",), ("--here",), ("--host", "forge"), ("--files-from", self.source)):
            with self.subTest(flags=flags):
                for extra in (("--path", "."), ("--exclude-path", "."), ("--unstaged",), ("--include-untracked",)):
                    self.assertIn("require --git-changes", self.invoke(*flags, *extra, ok=False))
                env = self.invoke(*flags)[2]
                self.assertNotIn("JVIDE_HUNK_DIGESTS", env)
                self.assertNotIn("JVIDE_MATCH_RANGES", env)
                self.assertNotIn("JVIDE_MATCH_LENGTHS", env)
        for flags in (("--base", "HEAD"), ("--merge-base",), ("--merge-base", "--base", "HEAD")):
            self.assertIn("error: --unstaged", self.invoke("--git-changes", "--unstaged", *flags, ok=False))

    def test_git_hunk_digests_use_vim_lines_and_preserve_interior_bom(self):
        self.git("init", "-q")
        self.source.write_bytes(b"old one\r\nold two\r\nsame\r\nold end")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        self.source.write_bytes("\ufeff中文\r\n\r\n  新\t \r\nsame\r\n\ufeff终".encode())
        self.env.update(JVIDE_HUNK_DIGESTS="stale", JVIDE_MATCH_RANGES="stale", JVIDE_MATCH_LENGTHS="old")
        argv, _, env = self.invoke("--git-changes", "--path", self.source)
        self.assertNotIn("JVIDE_MATCH_RANGES", env)
        self.assertNotIn("JVIDE_MATCH_LENGTHS", env)
        self.assertEqual(argv[4:], ["+call JVideOpenMatches([[1,1],[5,1]], 0, [3,1])",
                                    "--", str(self.source), str(self.source)])
        expected = "".join(hashlib.sha256(text.encode()).hexdigest()[:16]
                           for text in ("中文\n\n  新\t \n", "\ufeff终\n"))
        self.assertEqual(env["JVIDE_HUNK_DIGESTS"], expected)

    def test_git_changes_resolves_a_commit_or_branch_fork_in_real_vim(self):
        result, source = self.real_vim()
        self.git("init", "-q")
        self.git("add", "--", source.name)
        self.git("commit", "-qm", "fork")
        self.git("checkout", "-qb", "target")
        lines = source.read_text().splitlines(keepends=True)
        lines[149] = "target branch only\n"
        source.write_text("".join(lines))
        self.git("commit", "-qam", "upstream")
        self.git("tag", "-am", "annotated tag", "release")

        self.git("checkout", "-qb", "topic", "HEAD~1")
        lines = source.read_text().splitlines(keepends=True)
        lines[9] = "topic commit\n"
        source.write_text("".join(lines))
        self.git("commit", "-qam", "topic")
        lines[37] = "staged\n"
        source.write_text("".join(lines))
        self.git("add", "--", source.name)
        lines.insert(4, "unstaged insertion\n")
        source.write_text("".join(lines))
        self.cwd /= "subdirectory"
        self.cwd.mkdir()
        self.env.update(GIT_DIR="../.git", GIT_WORK_TREE="..")
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  call writefile([json_encode([views, g:jvide_search_hits])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")
        for flags, rows in (([], [5, 39]), (["--base", "HEAD~1"], [5, 11, 39]),
                            (["--base", "target"], [5, 11, 39, 151]),
                            (["--base=release"], [5, 11, 39, 151]),
                            (["--base", "target", "--merge-base"], [5, 11, 39]),
                            (["--staged", "--base=release"], [11, 39, 151]),
                            (["--staged", "--base", "target", "--merge-base"], [11, 39]),
                            (["--base", "target", "--merge-base", "--path", "../" + source.name,
                              "--exclude-path", "."], [5, 11, 39])):
            with self.subTest(flags=flags):
                self.tty("--git-changes", "--tabs", *flags)
                points = [[row, 1] for row in rows]
                self.assertEqual(json.loads(result.read_text()), [
                    [[str(source), point] for point in points], points])
                result.unlink()

    def test_git_base_requires_one_commit_and_a_shared_history_for_merge_base(self):
        for flags in (("--base", "HEAD"), ("--merge-base",), ("--git-changes", "--merge-base"),
                      ("--tui", "--base", "HEAD"), ("--rg-json", "-", "--base", "tag")):
            with self.subTest(flags=flags):
                self.assertIn("require", self.invoke(*flags, ok=False))
        self.git("init", "-q")
        self.git("add", "--", self.source.name)
        self.assertIn("error: --base", self.invoke("--git-changes", "--base", "HEAD", ok=False))
        self.git("commit", "-qm", "root")
        self.git("tag", "blob", "HEAD:" + self.source.name)
        self.git("tag", "original")
        self.source.write_text("this hunk would be visible against HEAD\n")
        for rev in ("", "--help", "-p", "missing", "blob", "HEAD^{tree}", "^HEAD",
                    "HEAD^!", "HEAD..HEAD", "HEAD...HEAD", "HEAD\nHEAD", "HEAD:foo"):
            with self.subTest(rev=rev):
                self.assertIn("error: --base", self.invoke("--git-changes", "--base=" + rev, ok=False))
        self.invoke("--git-changes", "--base", "HEAD", "--base", "original", ok=False)
        self.git("checkout", "-q", "--orphan", "unrelated")
        self.git("commit", "-qam", "independent history")
        self.assertEqual(self.invoke("--git-changes", "--base", "original")[0][-1], str(self.source))
        self.assertIn("common ancestor", self.invoke("--git-changes", "--base", "original",
                                                     "--merge-base", ok=False))

    def test_review_does_not_interrupt_navigation_with_a_server_install_dialog(self):
        result, source = self.real_vim()
        self.git("init", "-q")
        self.git("add", "--", source.name)
        # Simulate an asynchronous missing-server event with no daemon,
        # no installation and no dependence on locally available servers.
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
let g:simplecc_auto_start = 0
execute 'set runtimepath^=' .. fnameescape(g:jvide_root .. '/runtime')
runtime plugin/simplecc.vim
runtime autoload/simplecc.vim
function! Record() abort
  let prompt = get(g:, 'simplecc_prompt_install', 1)
  if !prompt
    let sid = getscriptinfo({'name': 'autoload/simplecc.vim'})[0].sid
    call call(function(printf('<SNR>%d_OnServerStatus', sid)),
          \ [{'server': 'fixture', 'status': 'notFound', 'installable': v:true}])
  endif
  call writefile([json_encode([prompt, g:simplecc_auto_install, exists(':SimpleCCInstall')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")

        def check(prompt, *flags):
            self.tty(*flags)
            self.assertEqual(json.loads(result.read_text()), [prompt, 0, 2])
            result.unlink()

        check(0, "--tui", source.name)  # forge-kitty
        self.env["TERM_PROGRAM"] = "other"
        check(1, "--tui", source.name)
        check(0, "--tui", source.name, self.source.name)
        check(0, "--tabs", source.name, self.source.name)
        check(0, "--git-changes")
        for host in HOSTS:
            self.env["TERM_PROGRAM"] = host
            check(0, "--tui", source.name)
        self.env["SSH_CONNECTION"] = "remote"
        check(1, "--tui", source.name)
        del self.env["SSH_CONNECTION"]
        (self.home / ".vimrc.before").write_text("let g:simplecc_prompt_install = 1\n")
        check(1, "--tui", source.name)
        check(1, "--tui", source.name, self.source.name)
        check(1, "--tabs", source.name, self.source.name)
        check(1, "--git-changes")

    def test_git_changes_does_not_choose_between_multiple_merge_bases(self):
        self.git("init", "-q")
        self.git("add", "--", self.source.name)
        self.git("commit", "-qm", "root")
        # Two independent merges of the same parents have two best bases.
        a = self.git("commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "a")
        b = self.git("commit-tree", "HEAD^{tree}", "-p", "HEAD", "-m", "b")
        left = self.git("commit-tree", "HEAD^{tree}", "-p", a, "-p", b, "-m", "left")
        right = self.git("commit-tree", "HEAD^{tree}", "-p", b, "-p", a, "-m", "right")
        self.git("update-ref", "HEAD", left)
        self.assertIn("Multiple merge bases", self.invoke("--git-changes", "--base", right,
                                                         "--merge-base", ok=False))

    def test_git_changes_worktree_views_and_repeated_arguments_in_real_vim(self):
        result, source = self.real_vim()
        self.git("init", "-q")
        self.git("add", "--", source.name, self.source.name)
        self.git("commit", "-qm", "initial")
        lines = source.read_text().splitlines(keepends=True)
        lines[37] = "staged\n"
        source.write_text("".join(lines))
        self.git("add", "--", source.name)
        lines[4:4] = ["added\n", "before staged\n"]
        del lines[149]
        source.write_text("".join(lines))
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = []
  if tabpagenr('$') > 1 || winnr('$') > 1
    let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  else
    for cmd in [''] + repeat(['next'], argc() - 1)
      execute cmd
      call add(views, [expand('%:p'), [line('.'), col('.')]])
    endfor
  endif
  let meta = [get(g:, 'jvide_git_hunks', {}), exists('$JVIDE_HUNK_DIGESTS')]
  call writefile([json_encode([views, g:jvide_search_hits, argc(), tabpagenr('$')]), json_encode(meta)], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        points = [[5, 1], [40, 1], [149, 1]]
        digests = "".join(hashlib.sha256(text).hexdigest()[:16]
                          for text in (b"added\nbefore staged\n", b"staged\n", b""))
        for flags, tabs in (([], 1), (["--tabs"], 3)):
            with self.subTest(flags=flags):
                self.tty("--git-changes", *flags)
                state, meta = map(json.loads, result.read_text().splitlines())
                self.assertEqual(state, [[[str(source), point] for point in points], points, 3, tabs])
                self.assertEqual(meta, [{"counts": [2, 1, 0], "digests": digests}, 0])
                result.unlink()
        self.source.write_text("exclude this change\n")
        self.tty("--git-changes", "--staged")
        state, meta = map(json.loads, result.read_text().splitlines())
        self.assertEqual(state, [[[str(source), [40, 1]]], [[40, 1]], 1, 1])
        self.assertEqual(meta, [{"counts": [1], "digests": digests[16:32]}, 0])
        result.unlink()
        points = [[5, 1], [149, 1]]
        for layout in ([], ["--tabs"], ["--split"], ["--vsplit"]):
            with self.subTest(unstaged=True, layout=layout):
                self.tty("--git-changes", "--unstaged", "--path", ".", "--exclude-path", self.source, *layout)
                state, meta = map(json.loads, result.read_text().splitlines())
                self.assertEqual(state, [[[str(source), point] for point in points], points, 2,
                                         2 if layout == ["--tabs"] else 1])
                self.assertEqual(meta, [{"counts": [2, 0], "digests": digests[:16] + digests[-16:]}, 0])
                result.unlink()
        new = self.cwd / "untracked:7"
        new.write_bytes("\ufeff新行\r\n第二行".encode())
        self.tty("--git-changes", "--unstaged", "--include-untracked", "--path", new)
        state, meta = map(json.loads, result.read_text().splitlines())
        self.assertEqual(state, [[[str(new), [1, 1]]], [[1, 1]], 1, 1])
        digest = hashlib.sha256("新行\n第二行\n".encode()).hexdigest()[:16]
        self.assertEqual(meta, [{"counts": [2], "digests": digest}, 0])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for the end-to-end JSON test")
    def test_rg_json_pipe_and_grep_open_the_same_multiline_hits_in_real_vim(self):
        result, other = self.real_vim()
        other.write_text("context\r\n编 A汉\r\n文 x汉 x汉\r\nlast\r\nend\r\n")
        self.source.write_text("end\n")
        payload = subprocess.check_output(["rg", "--no-config", "--json", "-U", "-C1",
                                           r"A汉\r\n文|x汉(?:\r\nlast\r\n)?|end", self.source.name, other.name],
                                          cwd=self.cwd, timeout=10)
        self.source.unlink()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let states = []
  for cmd in [''] + repeat(['next'], argc() - 1)
    execute cmd
    call add(states, [expand('%:p'), line('.'), col('.')])
  endfor
  let ranges = [get(g:, 'jvide_match_ranges', ''), exists('$JVIDE_MATCH_RANGES')]
  let lengths = [get(g:, 'jvide_match_lengths', ''), exists('$JVIDE_MATCH_LENGTHS')]
  call writefile([json_encode([has('ttyin'), argc(), states, ranges, lengths])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        # The third match ends at CRLF. The following line belongs only to the fourth.
        ranges = (match_record("编 A汉", "文 x汉 x汉") + match_record("文 x汉 x汉")
                  + match_record("文 x汉 x汉", "last") + match_record("end"))
        expected = [1, 4, [[str(other), 2, 5], [str(other), 3, 5], [str(other), 3, 10], [str(other), 5, 1]],
                    [ranges, 0], ["000000000004000000000003", 0]]
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        for source in (("--rg-json", "-"),
                       ("--grep", "end", "--grep", r"x汉(?:\r\nlast\r\n)?", "--grep", r"A汉\r\n文", "--multiline")):
            with self.subTest(source=source):
                self.tty(*source, "--path", ".", "--exclude-path", self.source, payload=payload)
                self.assertEqual(json.loads(result.read_text()), expected)
                result.unlink()
        # When only the filter is piped, restore the terminal for Vim too.
        saved = self.home / "saved.json"
        saved.write_bytes(payload)
        self.tty("--rg-json", saved, "--paths-from", "-", "-0", payload=os.fsencode(other.name) + b"\0")
        self.assertEqual(json.loads(result.read_text()), expected)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_grep_opens_each_regex_hit_in_real_vim(self):
        (self.bin / "rg").symlink_to(shutil.which("rg"))
        result, other = self.real_vim()
        other.write_text("文\n")
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let states = [[line('.'), col('.')]]
  next
  call add(states, [line('.'), col('.')])
  call writefile([json_encode([has('ttyin'), argc(), states, g:jvide_match_ranges])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        for payload in (None, b"ignored"):
            self.tty("--grep", "文|x", "--exclude-path", other.name, payload=payload)
            self.assertEqual(json.loads(result.read_text()),
                             [1, 2, [[2, 4], [2, 8]], match_record("中文 x") * 2])
            result.unlink()
        self.git("init", "-q")
        self.git("add", "--all")
        self.git("commit", "-qm", "initial")
        self.source.write_text("replacement\n中文 x\n")
        self.tty("--grep", "文|x", "--changed-files", "--glob", "*.py")
        self.assertEqual(json.loads(result.read_text()),
                         [1, 2, [[2, 4], [2, 8]], match_record("中文 x") * 2])

    def real_vim(self):
        target = shutil.which(os.getenv("VIM9_TEST_VIM") or "vim")
        (self.bin / "vim").unlink()
        (self.bin / "vim").symlink_to(target)
        self.profile.unlink()
        self.profile.symlink_to(ROOT / ".vimrc")
        result = self.cwd / "startup.json"
        self.env.update(TERM="xterm-256color", TERM_PROGRAM="forge-kitty", RESULT=str(result),
                        VIMRC_SKIP_PLUGINS="1", VIMRC_SKIP_UPDATE_CHECK="1")
        other = self.cwd / "第二个 file:10"
        other.write_text("".join(f"中文 {i}\n" for i in range(1, 200)))
        return result, other

    def test_piped_file_list_restores_keyboard_and_opens_real_vim_tabs(self):
        result, other = self.real_vim()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  call writefile([json_encode([has('ttyin'), tabpagenr('$'), views])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")
        self.tty("--tabs", "-0", "--files-from", "-",
                 payload=f"{other.name}:20:4\0{self.source.name}:2:4\0{other.name}:90\0".encode())
        self.assertEqual(json.loads(result.read_text()), [1, 3, [
            [str(other), [20, 4]], [str(self.source), [2, 4]], [str(other), [90, 1]]]])

    def test_argument_positions_follow_indices_only_once_in_real_vim(self):
        result, other = self.real_vim()
        self.env["JTERM_VIM9_AUTO_GUI"] = "0"
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo= shortmess+=F
function! Record() abort
  let states = []
  for cmd in ['', '3argument', 'previous', 'next', 'next', 'next', 'call cursor(66, 4)', 'first', 'last']
    execute cmd
    silent doautocmd SafeState
    call add(states, [argidx(), expand('%:p'), line('.'), col('.')])
  endfor
  call writefile([json_encode([winnr('$'), tabpagenr('$'), states, exists('#jvide_argument_points#BufWinEnter')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        self.tty(other.name + ":20:4", self.source.name + ":2:5", other.name + ":100",
                 other.name + ":1", other.name + ":150:4")
        self.assertEqual(json.loads(result.read_text()), [1, 1, [
            [0, str(other), 20, 4], [2, str(other), 100, 1], [1, str(self.source), 2, 4],
            [2, str(other), 100, 1], [3, str(other), 1, 1], [4, str(other), 150, 4],
            [4, str(other), 66, 4], [0, str(other), 66, 1], [4, str(other), 66, 1]], 0])

    def test_tilde_arguments_stay_literal_after_changing_directory(self):
        result, _ = self.real_vim()
        target = self.cwd / "~root"
        target.write_text("abc\n" * 5)
        (self.home / "~root").write_text("def\n" * 5)
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo= shortmess+=F
function! Record() abort
  let first = [expand('%:p'), line('.'), col('.')]
  cd $HOME
  next
  call writefile([json_encode([first, [expand('%:p'), line('.'), col('.')]])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        self.tty("--tui", "~root:2:2", "~root:4:3")
        self.assertEqual(json.loads(result.read_text()), [[str(target), 2, 2], [str(target), 4, 3]])

    def test_replaced_argument_list_cannot_reuse_positions(self):
        result, other = self.real_vim()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo= shortmess+=F
function! Record() abort
  arglocal
  next
  let local_position = line('.')
  argglobal
  first
  2argdelete
  argadd replacement
  next
  call writefile([json_encode([local_position, expand('%:t'), line('.'), exists('#jvide_argument_points#BufWinEnter')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * ++nested call Record()
""")
        (self.cwd / "replacement").write_text("x\n" * 50)
        self.tty("--tui", self.source.name, other.name + ":20:4")
        self.assertEqual(json.loads(result.read_text()), [1, "replacement", 1, 0])

    def test_layout_positions_real_vim_views_including_the_same_buffer(self):
        result, other = self.real_vim()
        (self.home / ".vimrc.local").write_text(r"""
set noswapfile viminfo=
function! Record() abort
  let views = map(getwininfo(), {_, w -> [fnamemodify(bufname(w.bufnr), ':p'), getcurpos(w.winid)[1:2]]})
  let hits = get(g:, 'jvide_search_hits', [])
  call writefile([json_encode([winlayout()[0], tabpagenr('$'), argidx(), views, argc(), hits, execute('messages')])], $RESULT)
  qall!
endfunction
autocmd VimEnter * call Record()
""")
        # Use the same three locations for positional paths and structured
        # search hits. Two independent views of "other" share one buffer.
        views = [[str(other), [20, 4]], [str(self.source), [2, 4]], [str(other), [150, 1]]]
        points = [point for _, point in views]
        hits = []
        for path, line, term in ((other, 20, "文"), (self.source, 2, "文"), (other, 150, "中")):
            text = path.read_text().splitlines(keepends=True)[line - 1]
            start = text.encode().index(term.encode())
            span = {"start": start, "end": start + len(term.encode()), "match": {"text": term}}
            hits.append(json.dumps({"type": "match", "data": {
                "path": {"text": path.name}, "line_number": line,
                "lines": {"text": text}, "submatches": [span]}}))
        payload = "\n".join(hits).encode()
        for flag, layout, tabs in (("--vsplit", "row", 1), ("--split", "col", 1), ("--tabs", "leaf", 3)):
            with self.subTest(layout=flag, source="paths"):
                self.tty(flag, other.name + ":20:4", self.source.name + ":2:4", other.name + ":150")
                state = json.loads(result.read_text())
                self.assertEqual(state[:-1], [layout, tabs, 0, views, 3, []])
                self.assertNotIn("已显示", state[-1])
                result.unlink()
            with self.subTest(layout=flag, source="rg-json"):
                self.tty(flag, "--rg-json", "-", payload=payload)
                state = json.loads(result.read_text())
                self.assertEqual(state[:-1], [layout, tabs, 0, views, 3, points])
                self.assertNotIn("已显示", state[-1])
                result.unlink()
        with (self.home / ".vimrc.local").open("a") as profile:
            profile.write("set tabpagemax=2\n")
        self.tty("--tabs", other.name + ":20", self.source.name, other.name + ":150")
        state = json.loads(result.read_text())
        self.assertEqual((state[1], state[4]), (2, 3))
        self.assertIn("已显示 2/3", state[-1])
        result.unlink()
        self.tty("--tabs", "--rg-json", "-", payload=payload)
        state = json.loads(result.read_text())
        self.assertEqual(state[:-1], ["leaf", 2, 0, views[:2], 3, points])
        self.assertIn("已显示 2/3", state[-1])

    def test_doctor_reports_the_selected_route_without_starting_it(self):
        self.env.update(TERM_PROGRAM="ember-kitty", JTERM_VIM9_AUTO_GUI="0", JTERM_VIM9_TOKEN="private-test")
        self.assertIn(b"Launch --tui", self.tty("--doctor"))
        report = self.tty("--doctor", "--host", "frost", "--terminal")
        self.assertIn("Launch --terminal · frost", report.decode())
        self.assertNotIn(b"private-test", report)

    def test_tui_opens_a_real_vim_on_the_requested_cjk_byte(self):
        target = shutil.which(os.getenv("VIM9_TEST_VIM") or "vim")
        self.assertIsNotNone(target)
        (self.bin / "vim").unlink()
        (self.bin / "vim").symlink_to(target)
        result = self.cwd / "startup.json"
        self.env.update(TERM="xterm-256color", TERM_PROGRAM="anvil-kitty", JVIDE_HOST="frost",
                        JTERM_VIM9_ADDR="old", JTERM_VIM9_TOKEN="private-test", RESULT=str(result))
        self.profile.write_text(r"""
set noloadplugins noswapfile viminfo=
autocmd VimEnter * call writefile([json_encode([expand('%:p'), line('.'), col('.'),
      \ $JTERM_VIM9_AUTO_GUI, exists('$JTERM_VIM9_ADDR'), exists('$JTERM_VIM9_TOKEN')])], $RESULT) | qall!
""")
        self.tty("--tui", self.source.name + ":2:4")
        self.assertEqual(json.loads(result.read_text()), [str(self.source), 2, 4, "0", 0, 0])
        # --at never guesses which suffix the user meant, even with a
        # shorter, existing sibling and another file that looks positioned.
        literal = self.source.with_name(self.source.name + ":1")
        shutil.copyfile(self.source, literal)
        (self.cwd / (literal.name + ":2:4")).touch()
        result.unlink()
        self.tty("--at", "2:4", "--", literal.name)
        self.assertEqual(json.loads(result.read_text()), [str(literal), 2, 4, "0", 0, 0])

    def test_at_requires_one_literal_file_and_a_positive_byte_position(self):
        for position in ("", "0:1", "2:", "2", "1:0", "-1:1", "1:2:3", "1:3|q", "2:2147483648"):
            with self.subTest(position=position):
                self.invoke("--at", position, "--", self.source.name, ok=False)
        for args in (["--host", "forge", self.source.name], ["--terminal", "."], ["."],
                     ["missing"], [self.source.name + ":1"], [self.source.name] * 2,
                     ["--here", self.source.name], ["--doctor"], ["--setup-debug"]):
            with self.subTest(args=args):
                self.invoke("--at", "1:1", *args, ok=False)

    def test_host_uses_exact_path_and_one_based_position(self):
        for host in HOSTS:
            argv, cwd, env = self.invoke("--host", host, self.source.name + ":2:4")
            self.assertEqual(argv, [str(self.bin / host), "--ide", "--", str(self.source)])
            self.assertEqual(cwd, str(self.cwd))
            self.assertEqual(env["JTERM_VIM9_VIMRC"], str(self.profile))
            self.assertNotIn(self.checkout.name, env["VIMINIT"])
            self.assertEqual(json.loads(env["JVIDE_OPEN_AT"]), [str(self.source), 2, 4])
        self.env["TERM_PROGRAM"] = "ember-kitty"
        self.assertEqual(self.invoke(".")[0][0], str(self.bin / "ember"))
        self.env["JVIDE_HOST"] = "frost"
        self.assertEqual(self.invoke(".")[0][0], str(self.bin / "frost"))
        self.env["JVIDE_HOST"] = "bad"
        self.invoke(".", ok=False)

    def test_prepared_host_uses_child_local_profile_and_workspace_is_explicit(self):
        local = self.checkout / "target/terminals/forge/current/forge"
        self.probe(local)
        self.env["VIMINIT"] = "user setting"
        self.env["JVIDE_OPEN_AT"] = "stale"
        argv, _, env = self.invoke("--workspace", ".")
        self.assertEqual(argv, [str(local), str(self.cwd)])
        self.assertEqual(env, {"JTERM_VIM9_VIMRC": str(self.profile),
                               "VIMINIT": "user setting", "JVIDE_OPEN_AT": None})
        self.invoke("--workspace", str(self.source), ok=False)
        self.invoke("--workspace", "--here", ok=False)

    def test_setup_debug_is_opt_in_and_does_not_replace_a_user_environment(self):
        target = self.checkout / "target/debugpy"
        self.invoke("--setup-debug", str(self.source), ok=False)
        self.assertFalse(target.exists())
        self.invoke("--doctor", "--setup-debug", ok=False)
        target.mkdir(parents=True)
        marker = target / "keep"
        marker.write_text("personal")
        self.invoke("--setup-debug", ok=False)
        self.assertEqual(marker.read_text(), "personal")
        self.assertFalse((target / ".jvide-managed").exists())
        self.assertFalse((target / "bin/python").exists())

    def test_existing_colon_names_win_and_numbers_cannot_be_commands(self):
        literal = self.cwd / "src:10"
        literal.touch()
        for value, expected in (("src:10", None), ("src:10:2", [str(literal), 2, 1])):
            argv, _, env = self.invoke(value)
            self.assertEqual(argv[-1], str(literal))
            self.assertEqual(json.loads(env["JVIDE_OPEN_AT"]) if expected else env["JVIDE_OPEN_AT"], expected)
        for suffix in (":0", ":99999999999", ":5:0", ":1:2147483648"):
            self.invoke(self.source.name + suffix, ok=False)
        self.invoke("newline\nfile", ok=False)
        for raw in ("+quit", "--foo", "file:2", "src:10:1"):
            argv, _, env = self.invoke("--literal", "--", raw)
            self.assertEqual(argv[-2:], ["--", str(self.cwd / raw)])
            self.assertIsNone(env["JVIDE_OPEN_AT"])
        argv, _, _ = self.invoke("--here", self.source.name + ":2:4")
        self.assertEqual(argv[1:], ["-N", "-u", str(self.profile), "+call cursor(2, 4)",
                                    "+normal! zvzz", "--", str(self.source)])

    def test_vim_receives_location_once_and_drops_bootstrap_variables(self):
        vim = os.getenv("VIM9_TEST_VIM") or shutil.which("vim")
        result = self.cwd / "out"
        env = {**self.env, "JTERM_VIM9_VIMRC": str(ROOT / ".vimrc"),
               "VIMRC_SKIP_PLUGINS": "1", "VIMRC_SKIP_UPDATE_CHECK": "1",
               "PATH": os.environ["PATH"], "RESULT": str(result),
               "VIMINIT": "execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)"}
        env.pop("DISPLAY", None)
        for point, expected in (
                ([str(self.source), 2, 4], [2, 4]),
                ([str(self.source), 2, 5], [2, 4]),
                ([str(self.source), 4, 1], [1, 1]),
                (["/wrong", 2, 4], [1, 1]),
                (["ignored", "2 | quit", 1], [1, 1])):
            env["JVIDE_OPEN_AT"] = json.dumps(point)
            result.unlink(missing_ok=True)
            check = ("call writefile([json_encode([line('.'), col('.'), "
                     "exists('$JVIDE_OPEN_AT'), exists('$JTERM_VIM9_VIMRC'), exists('$VIMINIT')])], $RESULT)")
            proc = subprocess.run([vim, "-N", "-i", "NONE", "-n", "-es", "-u", str(ROOT / ".vimrc"),
                                   "+call cursor(1, 1)", "+doautocmd VimEnter", "+" + check, "+qa!", "--", str(self.source)],
                                  cwd=self.cwd, env=env, timeout=12, capture_output=True, check=False)
            self.assertEqual(proc.returncode, 0, proc.stderr)
            self.assertEqual(json.loads(result.read_text()), [*expected, 0, 0, 0])

    def test_version_completion_doctor_json_and_sessions(self):
        ver = self.tty("--version").decode()
        self.assertIn("jvide ", ver)
        self.assertIn(str(self.checkout), ver)
        self.invoke("--version", self.source.name, ok=False)

        for shell, token in (("bash", "_jvide_complete"), ("zsh", "#compdef jvide"), ("fish", "complete -c jvide")):
            out = self.tty("--completion", shell).decode()
            self.assertIn(token, out)
            self.assertIn("diagnostics", out)
            self.assertIn("group-size", out)
            self.assertIn("group-by", out)
            self.assertIn("item position line file", out)
        self.invoke("--completion", "bash", self.source.name, ok=False)
        for flags in (("--version",), ("--completion", "bash")):
            self.assertIn("separately", self.invoke(*flags, "--grep", "x", "--group-size", "2:",
                                                    "--print-summary", ok=False))
            self.assertIn("separately", self.invoke(*flags, "--files-from", "missing", ok=False))

        self.invoke("--json", ok=False)
        doc_json = json.loads(self.tty("--doctor", "--json").decode())
        self.assertEqual(doc_json["root"], str(self.checkout))
        self.assertIn("tools", doc_json)
        self.assertIn("lsp", doc_json)
        self.assertIn("hosts", doc_json)

        state_home = self.cwd / "xdg-state"
        sess_dir = state_home / "vim" / "session"
        sess_dir.mkdir(parents=True)
        old_sess = sess_dir / "alpha.vim"
        new_sess = sess_dir / "beta.vim"
        old_sess.write_text("let g:loaded_sess = 'alpha'\n")
        new_sess.write_text("let g:loaded_sess = 'beta'\n")
        os.utime(old_sess, (1000, 1000))
        os.utime(new_sess, (2000, 2000))
        self.env["XDG_STATE_HOME"] = str(state_home)
        argv, _, _ = self.invoke("--session", "alpha")
        self.assertEqual(argv[1:], ["-N", "-u", str(self.profile), "-S", str(old_sess.resolve())])
        argv, _, _ = self.invoke("--last-session")
        self.assertEqual(argv[1:], ["-N", "-u", str(self.profile), "-S", str(new_sess.resolve())])
        self.invoke("--session", "../escape", ok=False)
        self.invoke("--session", "missing", ok=False)
        self.invoke("--session", "alpha", self.source.name, ok=False)
        self.invoke("--session", "alpha", "--last-session", ok=False)


if __name__ == "__main__":
    unittest.main()
