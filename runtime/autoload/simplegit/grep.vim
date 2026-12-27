vim9script

import autoload 'jvide/grep.vim' as Grep

# Only the modified repository-relative names go to Git. The editor's text
# stays in memory, including edits hidden in a different window or tab.
export def Buffers(repo: string, modified: bool): dict<any>
  var result: dict<any> = {}
  for info in getbufinfo({bufloaded: 1})
    if (modified && !info.changed) || empty(info.name) || info.name =~# '^\a\+://'
        || getbufvar(info.bufnr, '&buftype') !=# ''
      continue
    endif
    var path = resolve(info.name)
    if stridx(path, repo) != 0
      continue
    endif
    var name = strpart(path, strlen(repo))
    if has_key(result, name)
      throw 'multiple buffers refer to ' .. strtrans(name)
    endif
    result[name] = [info.bufnr, info.changedtick, info.linecount]
  endfor
  return result
enddef

export def Modified(repo: string): dict<any>
  return Buffers(repo, true)
enddef

# Preserve exact source text and every nonempty match as half-open byte
# offsets. SimpleMulti must never mistake a partial capture for a whole row.
def Capture(text: string, pattern: string, literal: bool, first: number, last: number,
    remaining: number): dict<any>
  var unsafe = {vimrc_grep: true, truncated: true}
  if strlen(text) > 64 * 1024 || strlen(text) > remaining
    return unsafe
  endif
  var spans: list<list<number>> = []
  var start = first
  var stop = last
  while start >= 0
    if stop <= start || len(spans) >= 256
      return unsafe
    endif
    add(spans, [start, stop])
    if literal
      start = stridx(text, pattern, stop)
      stop = start + strlen(pattern)
    else
      # Passing count keeps ^ anchored at the beginning of the original line.
      var hit = matchstrpos(text, pattern, stop, 1)
      if hit[1] >= 0 && hit[1] < stop
        return unsafe
      endif
      start = hit[1]
      stop = hit[2]
    endif
  endwhile
  return {vimrc_grep: true, line: text, matches: spans}
enddef

# Vim's text-mode readfile() strips *every* UTF-8 BOM, even one embedded
# in a line. It also drops all CR bytes before each LF in a mixed file.
# Match the buffer that will open for a jump or a SimpleMulti import.
export def DiskLines(path: string, limit: number): list<string>
  # Allow one excess line and the extra empty string after a final LF.
  var lines = readfile(path, 'b', limit + 2)
  if empty(lines) || len(lines) > limit + 1
    return lines
  endif
  if stridx(lines[0], "\ufeff") == 0
    lines[0] = strpart(lines[0], 3)
  endif
  if len(lines) > 1 && lines[0] =~# '\r$' && match(lines, '\n') < 0
    # Splitting on CRLF can only preserve the count when every LF is
    # preceded by CR. Exclude embedded NUL bytes before rejoining lines.
    var dos = split(join(lines, "\n"), '\r\n', true)
    if len(dos) == len(lines)
      lines = dos
    endif
  endif
  if lines[-1] ==# ''
    remove(lines, -1)
  endif
  return lines
enddef

def ReadLines(path: string, buffer: list<number>, budget: dict<number>): list<string>
  var lines: list<string>
  if !empty(buffer)
    if buffer[2] > budget.lines
      throw 'more than 500000 lines'
    endif
    for start in range(1, buffer[2], 256)
      var batch = getbufline(buffer[0], start, start + 255)
      budget.bytes -= strlen(join(batch, '')) + len(batch)
      if budget.bytes < 0
        throw 'more than 16 MiB of text'
      endif
      extend(lines, batch)
    endfor
  else
    var size = getfsize(path)
    if size < 0 || size > budget.bytes
      throw 'more than 16 MiB of text'
    endif
    budget.bytes -= size
    lines = DiskLines(path, budget.lines)
  endif
  budget.lines -= len(lines)
  if budget.lines < 0
    throw 'more than 500000 lines'
  endif
  return lines
enddef

export def Collect(repo: string, entries: list<any>, pattern: string, literal: bool): dict<any>
  if len(entries) > 256
    throw 'more than 256 changed paths'
  endif
  var loaded = Buffers(repo, false)
  var paths: dict<bool> = {}
  for entry in entries
    # A rename's orig field is history. Only the destination is in scope.
    var name = entry.path
    if name ==# '' || name =~# '^/\|//\|\%(^\|/\)\.\.\=\%(/\|$\)'
      throw 'invalid repository-relative path'
    endif
    if entry.xy !~# 'D' || entry.xy =~# '^u'
      paths[name] = true
    endif
  endfor
  var budget = {bytes: 16 * 1024 * 1024, lines: 500000}
  # At most 2000 previews of up to 4096 bytes plus 8 MiB of complete
  # source lines. Oversized results stay navigable without a partial edit.
  var snapshots = 8 * 1024 * 1024
  var rows: list<dict<any>> = []
  var skipped = 0
  for name in sort(keys(paths))
    var path = repo .. name
    # Git does not track descendants of a symlink. A changed parent or
    # leaf must not redirect a delayed reply outside this worktree.
    if getftype(path) !=# 'file' || resolve(path) !=# path || !filereadable(path)
      skipped += 1
      continue
    endif
    var buffer = get(loaded, name, [])
    var lines = ReadLines(path, buffer, budget)
    # Vim represents a NUL byte as a newline inside a line string.
    if match(lines, '\n') >= 0
      skipped += 1
      continue
    endif
    var next = 0
    while next < len(lines)
      var start: number
      var stop: number
      if literal
        # Skip whole batches, then check candidate lines individually.
        # A literal spanning a join must never produce a result.
        if next % 256 == 0 && stridx(join(lines[next : next + 255], ''), pattern) < 0
          next += 256
          continue
        endif
        start = stridx(lines[next], pattern)
        next += 1
        if start < 0
          continue
        endif
        stop = start + strlen(pattern)
      else
        # Native list matching compiles the Vim expression once per
        # matching line, rather than once per line scanned.
        var hit = matchstrpos(lines, pattern, next)
        if hit[1] < 0
          break
        endif
        next = hit[1] + 1
        start = hit[2]
        stop = hit[3]
      endif
      if len(rows) >= 2000
        throw 'more than 2000 matching lines. Narrow the pattern'
      endif
      var lnum = next
      var text = lines[lnum - 1]
      var data = Capture(text, pattern, literal, start, stop, snapshots)
      if !get(data, 'truncated', false)
        snapshots -= strlen(text)
      endif
      var row: dict<any> = {lnum: lnum, end_lnum: lnum, col: start + 1, end_col: stop + 1,
        text: strlen(text) <= 4096 ? text : Grep.Excerpt(text, start, data), user_data: data}
      if empty(buffer)
        row.filename = path
      else
        row.bufnr = buffer[0]
      endif
      add(rows, row)
    endwhile
  endfor
  return {items: rows, skipped: skipped}
enddef
