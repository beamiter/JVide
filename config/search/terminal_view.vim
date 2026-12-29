vim9script

import '../workbench/inspector_card.vim' as Card

export def Applies(context: any): bool
  return type(context) == v:t_dict && type(get(context, 'vimrc', 0)) == v:t_string
    && context.vimrc ==# 'terminal'
enddef

# Vim shares a context dictionary with callers. Snapshot the identity
# separately so an in-place edit cannot redirect a live shell binding.
export def Shell(ctx: any): dict<any>
  if Applies(ctx) && type(get(ctx, 'session', '')) == v:t_number && ctx.session > 0
      && type(get(ctx, 'channel', '')) == v:t_number && ctx.channel >= 0
      && type(get(ctx, 'root', 0)) == v:t_string && !empty(ctx.root)
      && type(get(ctx, 'cwd', 0)) == v:t_string && !empty(ctx.cwd)
    return {vimrc: 'terminal', session: ctx.session, channel: ctx.channel, root: ctx.root, cwd: ctx.cwd}
  endif
  return {}
enddef

# Keep the resolved filenames from import time. :file and :bwipeout can
# retarget a quickfix item without changing the list tick. Keep no log text
# and never fetch all the results from a title or statusline callback.
var quickfix: dict<any> = {}

export def Track(local: bool, owner: number, spec: dict<any>)
  var win = owner > 0 ? owner : win_getid()
  var stack = local ? getwinvar(win, 'jvide_location_history', {}) : quickfix
  var fields = {id: 0, changedtick: 0, size: 0}
  var info = local ? getloclist(win, fields) : getqflist(fields)
  if get(info, 'id', 0) <= 0 || info.size != len(spec.items)
    return
  endif
  # Vim drops history both on overflow and on branching after :colder.
  for id in keys(stack)
    var find = {id: str2nr(id), nr: 0}
    if get(local ? getloclist(win, find) : getqflist(find), 'id', 0) != find.id
      remove(stack, id)
    endif
  endfor
  var marks: dict<dict<any>> = {}
  var paths: list<string> = []
  var by_kind: dict<list<number>> = {E: [], W: []}
  for row in spec.items
    var path = get(row, 'filename', '')
    add(paths, path)
    var kind = get(row, 'type', '')
    if has_key(by_kind, kind)
      add(by_kind[kind], len(paths))
    endif
    if kind ==# 'E' || (kind ==# 'W' && !has_key(marks, path))
      marks[path] = {kind: kind, idx: len(paths)}
    endif
  endfor
  stack[info.id] = {id: info.id, tick: info.changedtick, marks: marks, by_kind: by_kind,
    paths: paths, root: get(spec.context, 'root', ''), shell: Shell(spec.context)}
  if local
    setwinvar(win, 'jvide_location_history', stack)
  endif
enddef

def Record(local: bool, require_tick: bool): dict<any>
  var owner = local && win_gettype() ==# 'loclist'
    ? get(getloclist(0, {filewinid: 0}), 'filewinid', 0) : win_getid()
  var stack = local ? getwinvar(owner, 'jvide_location_history', {}) : quickfix
  if empty(stack) || owner <= 0
    return {}
  endif
  var fields = {id: 0, changedtick: 0}
  var info = local ? getloclist(owner, fields) : getqflist(fields)
  var list = get(stack, get(info, 'id', 0), {})
  return !empty(list) && (!require_tick || list.tick == info.changedtick) ? list : {}
enddef

export def Current(local: bool): dict<any>
  return Record(local, true)
enddef

# An index-only edit changes the tick. Only refresh can use this origin:
# it must still match the live context and will verify the rows afresh.
export def RefreshShell(local: bool): dict<any>
  return get(Record(local, false), 'shell', {})
enddef

# Closing a terminal popup can leave winnr('#') at zero. Keep the editor
# that owned the quickfix action, without guessing another split.
export def Editor(local: bool): number
  if local
    return get(getloclist(0, {filewinid: 0}), 'filewinid', 0)
  endif
  var previous = winnr('#')
  var owner = previous > 0 ? win_getid(previous) : get(w:, 'jvide_quickfix_editor', 0)
  return owner > 0 && win_id2win(owner) > 0 ? owner : 0
enddef

# :split and :tab split clone the window's entire location stack. Each
# copy gets a new ID, but Vim shares the original context object. Inherit
# only an unmodified entry from that stack, never an equal-looking list.
export def Inherit(owner: number)
  if owner <= 0 || !empty(win_gettype()) || exists('w:jvide_location_history')
    return
  endif
  var [tab, win] = win_id2tabwin(owner)
  if tab == 0
    return
  endif
  var stack: dict<any> = {}
  for record in values(gettabwinvar(tab, win, 'jvide_location_history', {}))
    var old = getloclist(owner, {id: record.id, nr: 0, context: 0, changedtick: 0})
    if get(old, 'id', 0) != record.id || old.changedtick != record.tick
      continue
    endif
    var next = getloclist(0, {nr: old.nr, id: 0, changedtick: 0, context: 0, size: 0})
    if get(next, 'id', 0) > 0 && old.context is next.context && next.size == len(record.paths)
      stack[next.id] = extend(copy(record), {id: next.id, tick: next.changedtick})
    endif
  endfor
  if !empty(stack)
    w:jvide_location_history = stack
  endif
enddef

export def Severity(path: string): string
  var result = ''
  for local in [false, true]
    var list = Current(local)
    if empty(list) || !has_key(list.marks, path)
      continue
    endif
    # Resolve Vim's actual buffer once per marked file. A new buffer with
    # the same path after :file or :bwipeout does not own the old entry.
    var mark = list.marks[path]
    if !has_key(mark, 'buf')
      var fields = {id: list.id, idx: mark.idx, items: 0}
      var rows = local ? getloclist(0, fields) : getqflist(fields)
      mark.buf = get(get(rows.items, 0, {}), 'bufnr', 0)
    endif
    if mark.buf != bufnr()
      continue
    endif
    if mark.kind ==# 'E'
      return 'E'
    endif
    result = 'W'
  endfor
  return result
enddef

# WinNew and WinEnter callbacks may redirect focus or replace the result
# list. Only use the new copy, never another editor selected by a hook.
export def SplitTarget(split: string, origin: number, Target: func): dict<any>
  var editor = win_getid()
  var buf = bufnr()
  var before = win_findbuf(buf)
  try
    execute split ==# 'tabedit' ? 'tab split' : split
  catch /^Vim\%((\a\+)\)\=:E36:/
    win_gotoid(origin)
    g:VimrcWarn('窗口太小，无法分屏')
    return {}
  endtry
  var copies = filter(win_findbuf(buf), (_, id) => index(before, id) < 0)
  if len(copies) == 1 && win_getid() == copies[0] && winbufnr(editor) == buf
    var target = Target()
    if !empty(target)
      return target
    endif
  else
    g:VimrcWarn('分屏时窗口已变化，已取消打开')
  endif
  if len(copies) == 1 && winbufnr(editor) == buf && winbufnr(copies[0]) == buf
    win_execute(copies[0], 'close')
  endif
  win_gotoid(origin)
  return {}
enddef

def Label(file: dict<any>, limit: number): string
  if strwidth(file.path) <= limit
    return file.path
  endif
  var name = join(file.parts[file.start :], '/')
  if strwidth(name) <= limit
    return name
  endif
  # Preserve the distinguishing directory and the filename ahead of
  # intermediate directories common to all the matches.
  var tail = file.parts[-1]
  var room = limit - strwidth(tail) - 1
  if room >= 2
    var parent = file.parts[file.start] .. (file.start < len(file.parts) - 2 ? '/…' : '')
    return Card.Clip(parent, room) .. '/' .. tail
  endif
  var head = strcharpart(name, 0, max([1, limit / 5]), true)
  return head .. Card.Clip(name, limit - strwidth(head), true)
enddef

# Keep a project-relative name when it fits. For longer paths, walk up
# from the basename only as far as needed to distinguish sibling results.
# Work once per buffer, even for a compiler reporting many hits in one file.
def Labels(rows: list<dict<any>>, root: string, limit: number): dict<string>
  var prefix = root ==# '/' ? root : root .. '/'
  var files: dict<dict<any>> = {}
  for row in rows
    if !row.valid || !row.bufnr || has_key(files, row.bufnr)
      continue
    endif
    var path = get(get(getbufinfo(row.bufnr), 0, {}), 'name', '')
    if stridx(path, prefix) == 0
      path = strpart(path, strlen(prefix))
    endif
    if !empty(path)
      # Preserve Vim's native path|location|message syntax highlighting.
      path = substitute(Card.Display(path), '\m|', '¦', 'g')
      var parts = split(path, '/')
      files[row.bufnr] = {path: path, parts: parts, start: len(parts)}
    endif
  endfor
  var pending = [values(files)]
  while !empty(pending)
    var groups: dict<list<dict<any>>> = {}
    for file in remove(pending, -1)
      if file.start == 0
        continue
      endif
      file.start -= 1
      var part = file.parts[file.start]
      if !has_key(groups, part)
        groups[part] = []
      endif
      add(groups[part], file)
    endfor
    extend(pending, filter(values(groups), (_, group) => len(group) > 1))
  endwhile

  var labels: dict<string> = {}
  var counts: dict<number> = {}
  for [buf, file] in items(files)
    var label = Label(file, limit)
    labels[buf] = label
    counts[label] = get(counts, label, 0) + 1
  endfor
  # An abbreviated directory or filename can introduce a fresh collision.
  for [buf, label] in items(labels)
    if counts[label] > 1
      var tag = '#' .. buf .. ' '
      labels[buf] = tag .. Card.Clip(label, limit - strlen(tag), true)
    endif
  endfor
  return labels
enddef

# Vim calls this when filling the list buffer, including on history changes.
# Read its current ID and rows instead of capturing an import snapshot.
export def Render(info: dict<any>): list<string>
  var fields = {id: info.id, items: 0, context: 0, winid: 0}
  var data = info.quickfix ? getqflist(fields) : getloclist(info.winid, fields)
  if !Applies(get(data, 'context', {}))
    return []
  endif
  var root = get(data.context, 'root', '')
  var win = get(getwininfo(data.winid), 0, {})
  var width = get(win, 'width', &columns) - get(win, 'textoff', 0)
  # On the first fill Vim measures the number column on the empty buffer.
  if !empty(win) && getwinvar(data.winid, '&number')
    width -= max([0, strlen(string(len(data.items))) + 1 - getwinvar(data.winid, '&numberwidth')])
  endif
  width = max([1, width])
  var limit = max([5, min([48, (width - 6) / 2])])
  var labels = Labels(data.items, type(root) == v:t_string ? root : '', limit)
  var pad = width >= 48 ? max(mapnew(values(labels), (_, name) => strwidth(name))) : 0
  var lines: list<string> = []
  for row in data.items[info.start_idx - 1 : info.end_idx - 1]
    if !row.valid || !has_key(labels, row.bufnr) || row.lnum <= 0
      add(lines, '')
      continue
    endif
    var kind = index(['E', 'W', 'I'], row.type) < 0 ? ' ' : row.type
    var position = string(row.lnum) .. (row.col > 0 ? ':' .. row.col : '')
    var label = labels[row.bufnr]
    var prefix = printf('%s %-*S|%s| ', kind, pad, label, position)
    var room = width - strwidth(prefix)
    if room < 1
      add(lines, Card.Clip(kind .. ' ' .. position .. ' ' .. label, width))
      continue
    endif
    var message = row.text
    if kind !=# ' '
      message = substitute(message, '\m\c^\%(error\|warning\|warn\|info\|note\)\%(:\s\+\ze\S\|\ze\[E\d\+\]\)', '', '')
    endif
    var shown = Card.Display(strcharpart(message, 0, room + 1, true))
    add(lines, prefix .. Card.Clip(shown, room))
  endfor
  return lines
enddef
