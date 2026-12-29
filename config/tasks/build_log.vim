vim9script

import './task_results.vim' as Results
import './diagnostic_bar.vim' as Bar
import '../search/terminal_view.vim' as TerminalView

# Resolve the history number afresh. Another command may have replaced the
# list in place, or Vim may have evicted it from its bounded history.
def History(log: dict<any>): dict<any>
  if !has_key(log, 'id')
    return {}
  endif
  var info = getqflist({id: log.id, nr: 0, changedtick: 0, idx: 0})
  return info.id == log.id && info.changedtick == log.tick && info.nr > 0 ? info : {}
enddef

def g:JVideHasBuildLog(): bool
  var buf = get(g:, 'jvide_build_log_buffer', -1)
  return buf > 0 && bufloaded(buf) && getbufvar(buf, '&buftype') ==# 'nofile'
    && !empty(getbufvar(buf, 'jvide_build_log', {}))
    && (bufnr() == buf || (g:VimrcLocalSource(false) && empty(win_gettype()) && !&previewwindow))
enddef

# Keep the keyboard guide on terminals without mouse reporting and when
# personal mappings own a gesture. In a direct shell the same panel also
# provides the metadata for a row of mouse controls.
def Clickable(): bool
  return exists('*g:VimrcDiagnosticClicks') && g:VimrcDiagnosticClicks() && &laststatus != 3
enddef

def LogPanel(panel: dict<any>, win: number, log: dict<any>)
  var back = get(get(w:, 'jvide_build_return', {}), 'win', 0) == win ? '返回' : '关闭'
  if panel.active
    add(panel.actions, back)
    add(panel.hints, 'q ' .. back)
  endif
  panel.title = '构建日志'
  panel.short = '日志'
  panel.total = len(log.lines)
  panel.id = get(log, 'id', 0)
  panel.tick = log.changed
  if panel.total == 0
    panel.detail = '无可跳转位置'
    if panel.active
      add(panel.hints, '/ 搜索')
    endif
  elseif getbufvar(winbufnr(win), 'changedtick') != log.changed || empty(History(log))
    panel.detail = '结果已变化'
  else
    panel.idx = get(log.positions, line('.', win), 0)
    panel.pos = (panel.idx > 0 ? string(panel.idx) : '-') .. '/' .. panel.total
    panel.by_kind = log.by_kind
    if panel.active
      panel.step = panel.total > 1 || panel.idx == 0
      if panel.idx > 0
        extend(panel.actions, ['预览', '打开'])
        extend(panel.hints, ['P 预览', '回车 打开'])
        var info = getqflist({winid: 0, id: 0})
        if info.id == log.id && info.winid > 0 && win_id2win(info.winid) > 0
          panel.peer = info.winid
          panel.peer_buf = winbufnr(info.winid)
          add(panel.actions, '列表')
        endif
      endif
      add(panel.hints, '[q ]q 定位')
      if !empty(log.by_kind.E)
        add(panel.hints, '[e ]e 错误')
      endif
    endif
  endif
enddef

# Browsing the quickfix list does not select a result. Only use the
# editor we came from, never another split or a new copy of the list.
def LogEditor(info: dict<any>): number
  var buf = get(g:, 'jvide_build_log_buffer', -1)
  if buf <= 0 || type(info.context.log) != v:t_number || info.context.log != buf
      || !bufloaded(buf) || getbufvar(buf, '&buftype') !=# 'nofile'
    return 0
  endif
  var log = getbufvar(buf, 'jvide_build_log', {})
  if get(log, 'id', 0) != info.id || log.tick != info.changedtick
      || log.changed != getbufvar(buf, 'changedtick')
    return 0
  endif
  var owner = TerminalView.Editor(false)
  if owner <= 0 || !empty(win_gettype(owner)) || getwinvar(owner, '&previewwindow') || getwinvar(owner, '&diff')
    return 0
  endif
  var editor = winbufnr(owner)
  if editor == buf
    return owner
  endif
  var root = g:VimrcCachedRoot(owner)
  if !empty(getbufvar(editor, '&buftype')) || !g:VimrcProjectBuffer(editor)
      || (!empty(root) && root !=# log.root) || bufname(editor) =~# '^\a[[:alnum:]+.-]*://'
      || (getbufvar(editor, '&modified') && index(['unload', 'delete', 'wipe'], getbufvar(editor, '&bufhidden')) >= 0)
    return 0
  endif
  return owner
enddef

def ListPanel(panel: dict<any>, win: number, info: dict<any>)
  var local = panel.local
  panel.title = local ? '窗口诊断' : '终端诊断'
  panel.short = local ? '窗口' : '诊断'
  var browsing = get(get(b:, 'jvide_build_log', {}), 'id', 0) == info.id
  panel.idx = panel.active || browsing ? line('.', win) : info.idx
  panel.total = info.size
  panel.pos = panel.idx .. '/' .. info.size
  panel.id = info.id
  panel.tick = info.changedtick
  # A location list belongs to its original editor. Reading Current() in
  # another split would offer to operate on a completely different stack.
  if !panel.active && ((local && get(info, 'filewinid', 0) != win_getid())
      || !empty(win_gettype()) || !g:VimrcLocalSource(false))
    return
  endif
  var list = TerminalView.Current(local)
  var tracked = !empty(list) && list.id == info.id && list.tick == info.changedtick
  var can_visit = tracked && exists('*g:JVideVisitDiagnostic') && (panel.active || g:VimrcCanResumeTerminal())
  panel.step = can_visit && info.size > 1
  if tracked
    panel.by_kind = get(list, 'by_kind', {})
  endif
  # After :only the list may be the last window. :cclose and :lclose
  # would raise E444, but the user can still open a result.
  var closable = winnr('$') > 1
  if closable
    add(panel.actions, '关闭')
  endif
  if panel.active
    add(panel.hints, '回车 打开')
    if can_visit
      extend(panel.actions, ['预览', '打开'])
      if !local && has_key(info.context, 'log')
        panel.peer = LogEditor(info)
        if panel.peer > 0
          panel.peer_buf = winbufnr(panel.peer)
          add(panel.actions, '日志')
        endif
      endif
      if maparg('P', 'n') ==# '<Cmd>JVideDiagnosticPreview<CR>'
        add(panel.hints, 'P 预览')
      endif
    endif
    if has_key(info.context, 'session') && exists('*g:JVideCanResumeDiagnostics')
        && g:JVideCanResumeDiagnostics(local)
      add(panel.actions, '原终端')
      if maparg('s', 'n') ==# '<Cmd>JVideDiagnosticsShell' .. (local ? '!' : '') .. '<CR>'
        add(panel.hints, 's 原终端')
      endif
    endif
    if closable
      add(panel.hints, 'q 关闭')
    endif
    return
  endif
  if tracked && has_key(info.context, 'log') && g:JVideHasBuildLog()
      && get(getbufvar(g:jvide_build_log_buffer, 'jvide_build_log', {}), 'id', 0) == info.id
    add(panel.actions, '日志')
    if maparg(' vB', 'n') ==# '<Cmd>JVideBuildLog<CR>'
      add(panel.hints, 'Space vB 日志')
    endif
  endif
  add(panel.hints, local ? '[l ]l 跳转' : '[q ]q 跳转')
  if has_key(info.context, 'session') && exists('*g:JVideCanRefreshDiagnostics')
      && g:JVideCanRefreshDiagnostics(local)
    add(panel.actions, '刷新')
    if maparg(local ? ' vG' : ' vg', 'n') ==# '<Cmd>JVideDiagnosticsRefresh' .. (local ? '!' : '') .. '<CR>'
      add(panel.hints, local ? 'Space vG 刷新' : 'Space vg 刷新')
    endif
    if tracked
      add(panel.actions, '原终端')
      if maparg(local ? ' vJ' : ' vj', 'n') ==# '<Cmd>JVideDiagnosticsShell' .. (local ? '!' : '') .. '<CR>'
        add(panel.hints, local ? 'Space vJ 原终端' : 'Space vj 原终端')
      endif
    endif
  endif
  if can_visit
    add(panel.actions, '预览')
  endif
  if tracked && exists('*g:JVideCanClearDiagnostics') && g:JVideCanClearDiagnostics(local)
    add(panel.actions, '清除')
  endif
enddef

# Severity indexes are built once at import. Drawing only needs their lengths.
def Panel(win: number): dict<any>
  var buf = winbufnr(win)
  var panel: dict<any> = {active: win == win_getid(), local: win_gettype(win) ==# 'loclist',
    log: buf == get(g:, 'jvide_build_log_buffer', -1), short: '诊断', title: '', detail: '',
    hints: [], actions: [], step: false, by_kind: {}, idx: 0, pos: ''}
  if panel.log
    var log = getbufvar(buf, 'jvide_build_log', {})
    if empty(log)
      return {}
    endif
    LogPanel(panel, win, log)
  elseif getbufvar(buf, '&buftype') ==# 'quickfix'
    var fields = {context: 0, idx: 0, size: 0, id: 0, changedtick: 0}
    var info = panel.local ? getloclist(win, extend(fields, {filewinid: 0})) : getqflist(fields)
    if !TerminalView.Applies(get(info, 'context', {})) || info.size == 0
      return {}
    endif
    ListPanel(panel, win, info)
  else
    return {}
  endif
  return panel
enddef

def g:JVideDiagnosticsStatus(win: number, width: number): string
  var panel = Panel(win)
  if empty(panel)
    return ''
  elseif Clickable()
    return Bar.Render(panel, width, {}).text
  endif
  var title = width < (panel.log ? 36 : 24) ? panel.short : panel.title
  if !empty(panel.pos)
    title ..= ' ' .. panel.pos
  endif
  var room = width - strwidth(title) - 3
  var right = ''
  for hint in panel.hints
    var cells = strwidth(hint) + 2
    if cells <= room
      right = '  ' .. hint .. right
      room -= cells
    endif
  endfor
  var detail = empty(panel.by_kind) ? panel.detail : 'E ' .. len(panel.by_kind.E) .. '  W ' .. len(panel.by_kind.W)
  var left = strwidth(detail) + 2 <= room ? ' ' .. detail : ''
  var head = panel.active ? '%#SimpleLineNormal#' : '%#SimpleLineInactive#'
  var body = panel.active ? '%#SimpleLineMid#' : '%#SimpleLineInactive#'
  return head .. ' ' .. title .. ' ' .. body .. left .. '%=' .. right .. ' '
enddef

# Recompute the target on release. A redraw, job or window hook may have
# changed the selection, list, buffer or pane since the button was pressed.
def g:JVideDiagnosticHit(repeated: bool = false): list<number>
  var point = getmousepos()
  var win = point.winid
  if win <= 0 || point.line != 0 || point.winrow != winheight(win) + 1
      || getwinvar(win, '&statusline') !~# '^%!simpleline#\%(Active\|Inactive\)Statusline()$'
      || mode(1) !=# 'n' || !empty(popup_list()) || !Clickable()
    return []
  endif
  var panel = Panel(win)
  if empty(panel)
    return []
  endif
  var action = Bar.Render(panel, winwidth(win), point).action
  if action <= 0 || (repeated && index(['‹', '›', 'E', 'W'], Bar.Name(action)) < 0)
    return []
  endif
  return Snapshot(action, win, panel) + [point.screenrow, point.screencol]
enddef

def Snapshot(action: number, win: number, panel: dict<any>): list<number>
  return [action, win, winbufnr(win), win_getid(), bufnr(), b:changedtick, line('.'), col('.'),
    panel.id, panel.tick, panel.idx, line('.', win), winwidth(win), winheight(win),
    get(panel, 'peer', 0), get(panel, 'peer_buf', 0)]
enddef

def MoreSelected(press: list<number>, name: string)
  var win = press[1]
  if win_id2win(win) == 0 || mode(1) !=# 'n' || !Clickable()
    return
  endif
  # The menu may outlive an async replacement of the list or shell.
  var panel = Panel(win)
  if !empty(panel) && Snapshot(press[0], win, panel) == press[: -3]
      && index(Bar.Render(panel, winwidth(win), {}).more, name) >= 0
    Dispatch(panel, name)
  endif
enddef

def g:JVideDiagnosticClick(press: list<number>)
  if empty(press) || press !=# g:JVideDiagnosticHit()
    return
  endif
  var name = Bar.Name(press[0])
  var win = press[1]
  var panel = Panel(win)
  if name ==# '更多'
    Bar.More(panel, press, function(MoreSelected, [press]))
  else
    Dispatch(panel, name)
    # Focus has changed. A second press in the same screen cell must not
    # turn into Vim's native double-click on a newly active quickfix row.
    if index(['日志', '列表', '返回'], name) >= 0
      g:VimrcDismissedCell()
    endif
  endif
enddef

def Dispatch(panel: dict<any>, name: string)
  if name ==# 'E' || name ==# 'W'
    # The log indexes physical lines. A list indexes results. Both wrap
    # without changing the selected result while browsing in the panel.
    var here = panel.log ? line('.') : panel.idx
    var entries = panel.by_kind[name]
    var next = indexof(entries, (_, row) => row > here)
    var row = entries[max([0, next])]
    if panel.active
      cursor(row, 1)
      normal! zz
    else
      g:JVideVisitDiagnostic(panel.local, row, false)
    endif
  elseif panel.log
    if name ==# '返回' || name ==# '关闭'
      ReturnToSource()
    elseif name ==# '列表'
      var list = {win: panel.peer, buf: panel.peer_buf, id: panel.id, tick: b:jvide_build_log.tick}
      if win_gotoid(list.win) && win_getid() == list.win && SameList(list)
        cursor(panel.idx, 1)
        normal! zz
      endif
    elseif name ==# '预览' || name ==# '打开'
      FromLog(name ==# '预览')
    else
      Step(name ==# '‹' ? -1 : 1)
    endif
  elseif name ==# '关闭'
    execute panel.local ? 'lclose' : 'cclose'
  elseif name ==# '日志'
    BuildLog(panel.active ? panel : {})
  elseif name ==# '原终端'
    execute panel.local ? 'JVideDiagnosticsShell!' : 'JVideDiagnosticsShell'
  elseif name ==# '刷新'
    execute panel.local ? 'JVideDiagnosticsRefresh!' : 'JVideDiagnosticsRefresh'
  elseif name ==# '清除'
    execute panel.local ? 'JVideDiagnosticsClear!' : 'JVideDiagnosticsClear'
  elseif name ==# '预览' || name ==# '打开'
    g:JVideVisitDiagnostic(panel.local, panel.idx, name ==# '预览')
  else
    var delta = name ==# '‹' ? -1 : 1
    var idx = (panel.idx - 1 + delta + panel.total) % panel.total + 1
    if panel.active
      cursor(idx, 1)
    else
      g:JVideVisitDiagnostic(panel.local, idx, false)
    endif
  endif
enddef

def MarkLocations(rows: list<dict<any>>)
  if !has('signs')
    return
  endif
  sign_define('JVideLogError', {text: 'E', texthl: 'ErrorMsg'})
  sign_define('JVideLogWarning', {text: 'W', texthl: 'WarningMsg'})
  sign_define('JVideLogLocation', {text: '>', texthl: 'Title'})
  var buf = bufnr()
  sign_placelist(mapnew(rows, (_, row) => ({
    buffer: buf, lnum: row.user_data.log_line, group: 'JVideBuildLog',
    name: row.type ==# 'E' ? 'JVideLogError' : row.type ==# 'W' ? 'JVideLogWarning' : 'JVideLogLocation',
  })))
enddef

def Target(log: dict<any>, idx: number): dict<any>
  var info = History(log)
  if empty(info) || !g:JVideHasBuildLog() || bufnr() != g:jvide_build_log_buffer
      || log.changed != b:changedtick
    g:VimrcWarn('构建日志或结果列表已变化')
    return {}
  endif
  # :file, :saveas and :bwipeout can change a quickfix target without
  # updating its list tick. Also recheck the link and the project boundary.
  var entry = get(getqflist({id: log.id, idx: idx, items: 0}).items, 0, {})
  var buf = get(entry, 'bufnr', 0)
  var path = buf > 0 ? get(getbufinfo(buf), 0, {name: ''}).name : ''
  if empty(path) || !empty(getbufvar(buf, '&buftype'))
      || Results.File(log.root, path) !=# log.files[idx - 1]
    g:VimrcWarn('报错对应的文件已移动或失效')
    return {}
  endif
  return {path: path, lnum: entry.lnum, col: max([1, entry.col]), nr: info.nr}
enddef

def Jump(log: dict<any>, idx: number, split: string = '', Place: func = null_function)
  var target = Target(log, idx)
  if empty(target)
    return
  endif
  if !empty(split)
    target = TerminalView.SplitTarget(split, win_getid(), function(Target, [log, idx]))
    if empty(target)
      return
    endif
  endif
  if log.id != getqflist({id: 0}).id
    execute 'silent :' .. target.nr .. 'chistory'
  endif
  execute 'silent :cc ' .. idx
  if Place != null_function
    Place()
  else
    normal! zvzz
  endif
enddef

def Preview(log: dict<any>, idx: number, previous: number = 0): number
  var target = Target(log, idx)
  if empty(target)
    return 0
  endif
  var browse: dict<any> = len(log.lines) > 1 ? {
    at: idx, count: len(log.lines), previous: previous, key: string(idx),
    Move: function(Browse, [log, idx]),
  } : {}
  browse.expected = log.files[idx - 1]
  browse.diagnostic = true
  browse.Target = function(Target, [log, idx])
  return g:VimrcShowTextPreview(target.path, target.lnum, target.col,
    function(Jump, [log, idx]), '构建日志', browse)
enddef

def Browse(log: dict<any>, idx: number, preview: number, delta: number)
  var size = len(log.lines)
  if Preview(log, (idx - 1 + delta + size) % size + 1, preview) > 0
    popup_close(preview)
  endif
enddef

def FromLog(preview: bool = false)
  var log = b:jvide_build_log
  var idx = get(log.positions, line('.'), 0)
  if idx == 0
    g:VimrcWarn('这一行没有对应的项目文件位置')
  elseif preview
    Preview(log, idx)
  else
    Jump(log, idx)
  endif
enddef

# Moving inside the log must not select a quickfix list or open a file.
def Step(delta: number, errors: bool = false)
  var log = b:jvide_build_log
  var rows = errors ? log.by_kind.E : log.lines
  if log.changed != b:changedtick
    g:VimrcWarn('构建日志已变化')
    return
  elseif empty(rows)
    g:VimrcWarn('日志中没有错误标记')
    return
  endif
  var here = line('.')
  var at = indexof(rows, (_, row) => delta > 0 ? row > here : row >= here)
  var size = len(rows)
  var offset = delta > 0 ? v:count1 - 1 : -v:count1
  cursor(rows[((at < 0 ? 0 : at) + offset % size + size) % size], 1)
  normal! zz
enddef

def SameList(list: dict<any>): bool
  if empty(list) || winbufnr(list.win) != list.buf || win_gettype(list.win) !=# 'quickfix'
    return false
  endif
  var info = getqflist({id: 0, changedtick: 0, winid: 0})
  return info.winid == list.win && info.id == list.id && info.changedtick == list.tick
enddef

def ReturnToSource()
  var origin = get(w:, 'jvide_build_return', {})
  if empty(origin) || origin.win != win_getid()
    quit
    return
  endif
  if !bufloaded(origin.buf) || getbufvar(origin.buf, '&buftype') !=# ''
    unlet! w:jvide_build_return
    g:VimrcWarn('原编辑缓冲区已关闭，再按 q 关闭日志')
    return
  endif
  execute 'buffer ' .. origin.buf
  if win_getid() != origin.win || bufnr() != origin.buf
    return
  endif
  if b:changedtick == origin.tick
    winrestview(origin.view)
  endif
  var list = get(origin, 'list', {})
  if SameList(list) && win_gotoid(list.win) && win_getid() == list.win && SameList(list)
    winrestview(list.view)
  endif
enddef

def BuildLog(panel: dict<any> = {})
  var list: dict<any> = {}
  if !empty(panel)
    list = {win: win_getid(), buf: bufnr(), id: panel.id, tick: panel.tick, view: winsaveview()}
    var root = get(TerminalView.Current(false), 'root', '')
    if !win_gotoid(panel.peer) || win_getid() != panel.peer || bufnr() != panel.peer_buf
        || !SameList(list) || line('.', list.win) != panel.idx
      g:VimrcWarn('原编辑窗口或诊断已变化')
      return
    endif
    if bufnr() != get(g:, 'jvide_build_log_buffer', -1)
        && (!g:VimrcCanResumeTerminal() || g:VimrcProjectRoot('', true) !=# root)
      win_gotoid(list.win)
      g:VimrcWarn('原编辑窗口不属于当前项目')
      return
    endif
  endif
  if !g:JVideHasBuildLog()
    g:VimrcWarn('没有可用的启动日志，请用 jvide --diagnostics 载入构建输出')
    return
  endif
  var buf = g:jvide_build_log_buffer
  var log = getbufvar(buf, 'jvide_build_log')
  var info = History(log)
  if bufnr() != buf
    if &modified && index(['unload', 'delete', 'wipe'], &bufhidden) >= 0
      g:VimrcWarn('当前缓冲区离开时会被清除，请先保存')
      return
    endif
    w:jvide_build_return = {win: win_getid(), buf: bufnr(), tick: b:changedtick, view: winsaveview()}
    execute 'hide buffer ' .. buf
  endif
  if !empty(list)
    if win_getid() != panel.peer || !SameList(list) || get(log, 'id', 0) != list.id
      return
    endif
    if exists('w:jvide_build_return')
      w:jvide_build_return.list = list
    endif
  endif
  if bufnr() == buf && !empty(info) && info.idx > 0 && log.changed == b:changedtick
    var idx = empty(list) ? info.idx : panel.idx
    cursor(log.lines[idx - 1], 1)
    normal! zz
  endif
enddef

def g:JVideOpenDiagnostics()
  if !v:vim_did_enter && exists('g:jvide_log_modelines')
    &modelines = g:jvide_log_modelines
    unlet g:jvide_log_modelines
  endif
  if v:vim_did_enter || !exists('b:jvide_build_directory') || !empty(bufname())
      || !g:VimrcLocalSource(false)
    return
  endif
  var cwd = b:jvide_build_directory
  unlet b:jvide_build_directory
  if !exists('g:simplecc_prompt_install')
    g:simplecc_prompt_install = 0
  endif
  var root = g:VimrcProjectRoot(cwd, true)
  var lines = getline(1, '$')
  var rows = Results.Diagnostics(root, cwd, lines, true)
  # Parse the original bytes before cleaning up colour escapes for display.
  if &modifiable && match(lines, '\e') >= 0
    setlocal undolevels=-1
    setline(1, map(lines, (_, line) => Results.LogText(line)))
  endif
  setlocal buftype=nofile bufhidden=hide nobuflisted nomodified nomodifiable readonly nomodeline
  var log: dict<any> = {changed: b:changedtick, root: root, lines: [], by_kind: {E: [], W: []}, positions: {}}
  g:jvide_build_log_buffer = bufnr()
  b:jvide_build_log = log
  setlocal number norelativenumber nolist
  nnoremap <silent> <nowait> <buffer> q <ScriptCmd>ReturnToSource()<CR>
  if empty(rows)
    cursor(1, 1)
    g:VimrcWarn('未找到项目内的源码位置，已保留只读日志')
    return
  endif
  var context = {vimrc: 'terminal', root: root, cwd: cwd, log: bufnr()}
  if g:VimrcPublishResults(false, {title: 'JVide · 构建日志', items: rows, context: context})
    var info = getqflist({id: 0, changedtick: 0, context: 0})
    if type(info.context) != v:t_dict || info.context !=# context || bufnr() != context.log
      return
    endif
    log.id = info.id
    log.tick = info.changedtick
    log.files = mapnew(rows, (_, row) => row.filename)
    for row in rows
      var lnum = row.user_data.log_line
      add(log.lines, lnum)
      log.positions[lnum] = len(log.lines)
      if has_key(log.by_kind, row.type)
        add(log.by_kind[row.type], lnum)
      endif
    endfor
    MarkLocations(rows)
    nnoremap <silent> <buffer> <CR> <ScriptCmd>FromLog()<CR>
    nnoremap <silent> <buffer> P <ScriptCmd>FromLog(true)<CR>
    nnoremap <silent> <buffer> ]q <ScriptCmd>Step(1)<CR>
    nnoremap <silent> <buffer> [q <ScriptCmd>Step(-1)<CR>
    nnoremap <silent> <buffer> ]e <ScriptCmd>Step(1, true)<CR>
    nnoremap <silent> <buffer> [e <ScriptCmd>Step(-1, true)<CR>
    Jump(log, 1)
  endif
enddef

command! JVideBuildLog call BuildLog()
