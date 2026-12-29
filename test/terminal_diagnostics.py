#!/usr/bin/env python3
"""Real Vim, nested shell and quickfix handoff in each plain terminal."""
import json
import unittest

import terminal_host


class Diagnostics(unittest.TestCase):
    send = terminal_host.Host.send
    launch = terminal_host.Host.launch
    quit = terminal_host.Host.quit

    def test_shell_buttons_on_the_diagnostic_bar(self):
        def snapshot(keys):
            self.send(keys + b":call Snapshot()\r", b"[buttons-ready]")
            state = json.loads((self.log.parent / "bar").read_text())
            self.assertEqual(state["err"], "")
            return state

        def click(state, name):
            x = state["cells"].index(name) + 1
            row = state["row"]
            return f"\x1b[<0;{x};{row}M\x1b[<0;{x};{row}m".encode()

        for local in (False, True):
            with self.subTest(location=local):
                self.launch("forge", "let g:simpleterminal_shell = '/bin/sh'\nset mousetime=0",
                            VIMRC_SKIP_PLUGINS="0", local=r"""
function! Snapshot() abort
  redraw!
  let state = {'row':&lines-1, 'err':v:errmsg, 'kind':&buftype, 'source':getline('.'),
        \ 'size':len(getqflist()) + len(getloclist(0)), 'win':win_getid(), 'count':winnr('$')}
  let state.cells = map(range(1,&columns), {_, col -> screenstring(state.row, col)})
  call writefile([json_encode(state)], $HOME .. '/bar')
  call echoraw('[buttons-ready]')
endfunction
""")
                self.send(b"A dirty\x1b vTs", "F8 隐藏".encode())
                self.send(b"pid=$$; printf '\\nsrc/text.txt:1:2: warning: original\\n'; echo first-'ready'\r",
                          b"first-ready")
                source = snapshot(b"\x1b[19~" + (b" vQ" if local else b" vq"))
                self.assertIn("E 0  W 1", "".join(source["cells"]))
                self.send(click(source, "原"), "F8 隐藏".encode())
                self.send(b'test "$pid" = "$$" && printf "\\nsrc/text.txt:1:3: error: next\\n"; '
                          b"echo same-'shell'\r", b"same-shell")
                refreshed = snapshot(b"\x1b[19~" + click(source, "刷"))
                self.assertEqual(refreshed["size"], 2)
                self.assertIn("E 1  W 1", "".join(refreshed["cells"]))
                self.assertEqual(refreshed["win"], source["win"])
                panel = snapshot(b"\x17j2G")
                self.assertEqual(panel["kind"], "quickfix")
                self.send(click(panel, "原"), "F8 隐藏".encode())
                restored = snapshot(b"\x1b[19~")
                for field in ("win", "kind", "source", "size"):
                    self.assertEqual(restored[field], panel[field])
                back = snapshot(b"\x17k")
                cleared = snapshot(click(back, "清"))
                self.assertEqual((cleared["count"], cleared["size"], cleared["source"]), (1, 0, "initial dirty"))
                snapshot(b":SimpleTerminalKill\r")
                self.quit()
                self.doCleanups()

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

    def launch_refresh(self, host, before=""):
        self.launch(host, "let g:simpleterminal_shell = '/bin/sh'\n" + before, VIMRC_SKIP_PLUGINS="0", local=r"""
let g:published = 0
autocmd User SimpleResultsChanged let g:published += 1
function! RefreshState() abort
  let fields = {'id':0, 'nr':0, 'idx':0, 'changedtick':0, 'context':0, 'title':0, 'items':0}
  let s = {'quickfix':getqflist(fields), 'local':getloclist(0, fields)}
  for info in [s.quickfix, s.local]
    call map(info.items, {_, r -> [fnamemodify(bufname(r.bufnr), ':t'), r.lnum, r.col, r.text]})
  endfor
  let s.source = [win_getid(), bufnr(), getpos('.'), getline(1), &modified, getcwd(), getreg('"')]
  let s.shells = simpleterminal#HiddenLocals()
  let s.selected = simpleterminal#HiddenLocals(get(s.quickfix.context, 'session', -1))
  let s.can = [JVideCanRefreshDiagnostics(v:false), JVideCanRefreshDiagnostics(v:true)]
  let s.actions = VimrcWorkbenchCapabilities(['simple_host_refresh', 'simple_host_refresh_locations'])
  let s.origins = VimrcWorkbenchCapabilities(['simple_host_origin', 'simple_host_origin_locations'])
  let s.message = get(split(execute('messages'), "\n"), -1, '')
  let s.published = g:published
  let s.error = v:errmsg
  call writefile([json_encode(s)], $HOME .. '/refresh')
  call echoraw('[refresh-state]')
endfunction
function! PanelState() abort
  let fields = {'id':0, 'idx':0, 'changedtick':0}
  let local = win_gettype() ==# 'loclist'
  let p = {'list':local ? getloclist(0, fields) : getqflist(fields), 'key':maparg('s', 'n')}
  let p.window = [win_getid(), bufnr(), win_gettype(), line('.')]
  let p.error = v:errmsg
  call writefile([json_encode(p)], $HOME .. '/panel')
  call echoraw('[panel-state]')
endfunction
""")

    def refresh_state(self, keys):
        self.send(keys + b":call RefreshState()\r", b"[refresh-state]")
        state = json.loads((self.log.parent / "refresh").read_text())
        self.assertEqual(state["error"], "")
        return state

    def panel_state(self, keys):
        self.send(keys + b":call PanelState()\r", b"[panel-state]")
        panel = json.loads((self.log.parent / "panel").read_text())
        self.assertEqual(panel["error"], "")
        return panel

    def test_shell_panel_without_workbench_revalidates_the_editor_project(self):
        self.launch_refresh("ember", "let g:vimrc_workbench_enable = 0")
        self.send(b":call echoraw('[root=' .. VimrcCachedRoot() .. ']')\r", b"[root=]")
        self.send(b":call simpleterminal#OpenLocal(VimrcProjectRoot('', v:true))\r", "F8 隐藏".encode())
        self.send(b"original=$$; printf '\\n%s\\n' 'src/text.txt:1:2: original'; echo built-'one'\r", b"built-one")
        source = self.refresh_state(b"\x1b[19~:JVideDiagnostics\r:cclose\r:JVideDiagnostics!\r:lclose\r")
        self.assertEqual(source["can"], [True, True])
        for panel, close, bang in ((b":copen\r", b":cclose\r", ""), (b":lopen\r", b":lclose\r", "!")):
            opened = self.panel_state(panel)
            self.assertEqual(opened["key"], f"<Cmd>JVideDiagnosticsShell{bang}<CR>")
            for action in (b"s", f":JVideDiagnosticsShell{bang}\r".encode()):
                self.send(action, "F8 隐藏".encode())
                self.send(b'test "$original" = "$$" && echo same-\'shell\'\r', b"same-shell")
                self.assertEqual(self.panel_state(b"\x1b[19~"), opened)
            # No window change or cache update. The new marker now owns
            # the source. Both the shortcut and the runtime must refuse.
            marker = self.source.parent / "pyproject.toml"
            marker.touch()
            self.send(b"s", "无法恢复原内嵌终端".encode())
            self.send(b":let r = simpleterminal#HiddenLocals()[0]\r"
                      b":call echoraw('[panel:' .. simpleterminal#ResumeLocal(r.bufnr, r.visit, v:true) .. ']')\r",
                      b"[panel:v:false]")
            self.assertEqual(self.panel_state(b""), opened)
            marker.unlink()
            self.refresh_state(close)
        self.send(b":SimpleTerminalKill\r:call echoraw('ok:' .. v:errmsg .. '!')\r", b"ok:!")
        self.quit()

    def test_diagnostics_shell_and_f8_return_to_the_right_process_and_panel(self):
        for host in terminal_host.HOSTS:
            with self.subTest(host=host):
                self.launch_refresh(host)
                self.send(b"A dirty\x1b vTs", "F8 隐藏".encode())
                self.send(b"build=$$; printf '\\n%s\\n' 'src/text.txt:1:2: build' 'src/text.txt:1:3: two'; "
                          b"echo built-'first'\r", b"built-first")
                # An unfinished command must remain untouched across both
                # importing the output and returning to the original job.
                self.send(b"echo saved-", b"saved-")
                self.send(b"\x1b[19~:SimpleTerminalAlias @build\r:JVideDiagnostics @build\r:cclose\r"
                          b":SimpleTerminalAlias @renamed\r vTs", "F8 隐藏".encode())
                self.send(b"watch=$$; printf '\\n%s\\n' 'src/text.txt:1:4: watch' 'src/text.txt:1:5: next'; "
                          b"echo watch-'ready'\r", b"watch-ready")
                before = self.refresh_state(b"\x1b[19~:SimpleTerminalAlias @build\r:JVideDiagnostics! @build\r:lclose\r")
                self.assertEqual(before["origins"], ["simple_host_origin", "simple_host_origin_locations"])
                self.assertEqual(before["selected"], [before["shells"][1]])
                # Vim shares the context dictionary. Redirecting it in
                # place to a different live process must not grant access.
                altered = self.refresh_state(b":let g:ctx = getqflist({'context':0}).context\r"
                                             b":let g:saved = copy(g:ctx)\r"
                                             b":call extend(g:ctx, getloclist(0, {'context':0}).context)\r"
                                             b":JVideDiagnosticsShell\r")
                self.assertEqual(altered["quickfix"]["changedtick"], before["quickfix"]["changedtick"])
                self.assertEqual(altered["quickfix"]["context"], before["local"]["context"])
                self.assertEqual(altered["origins"], ["simple_host_origin_locations"])
                self.assertEqual(altered["actions"], ["simple_host_refresh_locations"])
                self.assertIn("无法恢复原内嵌终端", altered["message"])
                self.assertEqual(altered["shells"], before["shells"])
                self.assertEqual(self.panel_state(b":copen\r")["key"], "")
                self.assertEqual(self.refresh_state(b":cclose\r:call extend(g:ctx, g:saved)\r")["quickfix"],
                                 before["quickfix"])
                for kind, panel, close, bang, var, key in (
                    ("quickfix", b":copen\r", b":cclose\r", "", b"build", b" vj"),
                    ("loclist", b":lopen\r", b":lclose\r", "!", b"watch", b" vJ"),
                ):
                    opened = self.panel_state(panel + b"2G")
                    self.assertEqual(opened["window"][2:], [kind, 2])
                    self.assertEqual(opened["key"], f"<Cmd>JVideDiagnosticsShell{bang}<CR>")
                    self.send(b"s", "F8 隐藏".encode())
                    if not bang:
                        self.send(b"'input'\r", b"saved-input")
                    self.send(b'test "$$" = "$' + var + b'" && echo exact-\'panel\'\r', b"exact-panel")
                    self.assertEqual(self.panel_state(b"\x1b[19~"), opened)
                    self.send(close + key, "F8 隐藏".encode())
                    self.send(b'test "$$" = "$' + var + b'" && echo exact-\'source\'\r', b"exact-source")
                    after = self.refresh_state(b"\x1b[19~")
                    for field in ("source", "quickfix", "local", "published"):
                        self.assertEqual(after[field], before[field])
                stopped = self.refresh_state(b":SimpleTerminalKill\r:SimpleTerminalKill\r")
                self.assertEqual(stopped["origins"], [])
                self.assertEqual(stopped["selected"], [])
                self.quit()
                self.assertEqual(self.source.read_text(), "initial\n")
                self.assertFalse(self.log.exists())
                self.doCleanups()

    def test_refresh_follows_original_process_and_selection(self):
        for host in terminal_host.HOSTS:
            with self.subTest(host=host):
                self.launch_refresh(host)
                (self.project / "other.txt").write_text("other\n")
                self.send(b"A dirty\x1b:let @\" = 'kept'\r vTs", "F8 隐藏".encode())
                self.send(b"printf '\\n%s\\n' 'src/text.txt:1:1: error: first' 'src/text.txt:1:2: warning: keep'; "
                          b"echo built-'one'\r", b"built-one")
                first = self.refresh_state(b"\x1b[19~:SimpleTerminalAlias @build\r"
                                           b":JVideDiagnostics @build\r:cc 2\r:cclose\r"
                                           b":JVideDiagnostics! @build\r:ll 1\r:lclose\r")
                self.assertEqual(first["can"], [True, True])
                self.assertEqual(first["actions"], ["simple_host_refresh", "simple_host_refresh_locations"])
                for kind, idx in (("quickfix", 2), ("local", 1)):
                    self.assertEqual(first[kind]["idx"], idx)
                    self.assertEqual(first[kind]["context"]["session"], first["shells"][0]["bufnr"])
                    self.assertEqual(first[kind]["context"]["vimrc"], "terminal")
                # Renaming alone and opening a closed panel should not use
                # a history slot or reset the selected item.
                same = self.refresh_state(b":SimpleTerminalAlias @renamed\r:JVideDiagnosticsRefresh\r:cclose\r"
                                          b":JVideDiagnosticsRefresh!\r:lclose\r")
                for key in ("quickfix", "local", "source"):
                    self.assertEqual(same[key], first[key])
                self.assertEqual(same["published"], first["published"] + 2)

                # Reopening changes the visit number. Age out the old
                # messages, then give the old name to another live shell.
                self.send(b"\x1b[19~", "F8 隐藏".encode())
                self.send(b"seq 2050; printf '%s\\n' 'other.txt:1:2: warning: keep' 'src/text.txt:1:2: error: new' "
                          b"'src/text.txt:4:3: warning: keep'; echo moved-'ready'\r", b"moved-ready")
                self.send(b"\x1b[19~ vTs", "F8 隐藏".encode())
                self.send(b"watch=$$; printf '\\n%s\\n' 'src/text.txt:1:4: error: wrong'; echo watch-'ready'\r",
                          b"watch-ready")
                before = self.refresh_state(b"\x1b[19~:SimpleTerminalAlias @build\r")
                self.assertEqual([s["alias"] for s in before["shells"]], ["@build", "@renamed"])
                self.assertEqual(before["source"], first["source"])
                self.assertEqual(before["can"], [True, True])
                quickfix = self.refresh_state(b" vg")
                self.assertEqual(quickfix["local"], first["local"])
                local = self.refresh_state(b":cclose\r vG")
                self.assertEqual(local["quickfix"], quickfix["quickfix"])
                for kind, state in (("quickfix", quickfix), ("local", local)):
                    self.assertEqual(state["source"], first["source"])
                    self.assertEqual(state["shells"], before["shells"])
                    self.assertEqual(state[kind]["context"], first[kind]["context"])
                    self.assertEqual(state[kind]["nr"], first[kind]["nr"] + 1)
                    self.assertIn("@renamed", state[kind]["title"])
                    self.assertEqual(state[kind]["items"], [["other.txt", 1, 2, "warning: keep"],
                                                          ["text.txt", 1, 2, "error: new"],
                                                          ["text.txt", 4, 3, "warning: keep"]])
                # The quickfix message moved to a later line in the same
                # file. The local one disappeared, so prefer the nearest row.
                self.assertEqual(quickfix["quickfix"]["idx"], 3)
                self.assertEqual(local["local"]["idx"], 2)
                self.assertEqual(local["published"], before["published"] + 2)
                same = self.refresh_state(b":JVideDiagnosticsRefresh!\r:lclose\r:JVideDiagnosticsRefresh\r:cclose\r")
                for key in ("quickfix", "local", "source", "shells"):
                    self.assertEqual(same[key], local[key])
                self.send(b"\x1b[19~", "F8 隐藏".encode())
                self.send(b'test "$watch" = "$$" && echo same-\'watch\'\r', b"same-watch")
                stopped = self.refresh_state(b"\x1b[19~:SimpleTerminalKill\r:SimpleTerminalKill\r")
                self.assertEqual(stopped["actions"], [])
                self.assertEqual(stopped["shells"], [])
                self.quit()
                self.assertEqual(self.source.read_text(), "initial\n")
                self.assertFalse(self.log.exists())
                self.doCleanups()

    def test_refresh_restores_tracking_after_an_external_selection_change(self):
        self.launch_refresh("ember")
        self.send(b" vTs", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' 'src/text.txt:1:2: error: build'; echo built-'one'\r", b"built-one")
        self.send(b"\x1b[19~:JVideDiagnostics\r:cclose\r:JVideDiagnostics!\r:lclose\r",
                  "JVide [E] · text.txt".encode())
        # Changing just the Vim selection advances changedtick. The title
        # must drop stale markers until an explicit refresh verifies the rows.
        for keys, close in ((b" vg", b":cclose\r"), (b" vG", b":lclose\r")):
            self.send(b":call setqflist([], 'a', {'idx': 1})\r"
                      b":call setloclist(0, [], 'a', {'idx': 1})\r", "JVide · text.txt".encode())
            edited = self.refresh_state(b"")
            self.assertEqual(edited["origins"], [])
            self.send(keys, "JVide [E] · text.txt".encode())
            current = self.refresh_state(close)
            self.assertEqual(current["origins"],
                             ["simple_host_origin" if keys == b" vg" else "simple_host_origin_locations"])
            for key in ("quickfix", "local", "source", "shells"):
                self.assertEqual(current[key], edited[key])
        self.send(b":SimpleTerminalKill\r:call echoraw('ok:' .. v:errmsg .. '!')\r", b"ok:!")
        self.quit()

    def test_refresh_requires_the_recorded_origin_even_after_clear(self):
        self.launch_refresh("anvil")
        self.send(b" vTs", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' 'src/text.txt:1:1: original'; echo built-'one'\r", b"built-one")
        self.send(b"\x1b[19~:JVideDiagnostics\r:cclose\r vTs", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' 'src/text.txt:1:2: different'; echo built-'two'\r", b"built-two")
        initial = self.refresh_state(b"\x1b[19~:JVideDiagnostics!\r:lclose\r"
                                     b":let g:one = copy(getqflist({'context':0}).context)\r"
                                     b":let g:two = copy(getloclist(0, {'context':0}).context)\r")
        self.assertEqual(initial["can"], [True, True])
        for kind, bang, setter, other, own, can in (
            ("quickfix", b"", b":call setqflist(", b"g:two", b"g:one", [False, True]),
            ("local", b"!", b":call setloclist(0, ", b"g:one", b"g:two", [True, False]),
        ):
            cleared = self.refresh_state(b":JVideDiagnosticsClear" + bang + b"\r")
            self.assertEqual(cleared[kind]["items"], [])
            self.assertEqual(cleared["can"], [True, True])
            # Replacing context advances the tick without changing the
            # list ID. A newly minted ID with a copied context is also stale.
            for mutation in (b"[], 'a', {'context':" + other + b"})",
                             b"[], ' ', {'context':" + own + b", 'items':[{'text':'copy'}]})"):
                edited = self.refresh_state(setter + mutation + b"\r")
                blocked = self.refresh_state(b":JVideDiagnosticsRefresh" + bang + b"\r")
                self.assertIn("来源已变化", blocked["message"])
                self.assertEqual(blocked["can"], can)
                for field in ("quickfix", "local", "shells", "published"):
                    self.assertEqual(blocked[field], edited[field])
            back = b":lolder\r" if bang else b":colder\r"
            restored = self.refresh_state(back + setter + b"[], 'a', {'context':" + own + b"})\r"
                                          b":JVideDiagnosticsRefresh" + bang + b"\r")
            self.assertEqual(restored[kind]["items"], initial[kind]["items"])
            self.assertEqual(restored["shells"], initial["shells"])
        self.send(b":SimpleTerminalKill\r:SimpleTerminalKill\r:call echoraw('ok:' .. v:errmsg .. '!')\r", b"ok:!")
        self.quit()

    def test_refresh_rejects_unrelated_lists_projects_and_reused_aliases(self):
        self.launch_refresh("forge")
        other = self.log.parent / "other"
        other.mkdir()
        (other / "pyproject.toml").touch()
        (other / "note.txt").write_text("other\n")
        self.send(b" vTs", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' 'src/text.txt:1:1: error: build'; echo built-'one'\r", b"built-one")
        first = self.refresh_state(b"\x1b[19~:SimpleTerminalAlias @build\r:JVideDiagnostics\r:cclose\r"
                                   b":let @\" = 'src/text.txt:1:2: own'\r:JVideDiagnostics! @\r:lclose\r:JVideReload\r")
        self.assertEqual(first["can"], [True, False])
        self.assertEqual(first["actions"], ["simple_host_refresh"])
        self.assertEqual(first["origins"], ["simple_host_origin"])
        opened = self.panel_state(b":copen\r")
        self.assertEqual(opened["key"], "<Cmd>JVideDiagnosticsShell<CR>")
        self.assertEqual(self.panel_state(b":call setqflist([{'text':'other'}])\r")["key"], "")
        self.assertEqual(self.panel_state(b":colder\r"), opened)
        self.assertEqual(self.refresh_state(b":cclose\r")["quickfix"], first["quickfix"])

        def rejected(keys, warning):
            current = self.refresh_state(keys)
            self.assertIn(warning, current["message"])
            for key in ("quickfix", "local", "published"):
                self.assertEqual(current[key], first[key])
            return current["can"]

        rejected(b":JVideDiagnosticsRefresh!\r", "并非来自内嵌终端")
        rejected(b":JVideDiagnosticsShell!\r", "无法恢复原内嵌终端")
        self.assertEqual(self.panel_state(b":lopen\r")["key"], "")
        rejected(b":lclose\r:let b:vimrc_remote_read = {'pending':1}\r:JVideDiagnosticsShell\r", "无法恢复原内嵌终端")
        rejected(b":unlet b:vimrc_remote_read\r:let $SSH_TTY = 'pts/0'\r:JVideDiagnosticsShell\r", "无法恢复原内嵌终端")
        self.send(b":unlet $SSH_TTY\r:call echoraw('local:' .. v:errmsg .. '!')\r", b"local:!")
        self.assertEqual(rejected(b":edit other/note.txt\r:JVideDiagnosticsRefresh\r", "当前项目"), [False, False])
        rejected(b":JVideDiagnosticsShell\r", "无法恢复原内嵌终端")
        self.send(b":buffer 1\r\x1b[19~", "F8 隐藏".encode())
        self.send(b"seq 2050; echo clean-'ready'\r", b"clean-ready")
        rejected(b"\x1b[19~:JVideDiagnosticsRefresh\r", "没有可用的项目文件位置")
        self.send(b":SimpleTerminalKill\r vTs", "F8 隐藏".encode())
        self.send(b"printf '\\n%s\\n' 'src/text.txt:1:2: wrong'; echo built-'two'\r", b"built-two")
        self.assertEqual(rejected(b"\x1b[19~:SimpleTerminalAlias @build\r:JVideDiagnosticsRefresh\r", "已退出"),
                         [False, False])
        rejected(b":JVideDiagnosticsShell\r", "无法恢复原内嵌终端")
        self.assertEqual(self.panel_state(b":copen\r")["key"], "")
        # Even a recycled terminal buffer number cannot identify the
        # original job once its channel has gone away.
        first = self.refresh_state(b":cclose\r:let g:ctx = deepcopy(getqflist({'context':0}).context)\r"
                                   b":let g:ctx.session = simpleterminal#HiddenLocal()\r"
                                   b":call setqflist([], 'a', {'context':g:ctx})\r")
        self.assertEqual(rejected(b":JVideDiagnosticsRefresh\r", "来源已变化"), [False, False])
        self.send(b":SimpleTerminalKill\r:call echoraw('ok:' .. v:errmsg .. '!')\r", b"ok:!")
        self.quit()

    def test_actions_follow_the_current_shell_and_keep_personal_keys(self):
        self.launch("ember", r"""
let g:simpleterminal_shell = '/bin/sh'
nnoremap <silent> <Space>vq <Cmd>call echoraw('[my-key]')<CR>
nnoremap <silent> <Space>vg <Cmd>call echoraw('[my-refresh]')<CR>
nnoremap <silent> <Space>vG <Cmd>call echoraw('[my-local-refresh]')<CR>
nnoremap <silent> <Space>vj <Cmd>call echoraw('[my-shell]')<CR>
nnoremap <silent> s <Cmd>call echoraw('[my-s]')<CR>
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
        self.send(b" vg", b"[my-refresh]")
        self.send(b" vG", b"[my-local-refresh]")
        self.send(b" vj", b"[my-shell]")
        self.send(b":copen\rs", b"[my-s]")
        self.send(b":cclose\r:SimpleTerminalKill\r:call Actions()\r", b"[actions:simple_host_clipboard]")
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
