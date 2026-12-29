#!/usr/bin/env python3
"""Select a destination inside a read-only preview using terminal Vim."""

import hashlib
import json
import os
import shlex
import unicodedata
import unittest

import terminal_drag
from terminal_host import HOSTS, PROBE


class Preview(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def open_history(self, edit=False):
        self.pty.send(":badd other\r80G07l bd")
        self.pty.wait(lambda s: s["name"] == "other" and s["history"] == 1)
        if edit:
            self.pty.send("A draft\x1b")
            self.pty.wait(lambda s: s["mode"] == "n" and s["modified"])
        self.pty.send(" bhtex\x0c")
        return self.pty.wait(lambda s: "80:8" in s.get("peek_title", ""))

    def click(self, preview, line, cell, count=1):
        frame = preview["peek_panel"]
        row = frame["core_line"] + line - preview["peek_top"]
        col = frame["core_col"] + cell
        for _ in range(count):
            self.pty.mouse("down", row, col)
            self.pty.mouse("up", row, col)

    def title_click(self, state, label, offset=0, motion=()):
        title = state["peek_title"]
        self.assertIn(label, title)
        frame = state["peek_panel"]
        x = frame["col"] + 1 + offset + sum(
            2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in title.split(label)[0])
        self.pty.mouse("down", frame["line"], x)
        for delta in motion:
            self.pty.mouse("drag", frame["line"], x + delta)
        self.pty.mouse("up", frame["line"], x)

    def copy_setup(self):
        # Observe the same register as color yanks, including on headless Vim.
        return self.pty.file_setup + """
let g:watch_preview_colors = 1
call setreg('"', 'untouched')
"""

    def diagnostic_setup(self):
        return self.pty.file_setup + """
let g:watch_arguments = 1
call writefile(['text:80:8: error: one', 'other:1:2: warning: two'], 'build.log')
"""

    def install_hosts(self):
        home = self.pty.state.parent
        for host in HOSTS:
            exe = home / host
            exe.write_text(PROBE)
            exe.chmod(0o700)
        self.pty.send(":let $LOG = $HOME .. '/handoff'\r:let $PATH = $HOME .. ':' .. $PATH\r")
        return home / "handoff"

    def view_in(self, menu, host, count=1):
        frame = menu["host_frame"]
        index = HOSTS.index(host)
        self.assertIn("查看", menu["host_rows"][index])
        x = frame["core_col"] + frame["core_width"] - 2
        y = frame["core_line"] + index - frame["firstline"] + 1
        for _ in range(count):
            self.pty.mouse("down", y, x)
            self.pty.mouse("up", y, x)

    def test_preview_terminal_uses_the_mark_without_opening_a_diagnostic(self):
        with self.pty.editor("forge", self.diagnostic_setup()) as state:
            if not state["key_input"]:
                self.skipTest("requires KeyInputPre")
            log = self.install_hosts()
            home = log.parent
            folder = home / "项目"
            folder.mkdir()
            path = folder / "商品 ' #.py"
            path.write_text("one\n中文\n")
            (home / "build.log").write_text("text:2:1: error: first\n项目/商品 ' #.py:2:1: error: second\n")
            self.pty.send("i草稿\x1b:JVideDiagnostics build.log\r\x17jP]")
            peek = self.pty.wait(lambda s: s.get("marked") == "中")
            self.click(peek, 2, 6 + 2)
            chosen = self.pty.wait(lambda s: s.get("marked") == "文")
            self.title_click(chosen, "[终端]", 2)
            menu = self.pty.wait(lambda s: s["hosts"])
            self.assertIn("商品 ' #.py:2:4", menu["host_title"])
            self.assertIn("只读", menu["host_title"])
            self.assertNotIn("内嵌", menu["host_title"])
            self.view_in(menu, "aether", 2)
            back = self.pty.wait(lambda s: not s["hosts"] and log.exists() and log.stat().st_size)
            self.pty.pump(.2)
            argv, _ = json.loads(log.read_text())
            self.assertEqual(argv[:5], [str(home / "aether"), "--no-restore", "--working-directory", str(folder), "--execute"])
            self.assertEqual(argv[-4:], ["+call cursor(2, 4)", "+normal! zvzz", "--", str(path)])
            for key in ("win", "line", "col", "qfidx", "peek_title", "peek_top", "marked", "preview"):
                self.assertEqual(back[key], chosen[key], key)
            self.pty.send("\x1b\x17k")
            self.pty.wait(lambda s: s["name"] == "text" and s["modified"] and "草稿" in s["text"])

    def test_preview_terminal_cancel_and_revalidate_unloaded_history(self):
        with self.pty.editor("anvil", self.copy_setup()) as state:
            if not state["key_input"]:
                self.skipTest("requires KeyInputPre")
            log = self.install_hosts()
            first = self.open_history(edit=True)
            self.title_click(first, "[终端]")
            menu = self.pty.wait(lambda s: s["hosts"])
            self.assertIn("text:80:8", menu["host_title"])
            self.pty.resize(40)
            self.pty.send("\x1b")
            back = self.pty.wait(lambda s: not s["hosts"])
            self.assertEqual([row.rstrip() for row in back["preview"]], [row.rstrip() for row in first["preview"]])
            self.assertFalse(log.exists())
            self.pty.resize(80)
            peek = self.pty.wait(lambda s: s.get("peek_title") == first["peek_title"])
            self.title_click(peek, "[终端]")
            hosts = self.pty.wait(lambda s: s["hosts"])
            (log.parent / "text").write_text("replaced\n")
            self.view_in(hosts, "ember")
            refused = self.pty.wait(lambda s: not s["hosts"])
            self.pty.pump(.2)
            self.assertFalse(log.exists())
            self.assertFalse(refused["loaded"])
            self.assertTrue(refused["modified"])
            self.assertEqual(refused["copied"], first["copied"])
            self.assertEqual(refused["preview"], first["preview"])

    def test_preview_terminal_rechecks_the_disk_even_for_a_loaded_buffer(self):
        for dirty, replacement in ((False, b"changed\n"), (True, b"\0\0"), (True, None)):
            with self.subTest(dirty=dirty, replacement=replacement), self.pty.editor(
                    "forge", self.diagnostic_setup()) as state:
                if not state["key_input"]:
                    self.skipTest("requires KeyInputPre")
                log = self.install_hosts()
                self.pty.resize(40)
                self.pty.send(("i草稿\x1b" if dirty else "") + ":JVideDiagnostics build.log\r\x17jP")
                peek = self.pty.wait(lambda s: "[终端]" in s.get("peek_title", ""))
                self.title_click(peek, "[终端]")
                menu = self.pty.wait(lambda s: s["hosts"])
                self.assertIn("磁盘版" if dirty else "只读", menu["host_title"])
                source = log.parent / "text"
                if replacement is not None:
                    source.write_bytes(replacement)
                self.view_in(menu, "frost")
                back = self.pty.wait(lambda s: not s["hosts"])
                self.assertEqual(back["preview"], peek["preview"])
                if replacement is not None:
                    self.pty.pump(.2)
                    self.assertFalse(log.exists())
                else:
                    self.pty.wait(lambda s: log.exists() and log.stat().st_size)
                    argv, _ = json.loads(log.read_text())
                    self.assertEqual(argv[-4:], ["+call cursor(80, 8)", "+normal! zvzz", "--", str(source)])
                    self.assertNotIn("草稿", log.read_text() + source.read_text())

    def test_preview_terminal_rechecks_diagnostic_owner(self):
        # A background result can replace the list without closing either
        # popup or changing the underlying window and buffer numbers.
        replace = r"""
function! ReplaceDiagnostics(timer) abort
  if filereadable($HOME .. '/replace')
    call timer_stop(a:timer)
    let entries = [{'filename': 'other', 'lnum': 1, 'text': 'new result'}]
    if win_gettype() ==# 'loclist'
      call setloclist(0, entries, 'r')
      let result = getloclist(0)
    else
      call setqflist(entries, 'r')
      let result = getqflist()
    endif
    call writefile([result[0].text], $HOME .. '/replaced')
  endif
endfunction
autocmd VimEnter * call timer_start(40, function('ReplaceDiagnostics'), {'repeat': -1})
"""
        for bang in ("", "!"):
            with self.subTest(local=bool(bang)), self.pty.editor("forge", self.diagnostic_setup() + replace) as state:
                if not state["key_input"]:
                    self.skipTest("requires KeyInputPre")
                log = self.install_hosts()
                self.pty.send(f":JVideDiagnostics{bang} build.log\r\x17jP")
                peek = self.pty.wait(lambda s: "text:80:8" in s.get("peek_title", ""))
                self.title_click(peek, "[终端]")
                menu = self.pty.wait(lambda s: s["hosts"])
                (log.parent / "replace").touch()
                done = log.parent / "replaced"
                self.pty.wait(lambda s: done.exists() and done.stat().st_size)
                self.assertEqual(done.read_text().strip(), "new result")
                self.view_in(menu, "ember")
                back = self.pty.wait(lambda s: not s["hosts"])
                self.pty.pump(.2)
                self.assertFalse(log.exists())
                self.assertEqual(back["preview"], peek["preview"])
                self.assertEqual(back["win"], peek["win"])

    def test_diagnostic_title_browse_drag_cancel_and_open(self):
        for bang in ("", "!"):
            with self.subTest(local=bool(bang)), self.pty.editor("forge", self.diagnostic_setup()):
                self.pty.send(f"i草稿\x1b:JVideDiagnostics{bang} build.log\r\x17jP")
                first = self.pty.wait(lambda s: "text:80:8 [+]" in s.get("peek_title", ""))
                self.assertIn("‹ 1/2 ›", first["peek_title"])
                self.assertNotIn("Enter", first["peek_title"])
                self.title_click(first, "›")
                short = self.pty.wait(lambda s: "other:1:2" in s.get("peek_title", ""))
                for key in ("line", "col"):
                    self.assertEqual(first["peek_panel"][key], short["peek_panel"][key])
                self.assertEqual(short["peek_panel"]["core_height"], 1)
                self.title_click(short, "[打开]", 2, motion=(1, 0))
                self.title_click(short, "‹")
                again = self.pty.wait(lambda s: s.get("peek_title") == first["peek_title"])
                self.title_click(again, "[返回]", 2)
                cancelled = self.pty.wait(lambda s: not s["preview"])
                for key in ("win", "line", "col", "qfidx", "localidx", "windows"):
                    self.assertEqual(cancelled[key], first[key], key)
                self.pty.send("P]")
                chosen = self.pty.wait(lambda s: "other:1:2" in s.get("peek_title", ""))
                self.title_click(chosen, "[打开]", 2)
                opened = self.pty.wait(lambda s: s["name"] == "other" and not s["preview"])
                self.assertEqual((opened["line"], opened["col"]), (1, 2))
                self.assertEqual(opened["localidx" if bang else "qfidx"], 2)

    def test_diagnostic_body_selection_scroll_and_double_click(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[80] = "\t中e\u0301文"
        for bang in ("", "!"):
            with self.subTest(local=bool(bang)), self.pty.editor("forge", self.diagnostic_setup(), lines=lines):
                self.pty.send(f":JVideDiagnostics{bang} build.log\r\x17jP")
                first = self.pty.wait(lambda s: "双击打开" in s.get("peek_title", ""))
                self.pty.resize(112)
                wide = self.pty.wait(lambda s: "单击选字" in s.get("peek_title", ""))
                self.click(wide, 81, 3)  # The gutter skips indentation.
                gutter = self.pty.wait(lambda s: "text:81:2" in s.get("peek_title", ""))
                self.assertEqual(gutter["marked"], "中")
                self.assertTrue(gutter["preview"][80 - gutter["peek_top"]].startswith("!"))
                self.pty.send("\x07")
                guide = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
                self.assertIn("标记原诊断行", "".join(guide["preview"]))
                self.pty.send("\x1b")
                gutter = self.pty.wait(lambda s: "text:81:2" in s.get("peek_title", ""))
                self.click(gutter, 81, 8 + 2 + 2)
                chosen = self.pty.wait(lambda s: "text:81:5" in s.get("peek_title", ""))
                self.assertEqual(chosen["marked"], "e\u0301")
                self.click(chosen, 81, 34, count=2)  # Padding cannot confirm a previous click.
                for wheel, delta, arrow in ((65, 10, "↑"), (64, -10, "↓")):
                    frame = chosen["peek_panel"]
                    top = chosen["peek_top"] + delta
                    self.pty.send(f"\x1b[<{wheel};{frame['core_col'] + 8};{frame['core_line'] + 2}M" * abs(delta))
                    away = self.pty.wait(lambda s: s.get("peek_top") == top)
                    self.assertIn(f"{arrow} {top}–{top + len(away['preview']) - 1}/200", away["peek_title"])
                    self.title_click(away, "[回看]", 2)
                    chosen = self.pty.wait(lambda s: s.get("marked") == "e\u0301")
                    for key in ("win", "line", "col", "localidx", "qfidx"):
                        self.assertEqual(chosen[key], first[key], key)
                # Second cell of 文 after a tab, 中 and a combining sequence.
                self.click(chosen, 81, 8 + 2 + 2 + 1 + 1, count=2)
                opened = self.pty.wait(lambda s: s["name"] == "text" and not s["preview"])
                self.assertEqual((opened["line"], opened["col"], opened["localidx" if bang else "qfidx"]), (81, 8, 1))

    def test_diagnostic_tab_rechecks_the_source_and_respects_disabled_double_click(self):
        for bang in ("", "!"):
            with self.subTest(local=bool(bang)), self.pty.editor("aether-kitty", self.diagnostic_setup()):
                self.pty.resize(102)
                self.pty.send(f":set mousetime=0\r:JVideDiagnostics{bang} build.log\r\x17jP]")
                first = self.pty.wait(lambda s: "other:1:2" in s.get("peek_title", ""))
                self.assertIn("单击选字", first["peek_title"])
                self.assertNotIn("双击打开", first["peek_title"])
                self.click(first, 1, 6 + 2, count=2)
                picked = self.pty.wait(lambda s: "other:1:3" in s.get("peek_title", ""))
                (self.pty.state.parent / "other").write_text("天清\n")
                self.title_click(picked, "[新页]", 2)
                cancelled = self.pty.wait(lambda s: not s["preview"])
                for key in ("win", "tabs", "line", "col", "qfidx", "localidx"):
                    self.assertEqual(cancelled[key], first[key], key)
                self.pty.send("P]")
                refreshed = self.pty.wait(lambda s: s.get("marked") == "天")
                self.click(refreshed, 1, 6 + 3)
                picked = self.pty.wait(lambda s: s.get("marked") == "清")
                self.title_click(picked, "[新页]", 2)
                opened = self.pty.wait(lambda s: s["name"] == "other" and not s["preview"])
                self.assertEqual((opened["tabs"], opened["line"], opened["col"]), (first["tabs"] + 1, 1, 4))
                self.assertEqual(opened["localidx" if bang else "qfidx"], 1)

    def test_diagnostic_log_preview_split_buttons(self):
        def launch(home):
            (home / ".vimrc.before").write_text("set t_u7= t_RV= t_RF= t_RB=\n")
            (home / "other").write_text("peer\n")
            (home / "check.log").write_text("text:80:8: error: one\nother:1:2: warning: two\n")
            return [terminal_drag.ROOT / "utils/jvide", "--diagnostics", "check.log"]

        path = os.path.dirname(terminal_drag.VIM) + os.pathsep + os.environ["PATH"]
        for label in ("[左右分屏]", "[上下分屏]", "[新页]"):
            with self.subTest(label=label), self.pty.editor(
                    "anvil", self.pty.file_setup + "\nlet g:watch_arguments = 1\n", launch=launch, PATH=path):
                if label == "[新页]":
                    self.pty.resize(106)
                self.pty.send(" vBP")
                log = self.pty.wait(lambda s: label in s.get("peek_title", ""))
                self.title_click(log, "›")
                chosen = self.pty.wait(lambda s: "other:1:2" in s.get("peek_title", ""))
                self.click(chosen, 1, 6 + 2)
                chosen = self.pty.wait(lambda s: "other:1:3" in s.get("peek_title", ""))
                self.title_click(chosen, label, 2)
                opened = self.pty.wait(lambda s: s["name"] == "other" and not s["preview"])
                self.assertEqual((opened["line"], opened["col"], opened["qfidx"]), (1, 3, 2))
                if label == "[新页]":
                    self.assertEqual(opened["tabs"], log["tabs"] + 1)
                else:
                    self.assertEqual(opened["windows"], log["windows"] + 1)
                    self.assertEqual(any(peer[2] != opened["left"] for peer in opened["peers"]), label == "[左右分屏]")

    def test_diagnostic_title_keeps_the_file_and_exit_on_narrow_displays(self):
        with self.pty.editor("ember", self.diagnostic_setup()):
            self.pty.send(":JVideDiagnostics build.log\r\x17jP")
            source = self.pty.wait(lambda s: "text:80:8" in s.get("peek_title", ""))
            self.pty.resize(32)
            tiny = self.pty.wait(lambda s: "[×]" in s.get("peek_title", ""))
            self.assertIn("text:80", tiny["peek_title"])
            self.assertNotIn("分屏", tiny["peek_title"])
            self.assertNotIn("新页", tiny["peek_title"])
            self.assertNotIn("双击", tiny["peek_title"])
            self.title_click(tiny, "›")
            other = self.pty.wait(lambda s: "other:1" in s.get("peek_title", ""))
            self.title_click(other, "[×]", 1)
            self.assertEqual(self.pty.wait(lambda s: not s["preview"])["win"], source["win"])
            self.pty.resize(96)
            self.pty.send(":set mouse=\rP")
            keys = self.pty.wait(lambda s: "Enter 打开" in s.get("peek_title", ""))
            self.assertNotIn("[打开]", keys["peek_title"])

    def test_diagnostic_title_does_not_treat_filenames_as_controls(self):
        setup = self.pty.file_setup + """
call writefile(['one', 'two'], '订单[返回].py')
call writefile(['订单[返回].py:1:2: error: first'], 'build.log')
"""
        with self.pty.editor("frost", setup):
            self.pty.send(":JVideDiagnostics build.log\r\x17jP")
            first = self.pty.wait(lambda s: "订单[返回].py:1:2" in s.get("peek_title", ""))
            self.assertNotIn("›", first["peek_title"])
            self.title_click(first, "[返回]", 2)  # Inside the filename.
            self.pty.send("J")
            moved = self.pty.wait(lambda s: "订单[返回].py:2:1" in s.get("peek_title", ""))
            self.title_click(moved, "[原位]", 1)
            restored = self.pty.wait(lambda s: s.get("peek_title") == first["peek_title"])
            self.title_click(restored, "[打开] [返回]", 9)
            self.assertEqual(self.pty.wait(lambda s: not s["preview"])["win"], first["win"])

    def test_copy_buttons_and_jump_history_leave_the_editor_and_picker_alone(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.copy_setup()):
                self.open_history(edit=True)
                self.pty.resize(116)
                ready = self.pty.wait(lambda s: "Y 位置" in s.get("peek_title", ""))
                self.title_click(ready, "Y 位置", 2)
                raw = self.pty.wait(lambda s: "已复制位置" in s.get("peek_title", ""))
                path = self.pty.state.parent / "text"
                self.assertEqual(raw["copied"], f"{path}:80:8")
                self.title_click(raw, "R 命令", 2)
                command = self.pty.wait(lambda s: "已复制命令" in s.get("peek_title", ""))
                self.assertEqual(shlex.split(command["copied"]), ["jvide", "--tui", "--at", "80:8", "--", str(path)])
                self.pty.send("\x07")
                guide = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
                self.assertIn("复制绝对路径和行列", "".join(guide["preview"]))
                self.assertIn("复制 jvide 定位命令", "".join(guide["preview"]))
                self.pty.send("\x1b:92:9\rjjY")
                chosen = self.pty.wait(lambda s: s["copied"] == f"{path}:92:8")
                self.assertEqual((chosen["marked"], chosen["peek_top"]), ("中", 87))
                self.pty.send("\x0f")
                back = self.pty.wait(lambda s: s.get("peek_title") == ready["peek_title"])
                for key in ("loaded", "preview", "peek_top", "marked", "origin", "history",
                            "modified", "name", "text", "line", "col", "closed", "selected"):
                    self.assertEqual(back[key], ready[key], key)
                self.assertFalse(back["loaded"])
                self.pty.send("\x12R")
                again = self.pty.wait(lambda s: "--at 92:8" in s["copied"])
                self.assertEqual(again["preview"], chosen["preview"])

    def test_copy_quoted_literal_path_search_and_original_color(self):
        with self.pty.editor("anvil", self.copy_setup()):
            name = "it's 中文 [a] $(touch BAD) | test:42"
            path = self.pty.state.parent / name
            path.write_text("a\n中文 #abc\n")
            self.pty.send(f':execute "edit " .. fnameescape("{name}")\r bd')
            self.pty.wait(lambda s: s["history"] == 1 and s["name"] == "text")
            self.pty.send(" bh\x0c/YR")
            draft = self.pty.wait(lambda s: "/YR" in s.get("peek_title", ""))
            self.assertEqual(draft["copied"], "untouched")
            self.pty.send("\x15文\rR")
            command = self.pty.wait(lambda s: "已复制命令" in s.get("peek_title", ""))
            self.assertEqual(command["copied"], f"jvide --tui --at 2:4 -- {shlex.quote(str(path))}")
            self.pty.send("cy")
            self.pty.wait(lambda s: s["copied"] == "#abc")
            self.pty.send("Y")
            location = self.pty.wait(lambda s: s["copied"] == f"{path}:2:8")
            self.assertEqual((location["history"], location["marked"]), (1, "#"))
            self.assertFalse((path.parent / "BAD").exists())

    def test_copy_revalidates_snapshot_and_rejects_newly_private_links(self):
        with self.pty.editor("forge", self.copy_setup()):
            self.open_history()
            path = self.pty.state.parent / "text"
            previous = path.read_bytes()
            path.write_text("changed\n")
            self.pty.send("MY")
            stale = self.pty.wait(lambda s: "预览已变化" in s.get("peek_title", ""))
            self.assertEqual(stale["copied"], "untouched")
            path.unlink()
            path.with_name(".private").write_bytes(previous)
            path.symlink_to(".private")
            self.pty.send("M")
            self.pty.wait(lambda s: "片段不可复制" in s.get("peek_title", ""))
            self.pty.send("R")
            blocked = self.pty.wait(lambda s: "位置不可复制" in s.get("peek_title", ""))
            self.assertEqual((blocked["copied"], blocked["loaded"], blocked["history"]), ("untouched", 0, 1))

    def test_copy_is_unavailable_in_an_ssh_session(self):
        with self.pty.editor("ember", self.copy_setup(), SSH_CONNECTION="fixture"):
            self.open_history()
            self.pty.send("V+j-oHyYRM\x07")
            guide = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.assertNotIn("Markdown", "".join(guide["preview"]))
            self.assertNotIn("选行", "".join(guide["preview"]))
            self.assertNotIn("切换选区端点", "".join(guide["preview"]))
            self.assertNotIn("扩选", "".join(guide["preview"]))
            self.assertNotIn("复制绝对路径", "".join(guide["preview"]))
            self.assertNotIn("复制 jvide", "".join(guide["preview"]))
            self.assertEqual(guide["copied"], "untouched")

    def test_markdown_current_line_click_and_search_leave_the_file_unloaded(self):
        with self.pty.editor("forge", self.copy_setup()):
            self.open_history(edit=True)
            self.pty.resize(116)
            ready = self.pty.wait(lambda s: "M 片段" in s.get("peek_title", ""))
            self.pty.send("\x07")
            guide = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.assertIn("复制本行 Markdown 片段", "".join(guide["preview"]))
            self.pty.send("\x1b/M")
            draft = self.pty.wait(lambda s: "/M▏" in s.get("peek_title", ""))
            self.assertEqual(draft["copied"], "untouched")
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s.get("peek_title") == ready["peek_title"])
            self.title_click(ready, "M 片段", 2)
            copied = self.pty.wait(lambda s: "已复制片段" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "`text:80`\n\n```\n" + self.pty.source[79] + "\n```\n")
            self.assertFalse(copied["loaded"])
            for key in ("preview", "peek_top", "marked", "selected", "history", "text", "origin", "modified"):
                self.assertEqual(copied[key], ready[key], key)

    def test_markdown_reverse_range_quotes_the_basename_and_nested_fences(self):
        with self.pty.editor("frost", self.copy_setup()):
            folder = self.pty.state.parent / "customer private"
            folder.mkdir()
            name = "`选项 [x]`.py"
            rows = ["skip", "\t中文e\u0301" * 36, "   `````", "", "end  ", "", "skip"]
            (folder / name).write_text("\n".join(rows))
            self.pty.send(f':execute "arglocal text " .. fnameescape("{folder.name}/{name}")\r')
            self.pty.send(" ba\t\x0c:6\rV:2\r")
            selection = self.pty.wait(lambda s: "选行 2–6" in s.get("peek_title", ""))
            self.title_click(selection, "M 片段", 3)
            result = self.pty.wait(lambda s: "已复制片段" in s.get("peek_title", ""))
            body = "\n".join(rows[1:6]) + "\n"
            self.assertEqual(result["copied"], f"`` {name}:2-6 ``\n\n``````python\n{body}``````\n")
            self.assertEqual(result["preview"], selection["preview"])
            self.pty.send("y")
            self.pty.wait(lambda s: s["copied"] == body)

    def test_markdown_reads_unsaved_text_and_labels_the_preview_language(self):
        with self.pty.editor("ember", self.copy_setup()):
            path = self.pty.state.parent / "Dockerfile"
            path.write_text("FROM scratch\n")
            # Infer the fence from the file name even without Vim's filetype runtime.
            self.pty.send(":noautocmd arglocal Dockerfile text\rA draft\x1b")
            before = self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\x0cM")
            copied = self.pty.wait(lambda s: "已复制片段 · 未保存" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "`Dockerfile:1`\n\n```dockerfile\nFROM scratch draft\n```\n")
            self.assertEqual(path.read_text(), "FROM scratch\n")
            for key in ("name", "modified", "text", "line", "col", "origin"):
                self.assertEqual(copied[key], before[key], key)

    def test_range_reverse_click_copies_full_lines_then_escape_cancels(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[77:79] = ["\t中e\u0301文" * 50 + "  ", ""]
        with self.pty.editor("forge", self.copy_setup(), lines=lines):
            self.open_history(edit=True)
            self.pty.resize(116)
            ready = self.pty.wait(lambda s: "V 选行" in s.get("peek_title", ""))
            self.title_click(ready, "V 选行", 3)
            first = self.pty.wait(lambda s: "选行 80–80" in s.get("peek_title", ""))
            self.click(first, 78, 2)
            selected = self.pty.wait(lambda s: "选行 78–80" in s.get("peek_title", ""))
            self.assertEqual(selected["copied"], "untouched")
            self.assertEqual([line[:5] for line in selected["preview"] if line.startswith("+")],
                             ["+  79", "+  80"])
            self.title_click(selected, "y 复制", 3)
            copied = self.pty.wait(lambda s: "已复制 3 行" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "\n".join(lines[77:80]) + "\n")
            self.assertEqual(copied["preview"], selected["preview"])
            self.pty.send("\x1b")
            cancelled = self.pty.wait(lambda s: "选中 78:2" in s.get("peek_title", ""))
            self.assertFalse(any(row.startswith("+") for row in cancelled["preview"]))
            for key in ("loaded", "history", "modified", "name", "line", "col", "text", "selected", "origin"):
                self.assertEqual(cancelled[key], ready[key], key)
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s["closed"] and not s["preview"])
            self.pty.send("\x1b:let @z = getregtype('\"')\r")
            self.pty.wait(lambda s: s["yank"] == "V")

    def test_range_search_resize_and_color_yank_have_separate_targets(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[83] = "\tcolor: #abc;"
        with self.pty.editor("ember", self.copy_setup(), lines=lines):
            self.open_history()
            self.pty.send("Vj/VyoH")
            draft = self.pty.wait(lambda s: "/VyoH" in s.get("peek_title", ""))
            self.assertEqual(draft["copied"], "untouched")
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "选行 80–81" in s.get("peek_title", ""))
            self.pty.send("/#abc\r\x07")
            help_page = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.assertIn("复制选中的整行", "".join(help_page["preview"]))
            self.pty.send("\x1bY")
            self.pty.wait(lambda s: s["copied"].endswith("text:84:9"))
            self.pty.send("R")
            self.pty.wait(lambda s: "--at 84:9" in s["copied"])
            self.pty.resize(24)
            self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 16)
            self.pty.send("ooy")
            copied = self.pty.wait(lambda s: "已复制 5 行" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "\n".join(lines[79:84]) + "\n")
            self.pty.send("Vy")
            self.pty.wait(lambda s: s["copied"] == "#abc")

    def test_range_swap_recalls_both_byte_columns_then_adjusts_the_other_end(self):
        with self.pty.editor("forge", self.copy_setup()):
            ready = self.open_history()
            self.pty.send("oHV:125:11\r\x07")
            guide = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.assertIn("切换选区端点", "".join(guide["preview"]))
            self.assertNotIn("Git 改动块", "".join(guide["preview"]))
            self.pty.send("\x1b")
            end = self.pty.wait(lambda s: "选行 80–125" in s.get("peek_title", ""))
            self.assertGreater(end["peek_top"], 80)
            self.assertEqual(end["marked"], "文")
            self.title_click(end, "o 另一端", 3)
            start = self.pty.wait(lambda s: "80:8" in s.get("peek_title", ""))
            self.assertIn("选行 80–125", start["peek_title"])
            self.assertLessEqual(start["peek_top"], 80)
            self.assertEqual((start["marked"], start["copied"]), ("中", "untouched"))
            self.pty.send("ko")
            other = self.pty.wait(lambda s: "125:11" in s.get("peek_title", ""))
            self.assertIn("选行 79–125", other["peek_title"])
            self.assertEqual(other["marked"], "文")
            self.pty.send("ky")
            copied = self.pty.wait(lambda s: "已复制 46 行" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "\n".join(self.pty.source[78:124]) + "\n")
            self.pty.send("\x1bo")
            cancelled = self.pty.wait(lambda s: "选中 124:1" in s.get("peek_title", ""))
            for key in ("loaded", "history", "name", "line", "col", "selected", "origin"):
                self.assertEqual(cancelled[key], ready[key], key)

    def test_range_context_clips_at_first_line_and_recovers_both_columns_after_swap(self):
        with self.pty.editor("forge", self.copy_setup()):
            self.open_history()
            self.pty.resize(116)
            self.pty.send("+-:3:11\rV:1:8\r\x07")
            guide = self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.assertIn("两端各扩一行", "".join(guide["preview"]))
            self.assertIn("至少保留一行", "".join(guide["preview"]))
            self.pty.send("\x1b")
            initial = self.pty.wait(lambda s: "选行 1–3" in s.get("peek_title", ""))
            self.title_click(initial, "+ 扩选", 3)
            wider = self.pty.wait(lambda s: "选行 1–4" in s.get("peek_title", ""))
            self.assertEqual((wider["marked"], wider["copied"]), ("中", "untouched"))
            self.pty.send("+o/+-")
            self.pty.wait(lambda s: "/+-" in s.get("peek_title", ""))
            self.pty.send("\x1b:+1\x1by")
            copied = self.pty.wait(lambda s: "已复制 5 行" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "\n".join(self.pty.source[:5]) + "\n")
            self.title_click(copied, "- 收窄", 3)
            self.pty.wait(lambda s: "选行 1–4" in s.get("peek_title", ""))
            self.pty.send("-")
            end = self.pty.wait(lambda s: "选行 1–3" in s.get("peek_title", ""))
            self.assertIn("3:11", end["peek_title"])
            self.assertEqual(end["marked"], "文")
            self.pty.send("o")
            start = self.pty.wait(lambda s: "1:8" in s.get("peek_title", ""))
            self.assertEqual(start["marked"], "中")
            self.assertEqual(start["preview"], initial["preview"])

    def test_range_context_restarts_after_manual_motion_and_keeps_last_active_line(self):
        with self.pty.editor("ember", self.copy_setup()):
            self.open_history()
            self.pty.send(":198:8\rV:200:11\r++")
            self.pty.wait(lambda s: "选行 196–200" in s.get("peek_title", ""))
            self.pty.send("--")
            restored = self.pty.wait(lambda s: "选行 198–200" in s.get("peek_title", ""))
            self.assertIn("200:11", restored["peek_title"])
            self.pty.send("+k-")
            self.pty.wait(lambda s: "选行 198–198" in s.get("peek_title", ""))
            self.pty.send(":199:11\r--o")
            single = self.pty.wait(lambda s: "选行 199–199" in s.get("peek_title", ""))
            self.assertIn("199:11", single["peek_title"])
            self.pty.resize(24)
            self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 16)
            self.pty.send("+y")
            copied = self.pty.wait(lambda s: "已复制 3 行" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "\n".join(self.pty.source[-3:]) + "\n")
            self.pty.send("o-Y")
            self.pty.wait(lambda s: s["copied"].endswith("text:199:11"))

    def show_hunk(self, count=3):
        text = "\n".join(self.pty.source[197:]) + "\n"
        digest = hashlib.sha256(text.encode()).hexdigest()[:16]
        self.pty.send(":call VimrcShowTextPreview(expand('%:p'),198,1,function('getpid'),'',"
                      f"{{'hunk':[198,{count}],'hunk_digest':'{digest}'}})\r")
        return self.pty.wait(lambda s: "H 选块" in s.get("peek_title", ""))

    def test_hunk_resets_context_even_if_manual_expansion_matches_imported_range(self):
        with self.pty.editor("frost", self.copy_setup()):
            self.show_hunk()
            self.pty.send(":199\rVj+H-")
            self.pty.wait(lambda s: "选行 199–199" in s.get("peek_title", ""))
            self.pty.send("H+")
            self.pty.wait(lambda s: "选行 197–200" in s.get("peek_title", ""))
            self.pty.send("-y")
            result = self.pty.wait(lambda s: "已复制 3 行" in s.get("peek_title", ""))
            self.assertEqual(result["copied"], "\n".join(self.pty.source[-3:]) + "\n")

    def test_hunk_refuses_out_of_bounds_private_or_changed_worktree(self):
        # Exercise the preview itself with an already loaded buffer. Its
        # unmodified flag cannot detect edits made by an external program.
        with self.pty.editor("anvil", self.copy_setup()):
            def blocked(message):
                self.pty.send("HyM\x0c")
                result = self.pty.wait(lambda s: message in s.get("peek_title", ""))
                self.assertEqual(result["copied"], "untouched")
                self.assertFalse(any(row.startswith("+") for row in result["preview"]))

            self.show_hunk(4)
            blocked("改动块已越界")
            self.pty.send("\x1b\x1bA draft\x1b")
            self.pty.wait(lambda s: s["modified"] and s["mode"] == "n" and not s["preview"])
            self.show_hunk()
            blocked("有未保存的修改")
            self.pty.send("\x1b\x1bu")
            self.pty.wait(lambda s: not s["modified"] and not s["preview"])
            self.show_hunk()
            path = self.pty.state.parent / "text"
            path.write_bytes(path.read_bytes() + b"new line\n")
            blocked("预览已变化")
            path.rename(path.with_name(".private"))
            path.symlink_to(".private")
            blocked("改动块不可用")
            self.pty.send("Vk")
            manual = self.pty.wait(lambda s: "选行 197–198" in s.get("peek_title", ""))
            self.assertEqual(manual["copied"], "untouched")

    def test_range_anchor_is_local_to_one_preview(self):
        with self.pty.editor("frost", self.copy_setup()):
            self.pty.send(":arglocal text other\r80G07l ba\x0c")
            self.pty.wait(lambda s: "预览 1/2" in s.get("peek_title", ""))
            self.pty.send("V:90\r")
            self.pty.wait(lambda s: "选行 80–90" in s.get("peek_title", ""))
            self.pty.send("]y")
            self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.pty.send("[y")
            back = self.pty.wait(lambda s: "选中 90:1" in s.get("peek_title", ""))
            self.assertEqual(back["copied"], "untouched")
            self.pty.send("Vky")
            self.pty.wait(lambda s: s["copied"] == "\n".join(self.pty.source[88:90]) + "\n")

    def test_range_paging_copies_unsaved_lines_beyond_the_viewport(self):
        with self.pty.editor("aether-kitty", self.copy_setup()):
            self.pty.send(":arglocal text other\r80GA draft\x1b")
            start = self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\x0cV")
            first = self.pty.wait(lambda s: "选行 80–80" in s.get("peek_title", ""))
            self.assertIn("[+]", first["peek_title"])
            self.pty.send("\x1b[6~")
            end = 79 + len(first["preview"])
            self.pty.wait(lambda s: f"选行 80–{end}" in s.get("peek_title", ""))
            self.pty.send("\x1bOF\x1bOAy")  # End, Up, copy through line 199.
            copied = self.pty.wait(lambda s: "已复制 120 行" in s.get("peek_title", ""))
            self.assertEqual(copied["copied"], "\n".join([start["text"], *self.pty.source[80:199]]) + "\n")
            self.assertGreater(copied["peek_top"], 80)
            for key in ("line", "col", "text", "modified", "name", "origin"):
                self.assertEqual(copied[key], start[key], key)

    def test_range_rechecks_source_before_yank_and_open_even_without_moving(self):
        with self.pty.editor("anvil", self.copy_setup()):
            self.open_history()
            self.pty.send("V")
            self.pty.wait(lambda s: "选行 80–80" in s.get("peek_title", ""))
            path = self.pty.state.parent / "text"
            source = path.read_bytes()
            path.unlink()
            path.with_name(".private").write_bytes(source)
            path.symlink_to(".private")
            self.pty.send("y")
            self.pty.wait(lambda s: "选区不可复制" in s.get("peek_title", ""))
            path.unlink()
            path.write_bytes(source + b"extra line\n")
            self.pty.send("y")
            self.pty.wait(lambda s: "预览已变化" in s.get("peek_title", ""))
            self.pty.send("\r")
            blocked = self.pty.wait(lambda s: not s["preview"])
            self.assertEqual((blocked["copied"], blocked["loaded"], blocked["name"], blocked["history"]),
                             ("untouched", 0, "other", 1))

    def test_title_ignores_same_cell_motion_but_cancels_a_drag_that_returns(self):
        with self.pty.editor("ember", self.pty.file_setup):
            ready = self.open_history()
            # Both cells are in the same button. Moving away and back
            # still cancels the gesture, even when it ends on the press.
            self.title_click(ready, ": 定位", 2, motion=(1, 0))
            self.pty.send("J")
            self.pty.wait(lambda s: "选中 81:1" in s.get("peek_title", ""))
            self.pty.send(".")
            self.pty.wait(lambda s: s.get("peek_title") == ready["peek_title"])
            self.title_click(ready, ": 定位", 2, motion=(0, 0))
            self.pty.wait(lambda s: ":▏" in s.get("peek_title", ""))

    def test_preview_live_address_recenter_and_open(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup):
                source = self.open_history(edit=True)
                self.title_click(source, ": 定位", 3)
                self.pty.wait(lambda s: ":▏" in s.get("peek_title", ""))
                self.pty.send("92:9")
                # Byte nine is inside 中. Keep typed bytes editable, and
                # report the destination Vim would actually open.
                address = self.pty.wait(lambda s: ":92:9▏" in s.get("peek_title", ""))
                self.assertEqual(address["marked"], "中")
                self.assertIn("→ 92:8", address["peek_title"])
                self.title_click(address, "Enter 选中", 7)
                chosen = self.pty.wait(lambda s: "选中 92:8" in s.get("peek_title", ""))
                self.pty.send("\x1bOF")
                end = self.pty.wait(lambda s: "zz 回看" in s.get("peek_title", ""))
                self.assertEqual(end["marked"], "")
                self.title_click(end, "zz 回看", 4)
                recovered = self.pty.wait(lambda s: s.get("peek_title") == chosen["peek_title"])
                self.assertEqual(recovered["preview"], chosen["preview"])
                for key in ("line", "col", "name", "origin", "windows", "history", "text", "modified"):
                    self.assertEqual(recovered[key], source[key], key)
                self.pty.send("zt")
                self.pty.wait(lambda s: s.get("peek_top") == 92)
                self.pty.send("zb")
                self.pty.wait(lambda s: s.get("peek_top", 0) + len(s["preview"]) - 1 == 92)
                self.pty.send("zz")
                self.pty.wait(lambda s: s.get("peek_top") == chosen["peek_top"])
                self.pty.send("\x16")
                opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
                self.assertEqual((opened["line"], opened["col"], opened["windows"]), (92, 8, 2))

    def test_address_at_snapshot_limits_opens_last_wide_character(self):
        # Exactly 1 MiB, 20,000 rows and a 16 KiB last line. The last byte
        # is a continuation byte, not a destination on its own.
        rows = ["x" * 50] * 19999 + ["x" * 16381 + "界"]
        rows[0] += "x" * (1024 * 1024 - len(("\n".join(rows) + "\n").encode()))
        with self.pty.editor("ember", self.pty.file_setup, lines=rows):
            self.open_history()
            self.pty.send(":20000:16384")
            last = self.pty.wait(lambda s: s.get("marked") == "界")
            self.assertIn("→ 20000:16382", last["peek_title"])
            self.pty.send("\r:20001\r")
            self.pty.wait(lambda s: "无效" in s.get("peek_title", ""))
            self.pty.send("\x1b\x14")
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertEqual((opened["line"], opened["col"], opened["history"]), (20000, 16382, 0))

    def test_invalid_address_cancel_restores_scrolled_search_and_keeps_histories_separate(self):
        with self.pty.editor("forge", self.pty.file_setup):
            self.open_history()
            self.pty.send(":+12:8\r/中文\rnjj")
            hit = self.pty.wait(lambda s: "选中 93:8" in s.get("peek_title", "") and s.get("peek_top") == 88)
            for value in ("0", "93:", "93:0", "201", "-93", "+108", "1234567890"):
                self.pty.send(f":{value}\r\x14\x16\x18")
                invalid = self.pty.wait(lambda s: "无效" in s.get("peek_title", "") and f":{value}▏" in s["peek_title"])
                self.assertNotIn("Enter", invalid["peek_title"])
                self.assertEqual((invalid["marked"], invalid["windows"]), ("", 1))
                self.pty.send("\x1b")
                restored = self.pty.wait(lambda s: s.get("peek_title") == hit["peek_title"])
                self.assertEqual(restored["preview"], hit["preview"])
                self.assertEqual(restored["marked"], "中文")
            self.pty.send(":\x12")
            self.pty.wait(lambda s: ":+12:8▏" in s.get("peek_title", "") and "105:8" in s["peek_title"])
            self.pty.send("\x1b/\x12")
            self.pty.wait(lambda s: "/中文▏" in s.get("peek_title", ""))
            self.pty.send("\x1b:-2:11\r")
            self.pty.wait(lambda s: "选中 91:11" in s.get("peek_title", "") and s["marked"] == "文")

    def test_edit_address_by_mouse_step_past_empty_lines_and_resize(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[83], lines[84] = "", "abcdé"
        with self.pty.editor("aether-kitty", self.pty.file_setup, lines=lines):
            self.open_history()
            self.pty.send(":823:11")
            invalid = self.pty.wait(lambda s: ":823:11▏" in s.get("peek_title", ""))
            self.title_click(invalid, "823:11", 1)
            self.pty.wait(lambda s: ":8▏23:11" in s.get("peek_title", ""))
            self.pty.send("\x1b[3~")
            edited = self.pty.wait(lambda s: ":8▏3:11" in s.get("peek_title", "") and s["marked"] == "文")
            self.assertEqual(edited["peek_title"].split(":8")[0], invalid["peek_title"].split(":8")[0])
            self.assertNotIn("83:11", edited["peek_title"])
            self.pty.send("\x1bOB")
            self.pty.wait(lambda s: "84:1 " in s.get("peek_title", "") and ":84:11▏" in s["peek_title"])
            self.pty.send("\x1bOB")
            self.pty.wait(lambda s: s.get("marked") == "é" and "85:5" in s["peek_title"])
            self.pty.resize(20)
            self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 12)
            self.pty.send("\x1bOB")
            self.pty.wait(lambda s: s.get("marked") == "文" and ":86:11▏" in s["peek_title"])
            self.pty.send("\x07")
            self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.pty.send("\x1b\r\r")
            result = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((result["name"], result["line"], result["col"]), ("text", 86, 11))

    def test_preview_search_finds_literal_text_and_opens_only_on_confirmation(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[79] += " Item[0] + item[0]"
        lines[80] = "  中ITEM[0]"
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup, lines=lines):
                source = self.open_history(edit=True)
                self.pty.send("/item[0]")
                first = self.pty.wait(lambda s: "1/3" in s.get("peek_title", "") and s.get("marked") == "Item[0]")
                self.assertIn("80:15", first["peek_title"])
                self.pty.send("\rn")
                self.pty.wait(lambda s: "选中 80:25" in s.get("peek_title", "") and s.get("marked") == "item[0]")
                self.pty.send("nnN")
                third = self.pty.wait(lambda s: "选中 81:6" in s.get("peek_title", "") and s.get("marked") == "ITEM[0]")
                self.pty.send("/Missing\r")
                failed = self.pty.wait(lambda s: "无匹配" in s.get("peek_title", ""))
                self.assertEqual(failed["marked"], "")
                self.assertNotIn("Enter", failed["peek_title"])
                self.pty.send("\x1b")
                restored = self.pty.wait(lambda s: s.get("peek_title") == third["peek_title"])
                for key in ("line", "col", "windows", "name", "origin", "modified", "text", "history"):
                    self.assertEqual(restored[key], source[key], key)
                self.assertEqual(restored["preview"], third["preview"])
                self.pty.send("\x16")
                opened = self.pty.wait(lambda s: s["name"] == "text" and s["windows"] == 2 and not s["popups"])
                self.assertEqual((opened["line"], opened["col"], opened["history"]), (81, 6, 0))

    def test_jump_history_restores_confirmed_search_address_and_scroll(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup):
                source = self.open_history(edit=True)
                self.pty.send(":92:9\r/中文\x0e\x0e\rjj")
                hit = self.pty.wait(lambda s: "94/200" in s.get("peek_title", "") and s.get("peek_top") == 89)
                self.pty.send("n")
                last = self.pty.wait(lambda s: "95/200" in s.get("peek_title", ""))
                self.title_click(last, "^O 后退", 4)
                back = self.pty.wait(lambda s: "94/200" in s.get("peek_title", "") and "^R 前进" in s["peek_title"])
                self.assertEqual((back["preview"], back["marked"]), (hit["preview"], "中文"))
                # Ctrl-R in a prompt still recalls input. Neither cancelling
                # the draft nor scrolling should invalidate the forward jump.
                self.pty.send(":\x12")
                self.pty.wait(lambda s: ":92:9▏" in s.get("peek_title", ""))
                self.pty.send("\x1bj")
                down = self.pty.wait(lambda s: s.get("peek_top") == 90 and "^R 前进" in s["peek_title"])
                self.title_click(down, "^R 前进", 4)
                self.pty.wait(lambda s: s.get("peek_title") == last["peek_title"])
                self.pty.send("\x0f\x0f")
                address = self.pty.wait(lambda s: "选中 92:8" in s.get("peek_title", ""))
                self.assertEqual(address["marked"], "中")
                self.pty.send("\x0f")
                initial = self.pty.wait(lambda s: s.get("peek_title") == source["peek_title"])
                for key in ("line", "col", "windows", "name", "origin", "modified", "text", "history"):
                    self.assertEqual(initial[key], source[key], key)
                self.pty.send("\x12\x12")
                restored = self.pty.wait(lambda s: "94/200" in s.get("peek_title", ""))
                self.assertEqual(restored["preview"], down["preview"])
                self.pty.send("\x16")
                opened = self.pty.wait(lambda s: s["name"] == "text" and s["windows"] == 2 and not s["popups"])
                self.assertEqual((opened["line"], opened["col"]), (94, 8))

    def test_jump_history_branches_after_a_new_choice_and_keeps_reset_reversible(self):
        with self.pty.editor("ember", self.pty.file_setup):
            source = self.open_history()
            self.pty.send("/中文\rn\x0f")
            hit = self.pty.wait(lambda s: "80/200" in s.get("peek_title", "") and "^R 前进" in s["peek_title"])
            self.click(hit, 82, 8 + 7 + 2 + 1)
            self.pty.wait(lambda s: "选中 82:11" in s.get("peek_title", ""))
            self.pty.send("\x12.")
            self.pty.wait(lambda s: s.get("peek_title") == source["peek_title"])
            self.pty.send("\x0f")
            self.pty.wait(lambda s: "选中 82:11" in s.get("peek_title", "") and s["marked"] == "文")
            self.pty.send("\x0f")
            self.pty.wait(lambda s: "80/200" in s.get("peek_title", "") and s["marked"] == "中文")

    def test_only_the_last_32_preview_destinations_are_retained(self):
        with self.pty.editor("anvil", self.pty.file_setup):
            self.open_history()
            self.pty.send("J" * 40)
            self.pty.wait(lambda s: "选中 120:1" in s.get("peek_title", ""))
            self.pty.send("\x0f" * 40 + "\r")
            opened = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((opened["name"], opened["line"], opened["col"]), ("text", 89, 1))

    def test_search_title_caret_history_help_and_cancel(self):
        with self.pty.editor("forge", self.pty.file_setup):
            self.open_history()
            self.pty.resize(116)
            ready = self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == 104)
            self.title_click(ready, "/ 查找", 3)
            self.pty.wait(lambda s: "/▏" in s.get("peek_title", ""))
            self.pty.send("中错文")
            failed = self.pty.wait(lambda s: "无匹配" in s.get("peek_title", ""))
            self.title_click(failed, "中错文", 1)
            self.pty.wait(lambda s: "中▏错文" in s.get("peek_title", ""))
            self.pty.send("\x1b[3~")
            found = self.pty.wait(lambda s: s.get("marked") == "中文" and "80/200" in s.get("peek_title", ""))
            self.assertIn("text", found["peek_title"])
            self.title_click(found, "↓ 下一处", 3)
            following = self.pty.wait(lambda s: "81/200" in s.get("peek_title", ""))
            self.pty.send("\x07")
            self.pty.wait(lambda s: "按键" in s.get("peek_title", ""))
            self.pty.send("\x1b")
            back = self.pty.wait(lambda s: s.get("peek_title") == following["peek_title"])
            self.title_click(back, "Enter 选中", 7)
            accepted = self.pty.wait(lambda s: "选中 81:8" in s.get("peek_title", ""))
            self.pty.send("/draft\x12")
            self.pty.wait(lambda s: "/中文▏" in s.get("peek_title", ""))
            self.pty.send("\x19")
            draft = self.pty.wait(lambda s: "/draft▏" in s.get("peek_title", ""))
            self.title_click(draft, "Esc 返回", 5)
            self.pty.wait(lambda s: s.get("peek_title") == accepted["peek_title"])
            self.pty.send(".")
            self.pty.wait(lambda s: s["peek_title"] == ready["peek_title"])

    def test_click_word_search_on_chinese_mark_and_recall_query(self):
        lines = [f"{i:03d} // 中文" for i in range(1, 101)]
        with self.pty.editor("aether-kitty", self.pty.file_setup, lines=lines):
            self.open_history()
            self.pty.resize(116)
            ready = self.pty.wait(lambda s: "* 取词" in s.get("peek_title", ""))
            self.title_click(ready, "* 取词", 3)
            following = self.pty.wait(lambda s: s.get("marked") == "中文" and "81/100" in s["peek_title"])
            self.assertIn("选中 81:8", following["peek_title"])
            self.pty.send("#")
            self.pty.wait(lambda s: "选中 80:8" in s.get("peek_title", "") and s.get("marked") == "中文")
            self.pty.send("./\x12")
            self.pty.wait(lambda s: "/中文▏" in s.get("peek_title", ""))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s.get("peek_title") == ready["peek_title"])

    def double_click_title(self, before, label, after, prefix="peek_"):
        def cell(state, field, key):
            title = state[field + "title"]
            self.assertIn(key, title)
            return state[field + "panel"]["col"] + 1 + sum(
                2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in title.split(key)[0])

        start = cell(before, prefix, label)
        opened = cell(after, "peek_", "Enter 打开")
        x = max(start, opened)
        self.assertLess(x, start + sum(2 if ord(c) > 127 else 1 for c in label))
        self.assertLess(x, opened + 10)
        y = before[prefix + "panel"]["line"]
        self.assertEqual(y, after["peek_panel"]["line"])
        for _ in range(2):
            self.pty.mouse("down", y, x)
            self.pty.mouse("up", y, x)
        self.pty.pump(.15)
        back = self.pty.wait(lambda s: s.get("peek_title") == after["peek_title"])
        self.assertEqual((back["name"], back["history"]), ("other", 1))

    def test_click_exact_byte_scroll_and_open_in_split(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, self.pty.file_setup):
                original = self.open_history(edit=True)
                # Gutter "  081 │ " plus "081 aaa中" and the right half of 文.
                self.click(original, 81, 8 + 7 + 2 + 1)
                picked = self.pty.wait(lambda s: "选中 81:11" in s.get("peek_title", ""))
                self.assertEqual(picked["marked"], "文")
                self.pty.send("j")
                lower = self.pty.wait(lambda s: s.get("peek_top") == original["peek_top"] + 1)
                self.assertIn("81:11", lower["peek_title"])
                for key in ("origin", "windows", "top", "line", "col", "name", "history", "text", "modified"):
                    self.assertEqual(lower[key], original[key], key)
                self.pty.send("\x16")
                opened = self.pty.wait(lambda s: s["windows"] == 2 and not s["popups"])
                self.assertEqual((opened["name"], opened["line"], opened["col"], opened["history"]),
                                 ("text", 81, 11, 0))
                self.pty.send("\x17w")
                old = self.pty.wait(lambda s: s["origin"] == original["origin"])
                self.assertEqual((old["text"], old["modified"]), ("peer draft", 1))

    def test_double_click_opens_with_tab_and_combining_marks(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[80] = "\t中e\u0301文"
        with self.pty.editor("forge", self.pty.file_setup, lines=lines):
            original = self.open_history()
            self.click(original, 81, 8 + 2 + 2, count=2)
            opened = self.pty.wait(lambda s: s["name"] == "text" and not s["popups"])
            self.assertEqual((opened["line"], opened["col"], opened["history"]), (81, 5, 0))

    def test_gutter_steps_reset_and_cancel_keep_history(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[81] = "  中e\u0301文"
        with self.pty.editor("ember", self.pty.file_setup, lines=lines):
            original = self.open_history()
            self.click(original, 82, 3)
            self.pty.wait(lambda s: "82:3" in s.get("peek_title", "") and s.get("marked") == "中")
            self.pty.send("\t")
            self.pty.wait(lambda s: s.get("marked") == "e\u0301")
            self.pty.send("\t")
            self.pty.wait(lambda s: "82:9" in s.get("peek_title", "") and s.get("marked") == "文")
            self.pty.send("J")
            self.pty.wait(lambda s: "83:1" in s.get("peek_title", ""))
            self.pty.send(".")
            restored = self.pty.wait(lambda s: s.get("peek_title") == original["peek_title"])
            self.assertEqual(restored["marked"], "中")
            self.pty.send("K\x1b")
            listing = self.pty.wait(lambda s: not s["preview"] and s["closed"])
            self.assertIn("tex", listing["title"])
            self.assertEqual(listing["history"], 1)
            self.pty.send("\r")
            self.pty.wait(lambda s: s["name"] == "text" and s["line"] == 80 and s["col"] == 8)

    def test_double_click_cannot_activate_open_after_title_reflow(self):
        for key, marker, label in (("J", "选中 81:1", ". 原位"), ("\x07", "按键", "Esc 返回")):
            with self.subTest(button=label), self.pty.editor("anvil", self.pty.file_setup):
                original = self.open_history()
                self.pty.send(key)
                picked = self.pty.wait(lambda s: marker in s.get("peek_title", ""))
                # At 80 columns part of each label becomes an open button.
                self.double_click_title(picked, label, original)

    def test_double_click_on_history_preview_cannot_open_the_file(self):
        with self.pty.editor("forge", self.pty.file_setup, lines=["one line"]) as editor:
            self.pty.send(":badd other\r bd")
            self.pty.wait(lambda s: s["name"] == "other" and s["history"] == 1)
            self.pty.send(" bh")
            self.pty.wait(lambda s: s["closed"])
            self.pty.resize(54 if editor["key_input"] else 50)
            menu = self.pty.wait(lambda s: s.get("panel", {}).get("core_width") == (49 if editor["key_input"] else 45))
            self.pty.send("\x0c")
            peek = self.pty.wait(lambda s: s["preview"])
            self.pty.send("\x0c")
            self.pty.wait(lambda s: s["closed"] and not s["preview"])
            self.double_click_title(menu, "[预览]" if editor["key_input"] else "Ctrl-L 预览", peek, prefix="")

    def test_stale_destination_preserves_source_and_history(self):
        with self.pty.editor("frost", self.pty.file_setup):
            original = self.open_history()
            self.pty.send("J")
            self.pty.wait(lambda s: "81:1" in s.get("peek_title", ""))
            (self.pty.state.parent / "text").write_text("changed on disk\n")
            self.pty.send("\r")
            back = self.pty.wait(lambda s: not s["preview"] and s["closed"])
            for key in ("history", "origin", "name", "line", "col", "text", "windows"):
                self.assertEqual(back[key], original[key], key)
            self.pty.send("\x0c")
            self.pty.wait(lambda s: any("changed on disk" in row for row in s["preview"]))

    def test_open_hook_changing_other_lines_invalidates_search_destination(self):
        setup = self.pty.file_setup + """
autocmd BufEnter text if filereadable('armed') | call setline(1, 'new header') | endif
"""
        with self.pty.editor("anvil", setup):
            self.open_history()
            self.pty.send("/081\r")
            self.pty.wait(lambda s: "选中 81:1" in s.get("peek_title", ""))
            (self.pty.state.parent / "armed").touch()
            self.pty.send("\r")
            changed = self.pty.wait(lambda s: s["name"] == "text" and s["modified"] and not s["popups"])
            self.assertEqual((changed["line"], changed["col"]), (80, 8))

    def test_padding_and_clipped_cells_cannot_confirm_a_selection(self):
        lines = [f"{i:03d} aaa中文" for i in range(1, 201)]
        lines[80] = "界" * 96
        with self.pty.editor("anvil", self.pty.file_setup, lines=lines):
            original = self.open_history()
            self.click(original, 80, 50, count=2)
            self.pty.pump(.15)
            self.pty.wait(lambda s: s.get("peek_title") == original["peek_title"])
            self.click(original, 81, 8 + 9)
            picked = self.pty.wait(lambda s: "选中 81:13" in s.get("peek_title", ""))
            for width in (40, 26):
                self.pty.resize(width)
                picked = self.pty.wait(lambda s: s.get("peek_panel", {}).get("core_width") == width - 8)
                self.assertIn("81:13", picked["peek_title"])
                self.assertEqual(picked["marked"], "界")
            self.assertIn("…", picked["preview"][81 - picked["peek_top"]])
            # At 26 columns the focused row begins with a clipped prefix.
            self.click(picked, 81, 8, count=2)
            self.pty.pump(.15)
            self.pty.wait(lambda s: s.get("peek_title") == picked["peek_title"])
            self.pty.send("\x18")
            self.pty.wait(lambda s: s["windows"] == 2 and s["line"] == 81 and s["col"] == 13)


if __name__ == "__main__":
    unittest.main()
