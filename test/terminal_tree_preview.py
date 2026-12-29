#!/usr/bin/env python3
"""Exercise tree-owned previews in terminal Vim with the real JVide daemon."""

import shutil
import subprocess
import unicodedata
import unittest

import terminal_drag


SETUP = r"""
execute 'set runtimepath^=' .. fnameescape(g:vimrc_root .. '/runtime')
let g:watch_status_links = 1
let g:jvide_daemon_path = g:vimrc_root .. '/target/release/jvide-daemon'
if !executable(g:jvide_daemon_path)
  let g:jvide_daemon_path = g:vimrc_root .. '/target/debug/jvide-daemon'
endif
let g:simpletree_daemon_path = g:jvide_daemon_path
let g:simpletree_terminal_ui = 1
let g:simpletree_persist_width = 0
runtime plugin/simpletree.vim
call mkdir('src/nested', 'p')
call writefile(['nested'], 'src/nested/other.txt')
call writefile(['cart', 'item 1', 'item 2'], 'src/cart.txt')
call writefile(['private'], 'src/cash.pem')
call writefile(['checkout', 'Item A', 'Item B', 'Item C'], 'src/checkout.txt')
"""


SHELL = SETUP + r"""
runtime plugin/simpleterminal.vim
set mousetime=0 shell=/bin/sh
autocmd User SimpleTerminalLocalShown let g:links = [popup_getpos(win_getid()), popup_getoptions(win_getid()).title]
call mkdir("src/quotes ' 报价 $(touch BAD)", 'p')
call mkdir('src/credentials/private', 'p')
"""


class TreePreview(unittest.TestCase):
    def setUp(self):
        self.pty = terminal_drag.Drag()

    def open_tree(self, *, buttons=False):
        self.pty.send(":edit src/cart.txt\r2G02l")
        source = self.pty.wait(lambda s: s["name"] == "cart.txt" and s["col"] == 3)
        self.pty.send(":SimpleTree\r")
        tree = self.pty.wait(lambda s: s["name"] == "SimpleTree" and "cart.txt" in s["text"])
        if buttons and not tree["key_input"]:
            self.skipTest("Tree buttons require KeyInputPre")
        self.assertEqual(tree["windows"], 2)
        self.assertEqual(tree["peers"][0][0], source["origin"])
        self.assertEqual(tree["peers"][0][-1], [2, 3])
        return tree

    def expect(self, name, title):
        state = self.pty.wait(lambda s: name in s["text"] and title in s.get("peek_title", ""))
        self.assertEqual((state["name"], state["windows"], state["popups"]), ("SimpleTree", 2, 1))
        self.assertEqual(state["peers"][0][-1], [2, 3])
        return state

    def button(self, state, label, *, popup=False):
        if popup:
            frame = state["peek_panel"]
            title, row, col = state["peek_title"], frame["line"], frame["col"] + 1
        else:
            title, row, col = state["bar"], state["last_row"] + 1, state["left"]
        before, caption, _ = title.rpartition(f"[{label}]")
        self.assertTrue(caption, title)
        # Target the second cell of the first wide character.
        x = col + 2 + sum(2 if unicodedata.east_asian_width(c) in "WF" else 1 for c in before)
        self.pty.mouse("down", row, x)
        self.pty.mouse("up", row, x)

    def test_tree_buttons_browse_return_and_open_across_hosts(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, SETUP):
                tree = self.open_tree(buttons=True)
                self.button(tree, "预览")
                first = self.expect("cart.txt", "[下个]")
                self.button(first, "下个", popup=True)
                second = self.expect("checkout.txt", "[返回]")
                self.assertEqual(second["peek_panel"]["line"], first["peek_panel"]["line"])
                self.button(second, "返回", popup=True)
                returned = self.pty.wait(lambda s: not s["popups"] and "[打开]" in s["bar"])
                self.assertIn("checkout.txt", returned["text"])
                self.assertEqual(returned["peers"], tree["peers"])
                self.assertEqual(returned["origin"], tree["origin"])
                self.button(returned, "打开")
                opened = self.pty.wait(lambda s: s["name"] == "checkout.txt")
                self.assertEqual((opened["origin"], opened["windows"]), (tree["peers"][0][0], 2))

    def test_tree_buttons_respect_width_paths_and_directories(self):
        setup = SETUP + """
call writefile(['sample'], 'src/lengthy [打开] 你好 [预览] 例子以及更多文字.txt')
set mousetime=0
"""
        with self.pty.editor("forge", setup):
            self.open_tree(buttons=True)
            self.pty.send(":vertical resize 19\r")
            slim = self.pty.wait(lambda s: s["separator"] == 20 and "[预览]" in s["bar"])
            self.assertNotIn("[打开]", slim["bar"])
            self.button(slim, "预览")
            first = self.expect("cart.txt", "[返回]")
            self.button(first, "返回", popup=True)
            self.pty.wait(lambda s: not s["popups"])
            self.pty.send(":vertical resize 26\r:call search('lengthy')\r")
            clipped = self.pty.wait(lambda s: "[路径]" in s["bar"])
            self.button(clipped, "路径")
            path = self.pty.wait(lambda s: "[收起]" in s["bar"] and s["popups"])
            self.button(path, "收起")
            self.pty.wait(lambda s: "[路径]" in s["bar"] and not s["popups"])
            self.pty.send(":call search('nested')\r")
            folder = self.pty.wait(lambda s: "[展开]" in s["bar"])
            self.button(folder, "展开")
            expanded = self.pty.wait(lambda s: "[折叠]" in s["bar"])
            self.button(expanded, "折叠")
            self.pty.wait(lambda s: "[展开]" in s["bar"])

    def test_tree_buttons_yield_to_drag_sensitive_names_and_personal_mappings(self):
        with self.pty.editor("ember", SETUP):
            tree = self.open_tree(buttons=True)
            row, col = tree["last_row"] + 1, tree["separator"] - 10
            self.pty.mouse("down", row, col)
            self.pty.mouse("drag", row, col - 2)
            self.pty.mouse("drag", row, col)
            self.pty.mouse("up", row, col)
            after = self.pty.wait(lambda s: s["seq"] > tree["seq"] + 3)
            self.assertFalse(after["popups"])
            self.pty.send(":call search('cash.pem')\r")
            private = self.pty.wait(lambda s: "cash.pem" in s["text"])
            self.assertNotIn("[预览]", private["bar"])
            self.pty.send(":call search('cart.txt')\r:nnoremap <buffer> <LeftRelease> <Nop>\r:redrawstatus\r")
            custom = self.pty.wait(lambda s: "P 预览" in s["bar"])
            self.assertNotIn("[打开]", custom["bar"])

    def test_tree_buttons_reject_file_retargeted_during_click(self):
        with self.pty.editor("anvil", SETUP):
            self.open_tree(buttons=True)
            self.pty.send(":call search('checkout.txt')\r")
            selected = self.pty.wait(lambda s: "checkout.txt" in s["text"] and "[打开]" in s["bar"])
            row, col = selected["last_row"] + 1, selected["separator"] - 5
            self.pty.mouse("down", row, col)
            down = self.pty.wait(lambda s: s["mouse"]["screencol"] == col)
            path = self.pty.state.parent / "src" / "checkout.txt"
            path.unlink()
            path.symlink_to("cart.txt")
            self.pty.mouse("up", row, col)
            result = self.pty.wait(lambda s: s["seq"] > down["seq"] + 3)
            for field in ("name", "origin", "windows", "peers"):
                self.assertEqual(result[field], selected[field])

    def test_directory_shell_starts_at_the_selection_and_returns_to_its_editor(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, SHELL):
                home = self.pty.state.parent
                tree = self.open_tree(buttons=True)
                editor = tree["peers"][0][0]
                self.pty.send(":call setbufline(winbufnr(t:simpletree_target_winid), 2, 'draft')\r"
                              ":call search('quotes')\r")
                selected = self.pty.wait(lambda s: "quotes" in s["text"] and "[终端]" in s["bar"])
                self.button(selected, "终端")
                shell = self.pty.wait(lambda s: s["mode"] == "t" and s["popups"] == 1)
                frame, title = shell["links"]
                self.assertIn("[导入报错]", title)
                self.assertIn("隐藏", title)
                self.pty.send('pwd > "$HOME/where"\r')
                self.pty.wait(lambda s: (home / "where").exists() and (home / "where").stat().st_size)
                self.assertEqual((home / "where").read_text().strip(), str(home / "src/quotes ' 报价 $(touch BAD)"))
                self.assertFalse(list(home.rglob("BAD")))
                row, col = frame["line"], frame["col"] + frame["width"] - 5
                self.pty.mouse("down", row, col)
                self.pty.mouse("up", row, col)
                back = self.pty.wait(lambda s: s["mode"] == "n" and not s["popups"])
                self.assertEqual((back["origin"], back["text"], back["modified"]), (editor, "draft", 1))
                self.assertEqual((back["line"], back["col"]), (2, 3))
                self.pty.send(":SimpleTerminalKill\r\x17h")
                returned = self.pty.wait(lambda s: s["origin"] == tree["origin"])
                self.assertEqual(returned["text"], selected["text"])
                self.assertEqual(returned["peers"], selected["peers"])

    def test_directory_shell_imports_relative_diagnostics_into_the_source_project(self):
        with self.pty.editor("frost", SHELL + "\nlet g:watch_arguments = 1\n"):
            tree = self.open_tree(buttons=True)
            self.pty.send(":call search('nested')\r")
            folder = self.pty.wait(lambda s: "nested" in s["text"] and "[终端]" in s["bar"])
            self.button(folder, "终端")
            shell = self.pty.wait(lambda s: s["mode"] == "t")
            frame, title = shell["links"]
            self.pty.send("echo 'other.txt:1:3: error: needs review'; : > ~/ready\r")
            self.pty.wait(lambda s: (self.pty.state.parent / "ready").exists())
            self.button({"peek_panel": frame, "peek_title": title}, "导入报错", popup=True)
            back = self.pty.wait(lambda s: s["exported"] and s["mode"] == "n")
            self.assertEqual(back["origin"], tree["peers"][0][0])
            self.assertEqual(len(back["exported"]), 1)
            name, line, col = back["exported"][0]
            home = self.pty.state.parent
            self.assertEqual((home / name, line, col), (home / "src/nested/other.txt", 1, 3))
            self.pty.send(":SimpleTerminalKill\r")

    def test_directory_shell_refuses_stale_selection_and_projection(self):
        with self.pty.editor("forge", SHELL):
            home = self.pty.state.parent
            self.open_tree(buttons=True)
            self.pty.send(":vertical resize 19\r:call search('nested')\r")
            selected = self.pty.wait(lambda s: s["separator"] == 20 and "[终端]" in s["bar"])
            row, col = selected["last_row"] + 1, selected["separator"] - 4
            self.pty.mouse("down", row, col)
            down = self.pty.wait(lambda s: s["mouse"]["screencol"] == col)
            path = home / "src/nested"
            path.rename(home / "moved")
            path.symlink_to(home / "moved")
            self.pty.mouse("up", row, col)
            result = self.pty.wait(lambda s: s["seq"] > down["seq"] + 4)
            self.assertEqual((result["origin"], result["popups"]), (selected["origin"], 0))
            self.pty.send(":let g:watch_tree_marks = 1 | let g:watch_tree_rows = 1\r:call search('credentials')\r")
            protected = self.pty.wait(lambda s: "credentials" in s["text"])
            self.assertNotIn("[终端]", protected["bar"])
            self.button(protected, "展开")
            # The expander can change before the directory scan completes.
            self.pty.wait(lambda s: "private" in s.get("tree_rows", ""))
            self.pty.send(":call search('private')\r")
            child = self.pty.wait(lambda s: "private" in s["text"])
            self.assertNotIn("[终端]", child["bar"])
            self.pty.send(":call search('quotes')\r"
                          ":call setbufvar(winbufnr(t:simpletree_target_winid), 'vimrc_remote_read', {'pending': 1})\r"
                          ":redrawstatus\r")
            remote = self.pty.wait(lambda s: "quotes" in s["text"] and "[路径]" in s["bar"])
            self.assertNotIn("[终端]", remote["bar"])

    def test_directory_shell_rechecks_project_after_the_editor_regains_focus(self):
        extra = """
autocmd WinEnter cart.txt let b:vimrc_remote_read = {'pending': 1}
"""
        with self.pty.editor("ember", SHELL + extra):
            tree = self.open_tree(buttons=True)
            self.pty.send(":call search('nested')\r")
            selected = self.pty.wait(lambda s: "nested" in s["text"] and "[终端]" in s["bar"])
            self.button(selected, "终端")
            result = self.pty.wait(lambda s: s["seq"] > selected["seq"] + 5)
            self.assertEqual((result["origin"], result["popups"]), (tree["origin"], 0))

    def test_switch_keeps_search_and_returns_to_last_tree_row(self):
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host), self.pty.editor(host, SETUP):
                tree = self.open_tree()
                self.pty.send("P")
                self.expect("cart.txt", "1/2")
                self.pty.send("]")
                self.expect("checkout.txt", "2/2")
                self.pty.send("/item\rn")
                found = self.expect("checkout.txt", "选中 3:1")
                self.assertEqual(found["marked"], "Item")
                self.pty.send("[")
                self.expect("cart.txt", "选中 2:1")
                self.pty.send("]")
                restored = self.expect("checkout.txt", "选中 3:1")
                self.assertEqual(restored["peek_title"], found["peek_title"])
                self.pty.send("\x1b")
                back = self.pty.wait(lambda s: not s["popups"])
                self.assertIn("checkout.txt", back["text"])
                for field in ("origin", "windows", "peers"):
                    self.assertEqual(back[field], tree[field], field)

    def test_batch_mark_history_survives_preview_and_restores_the_marked_view(self):
        with self.pty.editor("forge", SETUP + "\nlet g:watch_tree_marks = 1\n"):
            tree = self.open_tree()
            self.pty.send("gA")
            marked = self.pty.wait(lambda s: len(s["tree_marks"]) >= 3)
            self.pty.send("gV")
            self.pty.wait(lambda s: s["tree_filter"] == "marked")
            self.pty.send("P")
            self.pty.wait(lambda s: s.get("peek_title"))
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["popups"] and s["mode"] == "n")
            self.pty.send("gU")
            undone = self.pty.wait(lambda s: not s["popups"] and not s["tree_marks"] and s["tree_redo"])
            self.assertEqual(undone["tree_filter"], "marked")
            self.pty.send("gR")
            restored = self.pty.wait(lambda s: s["tree_marks"] == marked["tree_marks"] and not s["tree_redo"])
            self.assertEqual(restored["origin"], tree["origin"])
            self.pty.send("gMgU")
            self.pty.wait(lambda s: s["tree_marks"] == marked["tree_marks"] and s["tree_redo"])
            self.pty.send("gF")
            self.pty.wait(lambda s: not s["tree_filter"] and s["tree_marks"] == marked["tree_marks"])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_print_paths_to_tree_and_named_register_round_trip(self):
        with self.pty.editor("forge", SETUP + "\nlet g:watch_tree_marks = 1\n"):
            home = self.pty.state.parent
            tree = self.open_tree()
            paths = subprocess.check_output([terminal_drag.ROOT / "utils/jvide", "--grep", "item|nested",
                                             "--print-paths"], cwd=home / "src", timeout=10)
            (home / "review.txt").write_bytes(paths)
            self.pty.send(":SimpleTreeMarkFile review.txt\r")
            marked = self.pty.wait(lambda s: len(s["tree_marks"]) == 2)
            self.assertEqual(set(marked["tree_marks"]),
                             {str(home / "src/cart.txt"), str(home / "src/nested/other.txt")})
            self.pty.send('"agYgU')
            self.pty.wait(lambda s: not s["tree_marks"] and s["tree_redo"])
            self.pty.send('"agP')
            restored = self.pty.wait(lambda s: s["tree_marks"] == marked["tree_marks"] and not s["tree_redo"])
            self.assertEqual(restored["origin"], tree["origin"])
            self.pty.send("gU")
            self.pty.wait(lambda s: not s["tree_marks"] and s["tree_redo"])

    def test_finder_tree_filter_round_trip_preserves_hidden_marks_and_tree_selection(self):
        setup = SETUP + """
let g:watch_arguments = 1
let g:watch_tree_marks = 1
let g:watch_tree_rows = 1
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd() .. '/src'
let g:simplefinder_terminal_ui = 1
runtime plugin/simplefinder.vim
"""
        with self.pty.editor("forge", setup):
            self.pty.resize(156, 32)
            self.open_tree()
            checkout = str(self.pty.state.parent / "src/checkout.txt")
            self.pty.send(":SimpleTreeMarkPattern ^checkout\r")
            self.pty.wait(lambda s: s["tree_marks"] == [checkout])
            self.pty.send("\x17p:SimpleFinderIGrep item 2\r")
            # A partial result is visible before Finder accepts the tree action.
            self.pty.wait(lambda s: "1 result" in s["finder_status"] and "searching" not in s["finder_status"]
                          and "item 2" in s["text"])
            self.pty.send("\t\x1bOQ")
            filtered = self.pty.wait(lambda s: s["tree_filter"] == "paths" and "cart.txt" in s["tree_rows"]
                                     and "checkout.txt" not in s["tree_rows"])
            self.assertEqual(filtered["tree_marks"], [checkout])
            self.pty.send("\x15tem")
            self.pty.wait(lambda s: "5 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1bOS")
            review = self.pty.wait(lambda s: "标记复核" in s["finder_status"] and "1 marked" in s["finder_status"])
            # Replace the tree view, then send the hidden mark again from review.
            self.pty.send(":SimpleTreeFilterMarked\r")
            self.pty.wait(lambda s: s["tree_filter"] == "marked" and "checkout.txt" in s["tree_rows"])
            self.pty.send("\x1bOQ")
            restored = self.pty.wait(lambda s: s["tree_filter"] == "paths" and "cart.txt" in s["tree_rows"]
                                     and "checkout.txt" not in s["tree_rows"])
            self.pty.send("\x1b[24~")
            added = self.pty.wait(lambda s: "3 marked" in s["finder_status"])
            self.pty.send("\x1b[24;2~")
            removed = self.pty.wait(lambda s: "1 marked" in s["finder_status"])
            for state in (restored, added, removed):
                for field in ("origin", "line", "finder_query", "text", "tree_marks", "exported"):
                    self.assertEqual(state[field], review[field], field)
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: "3 marked" in s["finder_status"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 3)
            self.assertTrue(all(point[0].endswith("cart.txt") for point in result["exported"]))
            self.assertEqual([point[1:] for point in result["exported"]], [[3, 1], [2, 2], [3, 2]])
            self.assertEqual(result["tree_marks"], [checkout])
            self.assertEqual(result["tree_filter"], "paths")

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_location_list_to_tree_to_finder_review_and_quickfix(self):
        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "src").mkdir()
            (home / "src/cart.txt").write_text("cart\nitem 1\nitem 2\n")
            points = subprocess.check_output([cli, "--grep", "item", "--path", "src/cart.txt",
                                              "--print-locations"], cwd=home)
            (home / "points").write_bytes(points)
            return [cli, "--locations-from", "points"]

        setup = SETUP + """
let g:watch_arguments = 1
let g:watch_tree_marks = 1
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd() .. '/src'
let g:simplefinder_terminal_ui = 1
runtime plugin/simplefinder.vim
"""
        with self.pty.editor("forge", setup, launch=launch) as start:
            self.assertEqual((start["argc"], start["line"]), (2, 2))
            self.open_tree()
            cart = str(self.pty.state.parent / "src/cart.txt")
            self.pty.send(":VimrcAction simple_tree_replace_args\r")
            self.pty.wait(lambda s: s["tree_marks"] == [cart])
            self.pty.send("\x17p:SimpleFinderGrep tem\r")
            self.pty.wait(lambda s: "5 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[23~\x1bOS")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"] and "标记复核" in s["finder_status"])
            self.pty.send("\x1b[23;2~")
            cleared = self.pty.wait(lambda s: "0 marked" in s["finder_status"])
            self.assertEqual(cleared["tree_marks"], [cart])
            self.pty.send("\x1b[20;2~")
            self.pty.wait(lambda s: "2 marked" in s["finder_status"])
            self.pty.send("\x11")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertTrue(all(point[0].endswith("cart.txt") for point in result["exported"]))
            self.assertEqual([point[1:] for point in result["exported"]], [[2, 2], [3, 2]])
            self.assertEqual(result["tree_marks"], [cart])

    @unittest.skipUnless(shutil.which("rg"), "ripgrep required for direct search")
    def test_review_paths_file_register_and_filtered_arguments_keep_tree_marks(self):
        def launch(home):
            cli = terminal_drag.ROOT / "utils/jvide"
            (home / "src").mkdir()
            (home / "src/cart.txt").write_text("cart\nitem 1\nitem 2\n")
            (home / "src/checkout.txt").write_text("checkout\nItem A\nItem B\nItem C\n")
            for name in ("cart", "checkout"):
                data = subprocess.check_output([cli, "--grep", "item", "--ignore-case", "--path",
                                                f"src/{name}.txt", "--print-review"], cwd=home, timeout=10)
                (home / name).write_bytes(data)
            reviews = [cli, "--review-from", "cart", "--review-from", "checkout"]
            paths = subprocess.check_output([*reviews, "--items", "3:", "--print-paths"], cwd=home, timeout=10)
            (home / "my list").write_bytes(paths)
            return reviews

        setup = SETUP + """
let g:watch_arguments = 1
let g:watch_tree_marks = 1
let g:watch_tree_rows = 1
let g:watch_excerpts = 1
"""
        with self.pty.editor("forge", setup, launch=launch) as start:
            self.assertEqual(start["argc"], 5)
            self.pty.send(":SimpleTree .\r")
            self.pty.wait(lambda s: s["name"] == "SimpleTree" and "cart.txt" in s["tree_rows"])
            self.pty.send(":SimpleTreeMarkPattern ^src/cart\r")
            marked = self.pty.wait(lambda s: len(s["tree_marks"]) == 1)
            self.pty.send(":VimrcAction simple_tree_filter_file\rmy list\r")
            self.pty.wait(lambda s: s["tree_filter"] == "file" and "checkout.txt" in s["tree_rows"]
                          and "cart.txt" not in s["tree_rows"])
            self.pty.send(":call setreg('\"', ['src/cart.txt', 'src/checkout.txt'], 'V')\r")
            self.pty.send(":VimrcAction simple_tree_filter_marked_register\r")
            scoped = self.pty.wait(lambda s: s["tree_filter"] == "register-marked" and "cart.txt" in s["tree_rows"]
                                   and "checkout.txt" not in s["tree_rows"])
            self.pty.send("\x17p bacheckout")
            menu = self.pty.wait(lambda s: len(s["args"]) == 3)
            self.assertIn("F6 文件树", menu["title"])
            self.pty.send("\x1b[17~")
            filtered = self.pty.wait(lambda s: s["tree_filter"] == "paths" and "checkout.txt" in s["tree_rows"]
                                     and "cart.txt" not in s["tree_rows"])
            self.pty.send("\x15cart\x04\x15checkout\x1b[17~")
            hidden = self.pty.wait(lambda s: "cart.txt" in s["tree_rows"] and "checkout.txt" not in s["tree_rows"])
            self.assertTrue(all("checkout.txt" in row for row in hidden["args"]))
            for state in (filtered, hidden):
                self.assertEqual(state["tree_marks"], marked["tree_marks"])
                self.assertEqual(state["copied"], scoped["copied"])
                self.assertEqual((state["origin"], state["index"], len(state["args"])), (menu["origin"], 0, 3))
                self.assertFalse(state["exported"] or state["local"])

    def test_filter_history_replays_paths_across_clear_without_reading_register(self):
        setup = SETUP + "\nlet g:watch_tree_rows = 1\nlet g:watch_tree_marks = 1\n"
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            self.pty.send(":SimpleTreeMarkPattern ^cart\r:SimpleTreeFilterMarked\r")
            marked = self.pty.wait(lambda s: s["tree_filter"] == "marked" and "cart.txt" in s["tree_rows"])
            self.pty.send(":call setreg('\"', ['checkout.txt'], 'V')\r:SimpleTreeFilterRegister\r")
            register = self.pty.wait(lambda s: s["tree_filter"] == "register" and "checkout.txt" in s["tree_rows"])
            self.pty.send(":call setreg('\"', ['cart.txt'], 'V')\rgF")
            self.pty.wait(lambda s: not s["tree_filter"] and "checkout.txt" in s["tree_rows"])
            self.pty.send("[F")
            self.pty.wait(lambda s: s["tree_filter"] == "register" and "cart.txt" not in s["tree_rows"])
            self.pty.send(":VimrcAction simple_tree_filter_back\r")
            self.pty.wait(lambda s: s["tree_filter"] == "marked" and "checkout.txt" not in s["tree_rows"])
            self.pty.send(":VimrcAction simple_tree_filter_forward\r")
            replay = self.pty.wait(lambda s: s["tree_filter"] == "register" and s["tree_rows"] == register["tree_rows"])
            self.pty.send("]F")
            cleared = self.pty.wait(lambda s: not s["tree_filter"] and "cart.txt" in s["tree_rows"])
            for state in (register, replay, cleared):
                self.assertEqual(state["tree_marks"], marked["tree_marks"])
                self.assertEqual(state["origin"], tree["origin"])

    def test_filter_combine_actions_compare_original_snapshots_and_replay(self):
        setup = SETUP + "\nlet g:watch_tree_rows = 1\nlet g:watch_tree_marks = 1\n"
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            self.pty.send(":SimpleTreeMarkPattern ^c\\(art\\|heckout\\)\r:SimpleTreeFilterMarked\r")
            marked = self.pty.wait(lambda s: s["tree_filter"] == "marked" and len(s["tree_marks"]) == 2)
            self.pty.send(":call setreg('a', ['checkout.txt', 'nested/other.txt'], 'V')\r:SimpleTreeFilterRegister a\r")
            self.pty.wait(lambda s: s["tree_filter"] == "register" and "other.txt" in s["tree_rows"])
            self.pty.send(":call setreg('a', ['cart.txt'], 'V')\r")
            names = ("cart.txt", "checkout.txt", "other.txt")
            for operation, expected in [("intersect", [False, True, False]), ("subtract", [True, False, False]),
                                        ("xor", [True, False, True]), ("union", [True, True, True])]:
                self.pty.send(f":VimrcAction simple_tree_filter_{operation}\r")
                result = self.pty.wait(lambda s: s["tree_filter"] == operation and
                                       [name in s["tree_rows"] for name in names] == expected)
                self.assertEqual((result["origin"], result["tree_marks"]), (tree["origin"], marked["tree_marks"]))
                self.pty.send("[F")
                self.pty.wait(lambda s: s["tree_filter"] == "register" and "other.txt" in s["tree_rows"])
            self.pty.send("]F")
            self.pty.wait(lambda s: s["tree_filter"] == "union" and all(n in s["tree_rows"] for n in names))

    def test_filter_pattern_actions_narrow_replay_and_export_without_changing_marks(self):
        setup = SETUP + """
let g:watch_tree_rows = 1
let g:watch_tree_marks = 1
let g:watch_arguments = 1
let g:watch_excerpts = 1
call setreg('a', ['checkout.txt', 'nested/other.txt', 'cart.txt'], 'V')
"""
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            home = self.pty.state.parent
            names = ("cart.txt", "checkout.txt", "other.txt")

            def expect(source, *visible):
                state = self.pty.wait(lambda s: s["tree_filter"] == source and
                                      all((name in s["tree_rows"]) == (name in visible) for name in names))
                self.assertEqual(state["tree_marks"], [str(home / "src/cart.txt")])
                self.assertEqual(state["origin"], tree["origin"])

            self.pty.send(":SimpleTreeMarkPattern ^cart\r:SimpleTreeFilterRegister a\r")
            expect("register", *names)
            self.pty.send(":call setreg('a', 'cart.txt')\r:VimrcAction simple_tree_filter_pattern\r"
                          "^\\%(nested/\\|checkout\\.txt$\\)\r")
            expect("pattern", "checkout.txt", "other.txt")
            self.pty.send(":VimrcAction simple_tree_filter_exclude_pattern\r^checkout\\.\r")
            expect("pattern-invert", "other.txt")
            self.pty.send("[F")
            expect("pattern", "checkout.txt", "other.txt")
            self.pty.send("[F")
            expect("register", *names)
            self.pty.send("]F]F")
            expect("pattern-invert", "other.txt")
            self.pty.send(":VimrcAction simple_tree_filter_copy\r:VimrcAction simple_tree_filter_export\r")
            result = self.pty.wait(lambda s: s["copied"] == "nested/other.txt\n" and s["exported"])
            self.assertEqual([[str(home / path), line, col] for path, line, col in result["exported"]],
                             [[str(home / "src/nested/other.txt"), 1, 1]])
            expect("pattern-invert", "other.txt")

    def test_mark_filter_uses_exact_snapshot_and_one_history_step(self):
        setup = SETUP + "\nlet g:watch_tree_rows = 1\nlet g:watch_tree_marks = 1\n"
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            src = self.pty.state.parent / "src"
            cart, checkout, other = (str(src / name) for name in ("cart.txt", "checkout.txt", "nested/other.txt"))
            self.pty.send(":SimpleTreeMarkPattern ^c\\(art\\|heckout\\)\r:SimpleTreeFilterMarked\r")
            marked = self.pty.wait(lambda s: s["tree_filter"] == "marked" and len(s["tree_marks"]) == 2)
            self.pty.send(":call setreg('a', ['checkout.txt', 'nested/other.txt'], 'V')\r:SimpleTreeFilterRegister a\r")
            self.pty.wait(lambda s: s["tree_filter"] == "register" and "other.txt" in s["tree_rows"])
            self.pty.send(":SimpleTreeFilterCombine xor\r:call setreg('a', ['cart.txt'], 'V')\r")
            self.pty.wait(lambda s: s["tree_filter"] == "xor" and "checkout.txt" not in s["tree_rows"])
            for op, expected in (("replace", {cart, other}), ("intersect", {cart}), ("subtract", {checkout}),
                                 ("add", {cart, checkout, other}), ("xor", {checkout, other})):
                self.pty.send(f":VimrcAction simple_tree_mark_filter_{op}\r")
                result = self.pty.wait(lambda s: set(s["tree_marks"]) == expected)
                self.assertEqual((result["origin"], result["tree_filter"]), (tree["origin"], "xor"))
                self.pty.send("gU")
                self.pty.wait(lambda s: s["tree_marks"] == marked["tree_marks"] and s["tree_redo"])
            self.pty.send("[FgR")
            self.pty.wait(lambda s: s["tree_filter"] == "register" and set(s["tree_marks"]) == {checkout, other})

    def test_argument_filter_dotfiles_require_the_whole_selection_to_be_visible(self):
        setup = SETUP + """
let g:watch_arguments = 1
let g:watch_tree_marks = 1
let g:watch_tree_rows = 1
call writefile(['hidden'], 'src/.extra.txt')
"""
        with self.pty.editor("forge", setup):
            self.open_tree()
            self.pty.send(":SimpleTreeMarkPattern ^checkout\r:SimpleTreeFilterMarked\r")
            before = self.pty.wait(lambda s: s["tree_filter"] == "marked" and "checkout.txt" in s["tree_rows"]
                                   and "cart.txt" not in s["tree_rows"])
            self.assertEqual(before["tree_marks"], [str(self.pty.state.parent / "src/checkout.txt")])
            self.pty.send("\x17p:arglocal\r:%argdelete\r:argadd src/cart.txt src/.extra.txt\r:JVideArgs\r")
            menu = self.pty.wait(lambda s: len(s["args"]) == 2)
            self.pty.send("\x1b[17~")
            rejected = self.pty.wait(lambda s: "未应用筛选" in s.get("title", ""))
            self.assertEqual(rejected["tree_filter"], before["tree_filter"])
            self.assertEqual(rejected["tree_rows"], before["tree_rows"])
            self.pty.send("\x1b")
            self.pty.wait(lambda s: not s["args"])
            self.pty.send("\x17pH\x17p ba")
            self.pty.wait(lambda s: len(s["args"]) == 2)
            self.pty.send("\x1b[17~")
            applied = self.pty.wait(lambda s: s["tree_filter"] == "paths" and "cart.txt" in s["tree_rows"]
                                    and ".extra.txt" in s["tree_rows"] and "checkout.txt" not in s["tree_rows"])
            for state in (rejected, applied):
                self.assertEqual(state["tree_marks"], before["tree_marks"])
                for key in ("origin", "listid", "index", "args", "exported", "local"):
                    self.assertEqual(state[key], menu[key], key)

    def test_argument_filter_uses_mark_intersection_without_changing_arguments(self):
        setup = SETUP + "\nlet g:watch_arguments = 1\nlet g:watch_tree_marks = 1\n"
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            self.pty.send(":arglocal\r:%argdelete\r:argadd src/cart.txt src/checkout.txt src/cart.txt\r")
            self.pty.wait(lambda s: s["argc"] == 3)
            self.pty.send(":VimrcAction simple_tree_mark_pattern\r^cart\r")
            marked = self.pty.wait(lambda s: len(s["tree_marks"]) == 1)
            self.pty.send(":VimrcAction simple_tree_filter_args\r")
            filtered = self.pty.wait(lambda s: s["tree_filter"] == "args")
            self.pty.send(":VimrcAction simple_tree_filter_marked_args\r")
            narrow = self.pty.wait(lambda s: s["tree_filter"] == "args-marked" and "cart.txt" in s["text"])
            self.pty.send("gF")
            cleared = self.pty.wait(lambda s: s["tree_filter"] == "")
            for state in (filtered, narrow, cleared):
                self.assertEqual(state["tree_marks"], marked["tree_marks"])
                self.assertEqual((state["origin"], state["argc"], state["listid"]),
                                 (tree["origin"], 3, marked["listid"]))

    def test_finder_marks_to_tree_preserve_review_and_support_independent_undo(self):
        setup = SETUP + """
let g:watch_tree_marks = 1
let g:watch_finder = 1
let g:simplefinder_preview = 0
let g:simplefinder_root = getcwd() .. '/src'
let g:simplefinder_terminal_ui = 1
runtime plugin/simplefinder.vim
"""
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            folder = self.pty.state.parent / "src"
            cart, checkout = str(folder / "cart.txt"), str(folder / "checkout.txt")
            self.pty.send(":VimrcAction simple_tree_mark_pattern\r^cart\r")
            self.pty.wait(lambda s: s["tree_marks"] == [cart])
            self.pty.send("\x17p:SimpleFinderGrep Item\r")
            self.pty.wait(lambda s: "3 results" in s["finder_status"] and "searching" not in s["finder_status"])
            self.pty.send("\x1b[21~\x1bOS")
            review = self.pty.wait(lambda s: "3 marked" in s["finder_status"] and "标记复核" in s["finder_status"])
            self.pty.send("\x1b[15~")
            added = self.pty.wait(lambda s: set(s["tree_marks"]) == {cart, checkout})
            self.pty.send("\x1b[15;2~")
            replaced = self.pty.wait(lambda s: s["tree_marks"] == [checkout])
            for field in ("origin", "finder_query", "finder_status", "results"):
                self.assertEqual(added[field], review[field])
                self.assertEqual(replaced[field], review[field])
            self.pty.send("\x1b[20;2~")
            undone = self.pty.wait(lambda s: "0 marked" in s["finder_status"])
            self.assertEqual(undone["tree_marks"], [checkout])
            self.pty.send("\x03")
            self.pty.wait(lambda s: s["name"] == "cart.txt")
            # Closing Finder removes the previous window. Cycle to the
            # other visible split, instead of asking for that closed ID.
            self.pty.send("\x17w")
            self.pty.wait(lambda s: s["origin"] == tree["origin"])
            self.pty.send("gU")
            self.pty.wait(lambda s: s["origin"] == tree["origin"] and set(s["tree_marks"]) == {cart, checkout})
            self.pty.send(":VimrcAction simple_tree_unmark_pattern\r^check\r")
            self.pty.wait(lambda s: s["tree_marks"] == [cart])

    def test_tree_set_operations_include_collapsed_marks_and_undo_as_one_batch(self):
        setup = SETUP + """
let g:watch_tree_marks = 1
call writefile(['cart.txt', 'nested/other.txt'], 'initial')
call writefile(['checkout.txt', 'nested/other.txt'], 'update')
call setreg('a', ['nested/other.txt'], 'V')
"""
        with self.pty.editor("forge", setup):
            tree = self.open_tree()
            folder = self.pty.state.parent / "src"
            cart, bundle, nested = [str(folder / name) for name in ("cart.txt", "checkout.txt", "nested/other.txt")]

            def marks(keys, *expected):
                self.pty.send(keys)
                result = self.pty.wait(lambda s: set(s["tree_marks"]) == set(expected))
                self.assertEqual(result["origin"], tree["origin"])

            marks(":SimpleTreeMarkFile initial\r", cart, nested)
            marks(":SimpleTreeMarkFile! update\r", bundle, nested)
            marks("gU", cart, nested)
            marks("gR", bundle, nested)
            marks(":SimpleTreeMarkIntersectFile initial\r", nested)
            marks("gU", bundle, nested)
            marks(":SimpleTreeMarkSubtractRegister a\r", bundle)
            marks("gU", bundle, nested)

    def test_filtered_tree_exports_keep_snapshot_and_marks(self):
        setup = SETUP + """
let g:watch_arguments = 1
let g:watch_excerpts = 1
let g:watch_tree_marks = 1
let g:watch_tree_rows = 1
call setreg('a', ['nested/other.txt', 'checkout.txt', 'checkout.txt'], 'V')
"""
        with self.pty.editor("forge", setup):
            self.open_tree()
            home = self.pty.state.parent
            names = ["checkout.txt", "nested/other.txt"]
            paths = [str(home / "src" / name) for name in names]
            self.pty.send(":SimpleTreeMarkPattern ^cart\r:SimpleTreeFilterRegister a\r")
            view = self.pty.wait(lambda s: s["tree_filter"] == "register" and "other.txt" in s["tree_rows"]
                                 and "checkout.txt" in s["tree_rows"] and "cart.txt" not in s["tree_rows"])
            self.assertEqual(view["tree_marks"], [str(home / "src/cart.txt")])
            self.pty.send(":call setreg('a', 'cart.txt')\r:VimrcAction simple_tree_filter_copy\r")
            relative = self.pty.wait(lambda s: s["copied"] == "\n".join(names) + "\n")
            self.pty.send(":VimrcAction simple_tree_filter_copy_absolute\r")
            absolute = self.pty.wait(lambda s: s["copied"] == "\n".join(paths) + "\n")
            self.assertFalse(relative["exported"] or absolute["exported"])
            self.pty.send(":VimrcAction simple_tree_filter_export\r")
            result = self.pty.wait(lambda s: len(s["exported"]) == 2)
            self.assertEqual([[str(home / name), line, col] for name, line, col in result["exported"]],
                             [[path, 1, 1] for path in paths])
            self.assertEqual(result["copied"], absolute["copied"])
            for state in (relative, absolute, result):
                self.assertEqual(state["regtype"], "V")
                for key in ("origin", "tree_rows", "tree_filter", "tree_marks", "tree_redo", "local"):
                    self.assertEqual(state[key], view[key], key)

    def test_title_skips_binary_and_opens_only_selected_neighbor(self):
        with self.pty.editor("anvil", SETUP):
            (self.pty.state.parent / "src" / "cast.bin").write_bytes(b"\x00binary")
            tree = self.open_tree()
            self.pty.send("P")
            first = self.expect("cart.txt", "1/3")
            frame = first["peek_panel"]
            title = first["peek_title"]
            self.assertIn("下个", title)
            x = frame["col"] + 1 + sum(2 if unicodedata.east_asian_width(c) in "WF" else 1
                                       for c in title.split("下个")[0])
            self.pty.mouse("down", frame["line"], x)
            self.pty.mouse("up", frame["line"], x)
            self.expect("checkout.txt", "3/3")
            self.pty.send("J\r")
            opened = self.pty.wait(lambda s: not s["popups"] and s["name"] == "checkout.txt")
            self.assertEqual((opened["origin"], opened["line"], opened["col"]), (tree["peers"][0][0], 2, 1))


if __name__ == "__main__":
    unittest.main()
