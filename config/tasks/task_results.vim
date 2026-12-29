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

# Pyright, tsc and JavaScript stacks count UTF-16 units. Vim uses bytes.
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

# Stack locations end at the last two numbers, even when the filename
# itself ends in :digits. Keep that path intact for the terminal importer.
export def StackFrame(line: string, rust: bool): dict<any>
  var parts: list<string>
  if rust
    parts = matchlist(line, '\m^thread .\{-} panicked at \%(''.*'', \)\?\(.\+\):\(\d\+\):\(\d\+\):\?$')
  elseif line =~? '^file://'
    # The first line of an ECMAScript module error can omit the column.
    parts = matchlist(line, '\m^\(.\{-}\):\(\d\+\)\%(:\(\d\+\)\)\?$')
  else
    parts = matchlist(line, '\m^\%(at\|❯\)\s\+\(.\+\):\(\d\+\):\(\d\+\))\?$')
  endif
  if empty(parts)
    return {}
  endif
  if !rust
    var path = parts[1]
    # Only strip a function label around a parenthesized location.
    # A bare Vitest path can itself contain spaces and parentheses.
    if line[-1] ==# ')'
      path = matchstr(path, '\m^\%(.\{-} \)\?(\zs.\+$')
    elseif line =~# '\m^at '
      path = substitute(path, '\m^async \ze\%(/\|\.\.\?/\|file://\)', '', '')
    endif
    parts[1] = FramePath(path)
  endif
  return Frame(parts, line, rust ? 'E' : '', !rust)
enddef

def Frame(parts: list<string>, text: string, kind: string, utf16: bool): dict<any>
  var lnum = str2nr(parts[2])
  var col = empty(parts[3]) ? 1 : str2nr(parts[3])
  if empty(parts[1]) || lnum < 1 || lnum > 2147483647 || col < 1 || col > 2147483647
    return {}
  endif
  return {path: parts[1], lnum: lnum, col: col, utf16: utf16, text: text, type: kind}
enddef

# C1 controls and UTF-8 encodings of surrogate code points can survive
# Vim's ordinary control check and a round-trip through a list of numbers.
def Plain(text: string): bool
  if text =~# "\\m[[:cntrl:]\u0080-\u009f]"
    return false
  endif
  var chars = str2list(text)
  return list2str(chars) ==# text && max(chars) <= 0x10ffff
    && (stridx(text, "\xed") < 0 || indexof(chars, (_, c) => c >= 0xd800 && c <= 0xdfff) < 0)
enddef

def FramePath(path: string): string
  if path !~? '^file:'
    return path =~# '\m^\a[[:alnum:]+.-]*://\|^node:' ? '' : path
  endif
  # Only local absolute file URLs. Reject encoded NUL before printf()
  # can drop it, and decode UTF-8 bytes once without expanding '+'.
  if path !~? '\m^file:///[^/]' || path =~? '\m[?#]\|%00\|%2f\|%\%(\x\x\)\@!'
    return ''
  endif
  var decoded = substitute(strpart(path, strlen('file://')), '\m%\(\x\x\)',
    (m) => printf('%c', str2nr(m[1], 16)), 'g')
  return Plain(decoded) ? decoded : ''
enddef

# GCC appends ESC[K to SGR. Only remove a clear paired with a colour
# change. Keep line numbers stable in both the parser and the log view.
export def LogText(raw: string): string
  var text = substitute(raw, '\m^\%uFEFF\|\r$', '', 'g')
  return substitute(text, '\m\e\[[0-9;:]*m\%(\e\[K\)\?', '', 'g')
enddef

# Keep invalid lines as empty separators so messages cannot cross them.
def DiagnosticLine(raw: string): string
  if strlen(raw) > 8192
    return ''
  endif
  var text = substitute(LogText(raw), '\t', ' ', 'g')
  return Plain(text) ? text : ''
enddef

# pytest --tb=short prints the failing expression, sometimes a caret
# underline, then the exception. Do not search past another stack frame.
def PytestMessage(item: dict<any>, lines: list<string>, index: number)
  if item.text !~# '\m^in \S\+$'
    # --tb=line repeats the E summary after the file and line number.
    if index > 0 && trim(lines[index - 1], ' ', 2) ==# 'E   ' .. item.text
      item.type = 'E'
    endif
    return
  endif
  var offset = index + 1
  var next = get(lines, offset, '')
  if next =~# '\m^    \s*\S' && empty(Parse(next))
    offset += 1
    if get(lines, offset, '') =~# '\m^    [ ~^]*\^[ ~^]*$'
      offset += 1
    endif
  endif
  var summary = get(lines, offset, '')
  if summary =~# '\m^E   \S'
    item.text ..= ': ' .. trim(strpart(summary, 4))
    item.type = 'E'
  endif
enddef

def Diagnostic(lines: list<string>, index: number): dict<any>
  var text = trim(lines[index])
  if empty(text)
    return {}
  elseif text =~# '\m^-->\s'
    # rustc's primary span follows its header directly. Preserve standalone
    # arrows and take the final two numbers even for paths ending in :digits.
    var span = matchlist(text, '\m^-->\s\+\(\S.*\):\(\d\+\):\(\d\+\)$')
    if !empty(span)
      var header = index > 0 ? trim(lines[index - 1]) : ''
      if header =~# '\m^\%(error\|warning\)\%(\[E\d\{4}\]\)\?:\s\+\S'
        return Frame(span, header, toupper(header[0]), false)
      endif
      return Frame(span, trim(strpart(text, 3)), '', false)
    endif
  elseif text =~? '^file://'
    return StackFrame(text, false)
  elseif text =~# '\m^\%(thread\|at\|❯\)\s'
    var item = StackFrame(text, text =~# '^thread ')
    if !empty(item)
      return item
    endif
  endif
  var frame = matchlist(text, '\m^File "\(.\+\)", line \(\d\+\)\%(, .*\)\?$')
  if empty(frame)
    var item = Parse(text)
    if !empty(item) && item.path =~# '\m\.py$' && text =~# '\m\.py:\d\+: '
      PytestMessage(item, lines, index)
    endif
    return item
  endif
  # Never turn a literal traceback path ending in :digits into another
  # file's line number by re-parsing it as colon-delimited tool output.
  return Frame(frame, text, '', false)
enddef

export def Collect(task: dict<any>, cwd: string = ''): list<dict<any>>
  var rows: list<dict<any>> = []
  var paths: dict<string> = {}
  var cache: dict<any> = {files: {}, columns: {}, budget: 8388608, scan: 8388608}
  var lines: list<string> = empty(cwd) ? task.lines : mapnew(task.lines, (_, raw) => DiagnosticLine(raw))
  for index in range(len(lines))
    var item = empty(cwd) ? Parse(lines[index]) : Diagnostic(lines, index)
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
    # Task views prepend a title. A piped log preserves the original lines.
    if empty(cwd)
      row.user_data = {task_id: task.id, log_line: index + 2}
    elseif get(task, 'indexed', false)
      row.user_data = {log_line: index + 1}
    endif
    add(rows, row)
  endfor
  return rows
enddef

export def Diagnostics(root: string, cwd: string, lines: list<string>, indexed: bool = false): list<dict<any>>
  var seen: dict<bool> = {}
  var rows: list<dict<any>> = []
  for row in Collect({root: root, lines: lines, indexed: indexed}, cwd)
    # Watch mode often emits the same message again. Retain multiple
    # distinct problems at one address, keeping each first physical log line.
    var key = string([row.filename, row.lnum, row.col, row.type, row.text])
    if !has_key(seen, key)
      seen[key] = true
      add(rows, row)
    endif
  endfor
  return rows
enddef
