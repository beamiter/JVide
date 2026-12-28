vim9script

import '../workbench/inspector_card.vim' as Card
import '../core/terminal_location.vim' as Location
import './review_range.vim' as Hunk
import './preview_search.vim' as Search
import '../../runtime/autoload/simpleslice.vim' as Slice

export const HINTS = ['Ctrl-L 预览 Ctrl-D 标记 F8 概览 Ctrl-Q 导出 Enter F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  Enter 打开  F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  F1', 'Ctrl-L 预览  Ctrl-D 标记  F1',
  'Ctrl-L 预览  Enter 打开  F1', 'Ctrl-L 预览  F1', 'F1']
export const MARKED = ['Ctrl-L 预览 Ctrl-D 标记 Ctrl-Q 导出 Ctrl-K 位置列表 F1',
  'Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  F1', 'Ctrl-D 标记  Ctrl-Q 导出  F1',
  'Ctrl-Q 导出  F1', 'F1']
export const EXCERPTS = ['Ctrl-L 预览 Ctrl-Y 复制 Ctrl-Q 导出 Ctrl-K 位置列表 F1',
  'Ctrl-L 预览  Ctrl-Y 复制  Ctrl-Q 导出  F1', 'Ctrl-Y 复制  Ctrl-Q 导出  F1'] + MARKED
export const SCOPED = ['Ctrl-L 预览  Ctrl-D 标记  Ctrl-Q 导出  ^U 清空  F1',
  'Ctrl-L 预览  Ctrl-Q 导出  ^U 清空  F1', 'Ctrl-L 预览  ^U 清空  F1', '^U 清空  F1', 'F1']
export const REVIEW_HINTS = ['Ctrl-J 搜代码 Ctrl-L 预览 Ctrl-S 选块 Ctrl-O 上下文 F1',
  'Ctrl-J 搜代码 Ctrl-L 预览 Ctrl-S 选块 F1', 'Ctrl-J 搜代码 Ctrl-S 选块 F1', 'Ctrl-J 搜代码 F1']
export const REVIEW_MARKED = ['Ctrl-J 搜代码 Ctrl-S 选块 Ctrl-Y 复制 Ctrl-Q 导出 F1',
  'Ctrl-J 搜代码 Ctrl-S 选块 Ctrl-Y 复制 F1', 'Ctrl-S 选块 Ctrl-Y 复制 F1']
export const MATCH_HINTS = ['F3 标原匹配 Ctrl-J 搜代码 Ctrl-S 选块 Ctrl-Q 导出 F1',
  'F3 标原匹配 Ctrl-J 搜代码 Ctrl-Q 导出 F1', 'F3 标原匹配 Ctrl-J 搜代码 F1']
export const MULTI_HINTS = ['F4 直接多选 F3 标原匹配 Ctrl-J 搜代码 Ctrl-Q 导出 F1',
  'F4 直接多选 F3 标原匹配 Ctrl-J 搜代码 F1', 'F4 直接多选 F3 标原匹配 F1']
export const MULTI_GUIDE = ['F4     直接多选焦点文件的原匹配',
  '仅取筛选结果，有标记时只取标记项', '不更改 quickfix 和位置列表']
export const WORD_GUIDE = ['Ctrl-J 搜代码后按 F5 多选首词',
  '只取焦点文件筛选出的原始块', '有标记时只取其中已标记的块',
  '首词全选，其他词用于筛选块']
export const MATCH_GUIDE = ['F3     标记单行原匹配的精确范围', 'Ctrl-Q 导出后按 Space xg 多选',
  'Ctrl-K 导出后按 Space xG 多选', '只导入当前文件，跨行用 Ctrl-S']
const SELECTION = ['输入   按路径筛选', '↑ ↓    选择参数', 'Ctrl-D 标记或取消当前项',
  'Ctrl-F 仅看此文件或返回', 'Ctrl-R 仅看标记项或返回', 'Ctrl-U 清除全部筛选',
  'Ctrl-B 全选或取消筛选结果', 'Ctrl-L 预览，再按带回并标记',
  'Shift-F2 只保留重复行上的标记', 'Shift-F3 只保留单次标记的行',
  'Shift-F6 可见标记按起始行去重', 'F7     按序号筛选可见标记',
  '默认每个文件，例 2 或 !file -1', '也可用 line、position、all',
  '加 # 按次数整组筛选，如 line #2:4', '例 !file #1 排除只标记一次的文件',
  '以上筛选只处理可见标记',
  'Shift-F9 撤销标记或选段', 'Shift-F10 重做标记或选段']
const ACTIONS = ['F8     预览导出数量和文件分布', 'Ctrl-Q 导出到 quickfix',
  'Ctrl-K 导出到位置列表', '有标记时导出所有标记项', '未标记时导出筛选结果',
  '[ ]    在预览中切换参数', 'Enter  打开第 N 项', '双击   打开第 N 项',
  'Ctrl-V 左右分屏', 'Ctrl-X 上下分屏', 'Ctrl-T 新标签页', 'Esc    返回',
  '普通模式 [a / ]a 上一项/下一项', '普通模式 [A / ]A 跨文件']
export const GUIDE = SELECTION + ACTIONS
const EXCERPT_ACTIONS = ['V 选行后 Ctrl-L 带回整段',
  'Ctrl-Y 复制全部标记为 Markdown', '含隐藏标记，最多 32 段、1 MiB'] + ACTIONS
export const LOCAL_GUIDE = SELECTION + EXCERPT_ACTIONS
export const REVIEW_GUIDE = SELECTION + ['Ctrl-J 在当前结果里搜代码',
  '空格分词，匹配同一块内的正文', 'F2     标记每块中首词首次出现处',
  'Ctrl-J 或 Esc 回到原路径筛选', 'Ctrl-S 批选改动块或匹配行',
  'Ctrl-O 批选并带上前后文', '跳过纯删除，保留手选范围', '每次最多 32 个文件',
  'H 在预览中选中整块', '复制时合并连续重叠的批选范围'] + EXCERPT_ACTIONS

# A file may be visible at several positions (e.g. --tabs a:2 a:50).
# The argument index belongs to the window, not the buffer. A window
# can also have moved to an unrelated buffer with :edit.
def LivePositions(): dict<dict<any>>
  var positions: dict<dict<any>> = {}
  for win in getwininfo()
    if arglistid(win.winnr, win.tabnr) != arglistid() || !empty(getbufvar(win.bufnr, '&buftype'))
      continue
    endif
    var key = trim(win_execute(win.winid, 'echo argidx()'))
    var name = g:JVideArgumentPath(bufname(win.bufnr))
    if (win.winid == win_getid() || !has_key(positions, key)) && name ==# g:JVideArgumentPath(argv(str2nr(key)))
      positions[key] = {point: getcurpos(win.winid)[1 : 2], buf: win.bufnr, tick: getbufvar(win.bufnr, 'changedtick')}
    endif
  endfor
  return positions
enddef

# Only original global arguments may reuse positions from the launcher.
def Matches(): list<list<number>>
  return arglistid() == 0 ? get(g:, 'jvide_search_hits', []) : []
enddef

# Index loaded buffers once. Never open a file just to populate this list.
export def Rows(files: list<string>): list<dict<any>>
  var live = LivePositions()
  var saved: dict<dict<any>> = {}
  for info in getbufinfo({bufloaded: 1})
    var view = g:VimrcSavedBufferView(win_getid(), info.bufnr)
    if !empty(view)
      saved[info.name] = {point: [view.lnum, view.col + 1], buf: info.bufnr, tick: info.changedtick}
    endif
  endfor
  var rows: list<dict<any>> = []
  var pending = arglistid() == 0 ? get(g:, 'jvide_argument_points', {}) : {}
  var hits = Matches()
  var git = get(g:, 'jvide_git_hunks', {})
  var ranges = get(g:, 'jvide_match_ranges', '')
  var lengths = get(g:, 'jvide_match_lengths', '')
  var start = empty(pending) && empty(hits) ? 0 : index(v:argv, '--') + 1
  for i in range(len(files))
    var file = files[i]
    var name = g:JVideArgumentPath(file)
    var pos = get(live, string(i), get(saved, name, {}))
    var label = printf('%s%d', i == argidx() ? '>' : ' ', i + 1)
    if (i < len(hits) || has_key(pending, string(i))) && g:JVideOriginalArgument(i, name, start)
      pos = i < len(hits) ? {point: hits[i], hit: true} : {point: pending[string(i)]}
      if i < len(hits) && !empty(git)
        var count = git.counts[i]
        pos.hunk = [hits[i][0], count]
        pos.hunk_digest = strpart(git.digests, i * 16, 16)
        label ..= count == 0 ? ' 纯删' : printf(' %d行', count)
      elseif i < len(hits) && !empty(ranges)
        # Ripgrep records are a six-digit hex line count followed by
        # sixteen digest digits. Keep the exact hit column for navigation.
        var count = str2nr(strpart(ranges, i * 22, 6), 16)
        pos.hunk = [hits[i][0], count]
        pos.hunk_digest = strpart(ranges, i * 22 + 6, 16)
        pos.match_column = hits[i][1]
        if !empty(lengths)
          pos.match_length = str2nr(strpart(lengths, i * 6, 6), 16)
        endif
        if count > 1
          label ..= printf(' %d行', count)
        endif
      endif
    endif
    var point = get(pos, 'point', [])
    add(rows, {name: name, path: Card.Display(fnamemodify(name, ':~:.')), index: i, pos: pos,
      marked: false, batch: false, digest: '', exact: '', anchor: 0, anchor_column: 0, note: label, at: join(point, ':'),
      lnum: get(point, 0, 1), column: get(point, 1, 1)})
  endfor
  return rows
enddef

export def Available(menu: dict<any>): bool
  return arglistid() == menu.listid && getcwd() ==# menu.cwd && argv() ==# menu.files
enddef

# Rows are shared between the filtered and full lists. A mark belongs to
# an occurrence, never a path. Clearing it restores the original address.
# Return the count delta. Passing the entire typed menu on every row
# makes older Vim9 versions recheck all its contents on each call.
def Mark(row: dict<any>, value: bool): number
  if row.marked == value
    return 0
  endif
  row.marked = value
  row.width = 0
  if !value && !empty(row.digest)
    var point = get(row.pos, 'point', [])
    row.lnum = get(point, 0, 1)
    row.column = get(point, 1, 1)
    row.at = join(point, ':')
    row.batch = false
    row.digest = ''
    row.exact = ''
    row.anchor = 0
    row.anchor_column = 0
  endif
  return value ? 1 : -1
enddef

# Store only selection data, never the rendered label or a copy of the
# query. The same occurrence may be hidden when this change is replayed.
def Selection(row: dict<any>): dict<any>
  return {marked: row.marked, batch: row.batch, digest: row.digest, exact: row.exact,
    anchor: row.anchor, anchor_column: row.anchor_column, lnum: row.lnum, column: row.column, at: row.at}
enddef

def Capture(row: dict<any>): dict<any>
  return {row: row, saved: Selection(row)}
enddef

const HISTORY_ROWS = 8192

def Record(menu: dict<any>, changes: list<dict<any>>)
  if empty(changes)
    return
  endif
  if !has_key(menu, 'mark_history')
    menu.mark_history = {steps: [], at: 0, rows: 0, bytes: 0}
  endif
  var history = menu.mark_history
  while len(history.steps) > history.at
    var stale = remove(history.steps, -1)
    history.rows -= len(stale.changes)
    history.bytes -= stale.bytes
  endwhile
  # Budget both directions so swapping a saved state with a live one
  # never grows the history beyond its limit.
  var bytes = 0
  for change in changes
    bytes += strlen(change.saved.exact) + strlen(change.row.exact)
  endfor
  add(history.steps, {changes: changes, bytes: bytes})
  history.rows += len(changes)
  history.bytes += bytes
  while len(history.steps) > 32 || history.rows > HISTORY_ROWS || history.bytes > 8 * 1024 * 1024
    var oldest = remove(history.steps, 0)
    history.rows -= len(oldest.changes)
    history.bytes -= oldest.bytes
  endwhile
  history.at = len(history.steps)
enddef

def SetMarks(menu: dict<any>, rows: list<dict<any>>, select: bool): bool
  var retain = len(rows) <= HISTORY_ROWS
  var changes: list<dict<any>> = []
  for item in rows
    if retain
      add(changes, Capture(item))
    endif
    menu.marked += Mark(item, select)
    if !select && !has_key(menu, 'code') && has_key(item, 'reviewed')
      remove(item, 'reviewed')
    endif
  endfor
  if retain
    Record(menu, changes)
  elseif has_key(menu, 'mark_history')
    # A large, manually constructed :args can exceed the launcher limit.
    # Never replay a partial change across an unrecorded operation.
    remove(menu, 'mark_history')
  endif
  return retain
enddef

export def Toggle(menu: dict<any>, row: dict<any>, batch: bool): bool
  if !batch
    return SetMarks(menu, [row], !row.marked)
  endif
  var pending = filter(copy(menu.rows), (_, item) => !item.marked)
  return empty(pending) ? SetMarks(menu, menu.rows, false) : SetMarks(menu, pending, true)
enddef

# Keep the moving endpoint for revisiting a preview. External consumers
# always get the first through last line in source order.
def Bounds(row: dict<any>): list<number>
  var anchor = row.anchor > 0 ? row.anchor : row.lnum
  return [min([anchor, row.lnum]), max([anchor, row.lnum])]
enddef

# An exported range starts at its lower endpoint even when a preview
# selection was made backwards. Different files never share a group.
def MarkKey(row: dict<any>, scope: string): string
  if scope ==# 'all' || scope ==# 'file'
    return scope ==# 'all' ? 'all' : row.name
  endif
  var column = scope ==# 'position' ? string(row.anchor > 0 ? 1 : row.column) .. ':' : ''
  return column .. string(Bounds(row)[0]) .. ':' .. row.name
enddef

# Work only on the visible, marked occurrences. If focus is discarded,
# prefer a survivor from the same group, then the next row or the tail.
def ApplyFilter(menu: dict<any>, focus: dict<any>, rows: list<dict<any>>,
    keys: list<string>, mask: list<bool>, by_count: bool = false): dict<any>
  # Clearing the final mark would make Ctrl-Q export all filtered rows.
  if index(mask, true) < 0
    return {error: by_count ? '没有符合次数的可见标记' : '没有符合位置的可见标记'}
  endif
  var at = indexof(rows, (_, row) => row is focus)
  var keep = at >= 0 && !mask[at] ? {} : focus
  var next: dict<any> = {}
  var last: dict<any> = {}
  var drop: list<dict<any>> = []
  for i in range(len(rows))
    if mask[i]
      last = rows[i]
      if empty(keep) && at >= 0 && keys[i] ==# keys[at]
        keep = last
      endif
      if empty(next) && i >= at
        next = last
      endif
    elseif len(drop) == HISTORY_ROWS
      return {error: '需取消超过 8192 项标记，请先筛选'}
    else
      add(drop, rows[i])
    endif
  endfor
  if empty(drop)
    return {error: '当前标记已符合条件'}
  endif
  SetMarks(menu, drop, false)
  return {error: '', keep: !empty(keep) ? keep : empty(next) ? last : next}
enddef

export def SliceMarks(menu: dict<any>, focus: dict<any>, args: string): dict<any>
  var text = trim(args, " \t")
  var invert = stridx(text, '!') == 0
  var fields = split(invert ? strpart(text, 1) : text, '\m[ \t]\+')
  var scope = len(fields) == 2 ? fields[0] : 'file'
  var spec = len(fields) == 1 || len(fields) == 2 ? fields[-1] : ''
  var by_count = stridx(spec, '#') == 0
  var bounds = by_count ? Slice.ParseCount(strpart(spec, 1)) : Slice.Parse(spec)
  if empty(bounds) || index(['file', 'line', 'position', 'all'], scope) < 0
    return {error: by_count ? '请输入正整数次数，如 #2、#3: 或 line #2:4'
      : '请输入序号、odd、even 或 起点:终点:步长'}
  endif
  var rows = filter(copy(menu.rows), (_, row) => row.marked)
  var keys = mapnew(rows, (_, row) => MarkKey(row, scope))
  var mask = by_count ? Slice.SelectCount(keys, bounds, invert) : Slice.Select(keys, bounds, invert)
  return ApplyFilter(menu, focus, rows, keys, mask, by_count)
enddef

export def FilterMarks(menu: dict<any>, focus: dict<any>, mode: string): dict<any>
  if index(['first', 'repeated', 'single'], mode) < 0
    return {error: '未知标记筛选方式'}
  endif
  var rows = filter(copy(menu.rows), (_, row) => row.marked)
  var keys = mapnew(rows, (_, row) => MarkKey(row, 'line'))
  var first: dict<number> = {}
  var repeated: dict<bool> = {}
  for i in range(len(keys))
    var key = keys[i]
    if has_key(first, key)
      repeated[key] = true
    else
      first[key] = i
    endif
  endfor
  if mode ==# 'single' && len(first) == len(repeated)
    return {error: '当前结果没有只出现一次的标记'}
  elseif mode !=# 'single' && empty(repeated)
    return {error: '当前结果没有重复标记'}
  endif
  var mask = mapnew(keys, (i, key) => mode ==# 'first' ? first[key] == i
    : get(repeated, key, false) == (mode ==# 'repeated'))
  return ApplyFilter(menu, focus, rows, keys, mask)
enddef

export def UniqueMarks(menu: dict<any>, focus: dict<any>): dict<any>
  return FilterMarks(menu, focus, 'first')
enddef

def SetPick(row: dict<any>, lnum: number, column: number,
    anchor: number, anchor_column: number, digest: string, batch: bool, exact: string = ''): number
  var delta = Mark(row, true)
  row.width = 0
  row.lnum = lnum
  row.column = column
  row.anchor = anchor
  row.anchor_column = anchor_column
  row.at = row.anchor > 0 ? join(Bounds(row), '–') : printf('%d:%d', lnum, column)
  row.digest = digest
  row.batch = batch
  row.exact = exact
  return delta
enddef

export def Pick(menu: dict<any>, row: dict<any>, lnum: number, column: number, snapshot: dict<any>)
  var change = Capture(row)
  menu.marked += SetPick(row, lnum, column, snapshot.anchor, snapshot.anchor_column,
    sha256(join(snapshot.lines, "\n")), false)
  if change.saved !=# Selection(row)
    Record(menu, [change])
  endif
enddef

def Groups(rows: list<dict<any>>): dict<list<number>>
  var groups: dict<list<number>> = {}
  for i in range(len(rows))
    var path = rows[i].name
    if !has_key(groups, path)
      groups[path] = []
    endif
    add(groups[path], i)
  endfor
  return groups
enddef

def CheckPosition(source: dict<any>, pos: dict<any>): string
  return Hunk.Check(source.lines, pos.hunk[0], pos.hunk[1], pos.hunk_digest,
    has_key(pos, 'match_column'), get(source, 'mac_eol', false))
enddef

# The snippet flattens lines and drops outer whitespace. Resolve the first
# query term against the verified source to keep exact byte columns.
def FirstHit(lines: list<string>, first: number, count: number, word: string): list<number>
  for n in range(first, first + count - 1)
    var text = lines[n - 1]
    var folded = tolower(text)
    var hit = stridx(folded, word)
    if hit >= 0
      var byte = Search.SourceByte(text, folded, hit)
      return [n, byteidx(text, charidx(text, byte)) + 1]
    endif
  endfor
  return []
enddef

# Require whole display characters. A regex can match just the base letter
# of a composed character, which would leave its accents on the next edit.
def Boundary(text: string, byte: number): bool
  if byte == 0 || byte == strlen(text)
    return true
  elseif byte < 0 || byte > strlen(text) || byteidx(text, charidx(text, byte)) != byte
    return false
  endif
  # Vim groups combining marks but counts joined emoji and skin tone
  # modifiers separately. Do not leave an attached component behind.
  var next = char2nr(strpart(text, byte, 4))
  return next != 0x200d && (next < 0x1f3fb || next > 0x1f3ff)
    && (byte < 3 || strpart(text, byte - 3, 3) !=# "\u200d")
enddef

# A native quickfix row owns a full copy of its line. Count repeated
# occurrences separately and keep hidden selections inside the budget.
def MatchBytes(rows: list<dict<any>>): number
  var bytes = 0
  for row in rows
    if !empty(row.exact)
      bytes += strlen(row.exact) + 1
    endif
  endfor
  return bytes
enddef

# Verify the original imported ranges one file at a time. Only explicit
# searches and exact selections retain text. Publish nothing on failure.
def PrepareHunks(rows: list<dict<any>>, action: string, context: number = 0, word: string = '',
    retained: number = 0): dict<any>
  var targets: list<dict<any>> = []
  var deletions: list<dict<any>> = []
  for row in rows
    if has_key(row.pos, 'hunk') && (action ==# 'search' || empty(row.digest) || row.batch)
      add(row.pos.hunk[1] == 0 ? deletions : targets, row)
    endif
  endfor
  var groups = Groups(targets)
  if empty(groups)
    return {error: empty(deletions) ? '没有待选的代码块' : '纯删除，无可选行'}
  elseif action !=# 'verify' && len(groups) > 32
    return {error: '最多选 32 个文件，请先筛选'}
  endif
  var picks: list<dict<any>> = []
  var blocks: list<dict<any>> = []
  var snapshot: list<string> = []
  var entries: dict<dict<any>> = {}
  var remaining = 4 * 1024 * 1024 - retained
  for [path, indexes] in items(groups)
    var source = Hunk.Read(path, has_key(targets[indexes[0]].pos, 'match_column'))
    if !empty(source.error)
      return {error: printf('参数 %d %s', targets[indexes[0]].index + 1, source.error)}
    endif
    if len(groups) == 1 && (action ==# 'matches' || action ==# 'words')
      snapshot = source.lines
    endif
    var digest = action ==# 'select' || action ==# 'matches' ? sha256(join(source.lines, "\n")) : ''
    var checked: dict<number> = {}
    var points: dict<list<number>> = {}
    for i in indexes
      var row = targets[i]
      var [first, count] = row.pos.hunk
      # A line can contain thousands of separate matches. Check it once
      # but still reject inconsistent records from a different snapshot.
      var key = printf('%d:%d:%s', first, count, row.pos.hunk_digest)
      if !has_key(checked, key)
        var error = CheckPosition(source, row.pos)
        if !empty(error)
          return {error: printf('参数 %d %s', row.index + 1, error)}
        endif
        checked[key] = len(blocks)
        if action ==# 'search'
          var text = join(source.lines[first - 1 : first + count - 2], ' ')
          remaining -= strlen(text) + 1
          if remaining < 0
            return {error: '代码超过 4 MiB，请先筛选路径'}
          endif
          text = trim(text)
          add(blocks, {text: text, folded: tolower(text), ascii: strlen(text) == strchars(text)})
        elseif !empty(word)
          points[key] = FirstHit(source.lines, first, count, word)
          if empty(points[key])
            return {error: printf('参数 %d 找不到首词，请重新搜索', row.index + 1)}
          endif
        endif
      endif
      if action ==# 'verify' || action ==# 'words'
        continue
      elseif action ==# 'search'
        # Repeated hits share the source and snippet but keep distinct labels.
        entries[string(row.index)] = {block: blocks[checked[key]], width: 0}
        continue
      elseif action ==# 'matches'
        var text = source.lines[first - 1]
        var start = get(row.pos, 'match_column', 0) - 1
        var length = get(row.pos, 'match_length', 0)
        if count != 1 || length <= 0 || !Boundary(text, start) || !Boundary(text, start + length)
          return {error: printf('参数 %d 需非空单行完整匹配，可用 Ctrl-S 选行', row.index + 1)}
        endif
        remaining -= strlen(text) + 1
        if remaining < 0
          return {error: '匹配行合计超过 4 MiB，请先筛选'}
        endif
        add(picks, {row: row, first: first, start: start + 1, last: 0, end: 0, digest: digest, exact: text})
        continue
      elseif !empty(word)
        var point = points[key]
        add(picks, {row: row, first: point[0], start: point[1], last: 0, end: 0, digest: digest})
        continue
      endif
      var last = min([len(source.lines), first + count - 1 + context])
      first = max([1, first - context])
      var column = context == 0 ? get(row.pos, 'match_column', 0) : 0
      add(picks, {row: row, first: first, last: last, digest: digest,
        start: column > 0 ? column : max([1, match(source.lines[first - 1], '\S') + 1]),
        end: column > 0 && first == last ? column : max([1, match(source.lines[last - 1], '\S') + 1])})
    endfor
  endfor
  return {error: '', picks: picks, deletions: deletions, rows: targets, blocks: blocks,
    entries: entries, snapshot: snapshot}
enddef

export def SelectHunks(menu: dict<any>, action: string): string
  var context = action ==# 'Ctrl-O' ? get(g:, 'jvide_review_context', 3) : 0
  if type(context) != v:t_number || context < 0 || context > 20000
    return 'g:jvide_review_context 需为 0–20000 的整数'
  endif
  var word = action ==# 'F2' ? get(menu.code.words, 0, '') : ''
  if action ==# 'F2' && empty(word)
    return '请先输入要定位的词'
  endif
  var hidden = action ==# 'F3' && menu.marked > 0 ? MatchBytes(menu.all) - MatchBytes(menu.rows) : 0
  var plan = PrepareHunks(menu.rows, action ==# 'F3' ? 'matches' : 'select', context, word, hidden)
  if !empty(plan.error)
    return plan.error
  endif
  var changes: list<dict<any>> = []
  for pick in plan.picks
    var change = Capture(pick.row)
    menu.marked += SetPick(pick.row, pick.first, pick.start, pick.last, pick.end, pick.digest, true,
      get(pick, 'exact', ''))
    if change.saved !=# Selection(pick.row)
      add(changes, change)
    endif
  endfor
  for row in plan.deletions
    if row.marked
      add(changes, Capture(row))
    endif
    menu.marked += Mark(row, false)
  endfor
  Record(menu, changes)
  menu.skipped = len(plan.deletions)
  return ''
enddef

# Import the first literal term, never the flattened snippet or preview
# context. Folded columns may differ from source columns (e.g. K and k).
def WordRanges(rows: list<dict<any>>, lines: list<string>, word: string, limit: number): list<dict<any>>
  var ranges: list<dict<any>> = []
  var width = strchars(word)
  var seen: dict<bool> = {}
  for row in rows
    var [first, count] = row.pos.hunk
    # Thousands of rg hits can share a single multiline block.
    var key = printf('%d:%d', first, count)
    if has_key(seen, key)
      continue
    endif
    seen[key] = true
    for n in range(first, first + count - 1)
      if has_key(seen, string(n))
        continue
      endif
      seen[string(n)] = true
      var text = lines[n - 1]
      var folded = tolower(text)
      var start = stridx(folded, word)
      if start < 0
        continue
      endif
      var direct = text ==# folded || strchars(text) == strlen(text)
      var consumed = 0
      var source = 0
      while start >= 0
        var stop = start + strlen(word)
        var left = start
        var right = stop
        if !direct
          # Walk only the gap and the next match. Recounting characters
          # from the start of a long Unicode line for each hit is quadratic.
          var gap = strchars(strpart(folded, consumed, start - consumed))
          var tail = strpart(text, source)
          left = source + byteidxcomp(tail, gap)
          right = source + byteidxcomp(tail, gap + width)
          source = right
          consumed = stop
        endif
        add(ranges, {lnum: n, col: left + 1, length: right - left})
        if len(ranges) > limit
          return ranges
        endif
        start = stridx(folded, word, stop)
      endwhile
    endfor
  endfor
  return ranges
enddef

# Work on the highlighted file within the current filter. Never silently
# turn manual points back into ranges in the original source.
export def MultiSelect(menu: dict<any>, selected: dict<any>, code: bool = false): string
  var word = code ? get(menu.code.words, 0, '') : ''
  if code && empty(word)
    return '请先输入要多选的词'
  endif
  var marked = menu.marked > 0
  var rows = filter(copy(menu.rows), (_, row) => row.name ==# selected.name && (!marked || row.marked))
  if empty(rows)
    return '当前筛选中此文件没有标记，请用 Ctrl-D 标记'
  endif
  var limit = call('simplemulti#MaximumSelections', [])
  var overflow = printf('超出多选上限 %d 处，请筛选或用 Ctrl-D 标记', limit)
  if !code && len(rows) > limit
    return overflow
  endif
  var focus = !marked || selected.marked ? selected : rows[0]
  for row in rows
    if code
      if !empty(row.digest) && !row.batch
        return '请先用 Ctrl-D 取消手选范围，再多选原始块内的首词'
      endif
    elseif !has_key(row.pos, 'match_length') || (!empty(row.digest) && empty(row.exact))
      return '只支持原匹配，请先用 Ctrl-D 取消其他标记'
    endif
  endfor
  var plan = PrepareHunks(rows, code ? 'words' : 'matches')
  if !empty(plan.error)
    return plan.error
  endif
  var ranges: list<dict<any>> = []
  var preferred: dict<any> = {}
  var digest = code ? sha256(join(plan.snapshot, "\n")) : plan.picks[0].digest
  if indexof(rows, (_, row) => !empty(row.digest) && row.digest !=# digest) >= 0
    return '标记后文件已变化，请重新打开列表'
  endif
  if code
    # The first hit in the focused block becomes primary even when later
    # rows from the JSON stream cover some of the same source lines.
    ranges = WordRanges([focus] + rows, plan.snapshot, word, limit)
    if len(ranges) > limit
      return overflow
    elseif empty(ranges)
      return '找不到首词，请重新搜索'
    endif
    preferred = ranges[0]
  else
    for pick in plan.picks
      var span = {lnum: pick.first, col: pick.start, length: pick.row.pos.match_length}
      add(ranges, span)
      if pick.row is focus
        preferred = span
      endif
    endfor
  endif
  # Stay on the same argument for repeated occurrences in this buffer.
  # A switch may run BufRead/BufEnter hooks, so check the snapshot again.
  if g:JVideArgumentPath(bufname()) !=# focus.name
    if filewritable(focus.name) != 1 || indexof(getbufinfo({bufloaded: 1}),
        (_, info) => info.name ==# focus.name
          && (getbufvar(info.bufnr, '&readonly') || !getbufvar(info.bufnr, '&modifiable'))) >= 0
      return '目标文件只读或不可编辑'
    endif
    # Reject overlaps and split characters before consuming an argument.
    if !call('simplemulti#ValidateRanges', [plan.snapshot, ranges])
      return '匹配范围重叠或字符边界无效，请缩小选择'
    endif
    if !Visit(focus, '', false)
      return '未能打开匹配文件'
    endif
    var source = Hunk.Read(focus.name, has_key(focus.pos, 'match_column'))
    if !Available(menu) || !empty(source.error) || sha256(join(source.lines, "\n")) !=# digest
      return '打开时文件或参数已变化，请重新搜索'
    endif
  endif
  if !g:VimrcLocalProjectSource() || !g:VimrcEditablePreview() || g:JVideArgumentPath(bufname()) !=# focus.name
    return '需要可编辑的本地 UTF-8 源文件'
  endif
  if !call('simplemulti#SelectRanges', [ranges, preferred])
    return '选区重叠、字符边界无效或超出 SimpleMulti 选择上限'
  endif
  cursor(preferred.lnum, preferred.col)
  normal! zvzz
  return ''
enddef

# Freeze the current path results. Edits to the code query never issue
# filesystem reads, open a buffer or change an occurrence's original address.
export def CodeScope(menu: dict<any>): string
  var plan = PrepareHunks(menu.rows, 'search')
  if !empty(plan.error)
    return plan.error
  endif
  menu.code = {rows: plan.rows, blocks: plan.blocks, entries: plan.entries,
    query: menu.query, caret: menu.caret, file: menu.file, only_marked: menu.only_marked}
  for row in plan.rows
    # A selection saved before this search must also pass verification
    # when replayed later. This fact outlives the temporary code scope.
    row.seen_in_code = true
    row.reviewed = true
  endfor
  menu.query = ''
  menu.caret = 0
  menu.file = ''
  menu.only_marked = false
  menu.skipped = len(plan.deletions)
  return ''
enddef

export def LeaveCode(menu: dict<any>)
  var scope = remove(menu, 'code')
  # Keep verification on marked positions even after a return to paths.
  for row in scope.rows
    if !row.marked
      remove(row, 'reviewed')
    endif
  endfor
  menu.query = scope.query
  menu.caret = scope.caret
  menu.file = scope.file
  menu.only_marked = scope.only_marked
enddef

# Plain positions seen in code search keep their byte columns. Unlike
# excerpts, only the imported range needs to match, not the whole file.
export def CheckPositions(rows: list<dict<any>>): string
  var positions = filter(copy(rows), (_, row) => has_key(row, 'reviewed') && empty(row.digest))
  return empty(positions) ? '' : PrepareHunks(positions, 'verify').error
enddef

# Reuse each check across repeated occurrences. Automatic hunk ranges
# must still match the disk, while manual excerpts can use unsaved text.
def MatchesSnapshot(row: dict<any>, checked: dict<string>): bool
  if empty(row.digest)
    return true
  endif
  var key = (row.batch ? 'disk:' : 'view:') .. row.name
  if !has_key(checked, key)
    var source = row.batch ? Hunk.Read(row.name) : g:VimrcPreviewText(row.name)
    checked[key] = empty(source.error) ? sha256(join(source.lines, "\n")) : ''
  endif
  return checked[key] ==# row.digest
enddef

def Fresh(row: dict<any>, checked: dict<string>): bool
  if !MatchesSnapshot(row, checked)
    g:VimrcWarn(printf('参数 %d 的内容已变化，请重新预览或按 Ctrl-D 取消标记', row.index + 1))
    return false
  endif
  return true
enddef

# Validate every restored excerpt before exchanging any states. A failed
# retry leaves both the current selection and the history cursor intact.
export def Replay(menu: dict<any>, redo: bool): string
  var history = get(menu, 'mark_history', {steps: [], at: 0})
  var at = history.at - (redo ? 0 : 1)
  if at < 0 || at >= len(history.steps)
    return redo ? '没有可重做的标记' : '没有可撤销的标记'
  endif
  var entries = has_key(menu, 'code') ? menu.code.entries : {}
  var changes = history.steps[at].changes
  var checked: dict<string> = {}
  var positions: list<dict<any>> = []
  for change in changes
    if !change.saved.marked
      continue
    endif
    var row = change.row
    if !empty(change.saved.digest)
      var target = {name: row.name, batch: change.saved.batch, digest: change.saved.digest}
      if !MatchesSnapshot(target, checked)
        return printf('参数 %d 的内容已变化，未恢复标记', row.index + 1)
      endif
    elseif has_key(row, 'seen_in_code')
      add(positions, {name: row.name, index: row.index, pos: row.pos, digest: ''})
    endif
  endfor
  if !empty(positions)
    var error = PrepareHunks(positions, 'verify').error
    if !empty(error)
      return error
    endif
  endif
  for change in changes
    var row = change.row
    var previous = Selection(row)
    if row.marked != change.saved.marked
      menu.marked += row.marked ? -1 : 1
    endif
    extend(row, change.saved)
    row.width = 0
    if has_key(row, 'seen_in_code') && (row.marked || has_key(entries, string(row.index)))
      row.reviewed = true
    elseif has_key(row, 'reviewed')
      remove(row, 'reviewed')
    endif
    change.saved = previous
  endfor
  history.at += redo ? 1 : -1
  return ''
enddef

# Pass only a number to Ex. :sargument inherits local lists and keeps
# :next/:previous relative to the chosen occurrence, even for duplicates.
export def Visit(row: dict<any>, split: string, from_preview: bool): bool
  # An explicit selection in a new preview supersedes a carried position.
  # The preview checks its own snapshot before and after opening the file.
  if !from_preview && !Fresh(row, {})
    return false
  endif
  var exact = !empty(row.digest) || get(row.pos, 'hit', false)
  if get(row.pos, 'hit', false) && !filereadable(row.name)
      && indexof(getbufinfo({bufloaded: 1}), (_, info) => info.name ==# row.name) == -1
    g:VimrcWarn('文件已不存在或不可读，请刷新结果')
    return false
  endif
  if empty(split) && argidx() == row.index && g:JVideArgumentPath(bufname()) ==# row.name
    if !from_preview && exact
      normal! m'
      cursor(row.lnum, row.column)
      normal! zvzz
    endif
    return true
  endif
  var command = get({vsplit: 'rightbelow vertical sargument', split: 'rightbelow sargument',
    tabedit: 'tab sargument'}, split, 'argument')
  execute command .. ' ' .. (row.index + 1)
  # With 'confirm', cancelling a save may simply return from :argument.
  # Do not apply a preview selection to a different occurrence of the file.
  if argidx() != row.index || g:JVideArgumentPath(bufname()) !=# row.name
    return false
  endif
  g:JVideFinishArgument()
  var same_buffer = get(row.pos, 'buf', -1) == bufnr() && row.pos.tick == b:changedtick
  if !from_preview && (exact || same_buffer) && Fresh(row, {})
    cursor(row.lnum, row.column)
    normal! zvzz
  endif
  return true
enddef

# Resolve the whole count before leaving the editor. Each contiguous run
# of one file is a group, even when that path occurs again farther on.
def GroupTarget(at: number, step: number, count: number): number
  var files = argv()
  var i = at
  var remaining = count
  while remaining > 0
    var name = files[i]
    while i >= 0 && i < len(files) && files[i] ==# name
      i += step
    endwhile
    if i < 0 || i >= len(files)
      return -1
    endif
    remaining -= 1
  endwhile
  while step < 0 && i > 0 && files[i - 1] ==# files[i]
    i -= 1
  endwhile
  return i
enddef

# Do not build the popup or enumerate loaded buffers for a single jump.
export def Move(step: number, count: number, group: bool)
  var at = argidx()
  if count < 1 || at < 0 || at >= argc()
    g:VimrcWarn('请选择有效的参数和跳转次数')
    return
  endif
  var i = group ? GroupTarget(at, step, count) : at + step * count
  if i < 0 || i >= argc()
    g:VimrcInfo(step > 0 ? '已超出参数列表末尾' : '已超出参数列表开头')
    return
  endif
  var name = g:JVideArgumentPath(argv(i))
  var hits = Matches()
  var hit = i < len(hits) && g:JVideOriginalArgument(i, name, index(v:argv, '--') + 1)
  var point = hit ? hits[i] : [1, 1]
  if Visit({name: name, index: i, pos: {hit: hit}, digest: '', lnum: point[0], column: point[1]}, '', false)
    # Clear :argument's file message before showing progress on a single command line.
    redraw
    g:VimrcInfo(printf('参数 %d/%d', i + 1, argc()))
  endif
enddef

def Marked(menu: dict<any>): list<dict<any>>
  return filter(copy(menu.all), (_, row) => row.marked)
enddef

# Quickfix, location lists and tree filtering all prefer explicit marks,
# including any hidden behind a path, code or current-file filter.
def ExportRows(menu: dict<any>): list<dict<any>>
  return menu.marked > 0 ? Marked(menu) : menu.rows
enddef

# A read-only preview of export addresses, not a file-content check.
# F8 never opens a file or publishes a list. Export still verifies all
# captured ranges at the time the user actually requests the list.
export def ExportSummary(menu: dict<any>): list<string>
  var rows = ExportRows(menu)
  var files: dict<number> = {}
  var paths: list<string> = []
  var starts: dict<number> = {}
  var positions: dict<bool> = {}
  var repeated = 0
  var exact = 0
  var ranges = 0
  for row in rows
    if !has_key(files, row.name)
      add(paths, row.name)
      files[row.name] = 0
    endif
    files[row.name] += 1
    var key = MarkKey(row, 'line')
    starts[key] = get(starts, key, 0) + 1
    if starts[key] == 2
      repeated += 1
    endif
    positions[MarkKey(row, 'position')] = true
    if row.anchor > 0
      ranges += 1
    elseif !empty(row.exact)
      exact += 1
    endif
  endfor
  var source = printf('筛选结果  %d 项', len(rows))
  var hidden = 0
  if menu.marked > 0
    hidden = len(rows)
    for row in menu.rows
      if row.marked
        hidden -= 1
      endif
    endfor
    source = printf('已标记    %d 项', len(rows))
  endif
  # Keep a count on each line so it remains visible on narrow terminals.
  var lines = [source]
  if hidden > 0
    add(lines, printf('其中隐藏  %d 项', hidden))
  endif
  extend(lines, [printf('文件      %d 个', len(paths)), printf('起始位置  %d 处', len(positions)),
    printf('起始行    %d 行', len(starts)), printf('重复行    %d 行', repeated),
    printf('精确匹配  %d 项', exact), printf('整行选段  %d 项', ranges)])
  for path in paths
    add(lines, printf('%d 项    %s', files[path], Card.Display(fnamemodify(path, ':~:.'))))
  endfor
  return lines
enddef

# The tree may be showing a different project by the time the menu action
# runs. Never apply this list to a new sidebar or a changed root.
export def TreeTarget(): list<any>
  if exists('*simpletree#FilterPaths') && exists('*simpletree#GetRoot')
    for buf in tabpagebuflist()
      if getbufvar(buf, '&filetype') ==# 'simpletree'
        # Another tab can keep this buffer alive across a close/reopen.
        return [buf, bufwinid(buf), call('simpletree#GetRoot', [])]
      endif
    endfor
  endif
  return []
enddef

export def FilterTree(menu: dict<any>): string
  if empty(menu.tree) || TreeTarget() !=# menu.tree
    return '文件树已变化，请重新打开参数列表'
  endif
  # As for quickfix, explicit marks take precedence over the current
  # filter. Send paths only, without replacing a register or result list.
  var rows = ExportRows(menu)
  var paths: list<string> = []
  var seen: dict<bool> = {}
  for row in rows
    if !has_key(seen, row.name)
      add(paths, row.name)
      seen[row.name] = true
    endif
  endfor
  var handler = exists('*simpletree#FilterAllPaths') ? 'simpletree#FilterAllPaths' : 'simpletree#FilterPaths'
  if empty(paths) || !call(handler, [paths])
    return '未应用筛选，请检查路径、树根、隐藏项和数量'
  endif
  return printf('已按 %d 个文件筛选文件树', len(paths))
enddef

# Keep directory names private. Number distinct paths with the same basename
# in copy order, reusing the number for later excerpts from the same file.
def FileLabels(rows: list<dict<any>>): dict<string>
  var names: dict<list<string>> = {}
  for row in rows
    var name = fnamemodify(row.name, ':t')
    if !has_key(names, name)
      names[name] = [row.name]
    elseif index(names[name], row.name) < 0
      add(names[name], row.name)
    endif
  endfor
  var labels: dict<string> = {}
  for paths in values(names)
    if len(paths) > 1
      for [i, path] in items(paths)
        labels[path] = printf('文件 %d · ', i + 1)
      endfor
    endif
  endfor
  return labels
enddef

# One snapshot per distinct file, never retained in the menu. Validate the
# whole selection before changing any register, even for hidden entries.
export def CopyMarked(menu: dict<any>): string
  if !g:VimrcLocalTerminal()
    return '仅支持本地直连终端'
  elseif menu.marked == 0
    return '请先按 Ctrl-D 标记'
  endif
  # Merge only consecutive, overlapping automatic ranges from the same
  # snapshot. Manual picks, distinct occurrences in :args and exported
  # addresses are independent. Do not mutate the menu's shared rows.
  var rows: list<dict<any>> = []
  for row in Marked(menu)
    var [first, last] = Bounds(row)
    if row.batch && !empty(rows)
      var prior = rows[-1]
      if prior.batch && prior.name ==# row.name && prior.digest ==# row.digest
          && prior.first <= first && first <= prior.last
        prior.last = max([prior.last, last])
        continue
      endif
    endif
    if len(rows) >= 32
      return '最多复制 32 段'
    endif
    add(rows, {name: row.name, index: row.index, batch: row.batch, digest: row.digest,
      first: first, last: last, pos: empty(row.digest) && has_key(row, 'reviewed') ? row.pos : {}})
  endfor
  var labels = FileLabels(rows)
  var parts = repeat([''], len(rows))
  var size = len(rows) - 1
  for [path, indexes] in items(Groups(rows))
    var disk = indexof(indexes, (_, i) => rows[i].batch || !empty(rows[i].pos)) >= 0
    var snapshot = disk ? Hunk.Read(path) : Location.Readable(path) ? g:VimrcPreviewText(path) : {}
    if empty(snapshot) || !empty(snapshot.error)
      return printf('参数 %d 不可复制', rows[indexes[0]].index + 1)
    endif
    var digest = ''
    for i in indexes
      var row = rows[i]
      if !empty(row.pos)
        var error = CheckPosition(snapshot, row.pos)
        if !empty(error)
          return printf('参数 %d %s', row.index + 1, error)
        endif
      endif
      if !empty(row.digest) && empty(digest)
        digest = sha256(join(snapshot.lines, "\n"))
      endif
      if row.first < 1 || row.last > len(snapshot.lines) || (!empty(row.digest) && digest !=# row.digest)
        return printf('参数 %d 已变化，请重新预览', row.index + 1)
      endif
      parts[i] = get(labels, path, '') .. Location.Markdown(path, snapshot.lines, row.first, row.last)
      size += strlen(parts[i])
      if size > 1024 * 1024
        return '复制内容超过 1 MiB'
      endif
    endfor
  endfor
  Location.CopyText(join(parts, "\n"))
  return printf('已复制 %d 段 Markdown', len(rows))
enddef

export def Export(menu: dict<any>, id: number, selected: dict<any>, local: bool): string
  var rows = ExportRows(menu)
  var error = CheckPositions(rows)
  if !empty(error)
    return error
  endif
  # Vim scans buffers for each distinct filename. Index large exports once,
  # leaving aliases and unknown paths to Vim's normal filename lookup.
  var buffers: dict<number> = {}
  if len(rows) >= 256
    for info in getbufinfo()
      if !empty(info.name)
        buffers[info.name] = info.bufnr
      endif
    endfor
  endif
  var checked: dict<string> = {}
  var items: list<dict<any>> = []
  var at = 1
  for row in rows
    if !Fresh(row, checked)
      return ''
    endif
    if row is selected
      at = len(items) + 1
    endif
    var item: dict<any> = {lnum: row.lnum, col: row.column, text: '参数 ' .. (row.index + 1)}
    if row.anchor > 0
      var [first, last] = Bounds(row)
      item.lnum = first
      item.end_lnum = last
      item.col = 1
    elseif !empty(row.exact)
      # Native :vimgrep format. SimpleMulti verifies the complete line
      # again when importing these byte ranges, even after :QFFilter.
      item.end_lnum = row.lnum
      item.end_col = row.column + row.pos.match_length
      item.text = row.exact
    endif
    if has_key(buffers, row.name)
      item.bufnr = buffers[row.name]
    else
      item.filename = row.name
    endif
    add(items, item)
  endfor
  var label = menu.marked > 0 ? printf('已选 %d', menu.marked) : menu.query
  if g:VimrcPublishResults(local, {title: 'JVideArgs ' .. label, items: items, idx: at}, menu.source[0])
    popup_close(id)
  endif
  return ''
enddef
