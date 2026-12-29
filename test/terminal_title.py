#!/usr/bin/env python3
"""Replay JVide title changes from a real terminal Vim, including shell handoff."""
import os
import re
import unittest
from pathlib import Path

import terminal_cursor as tty


SAVE, RESTORE = b"\x1b[22;2t", b"\x1b[23;2t"
TITLE_EVENTS = re.compile(rb"\x1b(?:\[(?:22|23)[;\d]*t|\][012];[^\a\x1b]*(?:\a|\x1b\\))")


def title(name="", modified=False, others=False):
    mark = " [+]" if modified else " [*]" if others else ""
    text = "JVide" + mark + (" · " + name if name else "")
    return b"\x1b]2;" + text.encode() + b"\x07"


class TerminalTitle(unittest.TestCase):
    launch = tty.TerminalCursor.launch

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
                env = {"JTERM_JVIDE_TUI": "title-v1"}
                core = Path(os.getenv("JTERM_CORE_ROOT", tty.ROOT.parent / "jterm_core"))
                profile = core / "crates/jterm_runtime/terminfo/jterm-256color.bin"
                if host == "aether-kitty" and profile.is_file():
                    env.update(TERM="jterm-256color", TERMINFO="hex:" + profile.read_bytes().hex())
                _, _, output = self.launch(host, steps=steps, **env)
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
