vim9script

# Breakpoints follow edits via Vim's sign store. Keep the last line numbers
# across :bdelete in this session. No debug state is written to a checkout.
const GROUP = 'JVideBreakpoints'
const STOP = 'JVideStopped'
var catalog: dict<dict<any>> = {}

export def Setup()
  sign_define('JVideBreakpoint', {text: '●', texthl: 'VimrcInspectorError'})
  sign_define('JVideCondBreakpoint', {text: '◆', texthl: 'WarningMsg'})
  sign_define('JVideUnverified', {text: '○', texthl: 'WarningMsg'})
  sign_define('JVideStop', {text: '▶', texthl: 'Title', linehl: 'CursorLine'})
enddef

def Signs(buf: number): list<dict<any>>
  return get(get(sign_getplaced(buf, {group: GROUP}), 0, {}), 'signs', [])
enddef

def Place(buf: number, lnum: number, pending: bool = false, conditional: bool = false): number
  var kind = pending ? 'JVideUnverified' : conditional ? 'JVideCondBreakpoint' : 'JVideBreakpoint'
  return sign_place(0, GROUP, kind, buf, {lnum: lnum, priority: 95})
enddef

def Refresh(entry: dict<any>)
  if entry.buf > 0 && bufloaded(entry.buf)
    var rows = Signs(entry.buf)
    var id_conds: dict<string> = get(entry, 'id_conds', {})
    var line_conds: dict<string> = {}
    var active_ids: dict<string> = {}
    for row in rows
      var sid = string(row.id)
      if has_key(id_conds, sid)
        active_ids[sid] = id_conds[sid]
        line_conds[string(row.lnum)] = id_conds[sid]
      endif
    endfor
    entry.id_conds = active_ids
    entry.conds = line_conds
    entry.lines = uniq(sort(mapnew(rows, (_, row) => row.lnum), 'n'))
  endif
enddef

export def Attach()
  if empty(catalog) || !g:VimrcLocalProjectSource()
    return
  endif
  var path = expand('%:p')
  var entry = get(catalog, path, {})
  if empty(entry) || entry.buf == bufnr() || entry.root !=# g:VimrcCachedRoot()
    return
  endif
  entry.buf = bufnr()
  var line_conds: dict<string> = get(entry, 'conds', {})
  var id_conds: dict<string> = {}
  for n in entry.lines
    if n <= line('$')
      var cond = get(line_conds, string(n), '')
      var id = Place(entry.buf, n, false, !empty(cond))
      if !empty(cond) && id > 0
        id_conds[string(id)] = cond
      endif
    endif
  endfor
  entry.id_conds = id_conds
enddef

export def ForgetBuffer(buf: number)
  for entry in values(catalog)
    if entry.buf == buf
      Refresh(entry)
      entry.buf = 0
      entry.id_conds = {}
      sign_unplace(GROUP, {buffer: buf})
    endif
  endfor
enddef

export def Toggle(root: string, path: string, lnum: number): bool
  Attach()
  var buf = bufnr()
  var rows = Signs(buf)
  var found = filter(copy(rows), (_, row) => row.lnum == lnum)
  var entry = get(catalog, path, {root: root, buf: buf, lines: [], conds: {}, id_conds: {}})
  entry.root = root
  entry.buf = buf
  if empty(found)
    if len(rows) >= 128 || (!has_key(catalog, path) && len(catalog) >= 128)
      throw 'JVide: 断点过多，请先清除一些断点'
    endif
    Place(buf, lnum)
  else
    for row in found
      sign_unplace(GROUP, {buffer: buf, id: row.id})
      if has_key(entry.id_conds, string(row.id))
        remove(entry.id_conds, string(row.id))
      endif
    endfor
  endif
  Refresh(entry)
  catalog[path] = entry
  if empty(entry.lines)
    remove(catalog, path)
  endif
  return empty(found)
enddef

export def SetCondition(root: string, path: string, lnum: number, expr: string): bool
  Attach()
  var clean = trim(substitute(expr, '[[:cntrl:]]', ' ', 'g'))
  if strlen(clean) > 256
    throw 'JVide: 条件表达式过长（上限 256 字节）'
  endif
  var buf = bufnr()
  var rows = Signs(buf)
  var found = filter(copy(rows), (_, row) => row.lnum == lnum)
  var entry = get(catalog, path, {root: root, buf: buf, lines: [], conds: {}, id_conds: {}})
  entry.root = root
  entry.buf = buf
  if empty(found)
    if empty(clean)
      return false
    endif
    if len(rows) >= 128 || (!has_key(catalog, path) && len(catalog) >= 128)
      throw 'JVide: 断点过多，请先清除一些断点'
    endif
    var id = Place(buf, lnum, false, true)
    if id > 0
      entry.id_conds[string(id)] = clean
    endif
  else
    var primary = found[0]
    for extra in found[1 :]
      sign_unplace(GROUP, {buffer: buf, id: extra.id})
      if has_key(entry.id_conds, string(extra.id))
        remove(entry.id_conds, string(extra.id))
      endif
    endfor
    if empty(clean)
      if has_key(entry.id_conds, string(primary.id))
        remove(entry.id_conds, string(primary.id))
      endif
      sign_place(primary.id, GROUP, 'JVideBreakpoint', buf, {lnum: lnum, priority: 95})
    else
      entry.id_conds[string(primary.id)] = clean
      sign_place(primary.id, GROUP, 'JVideCondBreakpoint', buf, {lnum: lnum, priority: 95})
    endif
  endif
  Refresh(entry)
  catalog[path] = entry
  if empty(entry.lines)
    remove(catalog, path)
  endif
  return !empty(clean)
enddef

export def Condition(path: string, lnum: number): string
  var entry = get(catalog, path, {})
  if empty(entry)
    return ''
  endif
  Refresh(entry)
  return get(get(entry, 'conds', {}), string(lnum), '')
enddef

export def List(root: string): list<dict<any>>
  var items: list<dict<any>> = []
  for path in sort(keys(catalog))
    var entry = catalog[path]
    if entry.root !=# root
      continue
    endif
    Refresh(entry)
    var conds = get(entry, 'conds', {})
    for n in entry.lines
      add(items, {path: path, line: n, condition: get(conds, string(n), '')})
    endfor
  endfor
  return items
enddef

export def All(root: string): dict<list<number>>
  var result: dict<list<number>> = {}
  for [path, entry] in items(catalog)
    if entry.root ==# root
      Refresh(entry)
      if !empty(entry.lines)
        result[path] = copy(entry.lines)
      endif
    endif
  endfor
  return result
enddef

export def Clear(root: string)
  for path in keys(catalog)
    var entry = catalog[path]
    if entry.root ==# root
      if entry.buf > 0
        sign_unplace(GROUP, {buffer: entry.buf})
      endif
      remove(catalog, path)
    endif
  endfor
enddef

export def Confirm(path: string, requested: list<number>, actual: list<any>)
  var entry = get(catalog, path, {})
  if empty(entry) || entry.buf <= 0 || !bufloaded(entry.buf)
    return
  endif
  var id_conds = get(entry, 'id_conds', {})
  for row in Signs(entry.buf)
    var pos = index(requested, row.lnum)
    if pos < 0
      continue
    endif
    var reply = get(actual, pos, {})
    var verified = !!get(reply, 'verified', false) && get(reply, 'line', row.lnum) == row.lnum
    var has_cond = !empty(get(id_conds, string(row.id), ''))
    var kind = !verified ? 'JVideUnverified' : has_cond ? 'JVideCondBreakpoint' : 'JVideBreakpoint'
    if row.name !=# kind
      sign_place(row.id, GROUP, kind, entry.buf, {lnum: row.lnum, priority: 95})
    endif
  endfor
enddef

export def Position(lnum: number = 0)
  sign_unplace(STOP)
  if lnum > 0 && lnum <= line('$')
    sign_place(1, STOP, 'JVideStop', bufnr(), {lnum: lnum, priority: 125})
  endif
enddef
