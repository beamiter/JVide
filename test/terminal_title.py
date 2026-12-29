#!/usr/bin/env python3
"""Replay JVide title changes from a real terminal Vim, including shell handoff."""
import os
import re
import unittest
from pathlib import Path

import terminal_cursor as tty
import terminal_drag


SAVE, RESTORE = b"\x1b[22;2t", b"\x1b[23;2t"
TITLE_EVENTS = re.compile(rb"\x1b(?:\[(?:22|23)[;\d]*t|\][012];[^\a\x1b]*(?:\a|\x1b\\))")


def title(name="", modified=False, others=False, readonly=False, issue=""):
    mark = " [+]" if modified else " [*]" if others else " [RO]" if readonly else ""
    if issue:
        mark = f" [{issue}]"
    text = "JVide" + mark + (" · " + name if name else "")
    return b"\x1b]2;" + text.encode() + b"\x07"


def profile(host):
    env = {"JTERM_JVIDE_TUI": "title-v1"}
    core = Path(os.getenv("JTERM_CORE_ROOT", tty.ROOT.parent / "jterm_core"))
    entry = core / "crates/jterm_runtime/terminfo/jterm-256color.bin"
    if host == "aether-kitty" and entry.is_file():
        env.update(TERM="jterm-256color", TERMINFO="hex:" + entry.read_bytes().hex())
    return env


class TerminalTitle(unittest.TestCase):
    launch = tty.TerminalCursor.launch

    def test_narrow_viewer_keeps_an_exit_button_beside_long_names(self):
        # Use the same Vim startup marker as --view, with no host title hint.
        term = terminal_drag.Drag()
        filename = "订单归档与报告汇总计算模块.py"

        def launch(home):
            (home / filename).write_text("one\ntwo\n")
            return [tty.VIM, "-N", "-u", tty.ROOT / ".vimrc", "-R", "-n", "-i", "NONE",
                    "--cmd", "let g:jvide_terminal_view = 1", "--cmd", "set t_u7= t_RV= t_RF= t_RB=",
                    "+setlocal readonly nomodifiable noswapfile", "--", filename]

        with term.editor("forge", term.file_setup, launch=launch) as editor:
            if not editor["key_input"]:
                self.skipTest("Vim lacks KeyInputPre")
            for width in (40, 24, 22, 32, 20):
                term.resize(width)
                cells = term.wait(lambda s: s["size"][0] == width)["strip"]
                label = "".join(cells)
                self.assertIn("[退出查看]" if width >= 24 else "[退出]", label)
                self.assertIn("订", label)
                self.assertIn(".py", label)
            x = cells.index("退") + 2
            term.mouse("down", 1, x)
            term.mouse("up", 1, x)
            self.assertEqual(term.vim.wait(5), 0)

        # The same options in an ordinary Vim session do not opt in.
        with term.editor("forge", term.file_setup):
            term.send(":setlocal readonly nomodifiable\r")
            term.wait(lambda s: "[RO]" in s["bar"])
            term.resize(22)
            self.assertNotIn("退出", "".join(term.wait()["strip"]))

    def test_embedded_shell_never_exposes_its_title_or_alias(self):
        before = """let g:simpleterminal_shell = '/bin/sh'
let g:simplecc_prompt_install = 0
call writefile(['source'], 'main.txt')
call writefile(['main.txt:1:1: error: private'], 'build.log')
"""
        clean, dirty = title("main.txt"), title("main.txt", issue="E+")
        error = title("main.txt", issue="E")
        shell, changed = title(issue="SH"), title(issue="SH*")
        f8 = b"\x1b[19~"
        steps = [(b"", title()), (b":edit main.txt\r", clean),
                 (b":JVideDiagnostics build.log\r", error), (b" vTs", shell),
                 (b"printf '\\033]2;private\\007'; echo one-'done'\r", b"one-done"),
                 (f8, error), (b":SimpleTerminalAlias @private\rA!\x1b", dirty),
                 (f8, changed), (b"exit 0\r", dirty), (b"u", error),
                 (b" vx", clean), (b":colder\r", error)]
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host):
                _, _, output = self.launch(host, before, steps, VIMRC_SKIP_PLUGINS="0", **profile(host))
                self.assertEqual(TITLE_EVENTS.findall(output), [
                    SAVE, SAVE, title(), clean, error, shell, error, dirty, changed, dirty, error, clean,
                    error, RESTORE, RESTORE,
                ])

    def test_shell_marker_respects_private_edits_and_preferences(self):
        before = "let g:simpleterminal_shell = '/bin/sh'"
        shell, clean = title(issue="SH"), title("notes.txt")
        steps = [(b"", title()), (b":edit .env\rAsecret\x1b:hide edit notes.txt\r", clean),
                 (b" vTs", shell), (b"\x1b[19~", clean),
                 (b":let g:jvide_terminal_title_shell = 0\r\x1b[19~", title()),
                 (b"echo still-'here'\r", b"still-here"), (b"exit 0\r", clean)]
        _, _, output = self.launch("forge", before, steps, VIMRC_SKIP_PLUGINS="0", **profile("forge"))
        self.assertEqual(TITLE_EVENTS.findall(output), [
            SAVE, SAVE, title(), clean, shell, clean, title(), clean, RESTORE, RESTORE,
        ])

    def test_cleared_diagnostics_can_reopen_the_same_shell_and_refresh(self):
        before = """let g:simpleterminal_shell = '/bin/sh'
call writefile(['source'], 'main.txt')
function! Actions() abort
  let ids = ['simple_host_clear', 'simple_host_clear_locations',
        \\ 'simple_host_origin', 'simple_host_origin_locations']
  call echoraw('[actions:' .. join(VimrcWorkbenchCapabilities(ids), ',') .. ']')
endfunction
"""
        clean, error = title("main.txt"), title("main.txt", issue="E")
        f8, shell = b"\x1b[19~", title(issue="SH")
        for clear, origin, refresh, suffix in [(b" vx", b" vj", b" vg", b""),
                                               (b" vX", b" vJ", b" vG", b"_locations")]:
            with self.subTest(clear=clear):
                action = b"simple_host_origin" + suffix
                steps = [(b"", title()), (b":edit main.txt\r", clean), (b" vTs", shell),
                         (b"pid=$$; printf '\\nmain.txt:1: error\\n'; echo build-'one'\r", b"build-one"),
                         (f8, clean), (b" vQ" if suffix else b" vq", error),
                         (b":call Actions()\r", b"[actions:simple_host_clear" + suffix + b"," + action + b"]"),
                         (clear, clean), (b":call Actions()\r", b"[actions:" + action + b"]"),
                         (clear + origin, shell),
                         (b'test "$pid" = "$$" && echo same-\'process\'\r', b"same-process"),
                         (f8, clean), (refresh, error), (origin, shell), (b"exit 0\r", error)]
                # The confirmation must not block the next action with a
                # hit-enter prompt on a narrow terminal.
                self.launch("frost", before, steps, columns=32 if suffix else 48,
                            VIMRC_SKIP_PLUGINS="0", **profile("frost"))

    def test_terminal_diagnostics_follow_the_file_current_lists_and_privacy(self):
        before = r"""
call writefile(['text'], 'main.py')
call writefile(['text'], 'part.py')
call writefile(['text'], '.env')
call writefile(['main.py:1:2: warning: old', 'part.py:1:3: warning: private',
      \ 'main.py:1:3: error: private', '.env:1:2: error: private'], 'build.log')
call writefile(['main.py:1:1: warning: local'], 'local.log')
"""
        clean = title("main.py")
        error = title("main.py", issue="E")
        warning = title("main.py", issue="W")
        steps = [(b"", title()), (b":edit main.py\r", clean),
                 (b":JVideDiagnostics build.log\r", error),
                 (b":setlocal readonly\r", title("main.py", readonly=True)),
                 (b":setlocal noreadonly\r", error),
                 (b"A!\x1b", title("main.py", issue="E+")),
                 (b"]q", title("part.py", issue="W*")),
                 (b"A!\x1b", title("part.py", issue="W+")),
                 (b":hide buffer main.py\r", title("main.py", issue="E+")),
                 (b":write\r", title("main.py", issue="E*")),
                 (b":buffer part.py\r", title("part.py", issue="W+")),
                 (b":wall\r", title("part.py", issue="W")),
                 (b":clast\r", title()), (b":cfirst\r", error),
                 (b":call setqflist([{'text':'other'}])\r", clean),
                 (b":JVideDiagnostics! local.log\r", warning),
                 (b":colder\r", error), (b":cnewer\r", warning),
                 (b":let g:jvide_terminal_title_diagnostics = 0\r", clean),
                 (b":let g:jvide_terminal_title_diagnostics = 1\r:JVideReload\r", warning),
                 (b":call setloclist(0, [], 'r')\r", clean)]
        for host in ("anvil", "forge", "ember", "frost", "aether-kitty"):
            with self.subTest(host=host):
                _, _, output = self.launch(host, before, steps, **profile(host))
                self.assertEqual(TITLE_EVENTS.findall(output),
                                 [SAVE, SAVE, *(expected for _, expected in steps), RESTORE, RESTORE])

    def test_combined_indicators_respect_each_preference_and_list_history(self):
        before = r"""
call writefile(['original'], 'one.txt')
call writefile(['original'], 'two.txt')
call writefile(['one.txt:1:2: warning: private'], 'log')
"""
        clean = title("one.txt")
        warning = title("one.txt", issue="W")
        modified = title("one.txt", modified=True)
        other = title("one.txt", issue="W*")
        combined = title("one.txt", issue="W+")
        steps = [(b"", title()), (b":edit one.txt\r", clean),
                 (b":JVideDiagnostics! log\r", warning), (b"A!\x1b", combined),
                 (b":let g:jvide_terminal_title_diagnostics = 0\r", modified),
                 (b":let g:jvide_terminal_title_diagnostics = 1\r", combined),
                 (b":JVideDiagnosticsClear!\r", modified), (b":lolder\r", combined),
                 (b":hide edit two.txt\r", title("two.txt", others=True)),
                 (b"A!\x1b", title("two.txt", modified=True)),
                 (b":hide buffer one.txt\r", combined), (b"u", other),
                 (b":let g:jvide_terminal_title_others = 0\r", warning),
                 (b":let g:jvide_terminal_title_others = 1\r", other),
                 (b":let g:jvide_terminal_title_diagnostics = 0\r", title("one.txt", others=True)),
                 (b":let b:vimrc_remote_read = {'pending':1}\r", title())]
        _, _, output = self.launch("anvil", before, steps, **profile("anvil"))
        self.assertEqual(TITLE_EVENTS.findall(output),
                         [SAVE, SAVE, *(expected for _, expected in steps), RESTORE, RESTORE])

    def test_readonly_priority_and_reload_in_each_host(self):
        clean, locked = title("cart.py"), title("cart.py", readonly=True)
        dirty = title("cart.py", modified=True)
        other, view = title("查看.py", others=True), title("查看.py", readonly=True)
        steps = [(b"", title()), (b":edit cart.py\r", clean),
                 (b":setlocal readonly\r", locked), (b":JVideReload\r:setlocal noreadonly\r", clean),
                 (b":setlocal nomodifiable\r", locked), (b":setlocal modifiable\r", clean),
                 (b":call setline(1, 'unsaved') | setlocal readonly\r", dirty),
                 (":vsplit 查看.py | setlocal nomodifiable\r".encode(), other),
                 (b"\x17w", dirty), (b"\x17w", other), (b":bdelete! cart.py\r", view)]
        for host in ("Anvil", "Forge-kitty", "ember", "FROST", "aether-kitty"):
            with self.subTest(host=host):
                _, _, output = self.launch(host, steps=steps, **profile(host))
                self.assertEqual(TITLE_EVENTS.findall(output), [
                    SAVE, SAVE, title(), clean, locked, clean, locked, clean, dirty,
                    other, dirty, other, view, RESTORE, RESTORE,
                ])

    def test_diagnostic_title_does_not_follow_a_reused_name(self):
        before = "call writefile(['text'], 'main.py')\ncall writefile(['main.py:1:2: error: one'], 'log')"
        steps = [(b"", title()), (b":edit main.py\r:JVideDiagnostics log\r", title("main.py", issue="E")),
                 (b":file renamed.py\r", title("renamed.py")), (b":edit main.py\r", title("main.py"))]
        self.launch("forge", before, steps, **profile("forge"))

    def test_idle_option_changes_and_readonly_preferences(self):
        clean, locked = title("view.rs"), title("view.rs", readonly=True)
        steps = [(b"", title()), (b":set updatetime=100 | edit view.rs\r", clean),
                 (b":call timer_start(400, {_-> execute('setlocal readonly')})\r", locked),
                 (b":call timer_start(400, {_-> execute('setlocal noreadonly')})\r", clean),
                 (b":call timer_start(400, {_-> execute('setlocal nomodifiable')})\r", locked),
                 (b":let g:jvide_terminal_title_readonly = 0\r", clean)]
        _, _, output = self.launch("ember", steps=steps, **profile("ember"))
        self.assertEqual(TITLE_EVENTS.findall(output), [
            SAVE, SAVE, title(), clean, locked, clean, locked, clean, RESTORE, RESTORE])
        for before, env in [("let g:jvide_terminal_title_readonly = 0", profile("forge")),
                            ("let g:jvide_terminal_title = 1", {})]:
            with self.subTest(before=before):
                _, _, output = self.launch("forge", before, [
                    (b"", title()), (b":edit view.rs | setlocal readonly\r", clean)], **env)
                self.assertNotIn(b"JVide [RO]", output)

    def test_symlink_targets_are_checked_on_idle_and_for_hidden_changes(self):
        before = r"""
call writefile(['visible'], 'plain.py')
" Same inode, so this tests a name change without Vim's W12 conflict dialog.
call system('ln plain.py .env')
call system('ln -s plain.py alias.py')
"""
        locked = title("alias.py", readonly=True)
        next_file = title("next.py", readonly=True)
        steps = [(b"", title()), (b":set updatetime=600 | edit alias.py | setlocal readonly\r", locked),
                 # Replace the link after the command has finished. No user
                 # input or change to the buffer name invalidates the cache.
                 (b":call timer_start(100, {_-> system('ln -sfn .env alias.py')})\r", title()),
                 (b":setlocal noreadonly | call setline(1, 'edit')\r"
                  b":hide edit next.py | setlocal readonly\r", next_file),
                 (b":buffer alias.py\r", title()),
                 (b":call system('ln -sfn plain.py alias.py') | doautocmd FocusGained\r",
                  title("alias.py", True))]
        _, _, output = self.launch("anvil", before, steps, **profile("anvil"))
        self.assertEqual(TITLE_EVENTS.findall(output), [
            SAVE, SAVE, title(), locked, title(), next_file, title(), title("alias.py", True), RESTORE, RESTORE])

    def test_other_edits_survive_switch_undo_and_bulk_write(self):
        first, changed = title("one.py"), title("one.py", True)
        second = title("二.py")
        other = title("二.py", others=True)
        edited = title("二.py", True)
        steps = [(b"", title()), (b":edit one.py\r", first), (b"ia\x1b", changed),
                 (":vsplit 二.py\r".encode(), other), (b"ib\x1b", edited), (b"u", other),
                 (b"\x17w", changed), (b"\x17w", other), (b":wall\r", second),
                 (b":call setbufline('one.py', 1, 'changed')\r", other),
                 (b":bdelete! one.py\r", second)]
        for host in ("Anvil", "Forge-kitty", "ember", "FROST", "aether-kitty"):
            with self.subTest(host=host):
                _, _, output = self.launch(host, steps=steps, JTERM_JVIDE_TUI="title-v1")
                self.assertEqual(TITLE_EVENTS.findall(output), [
                    SAVE, SAVE, title(), first, changed, other, edited, other, changed,
                    other, second, other, second, RESTORE, RESTORE,
                ])

    def test_other_edits_respect_privacy_and_the_old_title_preference(self):
        steps = [(b"", title()), (b":edit .env\r:call setline(1, 'secret')\r"
                  b":hide edit safe.py\r", title("safe.py")),
                 (b":let b:vimrc_remote_read = {'pending': 1}\r", title()),
                 (b":call setline(1, 'projection')\r:hide edit next.py\r", title("next.py")),
                 (b":call setline(1, 'public')\r", title("next.py", True)),
                 (b":hide edit private.pem\r", title())]
        _, _, output = self.launch("forge", steps=steps, JTERM_JVIDE_TUI="title-v1")
        self.assertEqual(TITLE_EVENTS.findall(output), [
            SAVE, SAVE, title(), title("safe.py"), title(), title("next.py"),
            title("next.py", True), title(), RESTORE, RESTORE,
        ])
        steps = [(b"", title()), (b":edit one.py\r", title("one.py")),
                 (b"ia\x1b", title("one.py", True)), (b":hide edit two.py\r", title("two.py"))]
        _, _, output = self.launch("ember", "let g:jvide_terminal_title_others = 0",
                                   steps, JTERM_JVIDE_TUI="title-v1")
        self.assertNotIn(b"JVide [*]", output)

    def test_hidden_async_edit_is_noticed_at_idle(self):
        steps = [(b"", title()), (b":set updatetime=600 | edit one.py\r", title("one.py")),
                 (b":hide edit two.py\r", title("two.py")),
                 (b":call timer_start(100, {_-> setbufline('one.py', 1, 'edited')})\r",
                  title("two.py", others=True))]
        _, _, output = self.launch("forge", steps=steps, JTERM_JVIDE_TUI="title-v1")
        self.assertEqual(TITLE_EVENTS.findall(output), [
            SAVE, SAVE, title(), title("one.py"), title("two.py"),
            title("two.py", others=True), RESTORE, RESTORE,
        ])

    def test_exit_before_vimenter(self):
        # Without interactive steps the PTY harness supplies +qa!.
        _, _, output = self.launch("anvil", JTERM_JVIDE_TUI="title-v1")
        self.assertEqual(TITLE_EVENTS.findall(output), [SAVE, SAVE, RESTORE, RESTORE])

    def test_nested_vim_returns_to_unsaved_parent_and_then_shell(self):
        # :! shares the physical terminal. Both editors must release the
        # shell title before leaving their respective alternate screens.
        inner = (b':!"$INNER_VIM" -Nu "$INNER_PROFILE" -n -i NONE '
                 b'--cmd "set t_u7= t_RV= t_RF= t_RB=" -- child.rs\r')
        parent = title("parent.rs", True)
        steps = [(b"", title()), (b":edit parent.rs\r", title("parent.rs")),
                 (b"ifix\x1b", parent), (inner, title("child.rs")),
                 (b"iabc\x1b", title("child.rs", True)), (b":q!\r", tty.LEAVE), (b"\r", parent)]
        _, _, output = self.launch("forge", steps=steps, JTERM_JVIDE_TUI="title-v1",
                                   INNER_VIM=tty.VIM, INNER_PROFILE=str(tty.ROOT / ".vimrc"))
        outer, child, resumed, tail = output.split(tty.LEAVE)
        self.assertEqual(TITLE_EVENTS.findall(outer), [SAVE, SAVE, title(), title("parent.rs"), parent, RESTORE])
        self.assertEqual(TITLE_EVENTS.findall(child), [
            SAVE, SAVE, title("child.rs"), title("child.rs", True), RESTORE, RESTORE])
        self.assertEqual(TITLE_EVENTS.findall(resumed), [RESTORE, SAVE, SAVE, parent, RESTORE, RESTORE])
        self.assertFalse(TITLE_EVENTS.search(tail))

    def test_shell_handoff_and_editor_changes(self):
        name = "统计.py"
        clean, dirty = title(name), title(name, True)
        steps = [(b"", title()), (f":edit {name}\r".encode(), clean),
                 (b"iabc", dirty), (b"def\x1b:write\r", clean),
                 (b":JVideReload\r:!printf '\\033]2;child\\007'\r", b"child\x07"),
                 (b"\r", clean), (b":!true\r", tty.LEAVE),
                 (b"\r", clean), (b":vsplit other.py\r", title("other.py")),
                 (b"\x17w", clean)]
        for host in ("Anvil", "Forge-kitty", "ember", "FROST", "aether-kitty"):
            with self.subTest(host=host):
                _, _, output = self.launch(host, steps=steps, **profile(host))
                # The child replaces its own title. The outer save still
                # restores the pre-Vim shell. Reload and typing do not push.
                self.assertEqual(TITLE_EVENTS.findall(output), [
                    SAVE, SAVE, title(), clean, dirty, clean, RESTORE, b"\x1b]2;child\x07",
                    RESTORE, SAVE, SAVE, clean, RESTORE, RESTORE, SAVE, SAVE,
                    clean, title("other.py"), clean, RESTORE, RESTORE,
                ])
                self.assertEqual(output.count(tty.ENTER), 3)
                self.assertEqual(output.count(tty.LEAVE), 3)
                self.assertNotIn(b"\x1b[21t", output)

    def test_async_edits_update_the_idle_window_without_a_keystroke(self):
        clean, dirty = title("cart.py"), title("cart.py", True)
        # Let CursorHold pass first. A callback that redraws a long-idle
        # window need not produce another SafeState or TextChanged event.
        steps = [(b"", title()), (b":set updatetime=100 | edit cart.py\r", clean),
                 (b":call timer_start(1200, {_-> execute(\"call setline(1, 'updated') | redraw\")})\r", dirty),
                 (b":call timer_start(1200, {_-> execute('silent write')})\r", clean)]
        _, _, output = self.launch("forge", steps=steps, JTERM_JVIDE_TUI="title-v1")
        self.assertEqual(TITLE_EVENTS.findall(output),
                         [SAVE, SAVE, title(), clean, dirty, clean, RESTORE, RESTORE])

    def test_hidden_remote_and_unsafe_names_release_the_previous_label(self):
        steps = [(b"", title())]
        events = [SAVE, SAVE, title()]
        for i, command in enumerate([
                "setlocal buftype=nofile", "let b:vimrc_remote_read = {'pending': 1}",
                "let g:simpleremote_workspace = {'id': 1}", "file scp://host/private",
                "file .ssh/hidden", "file .env.production", "file private.key",
                r"file \ .env", r"file Credentials\ ", r"file secret.PEM\ ",
                "execute 'silent file bad' .. nr2char(0x202e) .. '/a.rs'",
                *[f"execute 'file suspicious' .. nr2char({char}) .. 'txt'"
                  for char in [7, 27, 0x9b, 0x202e, 0x034f, 0xfe0f, 0xfffd, 0xe0031]]]):
            name = f"local{i}.rs"
            steps += [(f":unlet! g:simpleremote_workspace | edit {name}\r".encode(), title(name)),
                      (f":{command}\r".encode(), title())]
            events += [title(name), title()]
        _, _, output = self.launch("frost", steps=steps, JTERM_JVIDE_TUI="title-v1")
        self.assertEqual(TITLE_EVENTS.findall(output), events + [RESTORE, RESTORE])

    def test_basename_length_and_legacy_opt_in(self):
        name = "终" * 50 + ".vim"
        label = title("…" + "终" * 43 + ".vim")
        steps = [(b"", title()), (f":edit /tmp/hidden-parent/{name}\r".encode(), label)]
        _, _, output = self.launch("forge", "let g:jvide_terminal_title = 1", steps)
        self.assertEqual(TITLE_EVENTS.findall(output), [SAVE, SAVE, title(), label, RESTORE, RESTORE])

    def test_user_can_reclaim_the_title_during_editing(self):
        steps = [(b"", title()), (b":edit example.py\r", title("example.py")),
                 (b":set notitle\r:edit other.py\r:echo 5295+3\r", b"5298")]
        _, _, output = self.launch("ember", steps=steps, JTERM_JVIDE_TUI="title-v1")
        self.assertEqual(TITLE_EVENTS.findall(output), [
            SAVE, SAVE, title(), title("example.py"), RESTORE, SAVE, RESTORE, RESTORE,
        ])

    def test_capability_and_user_ownership(self):
        scenarios = [
            ("forge", "", {"JTERM_JVIDE_TUI": value}) for value in ("", "title-v10", "TITLE-V1")
        ] + [
            ("other", "", {}), ("frost", "", {"TERM": "screen-256color"}),
            ("ember", "let g:jterm_vim9_bridge_loaded = 1", {}),
            ("anvil", "let g:jvide_terminal_title = 0", {}),
            ("forge", "set notitle", {}), ("forge", "set title titlestring=Personal", {}),
            ("forge", "set titlestring=Personal", {}), ("forge", "set t_ST=custom", {}),
            ("forge", "set t_ST= t_RT=", {}), ("forge", "set titleold=Personal", {}),
            ("forge", "set t_te=", {}),
        ] + [("forge", "let g:jvide_terminal_title = 1", {key: "nested"}) for key in
             ("TMUX", "STY", "SSH_CONNECTION", "SSH_TTY", "SSH_CLIENT", "VIM_TERMINAL", "ZELLIJ", "NVIM")]
        for host, before, extra in scenarios:
            with self.subTest(host=host, before=before, env=extra):
                env = {"JTERM_JVIDE_TUI": "title-v1", **extra}
                steps = [(b"", tty.ENTER), (b":echo 988000+26\r", b"988026")]
                _, _, output = self.launch(host, before, steps, **env)
                self.assertNotIn(b"\x1b]2;JVide", output)
                if before == "set title titlestring=Personal":
                    self.assertIn(b"\x1b]2;Personal\x07", output)


if __name__ == "__main__":
    unittest.main()
