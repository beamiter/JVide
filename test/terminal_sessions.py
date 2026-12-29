#!/usr/bin/env python3
"""Exercise hidden shells, editor focus and child PTYs in real Vim."""
import unittest

import terminal_host


HIDE = b"\x1b[19~"
PROBE = r"""
function! SessionProbe(timer) abort
  if mode() ==# 't'
    call echoraw('[shell ' .. bufnr() .. ']')
    " Vim may redraw the command in separate runs with cursor moves
    " between them. Inspect the child terminal row before hiding it.
    if term_getline(bufnr(), '.') =~# 'echo saved-\s*$'
      call echoraw('[pending-input]')
    endif
  elseif mode() ==# 'n' && &buftype ==# '' && exists('*simpleterminal#HiddenLocals')
    let rows = simpleterminal#HiddenLocals()
    let names = map(rows, {_, r -> r.alias})
    call echoraw(printf('[source:%s:%d:%d:%s]', join(names, ','), &modified, getcwd() ==# $HOME, v:errmsg))
  elseif &buftype ==# 'nofile' && getline(4) =~# '@'
    call echoraw('[picker:' .. matchstr(getline(4), '@\w\+') .. ']')
  endif
endfunction
autocmd VimEnter * call timer_start(80, function('SessionProbe'), {'repeat': -1})
"""


class ReturnToEditor(unittest.TestCase):
    launch = terminal_host.Host.launch
    send = terminal_host.Host.send
    quit = terminal_host.Host.quit

    def split(self, host):
        self.launch(host, "let g:simpleterminal_shell = '/bin/sh'", VIMRC_SKIP_PLUGINS="0",
                    local=r"""
function! ReadSplits(timer) abort
  if mode(1) ==# 'n' && exists('g:source') && win_getid() == g:source
    call echoraw(printf('[read:%s:%s:%d:%d:%s]', getline(1), getbufline(g:other, 1)[0],
          \ &modified, col('.'), v:errmsg))
  endif
endfunction
autocmd VimEnter * call timer_start(60, function('ReadSplits'), {'repeat': -1})
""")
        self.other = self.log.parent / "other.txt"
        self.other.write_text("split\n")
        self.send(b":vsplit other.txt | let g:other = bufnr() | wincmd p | let g:source = win_getid()\r"
                  b"A local\x1b", b"[read:initial local:split:1:13:]")

    def test_focus_and_resume_refresh_the_other_split(self):
        for host in terminal_host.HOSTS:
            with self.subTest(host=host):
                self.split(host)
                # Vim throttles its own all-buffer timestamp scan on rapid
                # focus changes. The second return must still see this edit.
                self.send(b"\x1b[O\x1b[I", b"[focus-in]")
                self.send(b"\x1b[O", b"[focus-out]")
                self.other.write_text("formatted\n")
                self.send(b"\x1b[I", b"[read:initial local:formatted:1:13:]")
                self.other.write_text("after-resume\n")
                self.send(b":doautocmd VimResume\r", b"[read:initial local:after-resume:1:13:]")
                self.quit()
                self.doCleanups()

    def test_shell_return_refreshes_splits_without_overwriting_local_edits(self):
        self.split("forge")
        self.send(b" vTs", "F8 隐藏".encode())
        self.source.write_text("external change\n")
        self.send(b"echo saved-from-shell > ~/other.txt && echo write-'done'\r", b"write-done")
        self.send(HIDE, b"[read:initial local:saved-from-shell:1:13:]")
        self.send(HIDE, "F8 隐藏".encode())
        self.send(b"echo final > ~/other.txt && exit 0\r", b"[read:initial local:final:1:13:]")
        self.assertEqual(self.source.read_text(), "external change\n")
        self.quit()

    def test_resume_skips_hidden_remote_and_noautoread_files(self):
        self.split("ember")
        protected = [self.log.parent / f"{name}.txt" for name in ("hidden", "remote", "manual")]
        for path in protected:
            path.write_text(f"{path.stem}\n")
        self.send(b":badd hidden.txt | call bufload('hidden.txt')\r"
                  b":split remote.txt | let b:vimrc_remote_read = {'pending': 1}\r"
                  b":split manual.txt | setlocal noautoread\r"
                  b":call win_gotoid(g:source) | call echoraw('[protected-' .. 'ready]')\r",
                  b"[protected-ready]")
        for path in protected + [self.other]:
            path.write_text("external edit\n")
        self.send(b":doautocmd VimResume\r", b"[read:initial local:external edit:1:13:]")
        self.send(b":call echoraw(join(map(['hidden', 'remote', 'manual'],"
                  b" {_, n -> getbufline(n .. '.txt', 1)[0]}), '/'))\r",
                  b"hidden/remote/manual")
        self.quit()

    def test_resume_leaves_the_visual_selection_alone(self):
        self.split("aether")
        self.send(b":xnoremap R <Cmd>doautocmd VimResume<CR><Cmd>call echoraw('[resumed]')<CR>\r"
                  b":call echoraw('[map-' .. 'ready]')\r", b"[map-ready]")
        self.other.write_text("external edit\n")
        self.send(b"0v3lR", b"[resumed]")
        self.send(b"y", b"[read:initial local:external edit:1:1:]")
        self.send(b":call echoraw('selected=' .. getreg('\"'))\r", b"selected=init")
        self.quit()


class Sessions(unittest.TestCase):
    launch = terminal_host.Host.launch
    send = terminal_host.Host.send
    quit = terminal_host.Host.quit

    def setUp(self):
        self.launch("frost", "let g:simpleterminal_shell = '/bin/sh'", local=PROBE,
                    VIMRC_SKIP_PLUGINS="0", JTERM_JVIDE_BACKGROUND="dark")
        self.send(b":setlocal number relativenumber signcolumn=yes\rA dirty\x1b vTs", b"[shell ")
        # Wait for the shell prompt itself. An earlier echo can race the
        # next keystrokes and draw the prompt after our unfinished line.
        self.send(b"root=$$; PS1=root-'ready>'\r", b"root-ready>")
        self.send(b"echo saved-", b"[pending-input]")
        self.send(HIDE + b":SimpleTerminalAlias @root\r", b"[source:@root:1:1:]")
        self.send(b" vT\ts", b"[shell ")
        self.send(b"file=$$; PS1=file-'ready>'\r", b"file-ready>")
        self.send(HIDE + b":SimpleTerminalAlias @file\r", b"[source:@file,@root:1:1:]")
        self.send(b":call echoraw('gutter=' .. &l:number .. &l:relativenumber .. &l:signcolumn)\r",
                  b"gutter=11yes")

    def test_session_picker_requires_a_regular_editing_window(self):
        for option, enabled in (("diff", 0), ("nodiff", 1), ("previewwindow", 0), ("nopreviewwindow", 1)):
            self.send(f":setlocal {option} | call echoraw('available=' .. !!VimrcHasLocalSessions())\r".encode(),
                      f"available={enabled}".encode())
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_query_restore_and_exit(self):
        self.send(b" vTh", b"[picker:@file]")
        self.send(b"\x0e\r", b"[shell ")  # Ctrl-N selects the older row.
        self.send(b"'input'\r", b"saved-input")  # The unfinished line survived.
        self.send(b'test "$root" = "$$" && pwd > ~/where && echo resumed-\'root\'\r', b"resumed-root")
        self.assertEqual((self.log.parent / "where").read_text().strip(), str(self.project))
        self.send(HIDE, b"[source:@root,@file:1:1:]")
        self.send(b":SimpleTerminalLocal @file\r", b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        self.send(b'test "$file" = "$$" && pwd > ~/where && echo resumed-\'file\'\r', b"resumed-file")
        self.assertEqual((self.log.parent / "where").read_text().strip(), str(self.source.parent))
        self.send(b"exit 0\r", b"[source:@root:1:1:]")
        self.send(b":SimpleTerminalLocal\r", b"[picker:@root]")
        self.send(b"\r", b"[shell ")
        self.send(b"exit 0\r", b"[source::1:1:]")
        self.send(b":call echoraw('kept=' .. getline(1))\r", b"kept=initial dirty")
        self.quit()
        self.assertFalse(self.log.exists())
        self.assertFalse((self.log.parent / "BAD").exists())
        self.assertEqual(self.source.read_text(), "initial\n")

    def test_diagnostics_from_an_older_session_leave_the_current_shell_alone(self):
        self.send(b":SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\r", b"[shell ")
        self.send(b"'input'\r", b"saved-input")
        self.send(b"echo 'src/text.txt:1:2: error: boom'; echo output-'ready'\r", b"output-ready")
        self.send(HIDE, b"[source:@root,@file:1:1:]")
        self.send(b":SimpleTerminalLocal @file\r", b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        self.send(HIDE, b"[source:@file,@root:1:1:]")

        self.send(b" vTh", b"[picker:@file]")
        self.send(b"\x0e\x16", b"[source:@file,@root:1:1:]")  # Ctrl-N, Ctrl-V
        self.send(b":call echoraw('qf=' .. getqflist()[0].text .. ':' .. len(getloclist(0)))\r",
                  b"qf=error: boom:0")
        self.send(b":cclose\r:SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\x18", b"[source:@file,@root:1:1:]")  # Ctrl-X
        self.send(b":call echoraw('loc=' .. getloclist(0)[0].text .. ':' .. getline(1))\r",
                  b"loc=error: boom:initial dirty")
        self.send(b":lclose\r" + HIDE, b"[shell ")
        self.send(b'test "$file" = "$$" && echo resumed-\'file\'\r', b"resumed-file")
        self.send(HIDE + b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()
        self.assertEqual(self.source.read_text(), "initial\n")

    def test_cancel_and_stale_result(self):
        self.send(b":SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\x1b", b"[source:@file,@root:1:1:]")
        self.send(b":SimpleTerminalAlias @renamed\r:SimpleFinderResume\r", b"[picker:@root]")
        self.send(b"\x1b", b"[source:@renamed,@root:1:1:]")
        self.send(b":SimpleTerminalLocal @renamed\r", b"[picker:@renamed]")
        self.send(b"\x1b", b"[source:@renamed,@root:1:1:]")
        self.send(b":SimpleTerminalKill\r:SimpleFinderResume\r", b"[picker:@renamed]")
        self.send(b"\r", b"[source:@root:1:1:]")
        self.send(b":SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_reimport_keeps_the_selected_error_until_output_changes(self):
        # Vim reuses the already loaded symlink buffer for a real path.
        (self.source.parent / "extra.txt").write_text("extra\n")
        (self.log.parent / "alias.txt").symlink_to(self.source.parent / "extra.txt")
        self.send(b":badd alias.txt | call bufload('alias.txt')\r", b"[source:@file,@root:1:1:]")
        self.send(HIDE, b"[shell ")
        self.send(b"printf '%s\\n' 'extra.txt:1:1: one' 'text.txt:1:2: two'; echo done-'now'\r",
                  b"done-now")
        self.send(HIDE, b"[source:@file,@root:1:1:]")
        for read, close, first, getter, bang in (
            (b" vq", b"cclose", b"cc", b"getqflist(", b""),
            (b" vQ", b"lclose", b"ll", b"getloclist(0,", b"!"),
        ):
            state = getter + b"{'id':0,'changedtick':0,'idx':0})"
            self.send(read + b":" + first + b" 2\r:let g:seen = " + state + b"\r:" + close
                      + b"\r:call echoraw('idx=' .. g:seen.idx)\r", b"idx=2")
            self.send(b":JVideDiagnostics" + bang + b" @file\r:call echoraw('same=' .. (g:seen == "
                      + state + b") .. ':' .. winnr('$'))\r", b"same=1:2")
            self.send(b":" + close + b"\r", b"[source:@file,@root:1:1:]")
        # A plugin can replace the items without changing the list id.
        self.send(b":let g:rows = getqflist() | let g:rows[0].vcol = 1\r"
                  b":call setqflist([], 'r', {'items':g:rows})\r vq"
                  b":call echoraw('vcol=' .. getqflist()[0].vcol)\r", b"vcol=0")
        self.send(b":cclose\r", b"[source:@file,@root:1:1:]")
        self.send(HIDE, b"[shell ")
        self.send(b"echo 'text.txt:1:3: three'; echo more-'now'\r", b"more-now")
        self.send(HIDE + b" vQ:call echoraw('new=' .. (g:seen.id != getloclist(0, {'id':0}).id)"
                  b" .. ':' .. len(getloclist(0)))\r", b"new=1:3")
        self.send(b":lclose\r:SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_interrupt_in_a_narrow_split_returns_to_its_source(self):
        self.send(b":let g:simplefinder_panel_width = 24 | let g:simplefinder_preview = 0\r"
                  b":vsplit | vertical resize 16 | let g:source = [win_getid(), winwidth(0)]\r vTh",
                  b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        # Wait for the foreground child, then the shell prompt. The PTY
        # echoes ^C before the shell has reclaimed its input queue.
        self.send(b"PS1=file-'prompt>'\r", b"file-prompt>")
        self.send(b"sh -c \"echo cat-'ready'; exec cat\"\r", b"cat-ready")
        self.send(b"\x03", b"file-prompt>")
        self.send(b'test "$file" = "$$" && echo stopped-\'cat\'\r', b"stopped-cat")
        self.send(HIDE, b"[source:@file,@root:1:1:]")
        self.send(b":call echoraw('split=' .. ([win_getid(), winwidth(0)] == g:source) .. winnr('$'))\r",
                  b"split=12")
        self.send(b":SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\r", b"[shell ")
        self.send(b"'input'\r", b"saved-input")
        self.send(b"exit 0\r", b"[source:@file:1:1:]")
        self.send(b":SimpleTerminalLocal @file\r", b"[picker:@file]")
        self.send(b"\r", b"[shell ")
        self.send(b"exit 0\r", b"[source::1:1:]")
        self.quit()


if __name__ == "__main__":
    unittest.main()
