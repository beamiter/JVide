vim9script

# Build logs are data. The live log, historical logs and list exports share
# a single location grammar and a check against the task's original root.
export def Parse(raw: string): dict<any>
  if raw !~# '\m[:(]\d'
    return {}
  endif
  var text = substitute(trim(raw), '\m^-->\s*', '', '')
  # Match either format at the earliest location. A tsc message can itself
  # contain a colon-style reference to another file.
  var parts = matchlist(text, '\m^\(.\{-}\)\%(:\(\d\+\)\%(:\(\d\+\)\)\?\%(:\|\s-\s\|$\)\|(\(\d\+\),\(\d\+\)):\)')
  if empty(parts) || empty(parts[1])
    return {}
  endif
  var tsc = !empty(parts[4])
  var lnum = str2nr(tsc ? parts[4] : parts[2])
  var col = max([1, str2nr(tsc ? parts[5] : parts[3])])
  if lnum < 1 || lnum > 2147483647 || col > 2147483647
    return {}
  endif
  var message = trim(strpart(text, strlen(parts[0])))
  var kind = message =~? '\m^\%(fatal \)\?error\>' ? 'E'
    : message =~? '\m^warn\%(ing\)\?\>' ? 'W'
    : message =~? '\m^\%(note\|info\|help\)\>' ? 'I' : ''
  return {path: parts[1], lnum: lnum, col: col, utf16: tsc || parts[0] =~# '\m\s-\s$',
    text: empty(message) ? text : message, type: kind}
enddef

export def File(root: string, name: string): string
  try
    var path = resolve(name =~# '^/' ? name : root .. '/' .. name)
    var prefix = root ==# '/' ? '/' : root .. '/'
    if stridx(path, prefix) == 0 && getftype(path) ==# 'file' && filereadable(path)
      return path
    endif
  catch /^Vim/
    # A malformed path or a cyclic symlink cannot invalidate other entries.
  endtry
  return ''
enddef

# Pyright and tsc count UTF-16 code units, while Vim expects byte columns.
export def ByteColumn(item: dict<any>, text: string): number
  if !item.utf16 || item.col == 1
    return item.col
  endif
  var offset = byteidxcomp(text, item.col - 1, true)
  return offset >= 0 && utf16idx(text, offset, true) == item.col - 1 ? offset + 1 : 1
enddef

# No :edit or :cd while populating results. Respect unsaved lines in loaded
# buffers. Bound disk reads for UTF-16 conversion and fall back to column 1
# if the file is too large or disappears between validation and reading.
def LineText(path: string, lnum: number, cache: dict<any>): string
  if !has_key(cache, 'loaded')
    cache.loaded = {}
    for info in getbufinfo({bufloaded: 1})
      if info.name =~# '^/' && getbufvar(info.bufnr, '&buftype') ==# ''
        try
          cache.loaded[resolve(info.name)] = info.bufnr
        catch /^Vim/
          # An unrelated broken link does not invalidate the task output.
        endtry
      endif
    endfor
  endif
  if has_key(cache.loaded, path)
    return get(getbufline(cache.loaded[path], lnum), 0, '')
  endif
  if !has_key(cache.files, path)
    var size = getfsize(path)
    cache.files[path] = []
    if size >= 0 && size <= min([2097152, cache.budget])
      cache.budget -= size
      try
        cache.files[path] = readfile(path, '', 100000)
      catch /^Vim/
      endtry
    endif
  endif
  return get(cache.files[path], lnum - 1, '')
enddef

# Repeated diagnostics often point to a single symbol. Avoid rescanning a
# generated one-line file for every entry. Retain the line on overflow.
def ExportColumn(item: dict<any>, path: string, cache: dict<any>): number
  if !item.utf16 || item.col == 1
    return item.col
  endif
  var key = printf('%d:%d:%s', item.lnum, item.col, path)
  if has_key(cache.columns, key)
    return cache.columns[key]
  endif
  if item.col > 65536 || cache.scan <= 0
    return 1
  endif
  var text = LineText(path, item.lnum, cache)
  cache.scan -= strlen(text)
  var col = ByteColumn(item, text)
  cache.columns[key] = col
  return col
enddef

# Terminal scrollback may contain SGR colours, shell prompts and unrelated
# output. Never interpret cursor movement, hyperlinks or control sequences.
def Diagnostic(raw: string): dict<any>
  if strlen(raw) > 8192
    return {}
  endif
  var text = substitute(raw, '\m^\%uFEFF\|\r$', '', 'g')
  text = substitute(text, '\m\e\[[0-9;:]*m', '', 'g')
  text = substitute(text, '\t', ' ', 'g')
  if text =~# '[[:cntrl:]]' || list2str(str2list(text)) !=# text
    return {}
  endif
  text = trim(text)
  var frame = matchlist(text, '\m^File "\(.\+\)", line \(\d\+\)\%(, .*\)\?$')
  if empty(frame)
    return Parse(text)
  endif
  # Never turn a literal traceback path ending in :digits into another
  # file's line number by re-parsing it as colon-delimited tool output.
  var lnum = str2nr(frame[2])
  return lnum > 0 && lnum <= 2147483647
    ? {path: frame[1], lnum: lnum, col: 1, utf16: false, text: text, type: ''} : {}
enddef

export def Collect(task: dict<any>, cwd: string = ''): list<dict<any>>
  var rows: list<dict<any>> = []
  var paths: dict<string> = {}
  var cache: dict<any> = {files: {}, columns: {}, budget: 8388608, scan: 8388608}
  var index = 0
  for raw in task.lines
    index += 1
    var item = empty(cwd) ? Parse(raw) : Diagnostic(raw)
    if empty(item)
      continue
    endif
    if !has_key(paths, item.path)
      var name = !empty(cwd) && item.path[0] !=# '/' ? cwd .. '/' .. item.path : item.path
      paths[item.path] = File(task.root, name)
    endif
    var path = paths[item.path]
    if empty(path)
      continue
    endif
    var col = ExportColumn(item, path, cache)
    var row: dict<any> = {filename: path, lnum: item.lnum, col: col, text: item.text, type: item.type}
    if empty(cwd)
      row.user_data = {task_id: task.id, log_line: index + 1}
    endif
    add(rows, row)
  endfor
  return rows
enddef

export def Diagnostics(root: string, cwd: string, lines: list<string>): list<dict<any>>
  var seen: dict<bool> = {}
  var rows: list<dict<any>> = []
  for row in Collect({root: root, lines: lines}, cwd)
    # Watch mode often emits the same message again. Retain multiple
    # distinct problems at one address, in the order the tool printed them.
    var key = string(row)
    if !has_key(seen, key)
      seen[key] = true
      add(rows, row)
    endif
  endfor
  return rows
enddef
