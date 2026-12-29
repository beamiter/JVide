vim9script

import './task_results.vim' as Results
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

# The statusline may be drawn from a different window. Only read metadata,
# never the contents of a log, a quickfix list or a source file on redraw.
def g:JVideDiagnosticsStatus(win: number, width: number): string
  var buf = winbufnr(win)
  var active = win == win_getid()
  var title: string
  var detail = ''
  var hints: list<string> = []
  if buf == get(g:, 'jvide_build_log_buffer', -1)
    var log = getbufvar(buf, 'jvide_build_log', {})
    if empty(log)
      return ''
    endif
    title = width < 36 ? '日志' : '构建日志'
    var total = len(log.lines)
    if active
      add(hints, get(get(w:, 'jvide_build_return', {}), 'win', 0) == win ? 'q 返回' : 'q 关闭')
    endif
    if total == 0
      detail = '无可跳转位置'
      if active
        add(hints, '/ 搜索')
      endif
    elseif getbufvar(buf, 'changedtick') != log.changed || empty(History(log))
      detail = '结果已变化'
    else
      var idx = get(log.positions, line('.', win), 0)
      title ..= ' ' .. (idx > 0 ? string(idx) : '-') .. '/' .. total
      detail = 'E ' .. len(log.errors) .. '  W ' .. log.warnings
      if active
        if idx > 0
          extend(hints, ['P 预览', '回车 打开'])
        endif
        add(hints, '[q ]q 定位')
        if !empty(log.errors)
          add(hints, '[e ]e 错误')
        endif
      endif
    endif
  elseif getbufvar(buf, '&buftype') ==# 'quickfix'
    var local = win_gettype(win) ==# 'loclist'
    var fields = {context: 0, idx: 0, size: 0}
    var info = local ? getloclist(win, extend(fields, {filewinid: 0})) : getqflist(fields)
    if !TerminalView.Applies(get(info, 'context', {})) || info.size == 0
      return ''
    endif
    var idx = active ? line('.', win) : info.idx
    title = (width < 24 ? '诊断 ' : local ? '窗口诊断 ' : '终端诊断 ') .. idx .. '/' .. info.size
    if active
      add(hints, '回车 打开')
      if maparg('P', 'n') ==# '<Cmd>JVideDiagnosticPreview<CR>' && !empty(TerminalView.Current(local))
        add(hints, 'P 预览')
      endif
      if has_key(info.context, 'session') && exists('*g:JVideCanResumeDiagnostics')
          && maparg('s', 'n') ==# '<Cmd>JVideDiagnosticsShell' .. (local ? '!' : '') .. '<CR>'
          && g:JVideCanResumeDiagnostics(local)
        add(hints, 's 原终端')
      endif
      add(hints, 'q 关闭')
    elseif (!local || get(info, 'filewinid', 0) == win_getid())
        && empty(win_gettype()) && g:VimrcLocalSource(false)
      if has_key(info.context, 'log') && g:JVideHasBuildLog()
          && maparg(' vB', 'n') ==# '<Cmd>JVideBuildLog<CR>'
        add(hints, 'Space vB 日志')
      endif
      add(hints, local ? '[l ]l 跳转' : '[q ]q 跳转')
      if has_key(info.context, 'session') && exists('*g:JVideCanRefreshDiagnostics')
          && g:JVideCanRefreshDiagnostics(local)
        if maparg(local ? ' vG' : ' vg', 'n') ==# '<Cmd>JVideDiagnosticsRefresh' .. (local ? '!' : '') .. '<CR>'
          add(hints, local ? 'Space vG 刷新' : 'Space vg 刷新')
        endif
        # Refresh can rebuild tracking after an external index change.
        # Returning to a shell requires the unmodified list right now.
        if !empty(TerminalView.Current(local))
            && maparg(local ? ' vJ' : ' vj', 'n') ==# '<Cmd>JVideDiagnosticsShell' .. (local ? '!' : '') .. '<CR>'
          add(hints, local ? 'Space vJ 原终端' : 'Space vj 原终端')
        endif
      endif
    endif
  else
    return ''
  endif
  var room = width - strwidth(title) - 3
  var right = ''
  for hint in hints
    var cells = strwidth(hint) + 2
    if cells <= room
      right = '  ' .. hint .. right
      room -= cells
    endif
  endfor
  var left = strwidth(detail) + 2 <= room ? ' ' .. detail : ''
  var head = active ? '%#SimpleLineNormal#' : '%#SimpleLineInactive#'
  var body = active ? '%#SimpleLineMid#' : '%#SimpleLineInactive#'
  return head .. ' ' .. title .. ' ' .. body .. left .. '%=' .. right .. ' '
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
  var rows = errors ? log.errors : log.lines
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
  if bufnr() == origin.buf && b:changedtick == origin.tick
    winrestview(origin.view)
  endif
enddef

def BuildLog()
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
  if bufnr() == buf && !empty(info) && info.idx > 0 && log.changed == b:changedtick
    cursor(log.lines[info.idx - 1], 1)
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
  var log: dict<any> = {changed: b:changedtick, root: root, lines: [], errors: [], warnings: 0, positions: {}}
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
      if row.type ==# 'E'
        add(log.errors, lnum)
      elseif row.type ==# 'W'
        log.warnings += 1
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
