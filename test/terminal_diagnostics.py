#!/usr/bin/env python3
"""Real Vim, nested shell and quickfix handoff in each plain terminal."""
import json
import unittest

import terminal_host


class Diagnostics(unittest.TestCase):
    send = terminal_host.Host.send
    launch = terminal_host.Host.launch
    quit = terminal_host.Host.quit

    def test_hidden_shell_to_source_and_back(self):
        for host in terminal_host.HOSTS:
            with self.subTest(host=host):
                self.launch(host, "let g:simpleterminal_shell = '/bin/sh'\nlet g:simplecc_prompt_install = 0",
                            VIMRC_SKIP_PLUGINS="0", local=r"""
autocmd SafeState * if mode() ==# 'n' | call echoraw(printf('[here:%s:%d]', getline(1), col('.'))) | endif
function! Snapshot() abort
  let rows = map(getqflist(), {_, r -> [fnamemodify(bufname(r.bufnr), ':t'), r.lnum, r.col, r.type, r.text]})
  call writefile([json_encode([rows, getline(1), &modified, getcwd() ==# $HOME, v:errmsg])], $HOME .. '/rows')
  call echoraw('[snapshot]')
endfunction
""")
                (self.project / "main.ts").write_text("中🙂x\n")
                self.send(b"A dirty\x1b vTs", "F8 隐藏".encode())
                self.send(b"pid=$$; PS1=ready-'here>'\r", b"ready-here>")
                # Include scrollback, a repeated message, an outside path
                # and the live screen. Do not type a second shell command
                # until the first one has actually finished.
                self.send(b"printf '%s\\n' 'main.ts(1,4): error TS1' 'main.ts(1,4): error TS1'; "
                          b"seq 40; echo '/etc/hosts:1: denied'; echo 'src/text.txt:1:2: warning: check'; "
                          b"echo done-'now'\r", b"done-now")
                self.send(b"\x1b[19~ vq:call Snapshot()\r", b"[snapshot]")
                rows = json.loads((self.log.parent / "rows").read_text())
                self.assertEqual(rows, [[["main.ts", 1, 8, "E", "error TS1"],
                                         ["text.txt", 1, 2, "W", "warning: check"]],
                                       "initial dirty", 1, 1, ""])
                self.send(b":cfirst\r", "[here:中🙂x:8]".encode())
                self.send(b"]q", b"[here:initial dirty:2]")
                self.send(b"\x1b[19~", "F8 隐藏".encode())
                self.send(b'test "$pid" = "$$" && echo same-\'shell\'\r', b"same-shell")
                # The filename also appears in terminal scrollback. Wait
                # until Normal mode is ready in the original source window.
                self.send(b"exit 0\r", b"[here:initial dirty:2]")
                self.quit()
                self.assertEqual(self.source.read_text(), "initial\n")
                self.assertFalse(self.log.exists())
                self.doCleanups()

    def test_file_shell_resolves_parent_inside_project_and_keeps_quickfix(self):
        self.launch("frost", "let g:simpleterminal_shell = '/bin/sh'", VIMRC_SKIP_PLUGINS="0")
        (self.project / "root.txt").write_text("root\n")
        self.send(b":call setqflist([{'text':'keep'}])\r vT\ts", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' '../root.txt:1:1: root' 'text.txt:1:2: local'; echo done-'now'\r",
                  b"done-now")
        self.send(b"\x1b[19~ vQ:call echoraw(json_encode([getqflist()[0].text, "
                  b"map(getloclist(0), {_, r -> fnamemodify(bufname(r.bufnr), ':t')})]))\r",
                  b'["keep",["root.txt","text.txt"]]')
        self.send(b":SimpleTerminalKill\r:call echoraw('killed:' .. v:errmsg .. '!')\r", b"killed:!")
        self.quit()

    def test_compact_rows_keep_native_enter_and_full_clipboard(self):
        self.launch("forge", r"""
let g:simpleclipboard_daemon_enabled = 0
let g:simpleclipboard_disable_osc52 = 1
let g:simpleclipboard_copy_command = ['/bin/sh', '-c', 'cat > "$HOME/copied"']
""", VIMRC_SKIP_PLUGINS="0", local=r"""
function! CopyPanel(local) abort
  let info = a:local ? getloclist(0, {'winid':0}) : getqflist({'winid':0})
  call win_gotoid(info.winid)
  call writefile(getline(1, '$'), $HOME .. '/shown')
  call delete($HOME .. '/copied')
  execute a:local ? 'SimpleCopyLoclist!' : 'SimpleCopyQuickfix!'
  for i in range(300)
    if filereadable($HOME .. '/copied') && simpleclipboard#LastCopy().outcome ==# 'success'
      call echoraw('[copied]')
      return
    endif
    sleep 10m
  endfor
endfunction
""")
        home = self.log.parent
        other = self.source.with_name("单价 test.txt")
        other.write_text("first\nsecond\n")
        message = "error: " + "缺少字段" * 24
        (home / "build.log").write_text(f"src/text.txt:1:2: {message}\nsrc/{other.name}:2:3: warning: check\n")
        for location, command, key, target in (
            (0, b":JVideDiagnostics build.log", b"2G", b"[here:second:3:]"),
            (1, b":cclose\r:JVideDiagnostics! build.log", b"1G", b"[here:initial:2:]"),
        ):
            self.send(command + f"\r:call CopyPanel({location})\r".encode(), b"[copied]")
            first, second = (home / "shown").read_text().splitlines()
            self.assertRegex(first, r"^E src/text\.txt +\|1:2\| 缺少字段.*…$")
            self.assertEqual(second, "W src/单价 test.txt|2:3| check")
            self.assertEqual((home / "copied").read_text().splitlines(),
                             [f"{self.source}:1:2: {message}", f"{other}:2:3: warning: check"])
            self.send(key + b"\r:call echoraw(printf('[here:%s:%d:%s]', getline('.'), col('.'), v:errmsg))\r",
                      target)
        self.quit()

    def test_read_named_shell_without_switching_the_current_shell(self):
        for host in terminal_host.HOSTS:
            with self.subTest(host=host):
                self.launch(host, "let g:simpleterminal_shell = '/bin/sh'", VIMRC_SKIP_PLUGINS="0", local=r"""
function! Sessions() abort
  let snapshot = {'shells': simpleterminal#HiddenLocals(), 'source': [getline(1), &modified, col('.')]}
  let snapshot.build = getcompletion('JVideDiagnostics! @b', 'cmdline')
  let snapshot.watch = getcompletion('JVideDiagnostics @w', 'cmdline')
  let snapshot.quickfix = map(getqflist(), {_, r -> [r.col, r.text]})
  let snapshot.local = map(getloclist(0), {_, r -> [r.col, r.text]})
  let snapshot.ids = [getqflist({'id': 0}).id, getloclist(0, {'id': 0}).id]
  call writefile([json_encode(snapshot)], $HOME .. '/sessions')
  call echoraw('[snapshot]')
endfunction
""")
                home = self.log.parent
                (home / "@build").write_text("src/text.txt:1:1: from disk\n")
                (home / "other").mkdir()
                (home / "other" / "pyproject.toml").touch()
                (home / "other" / "note.txt").write_text("other\n")

                def snapshot(keys):
                    self.send(keys + b":call Sessions()\r", b"[snapshot]")
                    return json.loads((home / "sessions").read_text())

                self.send(b"A dirty\x1b vT\ts", "F8 隐藏".encode())
                # Vim can draw the popup before /bin/sh prints its prompt.
                # Start each diagnostic on a fresh line even in that case.
                self.send(b"printf '\\n%s\\n' 'text.txt:1:3: warning: build'; echo first-'ready'\r", b"first-ready")
                self.send(b"\x1b[19~:SimpleTerminalAlias @build\r vTs", "F8 隐藏".encode())
                self.send(b"watch=$$; printf '\\n%s\\n' 'src/text.txt:1:4: error: watch'; echo second-'ready'\r",
                          b"second-ready")
                before = snapshot(b"\x1b[19~:SimpleTerminalAlias @watch\r:JVideDiagnostics\r:cclose\r")
                self.assertEqual(before["quickfix"], [[4, "error: watch"]])
                self.assertEqual((before["build"], before["watch"]), (["@build"], ["@watch"]))
                self.assertEqual([s["alias"] for s in before["shells"]], ["@watch", "@build"])
                named = snapshot(b":JVideDiagnostics! @build\r:lclose\r")
                self.assertEqual(named["local"], [[3, "warning: build"]])
                self.assertEqual(named["quickfix"], before["quickfix"])
                self.assertEqual(named["shells"], before["shells"])
                self.assertEqual(named["source"], before["source"])
                self.assertEqual(snapshot(b":JVideDiagnostics @bu\r:JVideDiagnostics! @missing\r"), named)
                selected = snapshot(b":JVideDiagnostics @build\r:cclose\r")
                self.assertEqual(selected["quickfix"], named["local"])
                other = snapshot(b":edit other/note.txt\r:JVideDiagnostics @watch\r")
                self.assertEqual(other["watch"], [])
                self.assertEqual(other["ids"], selected["ids"])
                disk = snapshot(b":buffer 1\r:JVideDiagnostics ./@build\r:cclose\r")
                self.assertEqual(disk["quickfix"], [[1, "from disk"]])
                self.assertEqual(disk["shells"], before["shells"])
                self.send(b"\x1b[19~", "F8 隐藏".encode())
                self.send(b'test "$watch" = "$$" && echo same-\'watch\'\r', b"same-watch")
                self.send(b"\x1b[19~:SimpleTerminalKill\r:SimpleTerminalKill\r:call echoraw('ok:' .. v:errmsg .. '!')\r",
                          b"ok:!")
                self.quit()
                self.assertEqual(self.source.read_text(), "initial\n")
                self.doCleanups()

    def test_actions_follow_the_current_shell_and_keep_personal_keys(self):
        self.launch("ember", r"""
let g:simpleterminal_shell = '/bin/sh'
nnoremap <silent> <Space>vq <Cmd>call echoraw('[my-key]')<CR>
""", VIMRC_SKIP_PLUGINS="0", local=r"""
function! Actions() abort
  let ids = ['simple_host_quickfix', 'simple_host_locations', 'simple_host_clipboard']
  call echoraw('[actions:' .. join(VimrcWorkbenchCapabilities(ids), ',') .. ']')
endfunction
""")
        self.send(b":call Actions()\r", b"[actions:simple_host_clipboard]")
        self.send(b" vTs", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' 'src/text.txt:1:2: error: action'; echo wait-'ok'\r", b"wait-ok")
        self.send(b"\x1b[19~:call Actions()\r",
                  b"[actions:simple_host_quickfix,simple_host_locations,simple_host_clipboard]")
        self.send(b" vq", b"[my-key]")
        self.send(b":VimrcAction simple_host_quickfix\r:call echoraw('got=' .. getqflist()[0].text)\r",
                  b"got=error: action")
        self.send(b":SimpleTerminalKill\r:call Actions()\r", b"[actions:simple_host_clipboard]")
        self.quit()

    def test_clipboard_never_pastes_and_rejects_a_late_result(self):
        self.launch("aether-kitty", r"""
let g:simpleclipboard_paste_command = ['/bin/sh', '-c', 'sleep 0.1; cat "$HOME/clipboard"']
""", VIMRC_SKIP_PLUGINS="0", local=r"""
autocmd User SimpleResultsChanged call echoraw('[published:' .. getqflist()[0].text .. ']')
function! CheckLate(_) abort
  call echoraw(printf('[late:%s:%s:%s:%s]', getqflist()[0].text, getline(1), getreg('"'), v:errmsg))
endfunction
""")
        clip = self.log.parent / "clipboard"
        clip.write_bytes(b"\x1b[31msrc/text.txt:1:2: error: bad\x1b[0m\r\n")
        self.send(b":let @\" = 'kept'\r vD", b"[published:error: bad]")
        clip.write_text("src/text.txt:1:3: stale\n")
        self.send(b" vD:call setqflist([{'text':'new'}]) | call timer_start(500, 'CheckLate')\r",
                  b"[late:new:initial:kept:]")
        self.quit()


if __name__ == "__main__":
    unittest.main()
