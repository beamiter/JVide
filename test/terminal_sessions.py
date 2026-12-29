#!/usr/bin/env python3
"""Exercise hidden shells, editor focus and child PTYs in real Vim."""
import fcntl
import json
import os
import signal
import struct
import termios
import unittest

import terminal_host


HIDE = b"\x1b[19~"
PROBE = r"""
function! SessionProbe(timer) abort
  if mode() ==# 't'
    let p = popup_getpos(win_getid())
    let cells = map(range(p.col + 1, p.col + p.width - 2), {_, x -> screenstring(p.line, x)})
    let state = {'row': join(cells, ''), 'buf': bufnr(), 'error': v:errmsg,
          \ 'pick': [p.col + 1 + index(cells, '会'), p.line]}
    call writefile([json_encode(state)], $HOME .. '/shell.new')
    call rename($HOME .. '/shell.new', $HOME .. '/shell')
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
  elseif &buftype ==# 'nofile' && getline(4) =~# '#\d'
    let state = {'row': line('.'), 'help': getline('$'), 'err': v:errmsg, 'popup': len(popup_list()),
          \ 'first': screenpos(win_getid(), 4, 1), 'last': screenpos(win_getid(), 5, 1),
          \ 'title': getline(1), 'extra': getline(3), 'rows': getline(4, 6),
          \ 'details': empty(popup_list()) ? [] : getbufline(winbufnr(popup_list()[0]), 1, '$'),
          \ 'mouse': exists('#SimpleFinderMouse#KeyInputPre')}
    for name in ['恢复', '导入报错', '位置列表', '详情', '收起', '返回']
      for row in [3, line('$')]
        let start = stridx(getline(row), '[' .. name .. ']')
        if start >= 0
          let state[name] = screenpos(win_getid(), row, start + 2)
        endif
      endfor
    endfor
    for id in popup_list()
      let pos = popup_getpos(id)
      let heading = popup_getoptions(id).title
      let key = stridx(heading, '[改名]')
      if key >= 0
        let state['改名'] = {'row': pos.line, 'endcol': pos.core_col + strwidth(strpart(heading, 0, key)) + 2}
      elseif getwinvar(id, 'simplefinder_preview_owner', 0) == 0
        let state['edit'] = heading
        let state['note'] = getbufline(winbufnr(id), 1)[0]
        let state['保存'] = {'row': pos.core_line + 1, 'endcol': pos.core_col + 2}
        let state['取消'] = {'row': pos.core_line + 1, 'endcol': pos.core_col + 10}
      endif
    endfor
    call writefile([json_encode(state)], $HOME .. '/picker')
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


class TitleButton(unittest.TestCase):
    launch = terminal_host.Host.launch
    send = terminal_host.Host.send
    quit = terminal_host.Host.quit

    def open_editor(self, host, settings="", **env):
        self.launch(host, "let g:simpleterminal_shell = '/bin/sh'", VIMRC_SKIP_PLUGINS="0",
                    **env, local=settings + r"""
set mouse=a ttymouse=sgr
let g:returns = 0
autocmd User SimpleTerminalLocalHidden let g:returns += 1
function! ButtonProbe(timer) abort
  let s = {'error':v:errmsg, 'returns':g:returns, 'size':&columns,
        \ 'handler':exists('#simpleterminal_button#KeyInputPre')}
  if win_gettype() ==# 'popup' && exists('b:simpleterminal_remote')
    let p = popup_getpos(win_getid())
    let s.buf = bufnr()
    let s.title = popup_getoptions(win_getid()).title
    let cells = map(range(p.col + 1, p.col + p.width - 2), {_, x -> screenstring(p.line, x)})
    let s.row = join(cells, '')
    let s.read = [p.col + 1 + index(cells, '导'), p.line]
    let s.pos = [p.col + p.width - 5, p.line]
    let s.body = [p.core_col + 2, p.core_line + 1]
    let s.width = strwidth(s.title)
    let s.limit = p.width - 2
    let kind = mode() ==# 't' ? 'running' : s.title =~# '退出' ? 'failed' : 'transition'
  elseif mode(1) ==# 'n' && empty(win_gettype())
    let s.editor = [win_getid(), bufnr(), getline(1), &modified, getpos('.')]
    let s.strip = map(range(1, &columns), {_, x -> screenstring(1, x)})
    let s.messages = map(getqflist(), {_,i -> i.text})
    let context = getqflist({'context':0}).context
    let s.origin = type(context) == v:t_dict ? get(context, 'session', 0) : 0
    let s.panel = getqflist({'winid':0}).winid
    let kind = 'editor'
  else
    return
  endif
  call writefile([json_encode(s)], $HOME .. '/header.new')
  call rename($HOME .. '/header.new', $HOME .. '/header')
  call echoraw(printf('[header:%s:%d]', kind, &columns))
endfunction
autocmd VimEnter * call timer_start(45, function('ButtonProbe'), {'repeat':-1})
""")

    def probe(self, keys, kind, width=105):
        marker = f"[header:{kind}:{width}]".encode()
        self.send(keys, marker)
        self.send(b"", marker)
        state = json.loads((self.log.parent / "header").read_text())
        self.assertEqual(state["error"], "")
        if kind == "editor":
            self.assertFalse(state["handler"])
        else:
            self.assertLessEqual(state["width"], state["limit"])
        return state

    @staticmethod
    def mouse(pos, event="M", button=0):
        return f"\x1b[<{button};{pos[0]};{pos[1]}{event}".encode()

    def test_mouse_hide_preserves_pending_input_and_returns_to_the_same_split(self):
        for host in terminal_host.HOSTS:
            with self.subTest(host=host):
                self.open_editor(host)
                before = self.probe(b":vsplit\rA dirty\x1b", "editor")
                running = self.probe(b" vTs", "running")
                self.assertIn("[ F8 隐藏 ]", running["row"])
                self.assertIn("启动 -目录", running["row"])
                self.send(b"pid=$$; PS1=ready-'shell>'\r", b"ready-shell>")
                self.send(b"echo saved-", b"saved-")
                pos = running["pos"]
                self.probe(self.mouse(pos), "running")
                back = self.probe(self.mouse(pos, "m"), "editor")
                self.assertEqual(back["editor"], before["editor"])
                self.assertEqual(back["returns"], 1)
                self.assertIn("[继续]", "".join(back["strip"]))
                resume = (1 + back["strip"].index("继"), 1)
                named = self.probe(b":SimpleTerminalAlias @build\r" + self.mouse(resume) + self.mouse(resume, "m"),
                                   "running")
                self.assertIn("@build", named["row"])
                self.send(b"'input'\r", b"saved-input")
                self.send(b'test "$pid" = "$$" && echo same-\'shell\'\r', b"same-shell")
                self.probe(b"exit 0\r", "editor")
                self.quit()
                self.assertEqual(self.source.read_text(), "initial\n")
                self.doCleanups()

    def test_drag_keyboard_and_inner_mouse_client_are_not_button_clicks(self):
        self.open_editor("frost")
        running = self.probe(b" vTs", "running")
        pos, body = running["pos"], running["body"]
        down, up = self.mouse(pos), self.mouse(pos, "m")
        self.probe(down + self.mouse(body, button=32) + up, "running")
        self.probe(down + self.mouse((pos[0] + 1, pos[1]), "m"), "running")
        self.send(down + b"echo can-" + up + b"'cel'\r", b"can-cel")
        # The inner PTY requests SGR reporting. Only clicks in its text
        # area should appear in the byte stream, even across hide/resume.
        (self.log.parent / "listen.py").write_text(r"""
import os, termios, tty
old = termios.tcgetattr(0)
try:
    tty.setraw(0)
    os.write(1, b"\x1b[?1002h\x1b[?1006hlistener-ready\r\n")
    data = b""
    while not data.endswith(b"q"):
        data += os.read(0, 1024)
        if data.endswith(b"m"):
            os.write(1, b"client-click\r\n")
    with open(os.path.expanduser("~/received"), "wb") as f:
        f.write(data)
finally:
    os.write(1, b"\x1b[?1002l\x1b[?1006l")
    termios.tcsetattr(0, termios.TCSANOW, old)
""")
        self.send(b"python3 -B ~/listen.py; echo client-'done'\r", b"listener-ready")
        self.send(self.mouse(body) + self.mouse(body, "m"), b"client-click")
        self.assertEqual(self.probe(down + up, "editor")["returns"], 1)
        self.probe(HIDE, "running")
        self.send(b"q", b"client-done")
        self.assertEqual((self.log.parent / "received").read_bytes(), b"\x1b[<0;3;2M\x1b[<0;3;2mq")
        self.probe(b"exit 0\r", "editor")
        self.quit()

    def test_import_click_reads_the_visible_shell_and_preserves_its_input(self):
        self.open_editor("aether")
        self.probe(b"A dirty\x1b vTs", "running")
        self.send(b"echo 'src/text.txt:1:3: error: other'; echo other-'ready'\r", b"other-ready")
        before = self.probe(HIDE, "editor")
        shell = self.probe(b" vT\ts", "running")
        self.assertIn("[会话] [导入报错] [ F8 隐藏 ]", shell["row"])
        self.send(b"pid=$$; echo 'text.txt:1:2: error: chosen'; echo linter-'ready'\r", b"linter-ready")
        self.send(b"echo saved-", b"saved-")
        read = shell["read"]
        # Start on the bracket, then on the label to avoid a double click.
        self.probe(self.mouse((read[0] - 1, read[1])) + self.mouse(shell["pos"], "m"), "running")
        state = self.probe(self.mouse(read) + self.mouse(read, "m"), "editor")
        self.assertEqual(state["messages"], ["error: chosen"])
        self.assertEqual(state["origin"], shell["buf"])
        self.assertGreater(state["panel"], 0)
        self.assertEqual(state["editor"], before["editor"])
        self.assertEqual(state["returns"], 2)
        again = self.probe(b":cclose\r" + HIDE, "running")
        self.assertEqual(again["buf"], shell["buf"])
        output = self.send(b"'input' && test \"$pid\" = \"$$\" && echo same-'shell'\r", b"same-shell")
        self.assertIn(b"saved-input", output)
        self.probe(b"exit 0\r", "editor")
        self.probe(b":SimpleTerminalKill\r", "editor")
        self.quit()

    def test_import_from_an_unnamed_local_buffer_uses_its_working_directory(self):
        self.open_editor("ember")
        before = self.probe(b":cd %:h:h\r:enew\riNotes\x1b", "editor")
        shell = self.probe(b" vTs", "running")
        self.assertIn("[导入报错]", shell["row"])
        self.send(b"echo 'src/text.txt:1:2: error: local'; echo done-'now'\r", b"done-now")
        state = self.probe(self.mouse(shell["read"]) + self.mouse(shell["read"], "m"), "editor")
        self.assertEqual(state["messages"], ["error: local"])
        self.assertEqual(state["editor"], before["editor"])
        self.assertEqual(state["editor"][2:4], ["Notes", 1])
        self.probe(b":SimpleTerminalKill\r", "editor")
        self.quit()

    def test_first_editor_mapping_after_hiding_or_importing(self):
        self.open_editor("anvil", r"""
nnoremap <silent> g_ <Cmd>call echoraw('[first-' .. 'key]')<CR>
""")
        shell = self.probe(b" vTs", "running")
        self.assertNotIn("[会话]", shell["row"])
        self.probe(self.mouse(shell["pos"]) + self.mouse(shell["pos"], "m"), "editor")
        self.send(b"g_", b"[first-key]")
        shell = self.probe(HIDE, "running")
        self.send(b"echo 'src/text.txt:1:3: error: local'; echo read-'ready'\r", b"read-ready")
        state = self.probe(self.mouse(shell["read"]) + self.mouse(shell["read"], "m"), "editor")
        self.assertEqual(state["messages"], ["error: local"])
        self.send(b"g_", b"[first-key]")
        self.probe(b":cclose\r:SimpleTerminalKill\r", "editor")
        self.quit()

    def test_import_rechecks_the_source_after_hide_and_skips_other_projects(self):
        self.open_editor("forge", r"""
autocmd User SimpleTerminalLocalHidden ++once let b:vimrc_remote_read = {'pending': 1}
""")
        shell = self.probe(b":call setqflist([{'text':'keep'}])\r vTs", "running")
        self.assertIn("[导入报错]", shell["row"])
        self.send(b"echo 'src/text.txt:1:1: error: blocked'; echo output-'ready'\r", b"output-ready")
        state = self.probe(self.mouse(shell["read"]) + self.mouse(shell["read"], "m"), "editor")
        self.assertEqual(state["messages"], ["keep"])
        self.assertEqual(state["panel"], 0)
        other = self.log.parent / "other"
        other.mkdir()
        (other / "other.txt").write_text("another project\n")
        (other / "pyproject.toml").touch()
        shell = self.probe(b":unlet b:vimrc_remote_read | edit other/other.txt\r" + HIDE, "running")
        self.assertNotIn("[导入报错]", shell["row"])
        self.assertIn("[ F8 隐藏 ]", shell["row"])
        self.probe(b"exit 0\r", "editor")
        self.quit()

    def test_failed_exit_keeps_the_alias_and_button_after_resize(self):
        self.open_editor("forge")
        self.probe(b" vTs", "running")
        self.probe(HIDE + b":SimpleTerminalAlias @build\r", "editor")
        self.probe(HIDE, "running")
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 28, 0, 0))
        os.kill(self.proc.pid, signal.SIGWINCH)
        narrow = self.probe(b"\x15", "running", 28)
        self.assertIn("@build", narrow["row"])
        self.assertIn("[ F8 隐藏 ]", narrow["row"])
        self.assertNotIn("[导入报错]", narrow["row"])
        self.probe(b"exit 7\r", "failed", 28)
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 56, 0, 0))
        os.kill(self.proc.pid, signal.SIGWINCH)
        failed = self.probe(b"", "failed", 56)
        self.assertIn("退出码 7", failed["row"])
        self.assertIn("@build", failed["row"])
        self.assertIn("[ F8 返回 ]", failed["row"])
        self.assertNotIn("[导入报错]", failed["row"])
        pos = failed["pos"]
        self.probe(self.mouse(pos) + self.mouse(pos, "m"), "editor", 56)
        self.quit()

    def test_personal_terminal_mappings_have_priority(self):
        self.open_editor("ember", r"""
tnoremap <silent> <LeftMouse> <Cmd>call echoraw('[personal-mouse]')<CR>
tnoremap <silent> <F8> <Cmd>call echoraw('[personal-f8]')<CR>
""")
        running = self.probe(b" vTs", "running")
        self.assertNotIn("F8", running["title"])
        self.assertNotIn("[", running["title"])
        self.assertFalse(running["handler"])
        self.send(self.mouse(running["body"]), b"[personal-mouse]")
        self.send(HIDE, b"[personal-f8]")
        self.probe(b"exit 0\r", "editor")
        self.quit()

    def test_opt_out_and_ssh_skip_the_mouse_handler(self):
        for settings, environment in (("let g:jvide_terminal_mouse = 0", ""), ("", "ssh")):
            with self.subTest(settings=settings, environment=environment):
                self.open_editor("forge", settings, SSH_TTY=environment)
                # Bypass the host chooser, which itself is local only.
                shell = self.probe(b":call simpleterminal#OpenLocal(expand('%:p:h'))\r", "running")
                self.assertIn("F8 隐藏", shell["row"])
                self.assertNotIn("[", shell["row"])
                self.assertFalse(shell["handler"])
                self.probe(HIDE, "editor")
                self.probe(b":SimpleTerminalKill\r", "editor")
                self.quit()
                self.doCleanups()


class Sessions(unittest.TestCase):
    launch = terminal_host.Host.launch
    send = terminal_host.Host.send
    quit = terminal_host.Host.quit

    def shell(self, keys):
        self.send(keys, b"[shell ")
        self.send(b"", b"[shell ")
        state = json.loads((self.log.parent / "shell").read_text())
        self.assertEqual(state["error"], "")
        return state

    def switch(self, shell):
        self.assertIn("[会话]", shell["row"])
        return TitleButton.mouse(shell["pick"]) + TitleButton.mouse(shell["pick"], "m")

    def panel(self, keys, row=b"@file"):
        marker = b"[picker:" + row + b"]"
        self.send(keys, marker)
        self.send(b"", marker)
        state = json.loads((self.log.parent / "picker").read_text())
        self.assertEqual(state["err"], "")
        return state

    def click(self, state, name, release=None):
        down, up = state[name], state[release or name]
        # Include the second cell of a wide character in a button.
        return (TitleButton.mouse((down["endcol"], down["row"]))
                + TitleButton.mouse((up["endcol"], up["row"]), "m"))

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

    def test_shell_title_switch_and_cancel_preserve_both_jobs(self):
        shell = self.shell(b":set mouse=a ttymouse=sgr mousetime=0\r" + HIDE)
        self.assertIn("@file", shell["row"])
        self.send(b"echo saved-", b"[pending-input]")
        for action in (b"\x1b", b"\x03", b""):
            panel = self.panel(self.switch(shell))
            panel = self.panel(self.click(panel, "last"))
            restored = self.shell(action or self.click(panel, "返回"))
            self.assertEqual(restored["buf"], shell["buf"])
            self.send(b"", b"[pending-input]")
            shell = restored

        self.send(b"'file' && test \"$file\" = \"$$\" && echo same-'file'\r", b"same-file")
        panel = self.panel(self.switch(shell))
        panel = self.panel(self.click(panel, "last"))
        root = self.shell(self.click(panel, "恢复"))
        self.assertNotEqual(root["buf"], shell["buf"])
        self.assertIn("@root", root["row"])
        self.send(b"", b"[pending-input]")
        self.send(b"'root' && test \"$root\" = \"$$\" && echo same-'root'\r", b"same-root")
        self.send(HIDE, b"[source:@root,@file:1:1:]")
        # Reopening a past search from the editor must not arm its old return.
        self.panel(b":SimpleFinderResume\r")
        self.send(b"\x1b", b"[source:@root,@file:1:1:]")
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.send(b":call echoraw('kept=' .. getline(1))\r", b"kept=initial dirty")
        self.quit()

    def test_cancel_never_reopens_a_changed_session(self):
        shell = self.shell(b":autocmd BufEnter SimpleFinder ++once SimpleTerminalAlias @changed\r" + HIDE)
        self.panel(self.switch(shell))
        self.send(b"\x1b", b"[source:@changed,@root:1:1:]")
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_switch_in_a_narrow_shell_and_background_exit(self):
        self.send(b":let g:simpleterminal_width = 33\r", b"[source:@file,@root:1:1:]")
        shell = self.shell(HIDE)
        self.assertIn("@file", shell["row"])
        self.assertIn("[会话] [导入报错] [隐藏]", shell["row"])
        self.panel(self.switch(shell))
        self.send(b"\x1b", b"[shell ")
        self.send(HIDE, b"[source:@file,@root:1:1:]")
        # While the popup is visible the last other shell exits. Drop the
        # button and preserve both input focus and the foreground process.
        self.shell(b":let g:peer = simpleterminal#HiddenLocals()[1].bufnr\r"
                   b":autocmd User SimpleTerminalLocalShown ++once call job_stop(term_getjob(g:peer), 'kill')\r"
                   + HIDE)
        self.send(b"test \"$file\" = \"$$\" && echo same-'file'\r", b"same-file")
        shell = self.shell(b"")
        self.assertIn("@file", shell["row"])
        self.assertNotIn("[会话]", shell["row"])
        self.send(HIDE + b":SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_pick_and_inspect_a_running_session_by_mouse(self):
        # Separate clicks on the same toggle, even when the PTY is fast.
        panel = self.panel(b":set mouse=a ttymouse=sgr mousetime=0\r vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        self.assertEqual(panel["popup"], 0)
        self.assertIn("[恢复] [导入报错] [位置列表] [详情]", panel["help"])
        panel = self.panel(self.click(panel, "恢复", "导入报错"))
        self.assertEqual(panel["row"], 4)
        panel = self.panel(self.click(panel, "last"))
        self.assertEqual(panel["row"], 5)
        panel = self.panel(self.click(panel, "详情"))
        self.assertEqual((panel["row"], panel["popup"]), (5, 1))
        panel = self.panel(self.click(panel, "收起"))
        self.assertEqual((panel["row"], panel["popup"]), (5, 0))
        self.send(self.click(panel, "恢复"), b"[pending-input]")
        self.send(b"'input'\r", b"saved-input")
        self.send(b'test "$root" = "$$" && echo resumed-\'root\'\r', b"resumed-root")
        self.send(HIDE + b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_alias_edit_preserves_session_selection_and_pending_input(self):
        panel = self.panel(b":set mouse=a ttymouse=sgr mousetime=0\r vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        selected = self.panel(self.click(panel, "last"))
        details = self.panel(self.click(selected, "详情"))
        editor = self.panel(self.click(details, "改名"))
        self.assertIn("@root", editor["edit"])
        duplicate = self.panel(b"\x15file" + self.click(editor, "保存"))
        self.assertIn("已占用", duplicate["note"])
        invalid = self.panel(b"\x151-bad\r")
        self.assertIn("英文开头", invalid["note"])
        cancelled = self.panel(self.click(invalid, "取消"))
        self.assertEqual((cancelled["row"], cancelled["popup"]), (5, 1))
        self.assertIn("@root", cancelled["details"][0])
        editor = self.panel(self.click(cancelled, "改名"))
        renamed = self.panel(b"\x15build" + self.click(editor, "保存"))
        self.assertEqual((renamed["row"], renamed["popup"]), (5, 1))
        self.assertIn("@build", renamed["details"][0])
        self.assertIn("@build", renamed["rows"][1])
        self.send(self.click(renamed, "返回"), b"[source:@file,@build:1:1:]")
        self.send(b":SimpleTerminalLocal @build\r", b"[picker:@build]")
        self.send(b"\r", b"[pending-input]")
        self.send(b"'input' && test \"$root\" = \"$$\" && echo same-'root'\r", b"same-root")
        self.send(HIDE + b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_alias_edit_on_filtered_original_returns_to_same_running_job(self):
        shell = self.shell(b":set mouse=a ttymouse=sgr mousetime=0\r" + HIDE)
        self.send(b"echo saved-", b"[pending-input]")
        panel = self.panel(self.switch(shell) + b"@file")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        details = self.panel(self.click(panel, "详情"))
        editor = self.panel(self.click(details, "改名"))
        empty = self.panel(b"\x15\r", b"")
        self.assertEqual(empty["row"], 4)
        self.assertNotIn("@file", empty["details"][0])
        self.assertIn("@root", empty["rows"][1])
        editor = self.panel(self.click(empty, "改名"), b"")
        self.assertNotIn("@file", editor["edit"])
        changed = self.panel(b"server\r", b"@server")
        self.assertIn("@server", changed["details"][0])
        restored = self.shell(self.click(changed, "返回"))
        self.assertEqual(shell["buf"], restored["buf"])
        self.assertIn("@server", restored["row"])
        self.send(b"'input' && test \"$file\" = \"$$\" && echo same-'file'\r", b"same-file")
        self.send(HIDE + b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_alias_edit_rechecks_project_boundaries_before_saving(self):
        panel = self.panel(b":set mouse=a ttymouse=sgr mousetime=0\r vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        selected = self.panel(self.click(panel, "last"))
        details = self.panel(self.click(selected, "详情"))
        editor = self.panel(self.click(details, "改名"))
        self.assertIn("@root", editor["edit"])
        # A new nested project can exclude a running shell even though
        # the originating editor's buffer, path and cwd have not changed.
        (self.source.parent / "pyproject.toml").touch()
        rejected = self.panel(b"\x15build" + self.click(editor, "保存"))
        self.assertIn("项目已变化", rejected["note"])
        self.send(self.click(rejected, "取消") + b"\x1b", b"[source:@file,@root:1:1:]")
        panel = self.panel(b" vTh")
        selected = self.panel(self.click(panel, "last"))
        self.assertIn("@root", selected["rows"][1])
        self.assertIn("仅恢复", selected["rows"][1])
        self.assertNotIn("改名", self.panel(self.click(selected, "详情")))
        self.send(b"\x1b:SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_alias_edit_rejects_a_stale_visit(self):
        panel = self.panel(b":set mouse=a ttymouse=sgr mousetime=0\r"
                           b":autocmd BufEnter SimpleFinder ++once SimpleTerminalAlias @outside\r vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        details = self.panel(self.click(panel, "详情"))
        editor = self.panel(self.click(details, "改名"))
        self.assertIn("@file", editor["edit"])
        rejected = self.panel(b"\x15changed\r")
        self.assertIn("已变化", rejected["note"])
        cancelled = self.panel(b"\x1b")
        self.send(self.click(cancelled, "返回"), b"[source:@outside,@root:1:1:]")
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_narrow_picker_and_mouse_opt_out(self):
        panel = self.panel(b":let g:simplefinder_panel_width = 24\r:set mouse=a ttymouse=sgr\r vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        self.assertEqual(panel["extra"], "[导入报错] [位置列表]")
        self.assertRegex(panel["help"], r"^\[恢复\] \[详情\] +\[返回\]$")
        self.assertNotIn("…", panel["title"])
        self.send(self.click(panel, "返回"), b"[source:@file,@root:1:1:]")
        panel = self.panel(b":set mouse=\r:SimpleTerminalLocal\r")
        self.assertIn("^V 报错", panel["help"])
        self.assertFalse(panel["mouse"])
        self.send(b"\x1b:SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_compact_session_details_and_import_share_a_40_column_terminal(self):
        self.shell(HIDE)
        self.send(b"echo 'text.txt:1:4: error: bad'; echo compact-'ready'\r", b"compact-ready")
        self.send(HIDE + b":let g:simplefinder_position = 'left'\r:set mouse=a ttymouse=sgr mousetime=0\r"
                  b":autocmd VimResized * call echoraw('[reflow:' .. &columns .. ']')\r", b"[source:")
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 40, 0, 0))
        os.kill(self.proc.pid, signal.SIGWINCH)
        self.send(b"", b"[reflow:40]")
        panel = self.panel(b" vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        self.assertIn("[导入报错] [位置列表]", panel["extra"])
        self.assertEqual(panel["rows"][0].count("src"), 1)
        preview = self.panel(self.click(panel, "详情"))
        self.assertEqual(preview["popup"], 1)
        self.assertIn("当前会话", preview["details"])
        self.assertIn("可导入报错", preview["details"])
        self.assertEqual(preview["details"][-1], str(self.source.parent) + "/")
        self.assertNotIn("error: bad", " ".join(preview["details"]))
        older = self.panel(self.click(preview, "last"))
        self.assertIn("运行中", older["details"])
        self.assertEqual(older["details"][-1], str(self.project) + "/")
        editor = self.panel(self.click(older, "改名"))
        self.assertIn("@root", editor["edit"])
        editor = self.panel(self.click(editor, "保存", "取消"))
        self.assertEqual(editor["popup"], 2)
        older = self.panel(self.click(editor, "取消"))
        cancelled = self.panel(self.click(older, "导入报错", "位置列表"))
        self.assertEqual((cancelled["popup"], cancelled["row"]), (1, 5))
        selected = self.panel(self.click(cancelled, "first"))
        self.send(self.click(selected, "位置列表"), b"[source:@file,@root:1:1:]")
        self.send(b":lclose\r:call echoraw('loc=' .. getloclist(0)[0].text .. len(getqflist()))\r",
                  b"loc=error: bad0")
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_session_import_buttons_follow_the_selected_project(self):
        other = self.log.parent / "other"
        other.mkdir()
        (other / "other.txt").write_text("other project\n")
        (other / "pyproject.toml").touch()
        self.send(b":set mouse=a ttymouse=sgr mousetime=0\r:edit other/other.txt\r vTs", b"[shell ")
        self.send(b"PS1=other-'ready>'\r", b"other-ready>")
        self.send(HIDE + b":SimpleTerminalAlias @other\r:buffer #\r", b"[source:@other,@file,@root:1:1:]")
        panel = self.panel(b" vTh", b"@other")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        self.assertIn("仅恢复", panel["rows"][0])
        self.assertNotIn("导入报错", panel)
        self.assertNotIn("位置列表", panel)
        preview = self.panel(self.click(panel, "详情"), b"@other")
        self.assertIn("仅可恢复", preview["details"])
        self.assertNotIn("改名", preview)
        selected = self.panel(self.click(preview, "last"), b"@other")
        self.assertIn("导入报错", selected)
        self.assertIn("位置列表", selected)
        self.assertNotIn("仅可恢复", selected["details"])
        other_row = self.panel(self.click(selected, "first"), b"@other")
        self.assertNotIn("导入报错", other_row)
        self.assertNotIn("位置列表", other_row)
        self.send(self.click(other_row, "恢复"), b"other-ready>")
        self.send(HIDE + b":SimpleTerminalKill\r:SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()

    def test_mouse_imports_leave_the_other_shell_and_source_untouched(self):
        self.send(HIDE, b"[shell ")
        self.send(b"echo 'text.txt:1:3: error: failed'; echo output-'ready'\r", b"output-ready")
        self.send(HIDE + b":SimpleTerminalLocal @root\r", b"[picker:@root]")
        self.send(b"\r", b"[pending-input]")
        self.send(HIDE, b"[source:@root,@file:1:1:]")
        for action, check in (
            ("导入报错", b":cclose\r:call echoraw('qf=' .. getqflist()[0].text)\r"),
            ("位置列表", b":lclose\r:call echoraw('loc=' .. getloclist(0)[0].text)\r"),
        ):
            # Both entry points return to the editor after an import.
            start = self.switch(self.shell(HIDE)) if action == "导入报错" else b" vTh"
            panel = self.panel(start, b"@root")
            if not panel["mouse"]:
                self.skipTest("Finder clicks require KeyInputPre")
            panel = self.panel(self.click(panel, "last"), b"@root")
            self.send(self.click(panel, action), b"[source:@root,@file:1:1:]")
            self.send(check, b"=error: failed")
        self.send(HIDE, b"[pending-input]")
        self.send(b"'input'\r", b"saved-input")
        self.send(HIDE + b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.send(b":call echoraw('kept=' .. getline(1))\r", b"kept=initial dirty")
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

    def test_session_picker_recovers_controls_after_resize(self):
        def resize(columns):
            fcntl.ioctl(self.fd, termios.TIOCSWINSZ, struct.pack("HHHH", 24, columns, 0, 0))
            os.kill(self.proc.pid, signal.SIGWINCH)
            self.send(b"", f"[reflow:{columns}]".encode())
            panel = self.panel(b"")
            self.assertEqual(panel["row"], 5)
            return panel

        panel = self.panel(b":let g:simplefinder_panel_width = 48\r:set mouse=a ttymouse=sgr mousetime=0\r"
                           b":autocmd VimResized * call echoraw('[reflow:' .. &columns .. ']')\r"
                           b":nnoremap <F11> <Cmd>vertical resize 32<CR>\r vTh")
        if not panel["mouse"]:
            self.skipTest("Finder clicks require KeyInputPre")
        panel = self.panel(self.click(panel, "last"))
        wide = self.panel(self.click(panel, "详情"))
        small = resize(24)
        self.assertNotIn("导入报错", small["help"])
        self.assertEqual(small["popup"], 0)
        normal = resize(80)
        self.assertIn("[位置列表] [收起]", normal["help"])
        self.assertEqual(normal["popup"], 1)
        self.assertEqual(resize(106)["help"], wide["help"])
        # A manual divider adjustment takes precedence over the configured width.
        self.panel(b"\x1b[23~")
        manual = resize(110)
        self.assertEqual(manual["first"]["col"], 110 - 32 + 1)
        self.send(self.click(manual, "返回"), b"[source:@file,@root:1:1:]")
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r", b"[source::1:1:]")
        self.quit()


if __name__ == "__main__":
    unittest.main()
