#!/usr/bin/env python3
"""Exercise the argument list and preview handoff in an interactive Vim."""

import os
import shutil
import subprocess
import unicodedata
import unittest

import terminal_drag


class Arguments(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()
        self.setup = self.pty.file_setup + """
let g:watch_arguments = 1
set t_u7= t_RV= t_RF= t_RB=
"""

    @staticmethod
    def launch(home):
        name = "中文 file[3].txt"
        (home / name).write_text("".join(f"中文 line {n}\n" for n in range(1, 31)))
        (home / "list").write_text(f"text:17:2\n{name}:2:4\nother\n{name}:22:4\n")
        return [terminal_drag.ROOT / "utils/jvide", "--files-from", "list"]

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_exported_locations_reopen_repeated_byte_columns_despite_literal_collision(self):
        name = "审阅 file:7"

        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / name).write_text("hit\n中 hit hit\nend hit\n")
            (home / (name + ":2:5")).write_text("other\n")
            points = subprocess.check_output([cli, "--grep", "hit", "--path", name, "--lines", "2:", "-0",
                                              "--print-locations"], cwd=home)
            (home / "review").write_bytes(points)
            return [cli, "-0", "--locations-from", "review"]

        with self.pty.editor("forge", self.setup, launch=launch) as start:
            self.assertEqual((start["argc"], start["name"], start["line"], start["col"]), (3, name, 2, 5))
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertEqual([row.split()[-1] for row in menu["args"]], ["2:5", "2:9", "3:5"])
            self.pty.send("\x1b]a")
            self.pty.wait(lambda s: s["index"] == 1 and s["line"] == 2 and s["col"] == 9)
            self.pty.send("]a")
            self.pty.wait(lambda s: s["index"] == 2 and s["line"] == 3 and s["col"] == 5)
            self.pty.send(" ba\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual([point[1:] for point in result["exported"]], [[2, 5], [2, 9], [3, 5]])

    def test_duplicate_locations_filter_preview_and_visit(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.assertEqual((start["argc"], start["line"]), (4, 17))
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 4)
            self.assertIn(">1 text", menu["args"][0])
            self.pty.send("file 中\x0c")
            first = self.pty.wait(lambda s: "预览 1/2" in s.get("peek_title", ""))
            self.assertIn("2:4", first["peek_title"])
            self.assertEqual(first["marked"], "文")
            self.pty.send("J]")
            second = self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.assertIn("22:4", second["peek_title"])
            self.assertEqual(second["pending"], start["pending"])
            self.pty.send("[")
            self.pty.wait(lambda s: "选中 3:1" in s.get("peek_title", ""))
            self.pty.send("]\x1b")
            self.pty.wait(lambda s: s.get("selected") == 2 and not s["preview"])
            self.pty.send("\x15")
            self.pty.wait(lambda s: s.get("selected") == 4)
            self.pty.send("\r")
            result = self.pty.wait(lambda s: not s["popups"] and s["index"] == 3)
            self.assertEqual((result["line"], result["col"]), (22, 4))
            self.assertEqual(result["pending"], {"1": [2, 4]})
            self.pty.send(":previous\r")
            self.pty.wait(lambda s: s["name"] == "other" and s["index"] == 2)

    def test_existing_views_use_their_own_argument_position(self):
        def layout(home):
            command = self.launch(home)
            return command + ["--tabs"]

        with self.pty.editor("ember", self.setup, launch=layout):
            self.pty.send(":VimrcAction simple_arguments\rfile")
            menu = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertTrue(menu["args"][0].endswith("2:4"))
            self.assertTrue(menu["args"][1].endswith("22:4"))
            self.pty.send("\t\x0c\r")
            result = self.pty.wait(lambda s: s["index"] == 3 and not s["popups"])
            self.assertEqual((result["line"], result["col"], result["tabs"]), (22, 4, 4))

    def test_export_retains_filtered_order_and_pending_locations(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch) as start:
            self.pty.send(" baFILE\t\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([item[1:] for item in result["exported"]], [[2, 4], [22, 4]])
            self.assertEqual((result["qfidx"], result["pending"]), (2, start["pending"]))
            self.assertEqual(result["exported"][0][0], result["exported"][1][0])

    def test_bulk_export_keeps_unloaded_files_aliases_and_missing_buffers(self):
        names = [f"文件 {i:03d}/同名[1].txt" for i in range(300)]

        def launch(home):
            for name in names:
                path = home / name
                path.parent.mkdir()
                path.write_text("甲乙丙\n" * 3)
            (home / "alias").symlink_to(names[3])
            entries = [f"{name}:2:4" for name in names] + ["alias:3:7", f"{names[0]}:1:4"]
            (home / "list").write_text("\n".join(entries))
            return [terminal_drag.ROOT / "utils/jvide", "--files-from", "list"]

        with self.pty.editor("anvil", self.setup, launch=launch) as start:
            # Wipe one buffer while keeping the argument. It must still
            # export by filename alongside entries using existing buffers.
            self.pty.send(":bwipeout 3\r ba\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == len(names) + 2)
            expected = [[name, 2, 4] for name in names] + [[names[3], 3, 7], [names[0], 1, 4]]
            self.assertEqual(result["exported"], expected)
            self.assertEqual(result["pending"], start["pending"])

    def test_marks_survive_filter_changes_and_export_in_argument_order(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch) as start:
            # Mark the two occurrences of the same file, drop one and add
            # a file under another filter, then export only marked entries.
            self.pty.send(" bafile\x02")
            both = self.pty.wait(lambda s: "已选 2" in s.get("title", ""))
            self.assertTrue(all(row.startswith("*") for row in both["args"]))
            self.pty.send("\x04\x15text\x04")
            self.pty.wait(lambda s: len(s["args"]) == 1 and "已选 2" in s["title"])
            self.pty.send("\x15file\t\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2 and not s["popups"])
            self.assertEqual([item[1:] for item in result["local"]], [[17, 2], [22, 4]])
            self.assertEqual((result["localidx"], result["exported"]), (2, []))
            for key in ("pending", "origin", "line", "col", "index", "argc"):
                self.assertEqual(result[key], start[key], key)

    def click_title(self, menu, label):
        prefix = menu["title"].split(label)[0]
        x = menu["panel"]["col"] + 1 + sum(
            2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in prefix)
        for event in ("down", "up"):
            self.pty.mouse(event, menu["panel"]["line"], x)
        return x

    def test_marked_title_exports_to_source_window_by_click(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.resize(112)
            self.pty.send(" ba\x04")
            menu = self.pty.wait(lambda s: "已选 1" in s.get("title", ""))
            self.assertIn("Ctrl-K 位置列表", menu["title"])
            self.click_title(menu, "位置列表")
            result = self.pty.wait(lambda s: s["local"] and not s["popups"])
            self.assertEqual([entry[1:] for entry in result["local"]], [[17, 2]])
            self.assertEqual((result["exported"], result["origin"]), ([], start["origin"]))

    def test_pick_positions_per_occurrence_then_export_or_discard(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.send(" bafile\x0c:5:4\r\x0c")
            first = self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            self.assertTrue(first["args"][0].endswith("5:4"))
            self.pty.send("\x0c]")
            self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.pty.send(":18:4\r\x0c")
            second = self.pty.wait(lambda s: "已选 2" in s.get("title", "") and not s["preview"])
            self.assertEqual(second["selected"], 2)
            self.assertTrue(second["args"][1].endswith("18:4"))
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2 and not s["popups"])
            self.assertEqual([item[1:] for item in result["exported"]], [[5, 4], [18, 4]])
            self.assertEqual((result["qfidx"], result["pending"]), (2, start["pending"]))
            self.pty.send(":cclose\r bafile")
            fresh = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertTrue(fresh["args"][0].endswith("2:4"))
            self.assertTrue(fresh["args"][1].endswith("22:4"))
            self.assertNotIn("已选", fresh["title"])

    def test_export_summary_title_button_does_not_publish_results(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.resize(112)
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 4)
            self.assertIn("F8 概览", menu["title"])
            self.click_title(menu, "概览")
            view = self.pty.wait(lambda s: "导出概览" in s.get("title", ""))
            self.assertEqual(view["args"][:2], ["筛选结果  4 项", "文件      3 个"])
            self.pty.send("\r")
            back = self.pty.wait(lambda s: s["args"] == menu["args"])
            self.assertEqual((back["pending"], back["local"], back["exported"]), (start["pending"], [], []))

    def test_export_summary_long_paths_keep_counts_and_filenames_on_resize(self):
        def launch(home):
            base = "shared folder/" * 6
            (home / base).mkdir(parents=True)
            for name in ("项目A.py", "项目B.py"):
                (home / base / name).write_text("one\ntwo\n")
            (home / "list").write_text(f"{base}项目A.py:1\n{base}项目B.py:1\n{base}项目A.py:2\n")
            return [terminal_drag.ROOT / "utils/jvide", "--files-from", "list"]

        with self.pty.editor("forge", self.setup, launch=launch):
            self.pty.send(" ba\t")
            menu = self.pty.wait(lambda s: s.get("selected") == 2 and len(s["args"]) == 3)
            self.pty.send("\x1b[19~")
            wide = self.pty.wait(lambda s: "导出概览" in s.get("title", ""))
            self.pty.resize(36)
            narrow = self.pty.wait(lambda s: s["panel"].get("core_width") == 31)
            for view in (wide, narrow):
                self.assertRegex(view["args"][-2], r"^2 项 .*项目A\.py$")
                self.assertRegex(view["args"][-1], r"^1 项 .*项目B\.py$")
            self.pty.resize(*menu["size"])
            self.pty.wait(lambda s: s["args"] == wide["args"])
            self.pty.send("\x1b[19~")
            self.pty.wait(lambda s: s["args"] == menu["args"] and s.get("selected") == 2)

    def test_export_summary_counts_hidden_marks_and_restores_query_and_focus(self):
        summary = "\x1b[19~"
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch) as start:
            self.pty.send(" bafile\t")
            menu = self.pty.wait(lambda s: s.get("selected") == 2 and len(s["args"]) == 2)
            self.pty.send(summary)
            view = self.pty.wait(lambda s: "导出概览" in s.get("title", ""))
            self.assertEqual(view["args"][0], "筛选结果  2 项")
            self.assertIn("中文 file[3].txt", view["args"][-1])
            self.pty.send("\x1b[F")
            self.pty.wait(lambda s: s.get("selected") == len(view["args"]))
            self.pty.resize(31)
            narrow = self.pty.wait(lambda s: s["panel"].get("core_width") == 26)
            self.assertLessEqual(narrow["panel"]["width"], 31)
            self.assertEqual(narrow["args"][:7], view["args"][:7])
            self.pty.resize(*menu["size"])
            self.pty.wait(lambda s: s["args"] == view["args"] and "导出概览" in s["title"])
            self.pty.send(summary)
            self.pty.wait(lambda s: s["args"] == menu["args"] and s.get("selected") == 2)
            self.pty.send("\x02\x0cVkk\x0c")
            picked = self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][1].endswith("20–22"))
            self.pty.send("none" + summary)
            hidden = self.pty.wait(lambda s: "导出概览" in s.get("title", ""))
            self.assertEqual(hidden["args"][:2], ["已标记    2 项", "其中隐藏  2 项"])
            self.assertIn("整行选段  1 项", hidden["args"])
            self.assertEqual((hidden["pending"], hidden["exported"], hidden["local"], hidden["copied"]),
                             (start["pending"], [], [], "original"))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "无匹配" in s["args"][0])
            self.pty.send("\x15file")
            self.pty.wait(lambda s: s["args"] == picked["args"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([row[1:] for row in result["exported"]], [[2, 4], [20, 1]])
            self.assertEqual(result["ends"], [0, 22])

    def test_argument_mark_history_keeps_hidden_occurrences_and_manual_ranges(self):
        undo, redo = "\x1b[20;2~", "\x1b[21;2~"
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.launch) as start:
            self.pty.send(" bafile\x02\t\x0cVkk\x0c")
            picked = self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][1].endswith("20–22"))
            self.pty.send("\x02")
            self.pty.wait(lambda s: len(s["args"]) == 2 and not any(r.startswith("*") for r in s["args"]))
            self.pty.send("none" + undo)
            self.pty.wait(lambda s: "已选 2" in s.get("title", "") and "无匹配" in s["args"][0])
            self.pty.send("\x15file" + undo)
            self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][1].endswith("22:4"))
            self.pty.send(undo)
            self.pty.wait(lambda s: len(s["args"]) == 2 and "已选" not in s["title"])
            self.pty.send(redo + redo)
            restored = self.pty.wait(lambda s: s["args"] == picked["args"])
            self.assertEqual((restored["pending"], restored["copied"]), (start["pending"], start["copied"]))
            self.pty.send("\x04" + redo)
            self.pty.wait(lambda s: "没有可重做" in s.get("title", ""))
            self.pty.send("\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 1)
            self.assertEqual((result["local"][0][1:], result["localends"]), ([20, 1], [22]))
            self.pty.send(":lclose\r ba" + undo)
            self.pty.wait(lambda s: "没有可撤销" in s.get("title", ""))

    def test_stale_pick_leaves_lists_intact_until_unmarked(self):
        with self.pty.editor("frost", self.setup, launch=self.launch):
            self.pty.send(" bafile\x0c:14:4\r\x0c")
            self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            (self.pty.state.parent / "中文 file[3].txt").write_text("other\ncontent\n")
            self.pty.send("\x11\x0b\r\t")
            blocked = self.pty.wait(lambda s: s.get("selected") == 2)
            self.assertEqual((blocked["index"], blocked["exported"], blocked["local"]), (0, [], []))
            self.pty.send("\x10\x04")
            reset = self.pty.wait(lambda s: s["args"] and "已选" not in s["title"])
            self.assertTrue(reset["args"][0].endswith("2:4"))
            self.pty.send("\x0c:2:3\r\x0c\x16")
            split = self.pty.wait(lambda s: s["windows"] == 2 and not s["popups"])
            self.assertEqual((split["index"], split["line"], split["col"]), (1, 2, 3))

    excerpts = r"""
let g:watch_excerpts = 1
call setreg('"', 'original')
"""

    def test_line_ranges_round_trip_then_copy_marked_excerpts_in_argument_order(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch) as start:
            # Start with the last occurrence. Select towards the start of
            # the file, then reopen that selection to extend it by a row.
            self.pty.send(" bafile\t\x0cVkk\x0c")
            first = self.pty.wait(lambda s: s["args"] and s["args"][-1].endswith("20–22"))
            self.assertEqual((first["selected"], first["copied"]), (2, "original"))
            self.pty.send("\x0c")
            self.pty.wait(lambda s: "选行 20–22" in s.get("peek_title", ""))
            self.pty.send("k\x0c\x10\x0cVj\x0c")
            both = self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][0].endswith("2–3"))
            self.assertTrue(both["args"][1].endswith("19–22"))
            self.pty.send("\x15other\x04-none\x19")
            result = self.pty.wait(lambda s: "已复制 3 段" in s.get("title", ""))
            self.assertIn("无匹配", result["args"][0])
            name = "中文 file[3].txt"
            self.assertEqual(result["copied"], (
                f"`{name}:2-3`\n\n```\n中文 line 2\n中文 line 3\n```\n\n"
                "`other:1`\n\n```\npeer\n```\n\n"
                f"`{name}:19-22`\n\n```\n中文 line 19\n中文 line 20\n中文 line 21\n中文 line 22\n```\n"))
            self.assertEqual(result["regtype"], "V")
            for key in ("pending", "line", "col", "index", "exported", "local", "origin", "modified"):
                self.assertEqual(result[key], start[key], key)
            self.pty.send("\x15")
            self.pty.wait(lambda s: len(s["args"]) == 4 and s["selected"] == 3)
            self.pty.send("\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 3 and not s["popups"])
            self.assertEqual(exported["exported"], [[name, 2, 1], ["other", 1, 1], [name, 19, 1]])
            self.assertEqual(exported["ends"], [3, 0, 22])
            self.assertEqual((exported["qfidx"], exported["copied"]), (2, result["copied"]))

    def test_range_unmark_restores_position_and_location_export_includes_unsaved_lines(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.launch):
            self.pty.send("A draft\x1b")
            start = self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\t\x0cVjj\x0c")
            self.pty.wait(lambda s: s["args"] and s["args"][1].endswith("2–4"))
            self.pty.send("\x04\x04\x10\x0cVk\x0c\x19")
            copied = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertTrue(copied["args"][1].endswith("2:4"))
            self.assertIn(f"{self.pty.source[15]}\n{start['text']}\n", copied["copied"])
            self.assertIn("`中文 file[3].txt:2`", copied["copied"])
            self.pty.send("\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual([item[1:] for item in result["local"]], [[16, 1], [2, 4]])
            self.assertEqual((result["localends"], result["exported"]), ([17, 0], []))
            self.assertEqual((result["line"], result["modified"]), (17, 1))

    def test_changed_range_aborts_entire_copy_and_reopens_without_stale_anchor(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.launch):
            self.pty.send(" ba\x04\t\x0cVjj\x0c")
            self.pty.wait(lambda s: len(s["args"]) == 4 and s["args"][1].endswith("2–4"))
            (self.pty.state.parent / "中文 file[3].txt").write_text("changed\n" * 10)
            self.pty.send("\x19")
            failed = self.pty.wait(lambda s: "参数 2 已变化" in s.get("title", ""))
            self.assertEqual(failed["copied"], "original")
            self.pty.send("\x0c")
            fresh = self.pty.wait(lambda s: s["preview"])
            self.assertNotIn("选行 2–4", fresh["peek_title"])
            self.pty.send("Vj\x0c\x19")
            copied = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertIn("changed\nchanged\n", copied["copied"])

    def test_markdown_copy_requires_marks_and_rejects_protected_or_invalid_positions(self):
        def launch(home):
            (home / ".hidden").write_text("private\n")
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text", ".hidden", "text:500:1"]

        with self.pty.editor("frost", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x19")
            unmarked = self.pty.wait(lambda s: "请先按 Ctrl-D" in s.get("title", ""))
            self.assertEqual(unmarked["copied"], "original")
            self.pty.send("\x04\t\x04text\x19")
            blocked = self.pty.wait(lambda s: "参数 2 不可复制" in s.get("title", ""))
            self.assertEqual(blocked["copied"], "original")
            self.pty.send("\x15\t\x04\t\x04\x19")
            invalid = self.pty.wait(lambda s: "参数 3 已变化" in s.get("title", ""))
            self.assertEqual(invalid["copied"], "original")

    def test_markdown_copy_disambiguates_same_names_without_directory_disclosure(self):
        def launch(home):
            for folder in ("internal", "confidential"):
                (home / folder).mkdir()
                (home / folder / "lib.rs").write_text("first\nsecond\n")
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "internal/lib.rs:1",
                    "confidential/lib.rs:1", "internal/lib.rs:2", "text:2"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x02confidential\x19")
            result = self.pty.wait(lambda s: "已复制 4 段" in s.get("title", ""))
            headings = [line for line in result["copied"].splitlines() if line.endswith("`") and ":" in line]
            self.assertEqual(headings, ["文件 1 · `lib.rs:1`", "文件 2 · `lib.rs:1`",
                                        "文件 1 · `lib.rs:2`", "`text:2`"])
            self.assertNotIn("internal", result["copied"])
            self.assertNotIn("confidential", result["copied"])

    def test_markdown_copy_is_bounded_and_local_only(self):
        def launch(home):
            return [terminal_drag.ROOT / "utils/jvide", "--tui", *(["text"] * 33)]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x02\x19")
            blocked = self.pty.wait(lambda s: "最多复制 32 段" in s.get("title", ""))
            self.assertEqual(blocked["copied"], "original")
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch, SSH_TTY="/dev/pts/4"):
            self.pty.send(" ba\x04\x19\t")
            remote = self.pty.wait(lambda s: s.get("selected") == 2)
            self.assertEqual(remote["copied"], "original")

    def test_markdown_limit_counts_all_excerpts_of_the_same_file(self):
        def launch(home):
            (home / "sample").write_text(("文" * 3000 + "\n") * 65)
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text", "sample", "sample"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.pty.send(" basample\x0cV:65\r\x0c\t\x0cV:65\r\x0c\x19")
            refused = self.pty.wait(lambda s: "超过 1 MiB" in s.get("title", ""))
            self.assertEqual([row.split()[-1] for row in refused["args"]], ["1–65", "1–65"])
            for key in ("copied", "regtype", "index", "line", "modified", "pending"):
                self.assertEqual(refused[key], start[key], key)

    def test_marked_copy_by_click_and_narrow_notice_keep_the_filter_editable(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.launch):
            self.pty.send(" ba\x04")
            menu = self.pty.wait(lambda s: "Ctrl-Y 复制" in s.get("title", ""))
            self.click_title(menu, "复制")
            one = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertIn(self.pty.source[16], one["copied"])
            self.pty.resize(24)
            self.pty.wait(lambda s: s["panel"]["width"] <= 24)
            self.pty.send("fle\x19")
            narrow = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertEqual(narrow["copied"], one["copied"])
            self.pty.send("\x01\x1b[Ci")
            edited = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertTrue(edited["args"][0].endswith("2:4"))

    def test_pick_in_current_argument_uses_unsaved_buffer(self):
        with self.pty.editor("ember", self.setup, launch=self.launch):
            self.pty.send("A draft\x1b")
            self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\x0c/draft\r\x0c")
            pick = self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            self.pty.send("\r")
            result = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((result["line"], result["col"]), (17, len(pick["text"].encode()) - 4))
            self.assertTrue(result["modified"])

    def test_preview_overrides_pending_first_line_on_repeated_argument(self):
        def launch(home):
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text:37:2", "text:1:1"]

        with self.pty.editor("forge", self.setup, launch=launch):
            # Select a different column on the previous cursor line. Vim
            # can restore this line itself before the next SafeState.
            self.pty.send(" ba\t\x0c:37:4\r\r")
            result = self.pty.wait(lambda s: s["index"] == 1 and not s["popups"])
            ready = self.pty.wait(lambda s: s["seq"] > result["seq"])
            self.assertEqual((ready["line"], ready["col"], ready["pending"]), (37, 4, {}))

    def test_cancel_save_keeps_original_view(self):
        def launch(home):
            return [terminal_drag.ROOT / "utils/jvide", "--tui", "text:37:2", "text:111:3"]

        with self.pty.editor("anvil", self.setup, launch=launch):
            self.pty.send(":set confirm\rA draft\x1b")
            before = self.pty.wait(lambda s: s["modified"] and s["mode"] == "n")
            self.pty.send(" ba\t\x0c:145:4\r")
            self.pty.wait(lambda s: "选中 145:4" in s.get("peek_title", ""))
            self.pty.send("\rc")
            result = self.pty.wait(lambda s: not s["preview"] and s["args"])
            for key in ("line", "col", "index", "pending", "text", "modified"):
                self.assertEqual(result[key], before[key], key)

    def test_changed_argument_list_blocks_accept(self):
        setup = self.setup + r"""
function! Change(timer) abort
  if filereadable('change')
    call delete('change')
    2argdelete
  endif
endfunction
autocmd VimEnter * call timer_start(25, function('Change'), {'repeat':-1})
"""
        with self.pty.editor("forge", setup, launch=self.launch):
            self.pty.send(" bafile\x0c")
            self.pty.wait(lambda s: s["preview"])
            (self.pty.state.parent / "change").touch()
            self.pty.wait(lambda s: s["argc"] == 3)
            self.pty.send("\r")
            blocked = self.pty.wait(lambda s: not s["preview"])
            self.assertEqual((blocked["name"], blocked["index"], blocked["line"]), ("text", 0, 17))
            self.assertTrue(blocked["args"])

    def test_browse_skips_unavailable_paths_without_losing_selection(self):
        with self.pty.editor("frost", self.setup):
            self.pty.send(":arglocal text missing other\\ file other\r ba\x0c")
            self.pty.wait(lambda s: "预览 1/4" in s.get("peek_title", ""))
            self.pty.send("]")
            peer = self.pty.wait(lambda s: "预览 4/4" in s.get("peek_title", ""))
            self.assertEqual((peer["selected"], peer["index"], peer["name"]), (4, 0, "text"))
            self.pty.send("[")
            self.pty.wait(lambda s: "预览 1/4" in s.get("peek_title", ""))
            self.assertFalse((self.pty.state.parent / "missing").exists())

    def test_hidden_marks_export_even_when_there_are_no_visible_rows(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch):
            self.pty.send(" bafile\x02-none")
            self.pty.wait(lambda s: "已选 2" in s.get("title", "") and "无匹配" in s["args"][0])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2 and not s["popups"])
            self.assertEqual([item[1:] for item in result["exported"]], [[2, 4], [22, 4]])

    def test_focus_file_and_review_marks_keep_the_selected_occurrence(self):
        with self.pty.editor("forge", self.setup, launch=self.launch) as start:
            self.pty.send(" ba\x04\t\x06")
            focused = self.pty.wait(lambda s: len(s["args"]) == 2 and "本文件" in s["title"])
            self.assertEqual([r.split()[-1] for r in focused["args"]], ["2:4", "22:4"])
            self.pty.send("\t\x04\x12")
            marked = self.pty.wait(lambda s: len(s["args"]) == 1 and "仅标记" in s["title"])
            self.assertTrue(marked["args"][0].endswith("22:4"))
            self.pty.send("\x06")
            both = self.pty.wait(lambda s: len(s["args"]) == 2 and s["selected"] == 2)
            self.assertTrue(all(row.startswith("*") for row in both["args"]))
            self.pty.send("\x04")
            one = self.pty.wait(lambda s: len(s["args"]) == 1 and "仅标记 1" in s["title"])
            self.assertIn("text", one["args"][0])
            self.pty.send("\x04")
            reset = self.pty.wait(lambda s: len(s["args"]) == 4 and "参数列表" in s["title"])
            self.assertEqual((reset["selected"], reset["pending"]), (1, start["pending"]))
            self.assertFalse(any(row.startswith("*") for row in reset["args"]))

    def test_clear_combined_filters_and_restore_position_after_preview(self):
        with self.pty.editor("anvil", self.setup, launch=self.launch):
            self.pty.send(" ba\t\x06\x02\x12file\x0c]")
            self.pty.wait(lambda s: "预览 2/2" in s.get("peek_title", ""))
            self.pty.send(":13:4\r\x0c\x15")
            full = self.pty.wait(lambda s: len(s["args"]) == 4 and not s["preview"])
            self.assertEqual(full["selected"], 4)
            self.assertIn("已选 2", full["title"])
            self.pty.send("\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual([item[1:] for item in result["local"]], [[2, 4], [13, 4]])
            self.assertEqual(result["localidx"], 2)

    def test_clear_scopes_with_empty_query_or_no_visible_marks(self):
        with self.pty.editor("frost", self.setup, launch=self.launch):
            self.pty.send(" ba\x04\t\x06\t\x12")
            empty = self.pty.wait(lambda s: s["args"] and "无匹配" in s["args"][0])
            self.assertIn("仅标记 1", empty["title"])
            self.pty.send("\x12")
            restored = self.pty.wait(lambda s: len(s["args"]) == 2 and s["selected"] == 2)
            self.assertTrue(restored["args"][1].endswith("22:4"))
            self.pty.send("\x12\x15")
            reset = self.pty.wait(lambda s: len(s["args"]) == 4)
            self.assertTrue(reset["args"][0].startswith("*"))
            self.assertEqual(reset["selected"], 4)
            self.assertIn("已选 1", reset["title"])

    def test_argument_shortcuts_respect_personal_mappings_and_local_lists(self):
        def launch(home):
            (home / ".vimrc.before").write_text("nnoremap ]a 23G\nnnoremap [AX 31G\n")
            return self.launch(home)

        with self.pty.editor("forge", self.setup, launch=launch):
            self.pty.send("]a")
            self.pty.wait(lambda s: s["line"] == 23 and s["index"] == 0)
            self.pty.send("[AX")
            self.pty.wait(lambda s: s["line"] == 31 and s["index"] == 0)
            self.pty.send(":arglocal text other text\r:JVideArgNext\r")
            other = self.pty.wait(lambda s: s["name"] == "other" and s["index"] == 1)
            self.pty.send("]A")
            last = self.pty.wait(lambda s: s["name"] == "text" and s["index"] == 2)
            self.assertGreater(last["listid"], 0)
            self.assertEqual((last["listid"], last["pending"]), (other["listid"], other["pending"]))

    @staticmethod
    def git(home, *args):
        # Keep the fixture independent of inherited worktree and index paths.
        env = {"HOME": str(home), "PATH": os.environ["PATH"], "GIT_CONFIG_NOSYSTEM": "1"}
        subprocess.run(["git", *args], env=env, check=True, cwd=home, capture_output=True, timeout=10)

    @classmethod
    def changes(cls, home):
        cls.git(home, "init", "-q")
        for name in ("a.txt", "b file.txt", "c.txt"):
            (home / name).write_text("1\n2\n3\n4\n5\n")
        cls.git(home, "add", "--", "a.txt", "b file.txt", "c.txt")
        cls.git(home, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
                "commit", "--no-gpg-sign", "-qm", "base")
        (home / "a.txt").write_text("1\n二\n3\n4\n五\n")
        (home / "b file.txt").write_text("one\n2\n3\nfour\n5\n")
        (home / "c.txt").write_text("1\n2\nthree\n4\n5\n")
        return [terminal_drag.ROOT / "utils/jvide", "--git-changes"]

    @classmethod
    def hunks(cls, home):
        command = cls.changes(home)
        (home / "a.txt").write_text("1\n  二字\n\n末行\n3\n4\n五\n")
        (home / "b file.txt").write_text("1\n3\n4\n5\n")
        return command + ["--path", "b file.txt", "--path", "a.txt"]

    def test_saved_git_review_preserves_hunks_and_deletions_without_repository(self):
        def launch(home):
            command = self.hunks(home)
            data = subprocess.check_output([*command, "--print-review"], cwd=home, timeout=10)
            (home / "review.json").write_bytes(data)
            (home / ".git").rename(home / "offline")
            return [command[0], "--review-from", "review.json"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual(start["argc"], 3)
            self.pty.send(" ba\x13")
            selected = self.pty.wait(lambda s: "跳过 1" in s.get("title", ""))
            self.assertEqual([row.split()[-1] for row in selected["args"]], ["2–4", "7–7", "1:1"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([point[1] for point in result["exported"]], [2, 7])
            self.assertEqual(result["ends"], [4, 7])

    def test_git_batch_selects_whole_hunks_skips_deletions_and_preserves_manual_ranges(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.hunks) as start:
            self.pty.send(" ba\x02")
            menu = self.pty.wait(lambda s: "已选 3" in s.get("title", ""))
            self.assertIn("Ctrl-S 选块", menu["title"])
            self.click_title(menu, "选块")
            selected = self.pty.wait(lambda s: "跳过 1" in s.get("title", ""))
            self.assertEqual([r.split()[-1] for r in selected["args"]], ["2–4", "7–7", "1:1"])
            self.assertFalse(selected["args"][2].startswith("*"))
            self.assertEqual(selected["copied"], "original")
            self.pty.send("\x0c")
            first = self.pty.wait(lambda s: "选行 2–4" in s.get("peek_title", ""))
            self.assertIn("2:3", first["peek_title"])
            self.pty.send("+\x0c\x13\x19")
            result = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertIn("1–5", result["args"][0])
            self.assertIn("1\n  二字\n\n末行\n3\n", result["copied"])
            self.assertNotIn("b file", result["copied"])
            self.pty.send("\t\x0b")
            exported = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual(exported["local"], [["a.txt", 1, 1], ["a.txt", 7, 1]])
            self.assertEqual((exported["localends"], exported["localidx"]), ([5, 7], 2))
            for key in ("exported", "pending", "origin", "line", "index"):
                self.assertEqual(exported[key], start[key])

    def test_git_batch_is_atomic_with_hidden_marks_and_changed_hunks(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" ba\x06\x13")
            focused = self.pty.wait(lambda s: len(s["args"]) == 2 and s["args"][1].endswith("5–5"))
            self.assertEqual(focused["selected"], 1)
            self.pty.send("\x15")
            initial = self.pty.wait(lambda s: len(s["args"]) == 5)
            path = self.pty.state.parent / "c.txt"
            path.write_text("1\n2\nTHREE\n4\n5\n")
            self.pty.send("\x13\x19\x11\x0b")
            failed = self.pty.wait(lambda s: "参数 5 改动块已变化" in s.get("title", ""))
            for key in ("args", "pending", "copied", "local", "exported"):
                self.assertEqual(failed[key], initial[key])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "已选 2" in s.get("title", ""))
            self.pty.send("b file\x13\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 4)
            self.assertEqual(exported["ends"], [2, 5, 1, 4])
            self.assertEqual((exported["qfidx"], exported["copied"]), (3, "original"))

    def test_git_context_clips_both_ends_combines_overlap_and_keeps_export_rows(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.hunks) as start:
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: "Ctrl-O 上下文" in s.get("title", ""))
            self.click_title(menu, "上下文")
            selected = self.pty.wait(lambda s: "跳过 1" in s.get("title", ""))
            self.assertEqual([r.split()[-1] for r in selected["args"]], ["1–7", "4–7", "1:1"])
            self.pty.send("\x19")
            copied = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertEqual(copied["copied"].count("  二字"), 1)
            self.assertIn("a.txt:1-7", copied["copied"])
            self.pty.send("\t\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual(exported["exported"], [["a.txt", 1, 1], ["a.txt", 4, 1]])
            self.assertEqual((exported["ends"], exported["qfidx"]), ([7, 7], 2))
            self.assertEqual(exported["pending"], start["pending"])

    def test_code_filter_finds_words_across_a_hunk_and_preserves_hidden_marks(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.hunks) as start:
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: "Ctrl-J 搜代码" in s.get("title", ""))
            self.click_title(menu, "搜代码")
            code = self.pty.wait(lambda s: "搜代码" in s.get("title", "") and len(s["args"]) == 2)
            self.assertIn("二字", code["args"][0])
            self.assertNotIn("纯删", "".join(code["args"]))
            self.pty.send("\t\x04末行 二\x13\x19")
            result = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertEqual(len(result["args"]), 1)
            self.assertIn("a.txt:2-4", result["copied"])
            self.assertIn("a.txt:7", result["copied"])
            self.assertEqual(start["pending"], result["pending"])
            self.pty.send("\x1b")
            paths = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertNotIn("二字", "".join(paths["args"]))
            self.assertEqual([r.startswith("*") for r in paths["args"]], [True, True, False])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_code_highlight_follows_the_whole_term_and_restores_duplicate_hits(self):
        word = "MAX_STATUS_FIELD_BYTES:"
        prefix = "中文\t" + "x " * 80
        name = "crates/long-subdirectory/MAX_STATUS_FIELD_BYTES.txt"

        def launch(home):
            file = home / name
            file.parent.mkdir(parents=True)
            file.write_text(prefix + word + " tail" * 40 + " marker marker\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "marker", "--path", "crates"]

        with self.pty.editor("forge", self.setup + "\nlet g:watch_code = 1", launch=launch) as start:
            self.pty.send(" ba\x0amax")
            self.pty.wait(lambda s: s["code_marks"] == ["MAX"] * 2)
            self.pty.resize(29)
            short = self.pty.wait(lambda s: s["code_marks"] == ["MAX"] * 2)
            self.pty.resize(80)
            suffix = word[3:].lower() + " tail"
            self.pty.send(suffix)
            menu = self.pty.wait(lambda s: "tail" in s.get("title", ""))
            self.assertEqual(menu["code_marks"], [word] * 2)
            self.assertNotEqual(menu["args"][0].split()[-1], menu["args"][1].split()[-1])
            self.pty.resize(29)
            narrow = self.pty.wait(lambda s: len(s["code_marks"]) == 2 and s["code_marks"][0] != word)
            self.assertTrue(all(mark and word.startswith(mark) for mark in narrow["code_marks"]))
            self.pty.send("\x7f" * len(suffix))
            restored = self.pty.wait(lambda s: s["code_marks"] == ["MAX"] * 2)
            self.assertEqual(restored["args"], short["args"])
            self.pty.send(suffix)
            self.pty.wait(lambda s: s["args"] == narrow["args"])
            self.pty.resize(80)
            self.pty.wait(lambda s: s["code_marks"] == [word] * 2)
            self.pty.send("\x1bOQ")
            marked = self.pty.wait(lambda s: all("命中 " in r for r in s["args"]))
            self.assertEqual(marked["code_marks"], [word] * 2)
            self.assertTrue(all(r.endswith(f"1:{len(prefix.encode()) + 1}") for r in marked["args"]))
            self.pty.send("\x0a")
            restored = self.pty.wait(lambda s: "Ctrl-J 搜代码" in s.get("title", ""))
            self.assertEqual(restored["code_marks"], [])
            self.assertEqual(start["pending"], restored["pending"])

    def test_code_highlight_uses_original_glyphs_after_case_folding(self):
        def launch(home):
            command = self.hunks(home)
            (home / "a.txt").write_text("1\n  K\t中文 Ke\u0301\n3\n4\n五\n")
            return command

        with self.pty.editor("ember", self.setup + "\nlet g:watch_code = 1", launch=launch):
            self.pty.send(" ba\x0ake")
            self.pty.wait(lambda s: s["code_marks"] == ["Ke\u0301"])
            self.pty.send("\x7f")
            self.pty.wait(lambda s: s["code_marks"] == ["K"])
            self.pty.send("\x7f中文")
            self.pty.wait(lambda s: s["code_marks"] == ["中文"])
            self.pty.send("\x7f\x7f")
            cleared = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.assertEqual(cleared["code_marks"], [])

    def test_focus_word_marks_first_term_across_lines_and_preserves_byte_columns(self):
        def launch(home):
            command = self.hunks(home)
            (home / "a.txt").write_text("1\n  start\n\n\t中文 K Match Match\n3\n4\n五\n")
            return command

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.pty.send(" ba\x0amATch start")
            menu = self.pty.wait(lambda s: len(s["args"]) == 1 and "start" in s.get("title", ""))
            self.assertIn("F2 标命中", menu["title"])
            self.click_title(menu, "标命中")
            selected = self.pty.wait(lambda s: s["args"] and "命中 4:13" in s["args"][0])
            self.assertTrue(selected["args"][0].startswith("*"))
            self.pty.send("\x19")
            copied = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertIn("\t中文 K Match Match\n", copied["copied"])
            self.assertNotIn("start", copied["copied"])
            self.pty.send("\x0c")
            preview = self.pty.wait(lambda s: "4:13" in s.get("peek_title", ""))
            self.assertEqual(preview["marked"], "M")
            self.pty.send("\x1b\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 1)
            self.assertEqual((result["exported"], result["ends"]), ([["a.txt", 4, 13]], [0]))
            self.assertEqual(start["pending"], result["pending"])

    def test_focus_word_keeps_manual_and_hidden_marks_and_reverts_to_whole_blocks(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" ba\x04\x15b file\x0c:2\r\x0c\x0ao\x1bOQ")
            marked = self.pty.wait(lambda s: len(s["args"]) == 2 and "命中 4:2" in s["args"][1])
            self.assertIn("手选 2:1", marked["args"][0])
            self.assertIn("已选 3", marked["title"])
            self.pty.send("\x13\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 3)
            self.assertEqual(result["local"], [["a.txt", 2, 1], ["b file.txt", 2, 1], ["b file.txt", 4, 1]])
            self.assertEqual(result["localends"], [0, 0, 4])

    def test_focus_word_revalidates_all_blocks_before_changing_any_mark(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" ba\x0ae")
            before = self.pty.wait(lambda s: len(s["args"]) == 2 and "three" in s["args"][1])
            (self.pty.state.parent / "c.txt").write_text("1\n2\nedited\n4\n5\n")
            self.pty.send("\x1bOQ\x19\x11")
            blocked = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            self.assertEqual(blocked["args"], before["args"])
            self.assertEqual((blocked["copied"], blocked["exported"]), ("original", []))

    def test_code_filter_returns_to_path_scope_and_respects_empty_intersections(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" bab file\x0aFoUR")
            one = self.pty.wait(lambda s: len(s["args"]) == 1 and "four" in s["args"][0])
            self.assertTrue(one["args"][0].endswith("4:1"))
            self.pty.send("[")
            self.pty.wait(lambda s: "无匹配" in "".join(s["args"]))
            self.pty.send("\x0a")
            paths = self.pty.wait(lambda s: len(s["args"]) == 2 and "b file" in s["title"])
            self.assertEqual(paths["selected"], 2)
            self.assertTrue(all("b file.txt" in r for r in paths["args"]))
            self.pty.send("\x0aFOUR\x15")
            cleared = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual(cleared["selected"], 4)
            self.assertNotIn("four", "".join(cleared["args"]))

    def test_code_filter_checks_disk_before_indexing_and_again_before_batch(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" ba\x04")
            original = self.pty.wait(lambda s: "已选 1" in s.get("title", ""))
            path = self.pty.state.parent / "c.txt"
            text = path.read_text()
            path.write_text("gone\n")
            self.pty.send("\x0a\x19\x11")
            blocked = self.pty.wait(lambda s: "已越界" in s.get("title", ""))
            self.assertEqual(blocked["args"], original["args"])
            self.assertEqual((blocked["copied"], blocked["exported"]), ("original", []))
            path.write_text(text)
            self.pty.send("\x0athree")
            self.pty.wait(lambda s: len(s["args"]) == 1 and "three" in s["args"][0])
            path.write_text(text.replace("three", "THREE"))
            self.pty.send("\x13\x19\x11")
            stale = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            self.assertEqual((stale["copied"], stale["exported"]), ("original", []))

    def test_code_filter_rechecks_a_plain_mark_before_copying(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" ba\x0athree")
            self.pty.wait(lambda s: len(s["args"]) == 1 and "three" in s["args"][0])
            path = self.pty.state.parent / "c.txt"
            path.write_text(path.read_text().replace("three", "replaced externally"))
            self.pty.send("\x04\x19")
            blocked = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            self.assertEqual(blocked["copied"], "original")
            self.assertTrue(blocked["args"][0].startswith("*"))

    def test_code_filter_rechecks_marked_and_unmarked_results_before_export(self):
        for mark in ("", "\x04"):
            with self.subTest(marked=bool(mark)), self.pty.editor("ember", self.setup, launch=self.changes):
                self.pty.send(" ba\x0athree")
                self.pty.wait(lambda s: len(s["args"]) == 1 and "three" in s["args"][0])
                path = self.pty.state.parent / "c.txt"
                path.write_text(path.read_text().replace("three", "changed"))
                self.pty.send(mark + "\x11")
                blocked = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
                self.assertEqual(blocked["exported"], [])
                self.assertEqual(blocked["args"][0].startswith("*"), bool(mark))

    def test_code_filter_checks_marks_after_returning_to_paths(self):
        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes) as start:
            self.pty.send(" ba\x0athree\x02\x0a")
            self.pty.wait(lambda s: len(s["args"]) == 5 and s["args"][-1].startswith("*"))
            path = self.pty.state.parent / "c.txt"
            path.write_text(path.read_text().replace("three", "edited"))
            self.pty.send("\r")
            blocked = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            self.assertEqual(blocked["index"], start["index"])
            self.pty.send("\x04a.txt\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual(result["exported"], [["a.txt", 2, 1], ["a.txt", 5, 1]])

    def test_argument_mark_history_validates_marks_saved_before_code_scope(self):
        undo = "\x1b[20;2~"
        with self.pty.editor("forge", self.setup, launch=self.changes):
            self.pty.send(" bac.txt\x04\x13\x0a\x0a")
            selected = self.pty.wait(lambda s: len(s["args"]) == 1 and "–" in s["args"][0])
            path = self.pty.state.parent / "c.txt"
            text = path.read_text()
            path.write_text(text.replace("three", "new"))
            self.pty.send(undo)
            stale = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            self.assertEqual((stale["args"], stale["exported"]), (selected["args"], []))
            path.write_text(text)
            self.pty.send(undo)
            self.pty.wait(lambda s: "已选 1" in s.get("title", "") and "–" not in s["args"][0])
            path.write_text(text.replace("three", "edited again"))
            self.pty.send("\x11")
            blocked = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            self.assertEqual(blocked["exported"], [])

    def test_code_filter_distinguishes_the_original_snippet_from_a_manual_pick(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.changes):
            self.pty.send(" baa.txt\x0c:4\r\x0c\x0a二")
            menu = self.pty.wait(lambda s: len(s["args"]) == 1 and "手选 4:1" in s["args"][0])
            self.assertIn("二", menu["args"][0])
            self.pty.send("\x19")
            copied = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertIn("a.txt:4", copied["copied"])
            self.assertNotIn("二", copied["copied"])

    def test_code_filter_budget_failure_does_not_expose_partial_results(self):
        def launch(home):
            self.git(home, "init", "-q")
            (home / "samples").mkdir()
            for n in range(5):
                (home / "samples" / f"large-{n}.txt").write_text("needle\n" + ("x" * 1023 + "\n") * 840)
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--include-untracked", "--path", "samples"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch):
            self.pty.send(" balarge-\x0a\x11")
            blocked = self.pty.wait(lambda s: "4 MiB" in s.get("title", ""))
            self.assertNotIn("needle", "".join(blocked["args"]))
            self.assertEqual(blocked["exported"], [])
            self.pty.send("2\x0anee")
            result = self.pty.wait(lambda s: len(s["args"]) == 1 and "needle" in s["args"][0])
            self.assertIn("large-2", result["args"][0])

    def test_untracked_review_with_custom_context_preserves_hidden_marks(self):
        def launch(home):
            self.changes(home)
            (home / "new.py").write_bytes("第一行\r\nlast".encode())
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--include-untracked",
                    "--path", "a.txt", "--path", "new.py"]

        setup = self.setup + self.excerpts + "let g:jvide_review_context = 1\n"
        with self.pty.editor("ember", setup, launch=launch):
            self.pty.send(" banew\x13\x15a.txt\x0f\x19")
            copied = self.pty.wait(lambda s: "已复制 3 段" in s.get("title", ""))
            self.assertEqual([r.split()[-1] for r in copied["args"]], ["1–3", "4–5"])
            self.assertIn("new.py:1-2", copied["copied"])
            self.assertIn("第一行\nlast\n", copied["copied"])
            self.pty.send("\x13\x0b")
            exact = self.pty.wait(lambda s: len(s["local"]) == 3)
            self.assertEqual(exact["localends"], [2, 5, 2])

    def test_invalid_context_leaves_marks_intact_and_allows_exact_retry(self):
        setup = self.setup + self.excerpts + "let g:jvide_review_context = 'five'\n"
        with self.pty.editor("forge", setup, launch=self.hunks):
            self.pty.send(" ba\x04\x0f\x19\x11")
            blocked = self.pty.wait(lambda s: "jvide_review_context" in s.get("title", ""))
            self.assertEqual((blocked["copied"], blocked["exported"]), ("original", []))
            self.assertEqual([r.startswith("*") for r in blocked["args"]], [True, False, False])
            self.pty.send("\x13\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual(result["ends"], [4, 7])

    def test_git_batch_rechecks_loaded_files_and_handles_only_deletions(self):
        with self.pty.editor("frost", self.setup + self.excerpts, launch=self.hunks):
            self.pty.send(" bab file\x13\x11\x19")
            failed = self.pty.wait(lambda s: "纯删除，无可选行" in s.get("title", ""))
            self.assertEqual((failed["copied"], failed["exported"]), ("original", []))
            self.pty.send("\x15\x13")
            self.pty.wait(lambda s: "已选 2" in s.get("title", ""))
            (self.pty.state.parent / "a.txt").write_text("changed on disk\n")
            self.pty.send("\x11\x19")
            stale = self.pty.wait(lambda s: "不可复制" in s.get("title", ""))
            self.assertEqual((stale["copied"], stale["exported"]), ("original", []))

    def test_git_batch_failure_survives_idle_clicks_and_redraw_until_dismissed(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.hunks):
            self.pty.send(":set updatetime=60\r bab file\x04\x13")
            blocked = self.pty.wait(lambda s: "纯删除，无可选行" in s.get("title", ""))
            self.pty.pump(.2)
            column = self.click_title(blocked, "纯删除")
            self.pty.wait(lambda s: s["held"] == column)
            self.pty.resize(29)
            frame = self.pty.wait(lambda s: s["panel"]["core_width"] == 24)
            self.pty.send("\x01")
            narrow = self.pty.wait(lambda s: s["seq"] >= frame["seq"] + 2)
            self.assertLessEqual(narrow["panel"]["width"], 29)
            self.assertIn("纯删除", narrow["title"])
            self.pty.resize(105)
            self.pty.wait(lambda s: s["panel"]["core_width"] == 76)
            self.pty.send("\x19\x0b\x11\x07")
            help_menu = self.pty.wait(lambda s: "按键" in s.get("title", ""))
            self.assertEqual((help_menu["copied"], help_menu["local"], help_menu["exported"]),
                             ("original", [], []))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "纯删除，无可选行" in s.get("title", ""))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: "已选 1" in s.get("title", ""))
            self.pty.send("\x15\x13\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 2 and not s["popups"])
            self.assertEqual(exported["ends"], [4, 7])

    def test_git_batch_bounds_distinct_paths_and_uses_unstaged_filtered_hunks(self):
        def launch(home):
            files = [home / f"sample-{n:02d}" for n in range(34)]
            for path in files:
                path.write_text("staged\nold\n")
            self.git(home, "init", "-q")
            self.git(home, "add", "--", *files)
            for path in files:
                path.write_text("staged\nnew\nlast\n")
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--unstaged", "--exclude-path", files[-1]]

        with self.pty.editor("ember", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual(start["argc"], 33)
            self.pty.send(" ba\x13\x11")
            blocked = self.pty.wait(lambda s: "最多选 32 个文件" in s.get("title", ""))
            self.assertFalse(any(r.startswith("*") for r in blocked["args"]))
            self.pty.send("sample-3\x13\x19")
            copied = self.pty.wait(lambda s: "已复制 3 段" in s.get("title", ""))
            self.assertEqual(copied["copied"].count("new\nlast\n"), 3)
            self.assertNotIn("staged", copied["copied"])
            self.assertNotIn("sample-33", copied["copied"])

    def test_staged_review_maps_worktree_shifts_and_focuses_only_indexed_lines(self):
        def launch(home):
            self.changes(home)
            path = home / "c.txt"
            path.write_text("1\n2\n  change\n中文 Retry detail\n4\n5\n")
            self.git(home, "add", "--", "c.txt")
            path.write_text("local only\n" + path.read_text() + "other edit\n")
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--staged"]

        with self.pty.editor("anvil", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual((start["argc"], start["line"]), (1, 4))
            self.pty.send(" ba\x0aretry change\x1bOQ\x19")
            copied = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertIn("命中 5:8", copied["args"][0])
            self.assertIn("中文 Retry detail", copied["copied"])
            self.assertNotIn("change", copied["copied"])
            self.pty.send("\x13\x19")
            block = self.pty.wait(lambda s: "c.txt:4-5" in s["copied"])
            self.assertIn("  change\n中文 Retry detail", block["copied"])
            self.assertNotIn("local only", block["copied"])
            self.assertNotIn("other edit", block["copied"])
            self.pty.send("\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 1)
            self.assertEqual((exported["exported"], exported["ends"]), ([["c.txt", 4, 1]], [5]))

    def test_git_batch_at_the_location_limit_preserves_every_range(self):
        # Passing the whole menu through Vim9 type checks once per hunk
        # can make an otherwise linear selection stall on older Vim.
        def launch(home):
            path = home / "series.txt"
            self.git(home, "init", "-q")
            path.write_text("".join(f"{i}\nold\n" for i in range(5000)))
            self.git(home, "add", "--", path)
            path.write_text("".join(f"{i}\nnew\ncontinued\n" for i in range(5000)))
            return [terminal_drag.ROOT / "utils/jvide", "--git-changes", "--unstaged"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual(start["argc"], 5000)
            self.pty.send(" ba\x13\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 5000 and not s["popups"])
            self.assertEqual(result["ends"], list(range(3, 15001, 3)))
            self.assertEqual(result["exported"], [["series.txt", i, 1] for i in range(2, 15000, 3)])
            self.assertEqual((result["line"], result["pending"]), (start["line"], start["pending"]))

    def test_git_hunks_select_original_ranges_and_round_trip_endpoints(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.hunks) as start:
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertEqual([row.split()[1] for row in menu["args"]], ["3行", "1行", "纯删"])
            self.pty.send("\x0c:6\rH")
            self.pty.wait(lambda s: "选行 2–4" in s.get("peek_title", ""))
            self.pty.send("o\t\x0c")
            self.pty.wait(lambda s: s["args"] and s["args"][0].endswith("2–4") and not s["preview"])
            self.pty.send("\x0co")
            self.pty.wait(lambda s: "4:1" in s.get("peek_title", ""))
            self.pty.send("o")
            restored = self.pty.wait(lambda s: "2:6" in s.get("peek_title", ""))
            self.assertEqual(restored["marked"], "字")
            self.pty.send("]H\x0c\x19")
            result = self.pty.wait(lambda s: "已复制 2 段" in s.get("title", ""))
            self.assertEqual(result["copied"], (
                "`a.txt:2-4`\n\n```\n  二字\n\n末行\n```\n\n"
                "`a.txt:7`\n\n```\n五\n```\n"))
            self.assertEqual(result["pending"], start["pending"])
            self.pty.send("\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual(exported["exported"], [["a.txt", 2, 1], ["a.txt", 7, 1]])
            self.assertEqual(exported["ends"], [4, 7])

    def test_git_pure_deletion_and_stale_hunk_cannot_copy_neighboring_lines(self):
        with self.pty.editor("ember", self.setup + self.excerpts, launch=self.hunks):
            self.pty.send(" bab file\x0cHyM\x0c")
            rejected = self.pty.wait(lambda s: "纯删除" in s.get("peek_title", ""))
            self.assertEqual(rejected["copied"], "original")
            self.pty.send("Vj\x0c")
            manual = self.pty.wait(lambda s: len(s["args"]) == 1 and s["args"][0].endswith("1–2"))
            self.assertEqual(manual["copied"], "original")

        with self.pty.editor("anvil", self.setup + self.excerpts, launch=self.changes):
            # Same line number and file size, but different bytes since launch.
            (self.pty.state.parent / "c.txt").write_text("1\n2\nTHREE\n4\n5\n")
            self.pty.send(" bac.txt\x0cHM\x0c")
            rejected = self.pty.wait(lambda s: "改动块已变化" in s.get("peek_title", ""))
            self.assertEqual(rejected["copied"], "original")
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s["preview"] and "改动块已变化" not in s["peek_title"])
            self.pty.send("\x1b")
            result = self.pty.wait(lambda s: not s["preview"])
            self.assertNotIn("已选", result["title"])
            self.assertEqual(result["copied"], "original")

    def test_git_hunk_normalizes_bom_crlf_and_unterminated_last_line(self):
        def launch(home):
            command = self.changes(home)
            (home / "a.txt").write_bytes("\ufeff甲\r\n乙\r\n丙".encode())
            return command + ["--path", "a.txt", "--path", "c.txt", "--tabs"]

        with self.pty.editor("frost", self.setup + self.excerpts, launch=launch):
            self.pty.send(":VimrcReload\r ba\x0cHy")
            copied = self.pty.wait(lambda s: s["copied"] != "original")
            self.assertEqual(copied["copied"], "甲\n乙\n丙\n")
            self.pty.send("q\x1b")
            self.pty.wait(lambda s: not s["popups"])
            self.pty.send(":arglocal\r ba\x0cH")
            local = self.pty.wait(lambda s: s["listid"] > 0 and s["preview"])
            self.assertNotIn("选行", local["peek_title"])
            self.assertNotIn("3行", local["args"][0])

    def test_git_change_navigation_restores_exact_hunks_and_honors_counts(self):
        with self.pty.editor("ember", self.setup, launch=self.changes) as start:
            self.assertEqual((start["argc"], start["line"]), (5, 2))
            self.pty.send("]a")
            second = self.pty.wait(lambda s: s["index"] == 1 and s["line"] == 5)
            self.assertEqual(second["mode"], "n")
            self.pty.send(" ba")
            current = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual(current["selected"], 2)
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["popups"])
            self.pty.send("2]a")
            other = self.pty.wait(lambda s: s["index"] == 3 and s["line"] == 4)
            self.assertEqual(other["mode"], "n")
            self.pty.send("]A")
            self.pty.wait(lambda s: s["index"] == 4 and s["line"] == 3)
            self.pty.send("[A")
            back = self.pty.wait(lambda s: s["index"] == 2 and s["line"] == 1)
            self.assertEqual(back["name"], "b file.txt")
            self.pty.send("[a")
            self.pty.wait(lambda s: s["index"] == 1 and s["line"] == 5)
            self.pty.send("2]A")
            self.pty.wait(lambda s: s["index"] == 4 and s["line"] == 3)
            self.pty.send(":2JVideArgPrev!\r")
            first = self.pty.wait(lambda s: s["index"] == 0 and s["line"] == 2)
            self.assertEqual((first["origin"], first["exported"], first["local"]), (start["origin"], [], []))
            self.pty.send("7]a ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual((menu["index"], menu["selected"]), (0, 1))
            self.assertEqual([row.split()[-1] for row in menu["args"]], ["2:1", "5:1", "1:1", "4:1", "3:1"])

    def test_missing_hunk_file_does_not_create_an_empty_buffer_or_consume_address(self):
        with self.pty.editor("anvil", self.setup, launch=self.changes) as start:
            (self.pty.state.parent / "b file.txt").unlink()
            self.pty.send("]A ba")
            unchanged = self.pty.wait(lambda s: len(s["args"]) == 5)
            self.assertEqual((unchanged["index"], unchanged["name"], unchanged["pending"]),
                             (0, "a.txt", start["pending"]))
            self.assertFalse((self.pty.state.parent / "b file.txt").exists())

    def test_new_preview_choice_supersedes_stale_carried_position(self):
        with self.pty.editor("forge", self.setup, launch=self.launch):
            self.pty.send(" bafile\x0c:5:4\r\x0c")
            self.pty.wait(lambda s: "已选 1" in s.get("title", "") and not s["preview"])
            (self.pty.state.parent / "中文 file[3].txt").write_text("changed\ncontent\n")
            self.pty.send("\x0c:2:2\r\r")
            result = self.pty.wait(lambda s: not s["popups"])
            self.assertEqual((result["index"], result["line"], result["col"]), (1, 2, 2))

    @staticmethod
    def multiline(home):
        (home / "hits.txt").write_bytes("head\r\n编 A汉\r\n文 x汉 x汉\r\nend".encode())
        payload = subprocess.check_output(["rg", "--no-config", "--json", "-U", "-C1",
                                           r"A汉\r?\n文|x汉(?:\r?\n)?", "hits.txt"], cwd=home, timeout=10)
        (home / "hits.json").write_bytes(payload)
        return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "hits.json"]

    multi = "\nlet g:watch_multi = 1\n"

    def test_finder_fast_query_keeps_leader_sequences_and_custom_shortcuts_literal(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
nnoremap <silent> zq <Cmd>call cursor(23, 1)<CR>
call writefile(['hit end', 'hit x2', 'two  spaces', 'azq'], 'fast.txt')
"""
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(":SimpleFinderIGrep hit\r")
            self.pty.wait(lambda s: "2 results" in s["finder_status"] and "searching" not in s["finder_status"])
            for line, query in enumerate(("hit end", "hit x2", "two  spaces", "azq"), 1):
                # One terminal write can include a complete global mapping.
                self.pty.send("\x15" + query)
                hit = self.pty.wait(lambda s: query in s["finder_query"] and "1 result" in s["finder_status"]
                                    and "searching" not in s["finder_status"] and query in s["results"][0])
                self.assertIn(f"fast.txt:{line}:", hit["results"][0])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: s["origin"] == start["origin"] and not s["results"])
            self.pty.send("zq")
            self.pty.wait(lambda s: s["line"] == 23)

    def test_finder_review_moves_follow_focus_and_replay_in_quickfix_order(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['one hit', 'two hit', 'three hit'], 'result.txt')
"""
        up, down = "\x1b[1;2A", "\x1b[1;2B"
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit\r")
            self.pty.wait(lambda s: "3 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x1bOS")
            self.pty.wait(lambda s: "标记复核" in s["finder_status"] and "one hit" in s["text"])
            self.pty.send(down + down)
            self.pty.wait(lambda s: s["line"] == 6 and "one hit" in s["text"])
            self.pty.send(up)
            self.pty.wait(lambda s: s["line"] == 5 and "one hit" in s["text"])
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: "three hit" in s["results"][1])
            self.pty.send("\x1b[21;2~")
            self.pty.wait(lambda s: "one hit" in s["results"][1])
            self.pty.send("\x1bOS\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual([point[1:] for point in result["exported"]], [[2, 5], [1, 5], [3, 7]])

    def test_finder_review_sort_toggles_and_replays_after_manual_moves(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['one hit', 'two hit', 'three hit'], 'result.txt')
"""
        sort = "\x1b[1;2S"
        with self.pty.editor("anvil", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit\r")
            self.pty.wait(lambda s: "3 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x1bOS\x1b[1;2B")
            self.pty.wait(lambda s: "标记复核" in s["finder_status"] and s["line"] == 5 and "one hit" in s["text"])
            self.pty.send(sort)
            self.pty.wait(lambda s: s["line"] == 4 and "one hit" in s["text"])
            self.pty.send(sort)
            self.pty.wait(lambda s: s["line"] == 6 and "one hit" in s["text"])
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: s["line"] == 4 and "one hit" in s["text"])
            self.pty.send("\x1b[21;2~\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual([point[1:] for point in result["exported"]], [[3, 7], [2, 5], [1, 5]])

    def test_finder_review_sort_in_new_tab_closes_preview_in_original_tab(self):
        setup = self.setup + """
nnoremap <F12> <Cmd>wincmd T<CR>
let g:watch_finder = 1
let g:simplefinder_preview = 1
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['one hit', 'two hit', 'three hit'], 'result.txt')
"""
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS="") as original:
            self.pty.resize(168, 36)
            self.pty.send(":SimpleFinderIGrep hit\r")
            self.pty.wait(lambda s: "3 results" in s["finder_status"] and "result.txt" in s["finder_title"])
            self.pty.send("\x1b[21~\x1bOS")
            self.pty.wait(lambda s: "标记复核" in s["finder_status"] and s["finder_rows"])
            self.pty.send("\x1b[24~")
            self.pty.wait(lambda s: s["tabs"] == 2 and s["windows"] == 1)
            self.pty.send("\x1b[1;2S")
            self.pty.wait(lambda s: s["line"] == 6 and "one hit" in s["text"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual([point[1:] for point in result["exported"]], [[3, 7], [2, 5], [1, 5]])
            self.pty.send("gt")
            returned = self.pty.wait(lambda s: s["origin"] == original["origin"])
            self.assertEqual(returned["popups"], 0)

    def test_finder_mark_count_keeps_whole_groups_across_queries_and_undo(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['甲 hit hit end', 'next hit'], 'result.txt')
call writefile(['solo hit'], 'single.txt')
"""
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit end\r")
            self.pty.wait(lambda s: "1 result" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x15hit")
            self.pty.wait(lambda s: "3 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x15absent")
            self.pty.wait(lambda s: "0 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1bOS")
            original = self.pty.wait(lambda s: "4 marked" in s["finder_status"] and "标记复核" in s["finder_status"])
            self.pty.send(":SimpleFinderMarkCount! 2:\r")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"] and "next hit" in s["text"])
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: "4 marked" in s["finder_status"] and s["results"] == original["results"])
            self.pty.send(":SimpleFinderMarkSlice #3\r")
            self.pty.wait(lambda s: "3 marked" in s["finder_status"] and "甲 hit" in s["text"])
            self.pty.send(":SimpleFinderMarkCount 2\r")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"] and "甲 hit" in s["text"])
            self.pty.send("\x1bOS\x1b[20;2~")
            self.pty.wait(lambda s: "3 marked" in s["finder_status"] and "absent" in s["finder_query"])
            self.pty.send("\x1b[21;2~\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([point[1:] for point in result["exported"]], [[1, 9], [1, 5]])

    def test_finder_review_slice_from_command_line_preserves_match_columns(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['甲 hit hit end', 'next hit'], 'result.txt')
"""
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit end\r")
            self.pty.wait(lambda s: "1 result" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x15hit")
            self.pty.wait(lambda s: "2 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x1bOS")
            original = self.pty.wait(lambda s: "3 marked" in s["finder_status"] and "标记复核" in s["finder_status"])
            self.pty.send(":SimpleFinderMarkSlice line 2\r")
            self.pty.wait(lambda s: "1 marked" in s["finder_status"] and "甲 hit" in s["text"])
            self.pty.send(":SimpleFinderMarkUndo\r")
            self.pty.wait(lambda s: s["results"] == original["results"])
            self.pty.send(":SimpleFinderMarkSlice! file 1\r")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"])
            self.pty.send("\x1bOS:")
            self.pty.wait(lambda s: "hit:" in s["finder_query"] and "searching" not in s["finder_status"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([point[1:] for point in result["exported"]], [[1, 5], [2, 6]])

    def test_finder_review_unique_preserves_first_byte_and_follows_history(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['甲 hit hit end', 'next hit'], 'result.txt')
"""
        with self.pty.editor("anvil", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit end\r")
            self.pty.wait(lambda s: "1 result" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x15hit")
            self.pty.wait(lambda s: "2 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x1bOS\x1b[B")
            original = self.pty.wait(lambda s: "3 marked" in s["finder_status"] and s["line"] == 5)
            self.pty.send("\x1b[17;2~")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"] and s["line"] == 4)
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: s["results"] == original["results"] and s["line"] == 5)
            self.pty.send("\x1b[21;2~\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([point[1:] for point in result["exported"]], [[1, 9], [2, 6]])

    def test_finder_repeated_lines_keep_both_snapshots_and_replay(self):
        setup = self.setup + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['甲 hit hit end', 'next hit'], 'result.txt')
"""
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit end\r")
            self.pty.wait(lambda s: "1 result" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x15hit")
            self.pty.wait(lambda s: "2 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x1bOS\x1b[B\x1b[B")
            original = self.pty.wait(lambda s: "3 marked" in s["finder_status"] and s["line"] == 6)
            self.pty.send("\x1b[1;2R")
            self.pty.wait(lambda s: "1 marked" in s["finder_status"] and "next hit" in s["text"])
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: s["results"] == original["results"] and s["line"] == 6)
            self.pty.send("\x1b[1;2Q")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"] and s["line"] == 5)
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: s["results"] == original["results"] and s["line"] == 6)
            self.pty.send("\x1b[21;2~\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([point[1:] for point in result["exported"]], [[1, 9], [1, 5]])

    def test_finder_mark_history_restores_empty_review_and_handoff(self):
        setup = self.setup + self.multi + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['one hit', 'two hit', 'three hit hit'], 'test.txt')
"""
        f4, f10 = "\x1bOS", "\x1b[21~"
        undo, redo = "\x1b[20;2~", "\x1b[21;2~"
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep hit\r")
            self.pty.wait(lambda s: "3 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send(f10 + f4 + "\t")
            pruned = self.pty.wait(lambda s: "2 marked" in s["finder_status"] and "标记复核" in s["finder_status"])
            self.assertIn("two hit", pruned["results"][0])
            self.pty.send(f10)
            self.pty.wait(lambda s: "0 marked" in s["finder_status"])
            self.pty.send(undo)
            restored = self.pty.wait(lambda s: "2 marked" in s["finder_status"])
            self.assertEqual(restored["results"], pruned["results"])
            self.pty.send(undo)
            self.pty.wait(lambda s: "3 marked" in s["finder_status"] and "one hit" in s["results"][0])
            self.pty.send(redo)
            self.pty.wait(lambda s: "2 marked" in s["finder_status"] and s["results"] == pruned["results"])
            self.pty.send("\x02")
            selected = self.pty.wait(lambda s: s["multi"] == ["hit"] * 3)
            self.assertEqual((selected["name"], selected["line"]), ("test.txt", 2))

    def test_finder_review_prunes_marks_before_handoff_and_restores_search(self):
        setup = self.setup + self.multi + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
call writefile(['cost A', 'cost B', 'cost C cost'], 'prices.txt')
"""
        f4, f10 = "\x1bOS", "\x1b[21~"
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep cost\r")
            original = self.pty.wait(lambda s: "3 results" in s["finder_status"]
                                     and "searching" not in s["finder_status"])
            self.pty.send(f10 + f4)
            self.pty.wait(lambda s: "标记复核" in s["finder_status"] and "3 marked" in s["finder_status"])
            self.pty.send(f10 + "\x02")
            empty = self.pty.wait(lambda s: "0 marked" in s["finder_status"])
            self.assertFalse(empty["multi"])
            self.pty.send(f4)
            restored = self.pty.wait(lambda s: "3 results" in s["finder_status"])
            self.assertEqual(restored["results"], original["results"])
            self.assertEqual(restored["finder_query"], original["finder_query"])
            self.pty.send(f10 + f4 + "\t")
            pruned = self.pty.wait(lambda s: "2 marked" in s["finder_status"])
            self.assertIn("cost B", pruned["results"][0])
            self.pty.send("\x02")
            selected = self.pty.wait(lambda s: s["multi"] == ["cost"] * 3)
            self.assertEqual((selected["name"], selected["line"]), ("prices.txt", 2))
            self.pty.send(":SimpleMultiTemplate {line}_{i}\r")
            self.pty.wait(lambda s: s["text"] == "2_1 B")
            self.pty.send("G")
            self.pty.wait(lambda s: s["text"] == "3_1 C 3_2")
            self.pty.send("gg")
            self.pty.wait(lambda s: s["text"] == "cost A")

    def test_finder_file_and_global_marks_then_rotate_in_the_focused_file(self):
        setup = self.setup + self.multi + """
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.txt']
let g:simplefinder_regex = 1
call writefile(['中 item10 + item2', 'item4'], 'first.txt')
call writefile(['中 item10 + item2', 'item4'], 'other.txt')
"""
        f9, f10 = "\x1b[20~", "\x1b[21~"
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep item[0-9]+\r")
            panel = self.pty.wait(lambda s: "4 results" in s["finder_status"]
                                  and "searching" not in s["finder_status"])
            for key in ("F9", "F10"):
                self.assertIn(key, panel["finder_globs"])
            for key, count in ((f9, 2), (f10, 4), (f9, 2), (f10, 4)):
                self.pty.send(key)
                self.pty.wait(lambda s: f"{count} marked" in s["finder_status"])
            self.pty.send(f10)
            clear = self.pty.wait(lambda s: "4 results" in s["finder_status"] and "marked" not in s["finder_status"])
            self.assertEqual(panel["results"], clear["results"])
            self.pty.send(f9 + "\x02")
            selected = self.pty.wait(lambda s: s["multi"] == ["item10", "item2", "item4"])
            self.assertIn(selected["name"], panel["results"][0])
            self.pty.send(" x]")
            self.pty.wait(lambda s: s["text"] == "中 item4 + item10" and not s["multi"])
            self.pty.send("G")
            self.pty.wait(lambda s: s["text"] == "item2")
            self.pty.send("u")
            self.pty.wait(lambda s: not s["modified"] and not s["exported"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_change_context_orders_each_row_without_moving_separators(self):
        initial = "中 v10 | v2 | v1"
        original = f"v90 v4\n{initial}\nold\nv20, v3\nv22 v7\n"

        def launch(home):
            self.git(home, "init", "-q")
            path = home / "versions.txt"
            path.write_text(original)
            self.git(home, "add", path.name)
            self.git(home, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
                     "commit", "--no-gpg-sign", "-qm", "base")
            path.write_text(original.replace("old", "changed"))
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "v[0-9]+", "--changed-lines", "--change-context", "1"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["argc"], start["line"], start["col"]), (5, 2, 5))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["v10", "v2", "v1", "v20", "v3"])
            self.pty.send(" xo line natural\r")
            self.pty.wait(lambda s: s["text"] == "中 v1 | v2 | v10" and not s["multi"])
            self.pty.send("4G")
            self.pty.wait(lambda s: s["text"] == "v3, v20")
            self.pty.send("u2G")
            self.pty.wait(lambda s: not s["modified"] and s["text"] == initial)

    def test_finder_globs_limit_live_grep_and_handoff_to_multiedit(self):
        setup = self.setup + self.multi + """
let g:watch_finder = 1
let g:simplecc_prompt_install = 0
let g:simplecc_auto_install = 0
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd()
let g:simplefinder_include_globs = ['*.rs', '*.py']
call mkdir('src', 'p')
call writefile(['TODO'], 'src/keep.rs')
call writefile(['中文 TODO TODO'], 'src/keep.py')
call writefile(['TODO'], 'src/hidden.txt')
call writefile(['TODO'], 'outside.py')
"""
        f6 = "\x1b[17~"

        def results(count):
            # Streaming batches may briefly have the final count while
            # Ctrl-B still waits for the daemon's completion message.
            label = f"{count} result"
            return self.pty.wait(lambda s: label in s["finder_status"] and "searching" not in s["finder_status"])

        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleFinderIGrep TODO\r")
            initial = results(3)
            self.assertIn("F6", initial["finder_globs"])
            self.pty.send(f6 + "src/**\r")
            narrowed = results(2)
            self.assertIn("+src/**", narrowed["finder_globs"])
            self.pty.send(f6 + "ignored")
            self.pty.wait(lambda s: s["mode"].startswith("c"))
            self.pty.send("\x1b")
            restored = self.pty.wait(lambda s: s["mode"] == "n" and s["results"])
            for key in ("finder_query", "finder_globs", "results"):
                self.assertEqual(restored[key], narrowed[key])
            self.pty.send(f6 + "-\r")
            results(3)
            self.pty.send(f6 + "*.py\r")
            results(2)
            self.pty.send(f6 + "!outside.py\r")
            focused = results(1)
            self.assertIn("keep.py", focused["results"][0])
            self.assertIn("TODO", focused["finder_query"])
            self.pty.send("\x02")
            selected = self.pty.wait(lambda s: s["multi"] == ["TODO", "TODO"])
            self.assertEqual(selected["name"], "keep.py")
            self.pty.send(" xt{text}_{n}\r")
            self.pty.wait(lambda s: s["text"] == "中文 TODO_1 TODO_2")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == "中文 TODO TODO" and not s["modified"])

    @classmethod
    def code_changes(cls, home):
        command = cls.changes(home)
        (home / "a.txt").write_text("1\nkeep k\n3\n4\n5\n")
        (home / "b file.txt").write_text("1\n中 KK k\nkeep\n3\n4\nkeep K\n")
        (home / "c.txt").write_text("1\n2\n3\n4\n")
        return command

    def test_code_multi_selects_first_term_in_filtered_git_hunks_and_undoes(self):
        with self.pty.editor("forge", self.setup + self.multi, launch=self.code_changes,
                             VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba\x0ak keep\t")
            menu = self.pty.wait(lambda s: s.get("selected") == 2 and "F5 多选首词" in s["title"])
            self.assertEqual(len(menu["args"]), 3)
            self.click_title(menu, "多选首词")
            result = self.pty.wait(lambda s: s["multi"] == ["K", "K", "k", "k", "k", "K"])
            self.assertEqual((result["name"], result["line"], result["col"]), ("b file.txt", 2, 5))
            for key in ("exported", "local", "modified"):
                self.assertEqual(result[key], start[key], key)
            self.pty.send(":SimpleMultiReplace 新\r")
            self.pty.wait(lambda s: s["text"] == "中 新新 新")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == "中 KK k" and not s["modified"])

    def test_code_multi_honors_marks_and_never_selects_context(self):
        with self.pty.editor("anvil", self.setup + self.multi, launch=self.code_changes,
                             VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\x0ak keep\t\t\x04\x1b[15~")
            result = self.pty.wait(lambda s: s["multi"] == ["k", "K"])
            self.assertEqual((result["name"], result["line"], result["col"]), ("b file.txt", 6, 1))

        with self.pty.editor("forge", self.setup + self.multi, launch=self.code_changes,
                             VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\x0ak 中\x0f\x1b[15~")
            result = self.pty.wait(lambda s: s["multi"] == ["K", "K", "k", "k"])
            self.assertEqual((result["line"], result["col"]), (2, 5))

    def test_code_multi_does_not_switch_on_stale_hunks_cap_or_split_characters(self):
        def launch(home):
            command = self.code_changes(home)
            (home / "b file.txt").write_text("1\n中 KK k\nkeep\n3\n4\nz\u0301\n")
            return command

        setup = self.setup + self.multi + "\nlet g:simplemulti_max_selections=2\n"
        with self.pty.editor("forge", setup, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(":SimpleMultiSearch keep\r")
            self.pty.wait(lambda s: s["multi"] == ["keep"])
            self.pty.send(" ba\x0ak 中\x1b[15~")
            capped = self.pty.wait(lambda s: "多选上限 2" in s.get("title", ""))
            self.pty.send("\x15\x0az\x1b[15~")
            partial = self.pty.wait(lambda s: "字符边界" in s.get("title", ""))
            (self.pty.state.parent / "b file.txt").write_text("1\n2\n3\n4\n5\n6\n")
            self.pty.send("\x1b[15~")
            stale = self.pty.wait(lambda s: "改动块已变化" in s.get("title", ""))
            for state in (capped, partial, stale):
                self.assertEqual(state["multi"], ["keep"])
                for key in ("name", "index", "pending", "exported", "local", "modified"):
                    self.assertEqual(state[key], start[key], key)

    def test_code_multi_requires_a_term_and_preserves_manual_picks(self):
        with self.pty.editor("ember", self.setup + self.multi, launch=self.code_changes,
                             VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" bab file\x0c:4\r\x0c\x0a\x1b[15~")
            self.pty.wait(lambda s: "请先输入要多选的词" in s.get("title", ""))
            self.pty.send("中\x1b[15~\x11")
            blocked = self.pty.wait(lambda s: "取消手选范围" in s.get("title", ""))
            self.assertIn("手选 4:1", blocked["args"][0])
            for key in ("name", "index", "pending", "exported", "multi"):
                self.assertEqual(blocked[key], start[key], key)
            self.pty.send("\x04\x1b[15~")
            result = self.pty.wait(lambda s: s["multi"] == ["中"])
            self.assertEqual((result["line"], result["col"]), (2, 1))

    def test_code_multi_tracks_unicode_width_changes_between_matches(self):
        def launch(home):
            command = self.changes(home)
            (home / "b file.txt").write_text("1\nȺKkȺk\n3\n4\n🇨🇳🇨🇳\n")
            return command

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba\x0a🇨\x1b[15~")
            partial = self.pty.wait(lambda s: "字符边界" in s.get("title", ""))
            self.assertEqual(partial["pending"], start["pending"])
            self.pty.send("\x15\x0ak\x1b[15~")
            result = self.pty.wait(lambda s: s["multi"] == ["K", "k", "k"])
            self.assertEqual((result["line"], result["col"]), (2, 3))
            self.pty.send(":SimpleMultiReplace z\r")
            self.pty.wait(lambda s: s["text"] == "ȺzzȺz")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_code_multi_counts_each_source_line_once_in_overlapping_json(self):
        setup = self.setup + self.multi + "\nlet g:simplemulti_max_selections=2\n"
        with self.pty.editor("frost", setup, launch=self.multiline, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba\x0aX汉 文\x1b[15~")
            result = self.pty.wait(lambda s: s["multi"] == ["x汉", "x汉"])
            self.assertEqual((result["line"], result["col"], result["pending"]), (3, 5, start["pending"]))
            self.pty.send(" xiline 2\r")
            selection = self.pty.wait(lambda s: s["multi"] == ["x汉"])
            self.assertFalse(selection["modified"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == ["x汉", "x汉"])
            self.pty.send(" xIline 1\r:SimpleMultiReplace 新\r")
            self.pty.wait(lambda s: s["text"] == "文 x汉 新")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_selection_redo_from_empty_and_after_refinement(self):
        def launch(home):
            (home / "src.txt").write_text("甲 id_a id_b\nid_c\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "id_.", "--path", "src.txt"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\x1bOS")
            original = self.pty.wait(lambda s: s["multi"] == ["id_a", "id_b", "id_c"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: not s["multi"])
            self.pty.send(" xY")
            self.pty.wait(lambda s: s["multi"] == original["multi"])
            self.pty.send(" xE^id_\\zs.\\+\r")
            refined = self.pty.wait(lambda s: s["multi"] == ["a", "b", "c"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == original["multi"])
            self.pty.send(" xY")
            result = self.pty.wait(lambda s: s["multi"] == refined["multi"])
            for key in ("line", "col", "modified", "text", "exported", "local"):
                self.assertEqual(result[key], refined[key], key)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_line_filter_align_and_reselect_multiple_fields(self):
        before = ["title=x;0", "a=x;1", "long=xxx;2", "中=x;3", "footer=x;4"]

        def launch(home):
            (home / "rows.txt").write_text("\n".join(before) + "\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "[=;]", "--path", "rows.txt",
                    "--lines", "2:", "--exclude-lines", "5"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["argc"], start["line"], start["col"]), (6, 2, 2))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["=", ";"] * 3)
            self.pty.send(" x=")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == "a   =x  ;1")
            self.pty.send(" x.")
            self.pty.wait(lambda s: s["multi"] == ["=", ";"] * 3)
            self.pty.send(":SimpleMultiReplace |\r")
            self.pty.wait(lambda s: s["text"] == "a   |x  |1" and not s["multi"])
            for line, text in [(1, before[0]), (3, "long|xxx|2"), (4, "中  |x  |3"), (5, before[4])]:
                self.pty.send(f"{line}G")
                self.pty.wait(lambda s: s["text"] == text)
            self.pty.send("uu")
            self.pty.wait(lambda s: not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_saved_search_review_keeps_literal_tilde_and_bom_byte_positions(self):
        cli = terminal_drag.ROOT / "utils/jvide"
        for name, ending in (("~审阅 #$[3]:7", "\r"), ("~root", "\r\nend\r\n")):
            def launch(home):
                (home / name).write_bytes(("\ufeff中文 id id" + ending).encode())
                data = subprocess.check_output([cli, "--grep", "id", "--path", name, "--print-review"],
                                               cwd=home, timeout=10)
                (home / "review").write_bytes(data)
                return [cli, "--review-from", "review"]

            with self.subTest(ending=ending), self.pty.editor("forge", self.setup + self.multi, launch=launch,
                                                             VIMRC_SKIP_PLUGINS="") as start:
                self.assertEqual((start["argc"], start["col"]), (2, 8))
                self.pty.send(" ba\x1bOS")
                self.pty.wait(lambda s: s["multi"] == ["id", "id"])
                self.pty.send(" xtx_{col}\r")
                self.pty.wait(lambda s: s["text"] == "中文 x_8 x_11")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_saved_search_review_sorts_rows_by_selected_column_and_reselects(self):
        before = ["甲=apple,x10;A", "乙=梨,x2;B", "丙=banana,x02;C"]

        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "表:1").write_text("\n".join(before) + "\n")
            data = subprocess.check_output([cli, "--grep", "[^=,;]+", "--path", "表:1", "--print-review"],
                                           cwd=home, timeout=10)
            (home / "review.json").write_bytes(data)
            return [cli, "--review-from", "review.json"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual(start["argc"], 12)
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: len(s["multi"]) == 12)
            self.pty.send(":SimpleMultiSlice line 2:\r")
            self.pty.wait(lambda s: s["multi"] == ["apple", "x10", "A", "梨", "x2", "B", "banana", "x02", "C"])
            self.pty.send(" xb2 natural\r")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == "甲=梨,x2;B")
            self.pty.send(" x.")
            self.pty.wait(lambda s: s["multi"] == ["梨", "x2", "B", "banana", "x02", "C", "apple", "x10", "A"])
            self.pty.send(" xB-2 natural\r")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == before[0])
            self.pty.send("G")
            self.pty.wait(lambda s: s["text"] == before[2])
            self.pty.send("u2G")
            self.pty.wait(lambda s: s["text"] == "乙=banana,x02;C")
            self.pty.send("ugg")
            self.pty.wait(lambda s: not s["modified"] and s["text"] == before[0])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_merged_review_selects_unique_rows_without_editing_originals(self):
        before = ["甲=apple,A;1", "乙=梨,B;2", "丙=banana,A;3"]

        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "数据:1").write_text("\n".join(before) + "\n")
            for page, lines in [("first", "1:2"), ("second", "2:3")]:
                data = subprocess.check_output([cli, "--grep", "[^=,;]+", "--path", "数据:1", "--lines",
                                                lines, "--print-review"], cwd=home, timeout=10)
                (home / page).write_bytes(data)
            return [cli, "--review-from", "first", "--review-from", "second", "--unique-items"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual(start["argc"], 12)
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: len(s["multi"]) == 12)
            self.pty.send(":SimpleMultiSlice line 2:\r")
            fields = ["apple", "A", "1", "梨", "B", "2", "banana", "A", "3"]
            self.pty.wait(lambda s: s["multi"] == fields)
            self.pty.send(" xz2\r")
            self.pty.wait(lambda s: s["multi"] == fields[:6] and not s["modified"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == fields)
            self.pty.send(" xZ-2\r")
            self.pty.wait(lambda s: s["multi"] == fields[3:] and not s["modified"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == fields and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_compare_feeds_repeated_rows_and_text_selections(self):
        before = ["甲=apple,A;1", "乙=梨,B;2", "丙=banana,A;3", "丁=extra,C;4"]

        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "数据:1").write_text("\n".join(before) + "\n")
            for page, pattern in [("fields", "[^=,;]+"), ("keep", "^[甲乙丙]")]:
                data = subprocess.check_output([cli, "--grep", pattern, "--path", "数据:1", "--print-review"],
                                               cwd=home, timeout=10)
                (home / page).write_bytes(data)
            return [cli, "--review-from", "fields", "--review-from", "keep", "--review-op", "intersect",
                    "--compare-by", "line", "--unique-by", "position"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual(start["argc"], 12)
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: len(s["multi"]) == 12)
            self.pty.send(":SimpleMultiSlice line 2:\r")
            fields = ["apple", "A", "1", "梨", "B", "2", "banana", "A", "3"]
            self.pty.wait(lambda s: s["multi"] == fields)
            self.pty.send(" xm2\r")
            self.pty.wait(lambda s: s["multi"] == fields[:3] + fields[6:])
            self.pty.send(" xU xM-2\r")
            self.pty.wait(lambda s: s["multi"] == fields[3:6])
            self.pty.send(" xU x1")
            self.pty.wait(lambda s: s["multi"] == [x for x in fields if x != "A"])
            self.pty.send(" xU x2")
            self.pty.wait(lambda s: s["multi"] == ["A", "A"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == fields and not s["modified"])
            self.pty.send(" xY:SimpleMultiReplace 子\r")
            self.pty.wait(lambda s: s["text"] == "甲=apple,子;1")
            self.pty.send("3G")
            self.pty.wait(lambda s: s["text"] == "丙=banana,子;3")
            self.pty.send("u")
            self.pty.wait(lambda s: not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_slice_to_grouped_row_selection_and_undo(self):
        before = ["甲=apple,A;1", "乙=梨,B;2", "丙=banana,A;3"]

        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "数据:1").write_text("\n".join(before) + "\n")
            data = subprocess.check_output([cli, "--grep", "[^=,;]+", "--path", "数据:1", "--print-review"],
                                           cwd=home, timeout=10)
            (home / "fields").write_bytes(data)
            return [cli, "--review-from", "fields", "--slice-by", "line", "--slice", "2:"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual(start["argc"], 9)
            fields = ["apple", "A", "1", "梨", "B", "2", "banana", "A", "3"]
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == fields)
            self.pty.send(" x/2 2\r")
            self.pty.wait(lambda s: s["multi"] == fields[-3:] and not s["modified"])
            self.pty.send(" xU x?2 2\r")
            self.pty.wait(lambda s: s["multi"] == fields[:6])
            self.pty.send(" xU xivalue 2\r")
            self.pty.wait(lambda s: s["multi"] == ["A"])
            self.pty.send(":SimpleMultiReplace 子\r3G")
            self.pty.wait(lambda s: s["text"] == "丙=banana,子;3" and s["modified"])
            self.pty.send("gg")
            self.pty.wait(lambda s: s["text"] == before[0])
            self.pty.send("u3G")
            self.pty.wait(lambda s: s["text"] == before[2] and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_group_size_to_count_rows_action_and_undo(self):
        # The isolated A would change the key's count if it survived the CLI filter.
        before = ["A,苹果", "A", "B,桃", "A,梨", "C,青", "C,紫", "C,红"]

        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "颜色 水果.csv").write_text("\n".join(before) + "\n")
            data = subprocess.check_output([cli, "--grep", "[^,]+", "--path", "颜色 水果.csv", "--print-review"],
                                           cwd=home, timeout=10)
            (home / "fields").write_bytes(data)
            return [cli, "--review-from", "fields", "--group-by", "line", "--group-size", "2:"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            fields = ["A", "苹果", "B", "桃", "A", "梨", "C", "青", "C", "紫", "C", "红"]
            pair = ["A", "苹果", "A", "梨"]
            self.assertEqual(start["argc"], len(fields))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == fields)
            self.pty.send(":VimrcAction simple_multi_count_rows\r2 1\r")
            self.pty.wait(lambda s: s["multi"] == pair and not s["modified"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == fields)
            self.pty.send(" xY")
            self.pty.wait(lambda s: s["multi"] == pair and not s["modified"])
            self.pty.send(":SimpleMultiTemplate [{text}]\r4G")
            self.pty.wait(lambda s: s["text"] == "[A],[梨]" and s["modified"])
            self.pty.send("2G")
            self.pty.wait(lambda s: s["text"] == before[1])
            self.pty.send("ugg")
            self.pty.wait(lambda s: s["text"] == before[0] and not s["modified"])

    def test_transpose_selected_columns_reselect_inverse_and_undo(self):
        before = ["甲=apple,猫;003", "乙=β,🍀;end"]
        setup = self.setup + self.multi + f"\ncall writefile({before!r}, 'table.txt')\n"
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":edit table.txt\r:SimpleMultiSearch [^=,;]\\+\r:SimpleMultiSlice line 2:\r")
            self.pty.wait(lambda s: s["multi"] == ["apple", "猫", "003", "β", "🍀", "end"])
            self.pty.send(" xv")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == "甲=apple,β;猫")
            self.pty.send(" x.")
            self.pty.wait(lambda s: s["multi"] == ["apple", "β", "猫", "🍀", "003", "end"])
            self.pty.send(" xV")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == before[0])
            self.pty.send("G")
            self.pty.wait(lambda s: s["text"] == before[1])
            self.pty.send("uG")
            self.pty.wait(lambda s: s["text"] == "乙=🍀,003;end")
            self.pty.send("ugg")
            self.pty.wait(lambda s: not s["modified"] and s["text"] == before[0])

    def test_selection_align_end_preserves_unselected_delimiters(self):
        setup = self.setup + self.multi + "\ncall writefile(['a,1,2', 'b,30,400'], 'values.csv')\n"
        with self.pty.editor("forge", setup, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":edit values.csv\r:SimpleMultiSearch \\d\\+\r")
            self.pty.wait(lambda s: s["multi"] == ["1", "2", "30", "400"])
            self.pty.send(" x>")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == "a, 1,  2")
            self.pty.send(" x.")
            self.pty.wait(lambda s: s["multi"] == ["1", "2", "30", "400"])
            self.pty.send(" xcu")
            self.pty.wait(lambda s: not s["modified"] and s["text"] == "a,1,2")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_per_file_page_reselects_changed_widths_for_a_second_edit(self):
        initial = "中 v0 | v100, v2 | v8"

        def launch(home):
            (home / "versions.txt").write_text(initial + "\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "v[0-9]+", "--path", "versions.txt",
                    "--skip-per-file", "1", "--limit-per-file", "2"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["argc"], start["col"]), (2, 10))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["v100", "v2"])
            self.pty.send(":SimpleMultiSort natural\r")
            sorted_line = "中 v0 | v2, v100 | v8"
            self.pty.wait(lambda s: not s["multi"] and s["text"] == sorted_line)
            self.pty.send(" x.")
            self.pty.wait(lambda s: s["multi"] == ["v2", "v100"])
            self.pty.send(" xt{i}_{col}_{text}\r")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == "中 v0 | 1_10_v2, 2_14_v100 | v8")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == sorted_line)
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == initial and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_print_paths_to_line_aware_template_keeps_original_byte_columns(self):
        initial = "中文 id id"

        def launch(home):
            name = "client [1]:3"
            (home / name).write_text(initial + "\nid\n")
            (home / "skip.py").write_text("id\n")
            cli = terminal_drag.ROOT / "utils/jvide"
            paths = subprocess.check_output([cli, "--grep", "中文", "--glob", "client*", "--print-paths", "-0"],
                                            cwd=home, timeout=10)
            self.assertEqual(paths, os.fsencode(name) + b"\0")
            (home / "scope").write_bytes(paths)
            return [cli, "--grep", "id", "--paths-from", "scope", "-0"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["name"], start["argc"]), ("client [1]:3", 3))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["id"] * 3)
            self.pty.send(" xt{text}_{line:2}_{col}_{i}")
            preview = self.pty.wait(lambda s: "2 + id_02_1_1" in s["multi_preview"])
            first = "中文 id_01_8_1 id_01_11_2"
            self.assertIn("1 + " + first, preview["multi_preview"])
            self.assertFalse(preview["modified"])
            self.pty.send("\r")
            self.pty.wait(lambda s: not s["multi"] and s["text"] == first)
            self.pty.send("G")
            self.pty.wait(lambda s: s["text"] == "id_02_1_1")
            self.pty.send("u")
            self.pty.wait(lambda s: not s["modified"] and not s["multi_preview"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_export_summary_to_group_template_preserves_original_fields(self):
        def launch(home):
            (home / "中文.txt").write_text("甲 A\nskip\n乙 A\n丙 B\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "[甲乙丙AB]", "--path", "中文.txt"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\x1bOR\x1b[19~")
            view = self.pty.wait(lambda s: "导出概览" in s.get("title", ""))
            self.assertIn("起始位置  6 处", view["args"])
            self.assertIn("重复行    3 行", view["args"])
            self.assertIn("精确匹配  6 项", view["args"])
            self.pty.send("\r\x1bOS")
            fields = ["甲", "A", "乙", "A", "丙", "B"]
            self.pty.wait(lambda s: s["multi"] == fields)
            template = "{row:2}-{field:1}-{text}-{occurrence}/{count}"
            self.pty.send(" xt" + template)
            preview = self.pty.wait(lambda s: "3 + 02-乙-乙-1/1 02-乙-A-2/2" in s["multi_preview"])
            self.assertIn("1 + 01-甲-甲-1/1 01-甲-A-1/2", preview["multi_preview"])
            self.assertFalse(preview["modified"])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["multi_preview"] and s["multi"] == fields)
            self.pty.send(" xt" + template + "\r3G")
            self.pty.wait(lambda s: s["text"] == "02-乙-乙-1/1 02-乙-A-2/2" and not s["multi"])
            self.pty.send(" x.")
            self.pty.wait(lambda s: s["multi"][-1:] == ["03-丙-B-1/1"])
            self.pty.send(" xcu3G")
            self.pty.wait(lambda s: s["text"] == "乙 A" and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_template_previews_selected_path_list_hits_and_undoes_in_one_step(self):
        initial = "中 COST fee"

        def launch(home):
            (home / "client [1].py").write_text(initial + "\nfee\n")
            (home / "skip.py").write_text("COST fee\n")
            (home / "scope").write_bytes(b"client [1].py\0")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "COST|fee", "--paths-from", "scope", "-0"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["name"], start["argc"]), ("client [1].py", 3))
            self.pty.send(" ba\t\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["COST", "fee", "fee"])
            self.pty.send(" xtid_{n:2:7:-2}_{text}")
            preview = self.pty.wait(lambda s: "2 + id_03_fee" in s.get("multi_preview", []))
            self.assertIn("1 + 中 id_07_COST id_05_fee", preview["multi_preview"])
            self.assertEqual((preview["text"], preview["modified"]), (initial, False))
            self.pty.send("\x1b")
            cancelled = self.pty.wait(lambda s: not s["multi_preview"])
            self.assertEqual(cancelled["multi"], ["COST", "fee", "fee"])
            self.pty.send(" xtid_{n:2:7:-2}_{text}\r")
            self.pty.wait(lambda s: s["text"] == "中 id_07_COST id_05_fee" and not s["multi"])
            self.pty.send("G")
            self.pty.wait(lambda s: s["text"] == "id_03_fee")
            self.pty.send("u")
            self.pty.wait(lambda s: not s["modified"] and not s["multi_preview"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_lines_promote_only_mapped_staged_matches_and_preserve_case(self):
        name = "中文 [1].py"
        text = "中文 HTTP http Http hTtP HTTP2"
        staged = f"HTTP unchanged\ncontext\n{text}\nlast\n"
        disk = "http unstaged\n" + staged

        def launch(home):
            self.git(home, "init", "-q")
            (home / name).write_text("HTTP unchanged\ncontext\nold\nlast\n")
            self.git(home, "add", "--", name)
            self.git(home, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
                     "commit", "--no-gpg-sign", "-qm", "base")
            (home / name).write_text(staged)
            self.git(home, "add", "--", name)
            (home / name).write_text(disk)
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "http", "--ignore-case", "--word-regexp",
                    "--changed-lines", "--staged", "--type", "py"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["argc"], start["line"], start["col"]), (4, 4, 8))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["HTTP", "http", "Http", "hTtP"])
            self.pty.send(":SimpleMultiReplace! proxy\r")
            self.pty.wait(lambda s: s["modified"] and s["text"] == "中文 PROXY proxy Proxy proxy HTTP2")
            self.pty.send("u")
            undo = self.pty.wait(lambda s: s["text"] == text and not s["modified"])
            self.assertEqual((undo["exported"], undo["local"]), ([], []))
            self.assertEqual((self.pty.state.parent / name).read_text(), disk)
            index = subprocess.check_output(["git", "show", ":" + name], cwd=self.pty.state.parent,
                                            env={"PATH": os.environ["PATH"], "HOME": str(self.pty.state.parent)},
                                            text=True, timeout=10)
            self.assertEqual(index, staged)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_scoped_grep_substitutes_captures_only_inside_selected_words(self):
        initial = "中文 api_read api_write api_2 api_read2"

        def launch(home):
            (home / "src" / "库").mkdir(parents=True)
            for name in ["other.py", "src/库/client.py", "src/test_api.py", "src/lib.rs"]:
                (home / name).write_text(initial + "\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "api_[a-z]+", "--word-regexp",
                    "--glob", "src/**/*.py", "--exclude-glob", "test_*"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["argc"], start["name"], start["col"]), (2, "client.py", 8))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["api_read", "api_write"])
            self.pty.send(r":SimpleMultiSubstitute /^api_\(.*\)$/client_\1/" + "\r")
            self.pty.wait(lambda s: s["modified"] and s["text"] == "中文 client_read client_write api_2 api_read2")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == initial and not s["modified"])

    @staticmethod
    def direct_hits(home):
        (home / "start.py").write_text("TODO outside\n")
        (home / "源码 [1].py").write_bytes("中文 TODO + FIXME\r\n\tTODO next\r\n".encode())
        payload = subprocess.check_output(
            ["rg", "--no-config", "--json", "--sort=path", "TODO|FIXME", "start.py", "源码 [1].py"],
            cwd=home, timeout=10)
        (home / "hits.json").write_bytes(payload)
        return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "hits.json"]

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_changed_file_matches_refine_and_undo_in_the_workbench(self):
        initial = "中文 api_read api_write api_2"

        def launch(home):
            self.git(home, "init", "-q")
            for name in ("client.py", "unchanged.py"):
                (home / name).write_text(initial + "\nold\n")
            self.git(home, "add", "--", "client.py", "unchanged.py")
            self.git(home, "-c", "user.name=Fixture", "-c", "user.email=fixture@example.org",
                     "commit", "--no-gpg-sign", "-qm", "base")
            (home / "client.py").write_text(initial + "\nnew\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "api_[a-z]+", "--word-regexp",
                    "--changed-files", "--glob", "*.py"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual((start["argc"], start["name"], start["col"]), (2, "client.py", 8))
            self.pty.send(" ba\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["api_read", "api_write"])
            self.pty.send(" xS_\r")
            self.pty.wait(lambda s: s["multi"] == ["api", "read", "api", "write"])
            self.pty.send(" xU")
            self.pty.wait(lambda s: s["multi"] == ["api_read", "api_write"])
            self.pty.send(r" xE^api_\zs\w\+$" + "\r")
            self.pty.wait(lambda s: s["multi"] == ["read", "write"])
            self.pty.send(":SimpleMultiTransform upper\r")
            self.pty.wait(lambda s: s["modified"] and s["text"] == "中文 api_READ api_WRITE api_2")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == initial and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_direct_multi_opens_focused_file_without_overwriting_result_lists(self):
        lists = """
call setqflist([{'filename':'other', 'lnum':3, 'col':1, 'text':'retain'}])
call setloclist(0, [{'filename':'text', 'lnum':2, 'col':4, 'text':'keep'}])
"""
        with self.pty.editor("forge", self.setup + self.multi + lists, launch=self.direct_hits,
                             VIMRC_SKIP_PLUGINS="") as start:
            self.assertEqual(start["name"], "start.py")
            self.pty.send(" ba\t\t")
            menu = self.pty.wait(lambda s: s.get("selected") == 3 and "F4 直接多选" in s["title"])
            self.click_title(menu, "直接多选")
            selected = self.pty.wait(lambda s: s["multi"] == ["TODO", "FIXME", "TODO"])
            self.assertEqual((selected["index"], selected["name"], selected["col"]), (2, "源码 [1].py", 15))
            self.assertFalse(selected["modified"])
            self.assertEqual(selected["exported"], [["other", 3, 1]])
            self.assertEqual(selected["local"], [["text", 2, 4]])
            self.pty.send(":SimpleMultiReplace 新\r")
            self.pty.wait(lambda s: s["text"] == "中文 新 + 新")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == "中文 TODO + FIXME" and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_direct_multi_intersects_marks_and_code_filter_without_replacing_hidden_hits(self):
        def launch(home):
            (home / "file.py").write_text("TODO off\nTODO on FIXME\nTODO only\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "TODO", "--grep", "FIXME", "--type", "py"]

        with self.pty.editor("anvil", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba\x04\t\t\x04\x0aon\x1bOS")
            result = self.pty.wait(lambda s: s["multi"] == ["FIXME"])
            self.assertEqual((result["line"], result["col"]), (2, 9))
            self.assertEqual(result["pending"], start["pending"])
            self.assertEqual((result["exported"], result["local"]), ([], []))
            self.pty.send(":SimpleMultiReplace done\r")
            self.pty.wait(lambda s: s["text"] == "TODO on done")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_direct_multi_rejects_stale_other_file_and_absent_marks_before_opening_it(self):
        with self.pty.editor("ember", self.setup + self.multi, launch=self.direct_hits, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba\x04\t\x1bOS")
            blocked = self.pty.wait(lambda s: "没有标记" in s.get("title", ""))
            self.assertTrue(blocked["args"][0].startswith("*"))
            (self.pty.state.parent / "源码 [1].py").write_text("中文 TODO + FIXED\n")
            self.pty.send("\x04\x1bOS\x11")
            stale = self.pty.wait(lambda s: "匹配行已变化" in s.get("title", ""))
            for key in ("name", "index", "pending", "exported", "multi", "modified"):
                self.assertEqual(stale[key], start[key], key)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_hidden_grep_matches_remain_navigable_but_private(self):
        def launch(home):
            (home / ".hidden.py").write_text("TODO\n中文 TODO\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "TODO", "--type", "py", "--hidden"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\t\x1bOS")
            blocked = self.pty.wait(lambda s: "隐藏或受保护路径" in s.get("title", ""))
            self.assertEqual((blocked["multi"], blocked["exported"], blocked["selected"]), ([], [], 2))
            self.pty.send("\x1b\x1bOR\x11")
            self.pty.wait(lambda s: "不支持批选" in s.get("title", "") and s["seq"] > blocked["seq"])
            self.pty.send("\r")
            result = self.pty.wait(lambda s: s["index"] == 1 and not s["popups"])
            self.assertEqual((result["name"], result["line"], result["col"]), (".hidden.py", 2, 8))
            self.assertEqual((result["multi"], result["exported"], result["modified"]), ([], [], False))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_direct_multi_keeps_picker_on_readonly_target(self):
        with self.pty.editor("anvil", self.setup + self.multi, launch=self.direct_hits, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(":call bufload(bufnr(argv(1)))\r:call setbufvar(bufnr(argv(1)), '&readonly', 1)\r")
            self.pty.send(" ba\t\x1bOS")
            blocked = self.pty.wait(lambda s: "只读" in s.get("title", ""))
            self.assertEqual((blocked["index"], blocked["name"], blocked["pending"]),
                             (0, "start.py", start["pending"]))
            self.pty.send("\x1b\x1b")
            self.pty.wait(lambda s: not s["popups"] and not s["multi"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_direct_multi_rejects_overlapping_json_events_before_consuming_argument(self):
        def launch(home):
            (home / "a.py").write_text("First TODO\n")
            (home / "b.py").write_text("中文 TODO plus TODO\n")
            events = [subprocess.check_output(["rg", "--no-config", "--json", pattern, path],
                                              cwd=home, timeout=10)
                      for pattern, path in [("TODO", "a.py"), ("ODO", "b.py"), ("TODO", "b.py")]]
            (home / "combined.jsonl").write_bytes(b"".join(events))
            return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "combined.jsonl"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(":SimpleMultiSearch First\r")
            self.pty.wait(lambda s: s["multi"] == ["First"])
            self.pty.send(" ba\t\x1bOS")
            blocked = self.pty.wait(lambda s: "重叠" in s.get("title", ""))
            self.assertEqual((blocked["index"], blocked["name"], blocked["pending"], blocked["multi"]),
                             (0, "a.py", start["pending"], ["First"]))
            self.pty.send("\x04\t\t\t\x04\x1bOS")
            chosen = self.pty.wait(lambda s: s["multi"] == ["ODO", "TODO"])
            self.assertEqual((chosen["index"], chosen["name"], chosen["col"]), (4, "b.py", 18))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_direct_multi_preserves_prior_selections_on_unsupported_and_oversized_ranges(self):
        with self.pty.editor("aether", self.setup + self.multi, launch=self.multiline, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":SimpleMultiSearch head\r")
            self.pty.wait(lambda s: s["multi"] == ["head"])
            self.pty.send(" ba\x1bOS")
            invalid = self.pty.wait(lambda s: "非空单行" in s.get("title", ""))
            self.assertEqual(invalid["multi"], ["head"])
        with self.pty.editor("frost", self.setup + self.multi + "\nlet g:simplemulti_max_selections=1\n",
                             launch=self.direct_hits, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(":argument 2\r:SimpleMultiSearch FIXME\r")
            self.pty.wait(lambda s: s["multi"] == ["FIXME"])
            self.pty.send(" ba\x1bOS")
            capped = self.pty.wait(lambda s: "多选上限 1" in s.get("title", ""))
            self.assertEqual(capped["multi"], ["FIXME"])
            self.pty.send("\x04\x1bOS")
            self.pty.wait(lambda s: s["multi"] == ["TODO"] and not s["popups"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_direct_multi_checks_limit_before_switch_and_loads_plugin_on_demand(self):
        with self.pty.editor("forge", self.setup + "\nlet g:simplemulti_max_selections=1\n",
                             launch=self.direct_hits, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba\t\x1bOS")
            capped = self.pty.wait(lambda s: "多选上限 1" in s.get("title", ""))
            self.assertEqual((capped["index"], capped["name"], capped["pending"]),
                             (0, "start.py", start["pending"]))
            self.pty.send("\t\x04\x1bOS")
            self.pty.wait(lambda s: s["name"] == "源码 [1].py" and not s["popups"])
            self.pty.send(":SimpleMultiReplace done\r")
            self.pty.wait(lambda s: s["text"] == "中文 TODO + done")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_argument_mark_history_unique_keeps_hidden_hits_and_first_byte(self):
        def launch(home):
            (home / "hits.txt").write_text("中 hit hit\nother hit hit\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "hit", "--path", "hits.txt"]

        unique, undo, redo = "\x1b[17;2~", "\x1b[20;2~", "\x1b[21;2~"
        with self.pty.editor("ember", self.setup + self.multi, launch=launch):
            self.pty.send(" ba\x1bOR\x0a中\x12\t")
            before = self.pty.wait(lambda s: s.get("selected") == 2 and "仅标记 4" in s["title"])
            self.pty.send(unique)
            self.pty.wait(lambda s: s["args"] == before["args"][:1] and "仅标记 3" in s["title"])
            self.pty.send(undo)
            self.pty.wait(lambda s: s["args"] == before["args"])
            self.pty.send(redo + "\x0a\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual(result["ranges"], [[5, 8, 1, "中 hit hit"], [7, 10, 2, "other hit hit"],
                                               [11, 14, 2, "other hit hit"]])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_argument_repeated_lines_and_singles_preserve_hidden_marks(self):
        def launch(home):
            (home / "hits.txt").write_text("中 hit hit\n中 hit\nother hit\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "hit", "--path", "hits.txt"]

        repeated, single = "\x1b[1;2Q", "\x1b[1;2R"
        undo, redo = "\x1b[20;2~", "\x1b[21;2~"
        with self.pty.editor("ember", self.setup + self.multi, launch=launch):
            self.pty.send(" ba\x1bOR\x0a中\x12\t\t")
            before = self.pty.wait(lambda s: s.get("selected") == 3 and "仅标记 4" in s["title"])
            self.pty.send(repeated)
            self.pty.wait(lambda s: s["args"] == before["args"][:2] and "仅标记 3" in s["title"])
            self.pty.send(single)
            self.pty.wait(lambda s: "没有只出现一次" in s.get("title", ""))
            self.pty.send(undo + single)
            self.pty.wait(lambda s: s["args"] == before["args"][2:] and "仅标记 2" in s["title"])
            self.pty.send(undo)
            self.pty.wait(lambda s: s["args"] == before["args"])
            self.pty.send(redo + "\x0a\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual(result["ranges"], [[5, 8, 2, "中 hit"], [7, 10, 3, "other hit"]])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_argument_group_size_filters_whole_lines_and_retains_hidden_hits(self):
        def launch(home):
            (home / "hits.txt").write_text("中 hit hit\n中 hit\n中 hit hit hit\nother hit\n")
            (home / "skip.txt").write_text("hit\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "hit", "--glob", "*.txt",
                    "--group-by", "file", "--group-size", "7"]

        key, undo, redo = "\x1b[18~", "\x1b[20;2~", "\x1b[21;2~"
        with self.pty.editor("forge", self.setup + self.multi, launch=launch) as start:
            self.assertEqual((start["argc"], start["name"]), (7, "hits.txt"))
            self.pty.send(" ba\x1bOR\x0a中\x12")
            all_hits = self.pty.wait(lambda s: len(s["args"]) == 6 and "仅标记 7" in s["title"])
            self.pty.send(key + "line #2:1\r")
            bad = self.pty.wait(lambda s: "正整数次数" in s.get("title", ""))
            self.assertEqual(bad["args"], all_hits["args"])
            self.pty.send(key + "position #2:\r")
            self.pty.wait(lambda s: "没有符合次数" in s.get("title", ""))
            self.pty.send(key + "line #2\r")
            self.pty.wait(lambda s: s["args"] == all_hits["args"][:2] and "仅标记 3" in s["title"])
            self.pty.send("\x1b[19~")
            summary = self.pty.wait(lambda s: "导出概览" in s.get("title", ""))
            self.assertEqual(summary["args"][:2], ["已标记    3 项", "其中隐藏  1 项"])
            self.pty.send("\r" + undo + key + "!line #:2\r")
            self.pty.wait(lambda s: s["args"] == all_hits["args"][-3:] and "仅标记 4" in s["title"])
            self.pty.send(undo)
            self.pty.wait(lambda s: s["args"] == all_hits["args"])
            self.pty.send(redo + "\x0a\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 4 and not s["popups"])
            self.assertEqual(result["ranges"], [[5, 8, 3, "中 hit hit hit"], [9, 12, 3, "中 hit hit hit"],
                                                 [13, 16, 3, "中 hit hit hit"], [7, 10, 4, "other hit"]])
            self.assertEqual(result["pending"], start["pending"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_argument_slice_preserves_hidden_hits_and_exact_ranges(self):
        def launch(home):
            (home / "hits.txt").write_text("中 hit hit\n中 hit\nother hit\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "hit", "--path", "hits.txt"]

        key, undo, redo = "\x1b[18~", "\x1b[20;2~", "\x1b[21;2~"
        with self.pty.editor("ember", self.setup + self.multi, launch=launch):
            self.pty.send(" ba" + key)
            self.pty.wait(lambda s: "请先标记" in s.get("title", ""))
            self.pty.send("\x1bOR\x0a中\x12")
            before = self.pty.wait(lambda s: len(s["args"]) == 3 and "仅标记 4" in s["title"])
            self.pty.send(key + "position 2\r")
            self.pty.wait(lambda s: "没有符合位置" in s.get("title", ""))
            self.pty.send(key + "line 2\r")
            self.pty.wait(lambda s: s["args"] == before["args"][1:2] and "仅标记 2" in s["title"])
            self.pty.send(undo)
            self.pty.wait(lambda s: s["args"] == before["args"])
            self.pty.send(key + "!file 1\r")
            self.pty.wait(lambda s: s["args"] == before["args"][1:] and "仅标记 3" in s["title"])
            self.pty.send(undo + key + "2\x1b" + redo + "\x0a\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual(result["ranges"], [[9, 12, 1, "中 hit hit"], [5, 8, 2, "中 hit"], [7, 10, 3, "other hit"]])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_argument_mark_history_rechecks_exact_batch_before_redo(self):
        text = "中 hit hit\nother hit\n"

        def launch(home):
            (home / "hits.txt").write_text(text)
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "hit", "--path", "hits.txt"]

        undo, redo, exact = "\x1b[20;2~", "\x1b[21;2~", "\x1bOR"
        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\x13" + exact)
            marked = self.pty.wait(lambda s: len(s["args"]) == 3 and all("原匹配" in r for r in s["args"]))
            self.pty.send(undo + "\x13" + undo)
            self.pty.wait(lambda s: s["args"] and not any(r.startswith("*") for r in s["args"]))
            self.pty.send("\x0aother" + redo)
            self.pty.wait(lambda s: len(s["args"]) == 1 and "已选 3" in s["title"])
            path = self.pty.state.parent / "hits.txt"
            path.write_text(text + "new\n")
            self.pty.send(redo)
            stale = self.pty.wait(lambda s: "内容已变化" in s.get("title", ""))
            self.assertEqual((stale["exported"], stale["local"]), ([], []))
            path.write_text(text)
            self.pty.send(redo + "\x0a")
            self.pty.wait(lambda s: s["args"] == marked["args"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual(result["ranges"], [[5, 8, 1, "中 hit hit"], [9, 12, 1, "中 hit hit"],
                                               [7, 10, 2, "other hit"]])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_exact_hits_export_into_multi_selection_and_undo(self):
        text = "\t中文 testID testID_ TestId 🌐"

        def launch(home):
            (home / "源码 [1].txt").write_text(text + "\nsecond TODO\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "testid", "--grep", "TODO",
                    "--ignore-case", "--word-regexp", "--path", "源码 [1].txt"]

        with self.pty.editor("forge", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS="") as start:
            self.pty.send(" ba")
            menu = self.pty.wait(lambda s: "F3 标原匹配" in s.get("title", ""))
            self.click_title(menu, "标原匹配")
            marks = self.pty.wait(lambda s: "已选 3" in s.get("title", ""))
            self.assertTrue(all("原匹配" in r for r in marks["args"]))
            self.pty.send("\t\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual(result["qfidx"], 2)
            self.assertEqual(result["ranges"], [[9, 15, 1, text], [24, 30, 1, text],
                                               [8, 12, 2, "second TODO"]])
            self.assertEqual(result["pending"], start["pending"])
            self.pty.send(":QFFilter 中文\r xg")
            self.pty.wait(lambda s: s["multi"] == ["testID", "TestId"])
            self.pty.send(":SimpleMultiReplace 新\r")
            self.pty.wait(lambda s: s["text"] == "\t中文 新 testID_ 新 🌐")
            self.pty.send("u")
            self.pty.wait(lambda s: s["text"] == text and not s["modified"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_exact_hits_reject_mixed_multiline_then_import_marked_subset_locally(self):
        def launch(home):
            (home / "hits.txt").write_bytes("head\r\n编 A汉\r\n文 x汉 x汉\r\nend".encode())
            return [terminal_drag.ROOT / "utils/jvide", "--grep", r"A汉\r?\n文|x汉", "--multiline",
                    "--path", "hits.txt"]

        with self.pty.editor("ember", self.setup + self.multi, launch=launch, VIMRC_SKIP_PLUGINS=""):
            self.pty.send(" ba\t\x04\x1bOR\x0b")
            blocked = self.pty.wait(lambda s: "非空单行" in s.get("title", ""))
            self.assertEqual([r.startswith("*") for r in blocked["args"]], [False, True, False])
            self.assertEqual(blocked["local"], [])
            self.pty.send("\x1b\t\x04\x12\x1bOR\x0b")
            result = self.pty.wait(lambda s: len(s["local"]) == 2)
            self.assertEqual(result["localranges"], [[5, 9, 3, "文 x汉 x汉"], [10, 14, 3, "文 x汉 x汉"]])
            self.assertEqual(result["exported"], [])
            self.pty.send(" xG")
            self.pty.wait(lambda s: s["multi"] == ["x汉", "x汉"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_exact_hits_never_split_combining_marks_or_joined_emoji(self):
        for word, combined in [("e", "e\u0301"), ("👨", "👨‍👩‍👦"), ("👦", "👨‍👩‍👦"), ("👍", "👍🏽")]:
            def launch(home):
                (home / "accent.txt").write_text(f"{word} {combined}\n")
                return [terminal_drag.ROOT / "utils/jvide", "--grep", word, "--path", "accent.txt"]

            with self.subTest(word=word), self.pty.editor("frost", self.setup + self.multi, launch=launch,
                                                          VIMRC_SKIP_PLUGINS=""):
                self.pty.send(" ba\x1bOR\x11")
                blocked = self.pty.wait(lambda s: "参数 2" in s.get("title", ""))
                self.assertFalse(any(r.startswith("*") for r in blocked["args"]))
                self.assertEqual(blocked["exported"], [])
                self.pty.send("\x1b\x13\x11")
                result = self.pty.wait(lambda s: len(s["ranges"]) == 2)
                self.assertTrue(all(r[:3] == [1, 0, 1] for r in result["ranges"]))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_exact_hits_budget_includes_hidden_results_and_preserves_prior_selection(self):
        def launch(home):
            for name in ("first", "second"):
                (home / name).write_text("xy " * 150 + "z" * 15000 + "\n")
            return [terminal_drag.ROOT / "utils/jvide", "--grep", "xy", "--path", "first", "--path", "second"]

        with self.pty.editor("forge", self.setup, launch=launch):
            self.pty.send(" bafirst\x1bOR")
            self.pty.wait(lambda s: "已选 150" in s.get("title", ""))
            self.pty.send("\x15second\x1bOR\x11")
            blocked = self.pty.wait(lambda s: "4 MiB" in s.get("title", ""))
            self.assertEqual(blocked["exported"], [])
            self.assertFalse(any(r.startswith("*") for r in blocked["args"]))
            self.pty.send("\x1b\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 150)
            self.assertTrue(all(item[0] == "first" for item in result["exported"]))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_rg_multiline_and_duplicate_hits_share_excerpts_but_keep_addresses(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.multiline) as start:
            self.pty.send(" ba\x0cHo")
            preview = self.pty.wait(lambda s: "选行 2–3" in s.get("peek_title", "") and "2:5" in s["peek_title"])
            self.assertEqual(preview["marked"], "A")
            self.pty.send("\x1b\x1b\x13\x19")
            copied = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertEqual([r.split()[-1] for r in copied["args"]], ["2–3", "3–3", "3–3"])
            self.assertEqual(copied["copied"], "`hits.txt:2-3`\n\n```\n编 A汉\n文 x汉 x汉\n```\n")
            self.pty.send("\t\t\x0c")
            last = self.pty.wait(lambda s: "选行 3–3" in s.get("peek_title", ""))
            self.assertIn("3:10", last["peek_title"])
            self.pty.send("\x1b\x1b\x0f\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual(exported["exported"], [["hits.txt", 1, 1]] * 3)
            self.assertEqual((exported["ends"], exported["qfidx"]), ([4] * 3, 3))
            self.assertEqual(exported["pending"], start["pending"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_rg_mixed_line_endings_validate_without_rewriting_source(self):
        original = b"one\r\ntwo\nlast"

        def launch(home):
            (home / "mixed.txt").write_bytes(original)
            payload = subprocess.check_output(["rg", "--no-config", "--json", "-U", r"one\r?\ntwo", "mixed.txt"],
                                              cwd=home, timeout=10)
            (home / "hits.json").write_bytes(payload)
            return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "hits.json"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x13\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 1)
            self.assertEqual(result["ends"], [2])
            self.assertEqual((self.pty.state.parent / "mixed.txt").read_bytes(), original)

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_code_filter_keeps_rg_byte_columns_duplicate_hits_and_preview(self):
        with self.pty.editor("frost", self.setup + self.excerpts, launch=self.multiline) as start:
            self.pty.send(" ba\x0a文 X汉")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3 and "X汉" in s["title"])
            self.assertTrue(all("x汉" in row for row in menu["args"]))
            self.pty.send("\t\t\x0c")
            preview = self.pty.wait(lambda s: "预览 3/3" in s.get("peek_title", ""))
            self.assertIn("3:10", preview["peek_title"])
            self.pty.send("\x1b\x11")
            exported = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual([r[1:] for r in exported["exported"]], [[2, 5], [3, 5], [3, 10]])
            self.assertEqual((exported["pending"], exported["qfidx"]), (start["pending"], 3))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_focus_word_keeps_duplicate_matches_and_unmark_restores_original_addresses(self):
        with self.pty.editor("forge", self.setup + self.excerpts, launch=self.multiline) as start:
            self.pty.send(" ba\x0ax汉 文\x1bOQ\x19")
            marked = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertEqual(len(marked["args"]), 3)
            self.assertTrue(all(row.endswith("命中 3:5") for row in marked["args"]))
            self.assertEqual(marked["copied"].count("文 x汉 x汉"), 1)
            self.assertNotIn("编 A汉", marked["copied"])
            self.pty.send("\x02\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertEqual([r[1:] for r in result["exported"]], [[2, 5], [3, 5], [3, 10]])
            self.assertEqual((result["ends"], result["pending"]), ([0, 0, 0], start["pending"]))

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_rg_copy_limit_applies_after_merging_automatic_ranges(self):
        def launch(home):
            (home / "many.txt").write_text("x" * 5000)
            payload = subprocess.check_output(["rg", "--no-config", "--json", "x", "many.txt"],
                                              cwd=home, timeout=10)
            (home / "hits.json").write_bytes(payload)
            return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "hits.json"]

        with self.pty.editor("forge", self.setup + self.excerpts, launch=launch) as start:
            self.assertEqual(start["argc"], 5000)
            self.pty.send(" ba\x0ax\x13\x19")
            copied = self.pty.wait(lambda s: "已复制 1 段" in s.get("title", ""))
            self.assertEqual(copied["copied"].count("x" * 5000), 1)
            self.assertTrue(all(r.startswith("*") for r in copied["args"]))
            self.assertEqual(copied["pending"], start["pending"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_rg_stale_match_aborts_preview_batch_copy_and_export(self):
        def launch(home):
            command = self.multiline(home)
            path = home / "hits.txt"
            path.write_bytes(path.read_bytes().replace(b"x", b"z"))
            return command

        with self.pty.editor("anvil", self.setup + self.excerpts, launch=launch):
            self.pty.send(" ba\x04\x0f\x19\x11")
            blocked = self.pty.wait(lambda s: "参数 1 匹配行已变化" in s.get("title", ""))
            self.assertEqual((blocked["copied"], blocked["exported"]), ("original", []))
            self.assertEqual([r.startswith("*") for r in blocked["args"]], [True, False, False])
            self.pty.send("\x1b\x0cHM")
            failed = self.pty.wait(lambda s: "匹配行已变化" in s.get("peek_title", ""))
            self.assertEqual(failed["copied"], "original")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required to generate the fixture")
    def test_rg_hits_survive_native_visits_and_do_not_leak_into_local_lists(self):
        def launch(home):
            (home / "hits.txt").write_text("head\nα user and user\nend\nuser\n")
            matches = subprocess.check_output(["rg", "--no-config", "--json", "user", "hits.txt"],
                                              cwd=home, timeout=10)
            (home / "hits.json").write_bytes(matches)
            return [terminal_drag.ROOT / "utils/jvide", "--rg-json", "hits.json"]

        with self.pty.editor("forge", self.setup, launch=launch):
            self.pty.send(":next\r:next\r ba")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertEqual(menu["pending"], {})
            self.assertEqual([row.split()[-1] for row in menu["args"]], ["2:4", "2:13", "4:1"])
            self.pty.send("\x10\r")
            hit = self.pty.wait(lambda s: not s["popups"] and s["index"] == 1)
            self.assertEqual((hit["line"], hit["col"]), (2, 13))
            self.pty.send(":arglocal\r ba")
            local = self.pty.wait(lambda s: len(s["args"]) == 3 and s["listid"] > 0)
            self.assertFalse(local["args"][0].endswith("2:4"))

    def test_local_list_split_and_tab(self):
        with self.pty.editor("xterm", self.setup):
            self.pty.send(":arglocal text other\r:JVideArgs oth\r")
            menu = self.pty.wait(lambda s: len(s["args"]) == 1)
            self.assertGreater(menu["listid"], 0)
            self.pty.send("\x16")
            split = self.pty.wait(lambda s: s["name"] == "other" and s["windows"] == 2)
            self.assertEqual((split["listid"], split["index"]), (menu["listid"], 1))
            self.pty.send(" batext\x0c:52:3\r\x14")
            tab = self.pty.wait(lambda s: s["name"] == "text" and s["tabs"] == 2)
            self.assertEqual((tab["index"], tab["line"], tab["col"]), (0, 52, 3))
            self.pty.send(":tabprevious\r")
            self.pty.wait(lambda s: s["name"] == "other" and not s["popups"])


if __name__ == "__main__":
    unittest.main()
