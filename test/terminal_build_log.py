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
from terminal_title import TITLE_EVENTS, title


PROBE = r"""
function! LogState() abort
  redraw!
  let q = getqflist({'idx':0, 'items':0, 'id':0})
  let state = {'tty': VimrcLocalTerminal(), 'err': v:errmsg,
        \ 'strip': map(range(1, &columns), {_, col -> screenstring(1, col)}),
        \ 'preview_key': maparg('P', 'n'), 'location': getloclist(0, {'idx':0}).idx,
        \ 'status': [], 'bars': [], 'windows': winnr('$'), 'tabs': tabpagenr('$'),
        \ 'top': line('w0'), 'relative': &relativenumber,
        \ 'file': expand('%:t'), 'text': getline('.'), 'pos': [line('.'), col('.')],
        \ 'id': q.id, 'idx': q.idx, 'items': map(q.items, {_, r -> [r.type, r.text]}),
        \ 'modified': &modified, 'kind': &buftype, 'available': JVideHasBuildLog(),
        \ 'protected': &readonly && !&modifiable && !&swapfile && !&undofile,
        \ 'reg': getreg('"'), 'injected': exists('g:injected'), 'ts': &ts, 'mls': &mls}
  for win in getwininfo()
    if win.tabnr == tabpagenr() && win.winnr > 0
      let row = win.winrow + win.height
      let cells = map(range(win.wincol, win.wincol + win.width - 1), {_, col -> screenstring(row, col)})
      call add(state.status, join(cells, ''))
      call add(state.bars, [row, win.wincol, cells])
    endif
  endfor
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
    def launch(self, host, data, *, file=False, plain=False, settings="", width=105):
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
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 28, width, 0, 0))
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

    @staticmethod
    def click(state, label, panel=-1, offset=0):
        row, start, cells = state["bars"][panel]
        # Use screen cells, including the second half of a wide character.
        col = start + cells.index(label) + offset
        return f"\x1b[<0;{col};{row}M\x1b[<0;{col};{row}m".encode()

    @staticmethod
    def toolbar(state, label):
        col = 2 + state["strip"].index(label)
        return f"\x1b[<0;{col};1M\x1b[<0;{col};1m".encode()

    def test_diagnostics_mouse_round_trip_across_hosts(self):
        data = "test.ts:1:1: warning: first\n../单价 #.rs:2:3: error: second\n".encode()
        for host in HOSTS:
            with self.subTest(host=host):
                self.launch(host, data, settings="set mousetime=0\n")
                source = self.state(b"A dirty\x1b")
                for label in ("E 1", "W 1", "[日志]", "[预览]", "[关闭]"):
                    self.assertIn(label, source["status"][-1])
                self.assertNotIn("Space", source["status"][-1])
                cancel = self.state(self.click(source, "预", offset=1) + b"]q")
                for field in ("file", "kind", "id", "idx", "modified", "pos", "text"):
                    self.assertEqual(cancel[field], source[field], field)
                log = self.state(self.click(cancel, "志"))
                self.assertEqual(log["kind"], "nofile")
                moved = self.state(self.click(log, "›", 0))
                self.assertEqual((moved["pos"], moved["idx"]), ([2, 1], 1))
                back = self.state(self.click(moved, "返", 0))
                self.assertEqual((back["text"], back["pos"]), (source["text"], source["pos"]))
                next_file = self.state(self.click(back, "›"))
                self.assertEqual((next_file["file"], next_file["pos"]), (self.first.name, [2, 3]))
                previous = self.state(self.click(next_file, "‹"))
                self.assertTrue(previous["modified"])
                panel = self.state(b"\x17j")
                cursor = self.state(self.click(panel, "›"))
                self.assertEqual((cursor["kind"], cursor["pos"][0], cursor["idx"]), ("quickfix", 2, 1))
                # The list cursor may differ from the diagnostic already open
                # in the source pane. Viewing its log must not change either.
                viewed = self.state(self.click(cursor, "志", offset=1))
                self.assertTrue(viewed["protected"])
                self.assertEqual((viewed["pos"], viewed["idx"]), ([2, 1], 1))
                self.assertIn("2/2", viewed["status"][-1])
                first = self.state(self.click(viewed, "‹", 0))
                returned = self.state(self.click(first, "返", 0))
                for field in ("kind", "id", "idx", "pos", "text", "top", "windows"):
                    self.assertEqual(returned[field], cursor[field], field)
                selected = self.state(self.click(returned, "打"))
                self.assertEqual((selected["file"], selected["idx"]), (self.first.name, 2))
                hidden = self.state(self.click(selected, "关"))
                self.assertEqual((hidden["windows"], hidden["items"]), (1, source["items"]))
                self.assertIn("[诊断 2]", "".join(hidden["strip"]))
                restored = self.state(self.toolbar(hidden, "诊"))
                self.assertEqual(restored["windows"], 2)
                self.assertNotIn("[诊断", "".join(restored["strip"]))
                for field in ("file", "text", "pos", "modified", "idx", "id", "items"):
                    self.assertEqual(restored[field], hidden[field])
                self.quit()
                self.doCleanups()

    def test_browse_log_and_list_without_opening_or_changing_source(self):
        data = ("build\n../单价 #.rs:2:1: error: one\ncontext\ntest.ts:1:1: warning: two\n"
                "error[E1234]: bad value\n  --> ../单价 #.rs:1:4\n").encode()
        self.launch("forge", data, settings="set mousetime=0 nohidden\n")
        source = self.state(b":call append('$', repeat(['a long line'], 80))\r53Gzt3l")
        log = self.state(self.click(source, "志") + b"3G")
        self.assertNotIn("[列表]", log["status"][0])
        third = self.state(b"6G")
        self.assertIn("[列表]", third["status"][0])
        panel = self.state(self.click(third, "列", 0))
        self.assertEqual((panel["kind"], panel["pos"], panel["idx"]), ("quickfix", [3, 1], 1))
        self.assertIn("构建日志", panel["status"][0])
        second = self.state(self.click(panel, "‹"))
        other = self.state(self.click(second, "志"))
        self.assertEqual((other["kind"], other["pos"], other["idx"]), ("nofile", [4, 1], 1))
        back = self.state(self.click(other, "返", 0))
        self.assertEqual((back["kind"], back["pos"], back["idx"]), ("quickfix", [2, 1], 1))
        restored = self.state(b"\x17k")
        for field in ("file", "text", "modified", "pos", "top", "relative", "id", "idx", "windows"):
            self.assertEqual(source[field], restored[field], field)
        self.quit()

    def test_log_list_buttons_require_the_same_live_list_and_editor(self):
        self.launch("frost", b"test.ts:1:1: error: one\ntest.ts:1:1: warning: two\n",
                    settings="set mousetime=0\n")
        panel = self.state(b"A draft\x1b\x17jj")
        # A new marker changes the actual owner even when the UI metadata
        # still describes the project the panel was opened from.
        marker = self.second.parent / "Cargo.toml"
        marker.touch()
        refused = self.state(self.click(panel, "志"))
        self.assertEqual((refused["kind"], refused["pos"]), ("quickfix", panel["pos"]))
        marker.unlink()
        panel = self.state(b"\x17k\x17j")
        log = self.state(self.click(panel, "志"))
        self.assertIn("[列表]", log["status"][0])
        replaced = self.state(b":call setqflist([{'text':'other'}])\r")
        self.assertNotIn("[列表]", replaced["status"][0])
        back = self.state(self.click(replaced, "返", 0))
        self.assertEqual((back["file"], back["modified"], back["items"]), ("test.ts", 1, [["", "other"]]))
        only = self.state(b":colder\r\x17j:only\r")
        self.assertNotIn("[日志]", only["status"][0])
        self.quit()

    def test_repeated_log_click_does_not_open_the_browsed_row(self):
        self.launch("forge", b"test.ts:1:1: error: one\ntest.ts:1:1: warning: two\n",
                    settings="set mousetime=500\n")
        panel = self.state(b"\x17jj")
        log = self.state(self.click(panel, "志") * 2)
        self.assertEqual((log["kind"], log["pos"], log["idx"]), ("nofile", [2, 1], 1))
        focused = self.state(self.click(log, "列", 0))
        self.assertEqual((focused["kind"], focused["pos"], focused["idx"]), ("quickfix", [2, 1], 1))
        self.quit()

    def test_list_log_does_not_replace_an_editor_redirected_by_a_hook(self):
        self.launch("anvil", b"test.ts:1:1: error: one\n")
        panel = self.state(b"A draft\x1b\x17j:autocmd WinEnter * ++once hide edit ~/outside.rs\r")
        redirected = self.state(self.click(panel, "志"))
        self.assertEqual((redirected["kind"], redirected["file"]), ("", "outside.rs"))
        self.assertTrue(self.state(b":buffer #\r")["modified"])
        self.quit()

    def test_closed_diagnostics_are_separate_from_locations_and_other_searches(self):
        self.launch("forge", b"test.ts:1:1: error: old\n", settings="set mousetime=0\n")
        (self.home / "local.log").write_text("out/test.ts:1:1: warning: local\n单价 #.rs:2:3: another\n")
        hidden = self.state(b"A dirty\x1b:cclose\r:JVideDiagnostics! local.log\r:lclose\r")
        for label in ("[诊断 1]", "[本窗 2]"):
            self.assertIn(label, "".join(hidden["strip"]))
        local = self.state(self.toolbar(hidden, "本"))
        self.assertIn("窗口诊断", local["status"][-1])
        self.assertNotIn("[本窗", "".join(local["strip"]))
        self.assertIn("[诊断 1]", "".join(local["strip"]))
        both = self.state(self.toolbar(local, "诊"))
        self.assertEqual(both["windows"], 3)
        self.assertEqual((both["text"], both["modified"]), (hidden["text"], 1))
        gone = self.state(b":cclose\r:lclose\r:call setqflist([{'text':'ordinary'}])\r")
        self.assertNotIn("[诊断", "".join(gone["strip"]))
        self.assertIn("[本窗 2]", "".join(gone["strip"]))
        stale = self.state(b":call setloclist(0,[{'text':'changed'}],'r')\r")
        self.assertNotIn("[本窗", "".join(stale["strip"]))
        self.quit()

    def test_narrow_restore_survives_tree_layout_and_repeated_click(self):
        self.launch("frost", b"test.ts:1:1: error: first\n", width=28, settings="set mousetime=500\n")
        hidden = self.state(b":cclose\r")
        self.assertIn("[诊断 1]", "".join(hidden["strip"]))
        restored = self.state(self.toolbar(hidden, "诊") * 2)
        self.assertEqual((restored["tabs"], restored["windows"]), (1, 2))
        self.assertEqual((restored["file"], restored["items"]), (hidden["file"], hidden["items"]))
        self.quit()

    def test_reopen_requires_original_project_list_and_enabled_bar(self):
        self.launch("ember", b"test.ts:1:1: error: keep\n")
        hidden = self.state(b":cclose\r:let g:original = JVideHiddenDiagnostics(0)\r")
        self.assertIn("[诊断 1]", "".join(hidden["strip"]))
        outside = self.state(b":edit ~/outside.rs\r:call JVideReopenDiagnostics(0, g:original)\r")
        self.assertEqual(outside["windows"], 1)
        self.assertNotIn("[诊断", "".join(outside["strip"]))
        disabled = self.state(b":buffer #\r:let g:simpletabline_clickable = 0\r")
        self.assertNotIn("[诊断", "".join(disabled["strip"]))
        (self.home / "new.log").write_text("out/test.ts:1:1: warning: new\n")
        replaced = self.state(b":let g:simpletabline_clickable = 1\r:JVideDiagnostics new.log\r"
                              b":cclose\r:call JVideReopenDiagnostics(0, g:original)\r")
        self.assertEqual(replaced["windows"], 1)
        self.assertNotEqual(hidden["id"], replaced["id"])
        self.assertIn("[诊断 1]", "".join(replaced["strip"]))
        self.quit()

    def test_severity_buttons_wrap_and_keep_panel_browsing_separate_from_selection(self):
        data = (b"building\ntest.ts:1:1: warning: one\ntest.ts:1:2: error: two\ncontext\n"
                b"test.ts:1:3: warning: three\nmore\ntest.ts:1:4: error: four\n")
        self.launch("frost", data)
        source = self.state(b"")
        self.assertIn("[E 2] [W 2]", source["status"][-1])
        fourth = self.state(self.click(source, "E") * 2)
        self.assertEqual((fourth["kind"], fourth["idx"]), ("", 4))
        first = self.state(self.click(fourth, "W"))
        self.assertEqual(first["idx"], 1)
        log = self.state(self.click(first, "志") + b"4G")
        error = self.state(self.click(log, "E", 0))
        self.assertEqual((error["pos"], error["idx"]), ([7, 1], 1))
        warning = self.state(self.click(error, "W", 0))
        self.assertEqual((warning["pos"], warning["idx"]), ([2, 1], 1))
        panel = self.state(self.click(warning, "返", 0) + b"\x17j")
        next_row = self.state(self.click(panel, "W"))
        self.assertEqual((next_row["kind"], next_row["pos"][0], next_row["idx"]), ("quickfix", 3, 1))
        self.assertEqual(self.state(self.click(next_row, "打"))["idx"], 3)
        self.quit()

    def test_last_window_offers_to_open_the_result_without_an_invalid_close_button(self):
        self.launch("anvil", b"test.ts:1:1: error: first\n")
        only = self.state(b"\x17j:only\r")
        self.assertEqual((only["kind"], only["windows"]), ("quickfix", 1))
        self.assertNotIn("[关闭]", only["status"][0])
        self.assertEqual(self.state(self.click(only, "打"))["file"], "test.ts")
        self.quit()

    def test_rapid_arrow_clicks_keep_focus_and_advance_once_per_release(self):
        data = b"test.ts:1:1: warning: first\ntest.ts:1:2: error: second\ntest.ts:1:3: warning: last\n"
        self.launch("forge", data)
        source = self.state(b"")
        third = self.state(self.click(source, "›") * 2)
        self.assertEqual((third["kind"], third["idx"]), ("", 3))
        log = self.state(self.click(third, "志"))
        first = self.state(self.click(log, "‹", 0) * 2)
        self.assertEqual((first["kind"], first["pos"], first["idx"]), ("nofile", [1, 1], 3))
        panel = self.state(self.click(first, "返", 0) + b"\x17jgg")
        last = self.state(self.click(panel, "›") * 2)
        self.assertEqual((last["kind"], last["pos"][0], last["idx"]), ("quickfix", 3, 3))
        self.quit()

    def test_mouse_uses_the_correct_location_stack_and_keeps_quickfix(self):
        self.launch("aether", b"test.ts:1:1: error: old\n", settings="set mousetime=0\n")
        (self.home / "local.log").write_text("out/test.ts:1:1: warning: local\n单价 #.rs:2:3: another\n")
        both = self.state(b":JVideDiagnostics! local.log\r")
        bar = next(i for i, text in enumerate(both["status"]) if "窗口诊断" in text)
        self.assertIn("[W 1]", both["status"][bar])
        self.assertNotIn("E 0", both["status"][bar])
        moved = self.state(self.click(both, "›", bar))
        self.assertEqual((moved["location"], moved["idx"], moved["file"]), (2, 1, self.first.name))
        warning = self.state(self.click(moved, "W", bar))
        self.assertEqual((warning["location"], warning["idx"], warning["file"]), (1, 1, "test.ts"))
        cleared = self.state(self.click(warning, "清", bar))
        self.assertEqual((cleared["location"], cleared["windows"]), (0, 2))
        self.assertEqual(cleared["items"], both["items"])
        self.assertEqual(self.state(b":lolder\r")["location"], 1)
        self.quit()

    def test_bar_clicks_yield_to_personal_settings_and_dragging(self):
        data = b"test.ts:1:1: error: first\ntest.ts:1:1: warning: second\n"
        self.launch("ember", data, settings="set mousetime=0\n")
        log = self.state(b" vB")
        row, start, cells = log["bars"][0]
        col = start + cells.index("返")
        resized = self.state((f"\x1b[<0;{col};{row}M\x1b[<32;{col};{row-1}M"
                              f"\x1b[<0;{col};{row-1}m").encode())
        self.assertEqual(resized["kind"], "nofile")
        self.assertEqual(resized["bars"][0][0], row-1)
        down, up = self.click(resized, "返", 0).split(b"M")
        moved = self.state(down + b"Mj" + up)
        self.assertEqual(moved["kind"], "nofile")
        guide = self.state(b":let g:simpleline_clickable = 0\r")
        self.assertNotIn("[返回]", guide["status"][0])
        self.assertIn("q 返回", guide["status"][0])
        self.assertIn("P 预览", guide["status"][0])
        personal = self.state(b":let g:simpleline_clickable = 1\r:nnoremap <LeftMouse> <Nop>\r")
        self.assertIn("q 返回", personal["status"][0])
        self.quit()

    def test_narrow_more_menu_handles_mouse_cancel_drag_and_log_round_trip(self):
        watch = r"""
set mousetime=0
function! WatchMore(timer) abort
  for id in popup_list()
    if getwinvar(id, 'jvide_diagnostic_menu', 0) && !getwinvar(id, 'seen', 0)
      call setwinvar(id, 'seen', 1)
      let info = {'rows': getbufline(winbufnr(id), 1, '$'), 'pos': popup_getpos(id)}
      call writefile([json_encode(info)], $HOME .. '/more')
      if filereadable($HOME .. '/replace')
        call setqflist([{'text': 'unrelated'}])
      endif
      call echoraw('[more]')
    endif
  endfor
endfunction
autocmd VimEnter * call timer_start(20, 'WatchMore', {'repeat': -1})
"""

        def menu_click(state, label, panel=-1):
            os.write(self.fd, self.click(state, "更", panel))
            read_until(self.fd, b"[more]")
            menu = json.loads((self.home / "more").read_text())
            pos = menu["pos"]
            if label == "×":
                row, col = pos["line"], pos["col"] + pos["width"] - 3
            elif label == "outside":
                row, col = state["bars"][-1][0] - 1, len(state["strip"])
            else:
                row = pos["core_line"] + next(
                    i for i, text in enumerate(menu["rows"]) if text.startswith(label))
                col = pos["core_col"] + 1
            return f"\x1b[<0;{col};{row}M\x1b[<0;{col};{row}m".encode()

        self.launch("aether", b"test.ts:1:1: error: first\ntest.ts:1:1: warning: next\n",
                    width=24, settings=watch)
        state = self.state(b"")
        self.assertIn("[更多]", state["status"][-1])
        for close in ("×", "outside"):
            dismissed = self.state(menu_click(state, close))
            for key in ("kind", "file", "pos", "idx", "windows"):
                self.assertEqual(dismissed[key], state[key], (close, key))
        clear = menu_click(state, "清除")
        drag = clear.split(b"M")[0] + b"M\x1b[<32;5;6M\x1b[<0;5;6m"
        cancelled = self.state(drag + b"\x1b")
        for key in ("id", "items", "windows", "idx", "file"):
            self.assertEqual(cancelled[key], state[key])
        warning = self.state(menu_click(cancelled, "下一处警告"))
        self.assertEqual(warning["idx"], 2)
        log = self.state(menu_click(warning, "查看构建日志"))
        self.assertEqual(log["kind"], "nofile")
        moved = self.state(menu_click(log, "下一处错误", 0))
        self.assertEqual(moved["pos"], [1, 1])
        back = self.state(self.click(moved, "返", 0))
        self.assertEqual((back["kind"], back["idx"]), ("", 2))
        panel = self.state(b"\x17jgg")
        log = self.state(menu_click(panel, "查看构建日志"))
        self.assertEqual((log["kind"], log["pos"], log["idx"]), ("nofile", [1, 1], 2))
        focused = self.state(menu_click(log, "定位诊断列表", 0))
        self.assertEqual((focused["kind"], focused["pos"][0], focused["idx"]), ("quickfix", 1, 2))
        back = self.state(b"\x17kq\x17k")
        self.assertEqual((back["kind"], back["idx"]), ("", 2))
        # A background search can replace the list while the menu is open.
        (self.home / "replace").touch()
        stale = self.state(menu_click(back, "清除"))
        self.assertEqual(stale["items"], [["", "unrelated"]])
        self.assertEqual(stale["windows"], 2)
        self.quit()

    def test_narrow_bar_preserves_click_targets_and_respects_double_width(self):
        for width in (24, 32, 48):
            with self.subTest(width=width):
                self.launch("anvil", b"test.ts:1:1: error: first\ntest.ts:1:1: warning: next\n", width=width)
                state = self.state(b":set listchars= fillchars= ambiwidth=double\r")
                self.assertIn("1/2", state["status"][-1])
                self.assertIn("[关闭]", state["status"][-1])
                if "›" in state["status"][-1]:
                    state = self.state(self.click(state, "›"))
                    self.assertEqual(state["idx"], 2)
                closed = self.state(self.click(state, "关", offset=1))
                self.assertEqual(closed["windows"], 1)
                self.quit()
                self.doCleanups()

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
        self.assertIn("结果已变化", changed["status"][0])
        self.quit()

    def test_navigation_stays_in_log_and_return_preserves_dirty_source_view(self):
        data = ("build\n../单价 #.rs:1:1: error: one\ncontext\n"
                "test.ts:1:1: warning: two\n../单价 #.rs:2:4: error: three\nend\n").encode()
        self.launch("ember", data)
        source = self.state(b":call append('$', repeat(['a long line'], 80))\r53Gzt3l")
        self.assertIn("[日志]", source["status"][-1])
        log = self.state(b" vB]q")
        self.assertEqual((log["pos"], log["idx"]), ([4, 1], 1))
        self.assertFalse(log["relative"])
        for label in ("构建日志", "‹ 2/3 ›", "E 2", "W 1", "[预览]", "[返回]"):
            self.assertIn(label, log["status"][0])
        for keys, line in ((b"3G[q", 2), (b"[q", 5), (b"2]q", 4), (b"2[q", 5),
                           (b"]e", 2), (b"[e", 5), (b"3G]e", 5), (b"gg[q", 5), (b"G]q", 2)):
            state = self.state(keys)
            self.assertEqual((state["kind"], state["pos"], state["idx"]), ("nofile", [line, 1], 1))
        context = self.state(b"3GP")
        self.assertNotIn("[预览]", context["status"][0])
        back = self.state(b"q")
        for field in ("file", "text", "modified", "pos", "top", "relative", "id", "idx", "windows"):
            self.assertEqual(source[field], back[field], field)
        self.assertEqual(self.state(b"]q")["file"], self.second.name)
        self.quit()

    def test_preview_browse_cancel_accept_and_split(self):
        data = "../单价 #.rs:2:3: error: one\ntest.ts(1,4): warning: two\n".encode()
        source = self.launch("frost", data)
        cancelled = self.state(b" vBP]q")
        self.assertEqual((cancelled["kind"], cancelled["idx"], cancelled["pos"]), ("nofile", 1, [1, 1]))
        accepted = self.state(b"P]\r")
        self.assertEqual((accepted["file"], accepted["idx"], accepted["pos"]), ("test.ts", 2, [1, 8]))
        split = self.state(b" vBP[\x16")
        self.assertEqual((split["file"], split["idx"], split["pos"]), (self.first.name, 1, [2, 3]))
        self.assertEqual(split["windows"], source["windows"] + 1)
        self.assertTrue(any("构建日志" in status for status in split["status"]))
        tab = self.state(b":close\rP\x14")
        self.assertEqual((tab["file"], tab["tabs"]), (self.second.name, source["tabs"] + 1))
        self.assertEqual(self.state(b":tabclose\rq")["file"], self.second.name)
        self.quit()

    def test_panel_titles_do_not_publish_commands_paths_or_diagnostics(self):
        self.launch("forge", b"test.ts:1:1: error: private message\n", file=True)
        for keys, expected in ((b" vB", title("构建日志", readonly=True)),
                               (b"\x17j", title("终端诊断", readonly=True)),
                               (b"\x17k", title("构建日志", readonly=True)),
                               (b"q", title("test.ts", issue="E")),
                               (b"A!\x1b vB", title("构建日志", others=True)),
                               (b"q", title("test.ts", issue="E+"))):
            os.write(self.fd, keys)
            events = TITLE_EVENTS.findall(read_until(self.fd, expected))
            self.assertEqual(events[-1], expected)
            for event in events:
                for private in (b"private", b"build | #.log", b"BAD", b"/out/"):
                    self.assertNotIn(private, event)
        self.quit()

    def test_clear_hides_only_the_selected_list_and_preserves_log_history(self):
        original = self.launch("anvil", b"test.ts:1:1: error: failed\n")
        (self.home / "local.log").write_text("out/test.ts:1:1: warning: optional\n")
        both = self.state(b"A dirty\x1b:JVideDiagnostics! local.log\r")
        self.assertEqual((both["windows"], both["location"]), (3, 1))
        local = self.state(b" vx")
        self.assertEqual((local["items"], local["windows"], local["location"]), ([], 2, 1))
        self.assertNotEqual(local["id"], original["id"])
        self.assertEqual(self.state(b":JVideDiagnosticsClear\r")["id"], local["id"])
        clear = self.state(b" vX")
        self.assertEqual((clear["location"], clear["windows"]), (0, 1))
        self.assertTrue(clear["modified"])
        self.assertEqual((clear["text"], clear["pos"]), (both["text"], both["pos"]))
        back = self.state(b":lolder\r:colder\r")
        self.assertEqual((back["id"], back["items"], back["location"]),
                         (original["id"], original["items"], 1))
        self.assertEqual(self.state(b" vB")["text"], "test.ts:1:1: error: failed")
        self.assertEqual(self.state(b"q")["text"], both["text"])
        self.quit()

    def test_clear_rejects_other_projects_replaced_and_unrelated_lists(self):
        original = self.launch("ember", b"test.ts:1:1: error: keep\n")
        outside = self.state(b":edit ~/outside.rs\r vx")
        self.assertEqual(outside["id"], original["id"])
        changed = self.state(b":buffer #\r:call setqflist([{'text':'replaced'}], 'r')\r vx")
        self.assertEqual(changed["items"], [["", "replaced"]])
        unrelated = self.state(b":call setqflist([{'text':'ordinary'}])\r:JVideDiagnosticsClear\r")
        self.assertEqual(unrelated["items"], [["", "ordinary"]])
        self.assertEqual(unrelated["windows"], original["windows"])
        self.quit()

    def test_terminal_lists_preview_browse_and_open_without_moving_on_cancel(self):
        data = "../单价 #.rs:2:3: error: one\ntest.ts(1,4): warning: two\n".encode()
        for local in (False, True):
            with self.subTest(location=local):
                self.launch("forge", data)
                setup = b""
                if local:
                    (self.home / "local.log").write_text(
                        "单价 #.rs:2:3: error: one\nout/test.ts(1,4): warning: two\n")
                    setup = b":cclose\r:JVideDiagnostics! local.log\r"
                opened = self.state(b"A dirty\x1b" + setup + b"\x17j")
                self.assertEqual(opened["kind"], "quickfix")
                self.assertIn("[预览]", opened["status"][-1])
                cancelled = self.state(b"P]q")
                for key in ("kind", "idx", "location", "pos", "id", "windows", "text"):
                    self.assertEqual(cancelled[key], opened[key], key)
                visited = self.state(b"P]\r")
                self.assertEqual((visited["file"], visited["pos"]), ("test.ts", [1, 8]))
                self.assertEqual(visited["idx"], 1 if local else 2)
                if local:
                    self.assertEqual(visited["location"], 2)
                split = self.state(b"\x17jP[\x16")
                self.assertEqual((split["file"], split["pos"]), (self.first.name, [2, 3]))
                self.assertTrue(split["modified"])
                self.assertEqual(split["text"], "second dirty")
                self.assertEqual(split["windows"], opened["windows"] + 1)
                tab = self.state(b":close\r:call win_gotoid(" +
                                 (b"getloclist(0, {'winid':0})" if local else b"getqflist({'winid':0})") +
                                 b".winid)\rP\x14")
                self.assertEqual(tab["tabs"], opened["tabs"] + 1)
                self.assertEqual(tab["file"], "test.ts")
                self.quit()
                self.doCleanups()

    def test_preview_respects_personal_keys_history_and_original_files(self):
        data = b"test.ts:1:1: warning: one\n"
        self.launch("ember", data, settings="nnoremap P <Cmd>let g:mine = 1<CR>\n")
        custom = self.state(b"\x17j")
        self.assertEqual(custom["preview_key"], "<Cmd>let g:mine = 1<CR>")
        self.assertNotIn("P 预览", custom["status"][-1])
        self.quit()
        self.doCleanups()
        self.launch("anvil", data)
        first = self.state(b"\x17j")
        other = self.state(b":call setqflist([{'text':'ordinary'}])\r")
        self.assertEqual(other["preview_key"], "")
        old = self.state(b":colder\r")
        self.assertEqual(old["preview_key"], first["preview_key"])
        self.second.unlink()
        self.second.symlink_to(self.home / "outside.rs")
        kept = self.state(b"P")
        self.assertEqual((kept["kind"], kept["id"]), ("quickfix", first["id"]))
        os.write(self.fd, b":autocmd SafeState * if getqflist()[0].text ==# 'changed' | "
                          b"call echoraw('[repl' .. 'aced]') | endif\r"
                          b":call setqflist([{'text':'changed'}], 'r')\r")
        read_until(self.fd, b"[replaced]")
        self.assertEqual(self.state(b"")["preview_key"], "")
        self.quit()

    def test_copied_location_history_keeps_preview_and_independent_selection(self):
        self.launch("frost", b"test.ts:1:1: error: start\n")
        (self.home / "local.log").write_text("单价 #.rs:2:3: error: one\nout/test.ts:1:1: two\n")
        (self.home / "other.log").write_text("out/test.ts:1:4: warning: later\n")
        self.state(b":cclose\r:JVideDiagnostics! local.log\r:lclose\r"
                   b":JVideDiagnostics! other.log\r:lclose\r")
        for opening, closing in ((b":vsplit\r", b":close\r"), (b":tab split\r", b":tabclose\r")):
            panel = self.state(opening + b":lopen\r")
            self.assertIn("JVideDiagnosticPreview", panel["preview_key"])
            old = self.state(b":lolder\r")
            self.assertEqual(old["preview_key"], panel["preview_key"])
            opened = self.state(b"P]\r")
            self.assertEqual((opened["file"], opened["location"]), ("test.ts", 2))
            original = self.state(b":lclose\r" + closing + b":lopen\r")
            self.assertEqual(original["location"], 1)
            self.assertIn("later", original["text"])
            self.state(b":lclose\r")
        self.quit()

    def test_preview_split_does_not_replace_a_window_selected_by_a_hook(self):
        data = "../单价 #.rs:2:3: error: one\ntest.ts:1:1: warning: two\n".encode()
        for command, key in ((b"call win_gotoid(g:source)", b"\x16"),
                             (b"call setqflist([{'text':'other'}])", b"\x14")):
            with self.subTest(command=command):
                source = self.launch("anvil", data)
                panel = self.state(b":let g:source=win_getid()\r\x17j"
                                   b":autocmd WinNew * ++once " + command + b"\rP]" + key)
                self.assertEqual(panel["kind"], "quickfix")
                self.assertEqual((panel["windows"], panel["tabs"]), (source["windows"], source["tabs"]))
                back = self.state(b"\x17k")
                self.assertEqual((back["file"], back["pos"]), (source["file"], source["pos"]))
                self.quit()
                self.doCleanups()

    def test_narrow_status_and_custom_layout(self):
        data = b"test.ts:1:1: warning: one\n"
        self.launch("anvil", data, width=30)
        narrow = self.state(b" vB]e")
        self.assertIn("日志", narrow["status"][0])
        self.assertIn("1/1", narrow["status"][0])
        self.assertIn("[返回]", narrow["status"][0])
        self.assertNotIn("[Scratch]", narrow["status"][0])
        self.quit()
        self.doCleanups()
        self.launch("forge", data, settings="let g:simpleline_sections_filetype = {'nofile': {'left': ['mode']}}\n")
        self.assertNotIn("构建日志", self.state(b" vB")["status"][0])
        self.quit()

    def test_return_keeps_nohidden_and_handles_a_wiped_source(self):
        self.launch("aether", b"test.ts:1:1: warning: one\n", settings="set nohidden\n")
        log = self.state(b"A dirty\x1b vB")
        self.assertEqual(log["kind"], "nofile")
        kept = self.state(b"q")
        self.assertTrue(kept["modified"])
        self.assertEqual(kept["text"], "中🙂x dirty")
        guarded = self.state(b":setlocal bufhidden=wipe\r vB")
        self.assertEqual((guarded["file"], guarded["text"]), ("test.ts", kept["text"]))
        missing = self.state(b":setlocal bufhidden=\r vB:bwipeout! #\rq")
        self.assertEqual(missing["kind"], "nofile")
        self.assertIn("[关闭]", missing["status"][0])
        self.quit()

    def test_log_without_results_is_readable_and_does_not_open_external_paths(self):
        log = self.launch("ember", b"completed\n../../outside.rs:1: nope\nlink.rs:1: nope\n")
        self.assertTrue(log["protected"])
        self.assertEqual(log["items"], [])
        self.assertEqual(log["text"], "completed")
        status = self.state(b"")["status"][0]
        self.assertIn("无可跳转位置", status)
        self.assertIn("[关闭]", status)
        os.write(self.fd, b"q")
        read_until(self.fd)
        self.assertEqual(self.proc.wait(5), 0)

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
                self.assertEqual(self.state(b"P\r")["kind"], "nofile")
                self.quit()
                self.doCleanups()


if __name__ == "__main__":
    unittest.main()
