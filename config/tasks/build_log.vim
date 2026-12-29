vim9script

import './task_results.vim' as Results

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

def Jump(log: dict<any>, idx: number)
  var info = History(log)
  if empty(info) || !g:JVideHasBuildLog() || bufnr() != g:jvide_build_log_buffer
      || log.changed != b:changedtick
    g:VimrcWarn('构建日志或结果列表已变化')
    return
  endif
  # :file, :saveas and :bwipeout can change a quickfix target without
  # updating its list tick. Also recheck the link and the project boundary.
  var entry = get(getqflist({id: log.id, items: 0}).items, idx - 1, {})
  var buf = get(entry, 'bufnr', 0)
  var path = buf > 0 ? get(getbufinfo(buf), 0, {name: ''}).name : ''
  if empty(path) || !empty(getbufvar(buf, '&buftype'))
      || Results.File(log.root, path) !=# log.files[idx - 1]
    g:VimrcWarn('报错对应的文件已移动或失效')
    return
  endif
  if info.id != getqflist({id: 0}).id
    execute 'silent :' .. info.nr .. 'chistory'
  endif
  execute 'silent :cc ' .. idx
  normal! zvzz
enddef

def FromLog()
  var log = b:jvide_build_log
  var idx = index(log.lines, line('.')) + 1
  if idx > 0
    Jump(log, idx)
  else
    g:VimrcWarn('这一行没有对应的项目文件位置')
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
  execute 'buffer ' .. buf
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
  var log: dict<any> = {changed: b:changedtick, root: root, lines: []}
  g:jvide_build_log_buffer = bufnr()
  b:jvide_build_log = log
  if empty(rows)
    cursor(1, 1)
    g:VimrcWarn('未找到项目内的源码位置，已保留只读日志')
    return
  endif
  log.lines = mapnew(rows, (_, row) => row.user_data.log_line)
  log.files = mapnew(rows, (_, row) => row.filename)
  var context = {vimrc: 'terminal', root: root, cwd: cwd, log: bufnr()}
  if g:VimrcPublishResults(false, {title: 'JVide · 构建日志', items: rows, context: context})
    var info = getqflist({id: 0, changedtick: 0, context: 0})
    if type(info.context) != v:t_dict || info.context !=# context || bufnr() != context.log
      return
    endif
    log.id = info.id
    log.tick = info.changedtick
    MarkLocations(rows)
    nnoremap <silent> <buffer> <CR> <ScriptCmd>FromLog()<CR>
    Jump(log, 1)
  endif
enddef

command! JVideBuildLog call BuildLog()
