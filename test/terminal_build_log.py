#!/usr/bin/env python3
"""Run the actual launcher and Vim on a terminal with redirected build output."""
import fcntl
import json
import os
import pty
import struct
import subprocess
import tempfile
import termios
import unittest
from pathlib import Path

from terminal_cursor import ROOT, VIM, read_until
from terminal_host import HOSTS


PROBE = r"""
function! LogState() abort
  let q = getqflist({'idx':0, 'items':0, 'id':0})
  let state = {'tty': VimrcLocalTerminal(), 'err': v:errmsg,
        \ 'file': expand('%:t'), 'text': getline('.'), 'pos': [line('.'), col('.')],
        \ 'id': q.id, 'idx': q.idx, 'items': map(q.items, {_, r -> [r.type, r.text]}),
        \ 'modified': &modified, 'kind': &buftype, 'available': JVideHasBuildLog(),
        \ 'protected': &readonly && !&modifiable && !&swapfile && !&undofile,
        \ 'reg': getreg('"'), 'injected': exists('g:injected'), 'ts': &ts, 'mls': &mls}
  if has('signs')
    let state.signs = map(sign_getplaced(bufnr(), {'group':'JVideBuildLog'})[0].signs,
          \ {_, s -> [s.lnum, s.name]})
  endif
  call writefile([json_encode(state)], $HOME .. '/state')
  call echoraw('[log-state]')
endfunction
autocmd VimEnter * ++once call LogState()
"""


class BuildLog(unittest.TestCase):
    def launch(self, host, data, *, file=False, plain=False, settings=""):
        temp = tempfile.TemporaryDirectory(prefix="jvide-build-")
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name)
        self.project = self.home / "工程 ' # | $(touch BAD)"
        build = self.project / "out"
        build.mkdir(parents=True)
        (self.project / "Cargo.toml").touch()
        self.first = self.project / "单价 #.rs"
        self.first.write_text("first\nsecond\n")
        self.second = build / "test.ts"
        self.second.write_text("中🙂x\n")
        (self.home / "outside.rs").write_text("private\n")
        (build / "link.rs").symlink_to(self.home / "outside.rs")
        (self.home / ".vimrc.before").write_text("set t_u7= t_RV= t_RF= t_RB= nomore\n")
        # A personal chdir after launch must not change how relative diagnostics resolve.
        (self.home / ".vimrc.local").write_text("cd $HOME\ncall setreg('\"', 'keep')\n" + settings + PROBE)
        env = dict(HOME=str(self.home), PATH=str(Path(VIM).parent) + os.pathsep + os.environ["PATH"],
                   TERM="xterm-256color", TERM_PROGRAM=host, JTERM_JVIDE_TUI="title-v1",
                   LANG="C.UTF-8", VIMRC_SKIP_UPDATE_CHECK="1", VIMRC_SKIP_PLUGINS="0")
        if plain:
            argv = [VIM, "-Nu", ROOT / ".vimrc", "-"]
        else:
            path = "build | #.log" if file else "-"
            if file:
                (build / path).write_bytes(data)
            argv = [ROOT / "utils/jvide", "--diagnostics", path]
        self.fd, slave = pty.openpty()
        self.addCleanup(os.close, self.fd)
        try:
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 28, 105, 0, 0))
            self.proc = subprocess.Popen(argv, env=env, cwd=build, stdin=slave if file else subprocess.PIPE,
                                         stdout=slave, stderr=slave)
        finally:
            os.close(slave)
        self.addCleanup(self.proc.wait, 5)
        self.addCleanup(self.proc.kill)
        if not file:
            self.proc.stdin.write(data)
            self.proc.stdin.close()
        return self.state()

    def state(self, keys=None):
        if keys is not None:
            os.write(self.fd, keys + b":call LogState()\r")
        read_until(self.fd, b"[log-state]")
        result = json.loads((self.home / "state").read_text())
        self.assertEqual(result["err"], "")
        self.assertTrue(result["tty"])
        self.assertEqual(result["reg"], "keep")
        self.assertFalse(result["injected"])
        return result

    def quit(self):
        os.write(self.fd, b":qa!\r")
        read_until(self.fd)
        self.assertEqual(self.proc.wait(5), 0)
        self.assertFalse((self.home / "BAD").exists())
        self.assertEqual(self.first.read_text(), "first\nsecond\n")

    def test_pipeline_jumps_from_each_host_and_preserves_the_log(self):
        data = ("building\r\n\x1b[31merror[E0001]: bad value\x1b[0m\r\n"
                "   --> ../单价 #.rs:2:4\r\nlink.rs:1: excluded\r\n"
                "test.ts(1,4): warning: second | let g:injected = 1\r\n"
                "test.ts(1,4): warning: second | let g:injected = 1\r\n").encode()
        for host in HOSTS:
            with self.subTest(host=host):
                first = self.launch(host, data)
                self.assertEqual(first["items"], [["E", "error[E0001]: bad value"],
                                                  ["W", "warning: second | let g:injected = 1"]])
                self.assertEqual((first["file"], first["pos"]), (self.first.name, [2, 4]))
                log = self.state(b"A dirty\x1b vB")
                self.assertTrue(log["protected"] and log["available"])
                self.assertEqual(log["pos"], [3, 1])
                if "signs" in log:
                    self.assertEqual(log["signs"], [[3, "JVideLogError"], [5, "JVideLogWarning"]])
                self.assertEqual(self.state(b"2G")["text"], "error[E0001]: bad value")
                second = self.state(b"5G\r")
                self.assertEqual((second["file"], second["pos"], second["idx"]), ("test.ts", [1, 8], 2))
                self.assertEqual(self.state(b":JVideReload\r:JVideBuildLog\r")["pos"], [5, 1])
                kept = self.state(b"3G\r")
                self.assertTrue(kept["modified"])
                self.assertEqual(kept["text"], "second dirty")
                self.quit()
                self.doCleanups()

    def test_saved_log_and_quickfix_history_are_rechecked(self):
        initial = self.launch("forge", b"test.ts:1:1: one\n", file=True)
        log = self.state(b":call setqflist([{'text':'later'}])\r:JVideBuildLog\r")
        self.assertNotEqual(initial["id"], log["id"])
        self.assertEqual(self.state(b"\r")["id"], initial["id"])
        changed = self.state(b":call setqflist([{'text':'replaced'}], 'r')\r:JVideBuildLog\r\r")
        self.assertEqual(changed["kind"], "nofile")
        self.assertEqual(changed["items"], [["", "replaced"]])
        self.quit()

    def test_log_without_results_is_readable_and_does_not_open_external_paths(self):
        log = self.launch("ember", b"completed\n../../outside.rs:1: nope\nlink.rs:1: nope\n")
        self.assertTrue(log["protected"])
        self.assertEqual(log["items"], [])
        self.assertEqual(log["text"], "completed")
        self.quit()

    def test_normal_vim_stdin_remains_an_editable_buffer(self):
        state = self.launch("anvil", b"test.ts:1:1: plain\n", plain=True)
        self.assertFalse(state["available"] or state["protected"])
        self.assertEqual(state["kind"], "")
        self.assertTrue(state["modified"])
        self.assertEqual(state["items"], [])
        self.quit()

    def test_modelines_in_output_are_data_even_after_personal_stdin_settings(self):
        log = self.launch("frost", b"# vim: set ts=13:\ntest.ts:1:1: valid\n",
                          settings="set modelines=8 eventignore=StdinReadPre\n"
                                   "autocmd StdinReadPost * setlocal modeline\n")
        self.assertEqual((log["file"], log["mls"]), ("test.ts", 8))
        self.assertNotEqual(self.state(b" vB")["ts"], 13)
        self.quit()

    def test_changed_destination_does_not_redirect_enter(self):
        for operation in ("rename", "wipe", "symlink"):
            with self.subTest(operation=operation):
                self.launch("aether", b"test.ts:1:1: initial\n")
                if operation == "rename":
                    self.state(b":file outside.rs\r")
                self.state(b" vB")
                if operation == "wipe":
                    self.state(b":execute 'bwipeout! ' .. getqflist()[0].bufnr\r")
                elif operation == "symlink":
                    self.second.unlink()
                    self.second.symlink_to(self.home / "outside.rs")
                self.assertEqual(self.state(b"\r")["kind"], "nofile")
                self.quit()
                self.doCleanups()


if __name__ == "__main__":
    unittest.main()
