vim9script

import '../config/buffers/arguments.vim' as Args

set nomore
const TMP = tempname()
mkdir(TMP .. '/autoload', 'p')
execute 'set runtimepath^=' .. fnameescape(TMP)

def Has(action: string): bool
  return index(g:VimrcWorkbenchCapabilities(), 'simple_' .. action) >= 0
enddef

def Lines(): list<string>
  var panels = filter(popup_list(), (_, win) => getwinvar(win, 'vimrc_actions', false))
  assert_equal(1, len(panels))
  return getbufline(winbufnr(panels[0]), 1, '$')
enddef

def ArgumentMarkHistory()
  # A backward and a forward selection both start at line 1. The file
  # and the visible occurrences determine which duplicates are removed.
  var a = TMP .. '/a'
  var b = TMP .. '/b'
  var rows = Args.Rows([a, a, b, b, a])
  var menu: dict<any> = {rows: rows, marked: 0}
  var summary = Args.ExportSummary(menu)
  assert_equal(['筛选结果  5 项', '文件      2 个', '起始位置  2 处',
    '起始行    2 行', '重复行    2 行', '精确匹配  0 项', '整行选段  0 项'], summary[: 6])
  assert_match('^3 项 .*a$', summary[7])
  assert_match('^2 项 .*b$', summary[8])
  menu.all = rows
  Args.Toggle(menu, rows[0], true)
  var lines = ['one', 'two', 'three']
  Args.Pick(menu, rows[0], 1, 1, {anchor: 3, anchor_column: 1, lines: lines})
  Args.Pick(menu, rows[2], 3, 1, {anchor: 1, anchor_column: 1, lines: lines})
  menu.rows = rows[: 3]
  summary = Args.ExportSummary(menu)
  assert_equal(['已标记    5 项', '其中隐藏  1 项', '文件      2 个', '起始位置  2 处'], summary[: 3])
  assert_equal(['精确匹配  0 项', '整行选段  2 项'], summary[6 : 7])
  var result = Args.UniqueMarks(menu, rows[1])
  assert_equal('', result.error)
  assert_true(result.keep is rows[0])
  assert_equal([true, false, true, false, true], mapnew(rows, (_, row) => row.marked))
  assert_equal('', Args.Replay(menu, false))
  assert_equal(5, menu.marked)
  menu.rows = [rows[0], rows[2]]
  assert_false(empty(Args.UniqueMarks(menu, rows[0]).error))
  assert_equal('', Args.Replay(menu, true))
  assert_equal(3, menu.marked)

  # Hide one duplicate of each file. Visible B is now a singleton.
  # Dropping the focus picks the next survivor, or the last at EOF.
  execute 'source ' .. fnameescape(g:vimrc_root .. '/config/buffers/preview_text.vim')
  writefile(lines, a)
  writefile(lines, b)
  assert_equal('', Args.Replay(menu, false))
  menu.rows = rows[: 2]
  result = Args.FilterMarks(menu, rows[2], 'repeated')
  assert_true(result.keep is rows[1])
  assert_equal([true, true, false, true, true], mapnew(rows, (_, row) => row.marked))
  assert_false(empty(Args.FilterMarks(menu, rows[0], 'single').error))
  assert_false(empty(Args.FilterMarks(menu, rows[0], 'invalid').error))
  assert_equal(4, menu.marked)
  assert_equal('', Args.Replay(menu, false))
  assert_equal([1, 3], [rows[2].anchor, rows[2].lnum])
  result = Args.FilterMarks(menu, rows[0], 'single')
  assert_true(result.keep is rows[2])
  assert_equal([false, false, true, true, true], mapnew(rows, (_, row) => row.marked))
  assert_false(empty(Args.Replay(menu, true)))
  assert_equal('', Args.Replay(menu, false))
  assert_equal([3, 1], [rows[0].anchor, rows[0].lnum])
  assert_equal('', Args.Replay(menu, true))
  assert_equal(3, menu.marked)

  # Count visible marks in list order. Reversed whole-line ranges use
  # their exported start. The fifth (hidden) mark survives every slice.
  assert_equal('', Args.Replay(menu, false))
  menu.rows = rows[: 3]
  for spec in ['line 2', 'position -1', '!file 1', 'all even', '2']
    result = Args.SliceMarks(menu, rows[2], spec)
    assert_equal('', result.error, spec)
    assert_true(result.keep is rows[spec ==# 'all even' ? 1 : 3], spec)
    assert_equal([false, true, false, true, true], mapnew(rows, (_, row) => row.marked), spec)
    assert_equal('', Args.Replay(menu, false))
  endfor
  # Hide one of B's occurrences. The size filter must now retain all
  # of visible A but discard the visible B only.
  menu.rows = rows[: 2]
  for spec in ['#2', 'line #2:', '!position #:1', '!file #1', 'line #2:3']
    result = Args.SliceMarks(menu, rows[2], spec)
    assert_equal('', result.error, spec)
    assert_true(result.keep is rows[1], spec)
    assert_equal([true, true, false, true, true], mapnew(rows, (_, row) => row.marked), spec)
    assert_equal('', Args.Replay(menu, false))
  endfor
  for spec in ['', 'unknown 2', '!all :', 'file 3', '2|let g:injected=1',
      'line #', 'line #2:1', '#0', '!file #1:2', 'position #3', 'line #:']
    assert_false(empty(Args.SliceMarks(menu, rows[0], spec).error), spec)
    assert_equal(5, menu.marked)
  endfor
  assert_false(exists('g:injected'))
  assert_equal('', Args.Replay(menu, true))
  assert_equal(4, menu.marked)

  rows = Args.Rows(repeat([a], 8194))
  menu = {rows: rows[: 8191], marked: 0}
  for i in range(34)
    Args.Toggle(menu, rows[0], false)
  endfor
  for i in range(32)
    assert_equal('', Args.Replay(menu, false))
  endfor
  assert_false(empty(Args.Replay(menu, false)))
  assert_equal(0, menu.marked)
  assert_true(Args.Toggle(menu, rows[0], true))
  assert_equal(8192, menu.marked)
  assert_equal('', Args.Replay(menu, false))
  assert_equal(0, menu.marked)

  # An oversized batch still applies in full and invalidates both
  # directions. Deduplication instead refuses an unrecordable change.
  Args.Toggle(menu, rows[0], false)
  Args.Toggle(menu, rows[1], false)
  assert_equal('', Args.Replay(menu, false))
  assert_equal(1, menu.marked)
  menu.rows = rows
  assert_false(Args.Toggle(menu, rows[0], true))
  assert_false(empty(Args.Replay(menu, true)))
  assert_false(empty(Args.Replay(menu, false)))
  assert_false(empty(Args.UniqueMarks(menu, rows[0]).error))
  assert_false(empty(Args.SliceMarks(menu, rows[0], 'file 1').error))
  assert_equal(8194, menu.marked)
  assert_equal('', Args.SliceMarks(menu, rows[1], 'file -2:').error)
  assert_equal(2, menu.marked)
  assert_equal('', Args.Replay(menu, false))
  assert_equal(8194, menu.marked)
  menu.rows = rows[: 8192]
  assert_equal('', Args.UniqueMarks(menu, rows[1]).error)
  assert_equal(2, menu.marked)
  assert_equal('', Args.Replay(menu, false))
  assert_equal(8194, menu.marked)
enddef

ArgumentMarkHistory()
enew
file example.md
setlocal filetype=markdown commentstring=#%s
command! SimpleStartifySessions echo 'sessions'
command! SimpleGitPickStatus echo 'status'
command! SimpleMarkdownPickTask echo 'tasks'
command! SimpleMarkdownToggleTask echo 'toggle'
command! SimplePairsChange echo 'change'
command! SimpleEditUnicode echo 'symbol'
command! SimpleEditAlign g:aligned = true
command! SimpleMultiNumber echo 'number'
command! SimpleMultiTemplate g:template_prompted = true
command! SimpleMultiReselect g:reselected = true
command! SimpleMultiRedo g:redone = true
command! -bang SimpleMultiAlign g:aligned_edge = <bang>0 ? 'end' : 'start'
command! -bang SimpleMultiTranspose g:transpose = <bang>0 ? 'inverse' : 'columns'
command! -bang -nargs=* SimpleMultiSortRows echo 'sort rows'
command! -bang -nargs=+ SimpleMultiSliceRows echo 'slice rows'
command! -bang -nargs=+ SimpleMultiCountRows echo 'count rows'
command! -bang -nargs=1 SimpleMultiCount echo 'count'
command! -bang -nargs=? SimpleMultiUniqueRows g:unique_rows = [<q-args>, <bang>0 ? true : false]
command! -bang -nargs=? SimpleMultiRepeatedRows g:repeated_rows = [<q-args>, <bang>0 ? true : false]
command! -bang SimpleMultiRepeated g:single = <bang>0 ? true : false
assert_false(Has('multi_repeated_rows'))
assert_false(Has('multi_slice_rows'))
assert_false(Has('multi_count'))
assert_false(Has('multi_count_rows'))
assert_false(Has('multi_single'))
assert_false(Has('multi_unique_rows'))
assert_false(Has('multi_sort_rows'))
assert_false(Has('multi_transpose'))
assert_false(Has('multi_align'))
assert_false(Has('multi_reselect'))
command! -bang -nargs=* SimpleMultiSort g:reorder = ['sort' .. '<bang>', <q-args>]
command! -nargs=* SimpleMultiReverse g:reorder = ['reverse', <q-args>]
command! -nargs=* SimpleMultiRotate g:reorder = ['rotate', <q-args>]
command! -nargs=? SimpleMultiAdjust g:amount = <q-args>
command! -bang SimpleEditSortField g:descending = <bang>0 ? 'desc' : 'asc'
command! SimpleCopyPaste echo 'paste'
command! SimpleFinderGrepBuffers echo 'grep'
command! SimpleMultiFilter echo 'filter'
command! -bang SimpleMultiExtract echo 'extract'
command! -bang SimpleMultiSlice echo 'slice'
command! SimpleMultiUnique echo 'unique'
command! SimpleMultiLines echo 'lines'
command! SimpleCommentSelections echo 'comment'
command! SimpleCCLinkedEdit echo 'linked'
command! SimpleCCHighlight echo 'highlight'
command! -nargs=? SimpleCCSelectReferences g:reference_kind = <q-args>
command! -nargs=1 SimpleMinimapOverlay g:overlay_name = <q-args>
command! SimpleTreeMarkedQuickfix echo 'quickfix'
command! SimpleMotionLoclist echo 'diagnostics'
assert_false(Has('motion_loclist'))
command! SimpleGitHunkList echo 'hunks'
command! SimpleCCProjectDiagnostics echo 'project'
command! SimpleCCPickDiagnostics echo 'pick'
command! SimpleMarkdownCopySection echo 'copy'
command! SimpleMarkdownSectionPath echo 'headings'
command! SimpleWhichKeyOverrides echo 'overrides'
command! PlugFailures echo 'failures'
assert_false(Has('plugin_failures'))
assert_false(Has('markdown_copy_section'))
assert_true(Has('markdown_section_path'))
assert_true(Has('key_overrides'))
command! SimpleCopyYank echo 'clipboard'
assert_true(Has('markdown_copy_section'))
command! SimpleMultiLoclist echo 'export'
command! -nargs=1 SimpleMultiTransform g:transform = <q-args>
command! SimpleMultiFromLoclist echo 'restore'
command! PlugRetry echo 'retry'
assert_false(Has('plugin_retry'))
assert_false(Has('multi_restore'))
assert_false(Has('git_hunk_list'))
assert_true(Has('project_diagnostics'))
g:simpleremote_workspace = {kind: 'ssh', root: '/remote', target: 'test'}
assert_false(Has('project_diagnostics'))
unlet g:simpleremote_workspace

writefile(['vim9script', 'g:finder_loaded = true', 'export def GrepBuffers(pattern: string)',
  '  g:finder_pattern = pattern', 'enddef'], TMP .. '/autoload/simplefinder.vim')
for name in ['start_sessions', 'git_pick_status', 'markdown_tasks', 'edit_unicode',
    'multi_filter', 'multi_extract', 'multi_split', 'multi_slice', 'multi_exclude',
    'multi_comment', 'multi_linked', 'tree_marked']
  assert_false(Has(name), name)
endfor
command! SimpleFinderFiles echo 'files'
assert_false(Has('pick_diagnostics'))
g:simplefinder_pick_validate = 1
assert_true(Has('pick_diagnostics'))
for name in ['start_sessions', 'git_pick_status', 'markdown_tasks', 'edit_unicode',
    'pairs_change', 'markdown_toggle_task', 'copy_paste', 'finder_buffers_grep']
  assert_true(Has(name), name)
endfor
assert_false(exists('g:finder_loaded'))

# Prefix filters constrain both literal and fuzzy results, even after a miss.
VimrcActions @SimpleGit
assert_equal(1, len(Lines()))
assert_match('SimpleGitPickStatus', Lines()[0])
feedkeys("\<C-U>@finder GrpBff", 'xt')
assert_equal(1, len(Lines()))
assert_match('SimpleFinderGrepBuffers', Lines()[0])
feedkeys("\<C-U>@no-such git", 'xt')
assert_match('无匹配', Lines()[0])
feedkeys("\<C-U>@finder GrepBuffers\<CR>中|let g:injected=1\<CR>", 'xt')
assert_equal('中|let g:injected=1', get(g:, 'finder_pattern', ''))
assert_false(exists('g:injected'))
VimrcActions @finder
assert_match('^\* .*SimpleFinderGrepBuffers', Lines()[0])
feedkeys("\<Esc>", 'xt')
VimrcActions
var panel = popup_list()[0]
feedkeys("\<PageDown>", 'xt')
assert_true(line('.', panel) > 1)
feedkeys("\<PageUp>", 'xt')
assert_equal(1, line('.', panel))
feedkeys("\<Esc>", 'xt')
VimrcAction simple_minimap_quickfix
assert_equal('quickfix', g:overlay_name)
VimrcAction simple_minimap_selections
assert_equal('selections', g:overlay_name)

writefile(['vim9script', 'export def WorkbenchSupports(feature: string): bool',
  "  return feature ==# 'document_highlight'", 'enddef',
  'export def DiagnosticEntries()', 'enddef'], TMP .. '/autoload/simplecc.vim')
writefile(['vim9script', 'export def SelectRanges(ranges: list<any>)', 'enddef',
  'export def Summary(): dict<any>', "  return get(b:, 'selections', {})", 'enddef',
  'export def CanReorder(per_line: bool = false): bool',
  "  return get(b:, 'orderable', 0) >= (per_line ? 2 : 1)", 'enddef',
  'export def CanReselect(): bool',
  "  return get(b:, 'reselectable', false)", 'enddef',
  'export def CanRedoSelection(): bool',
  "  return get(b:, 'redoable', false)", 'enddef',
  'export def CanAlign(): bool',
  "  return get(b:, 'alignable', false)", 'enddef',
  'export def CanTranspose(): bool',
  "  return get(b:, 'transposable', false)", 'enddef',
  'export def CanSortRows(): bool', '  return CanTranspose()', 'enddef',
  'export def CanUniqueRows(): bool', '  return CanTranspose()', 'enddef',
  'export def CanRepeatedRows(): bool', '  return CanTranspose()', 'enddef',
  'export def CanSliceRows(): bool', '  return CanTranspose()', 'enddef',
  'export def CanCountRows(): bool', '  return CanTranspose()', 'enddef',
  'export def CountRows(args: string, invert: bool = false): bool',
  '  g:count_rows = [args, invert]', '  return true', 'enddef',
  'export def Count(args: string, invert: bool = false): bool',
  '  g:count_text = [args, invert]', '  return true', 'enddef',
  'export def SliceRows(args: string, invert: bool = false): bool',
  '  g:slice_rows = [args, invert]', '  return true', 'enddef',
  "export def RepeatedRows(args: string = '', single: bool = false): bool",
  '  g:repeated_rows = [args, single]', '  return true', 'enddef',
  "export def UniqueRows(args: string = '', last: bool = false): bool",
  '  g:unique_rows = [args, last]', '  return true', 'enddef',
  "export def SortRows(args: string = '', descending: bool = false): bool",
  '  g:row_sort = [args, descending]', '  return true', 'enddef',
  'export def CompleteTransform(lead: string, cmd: string, pos: number): list<string>',
  "  return get(g:, 'transforms', [])", 'enddef',
  'export def Filter(query: string): bool', '  g:filter_pattern = query',
  '  return true', 'enddef',
  'export def Extract(query: string, invert: bool = false): bool',
  '  g:extraction = [query, invert]',
  '  return true', 'enddef',
  'export def Slice(query: string, invert: bool = false): bool',
  '  g:slice = [query, invert]',
  '  return true', 'enddef'], TMP .. '/autoload/simplemulti.vim')
writefile(['vim9script', 'export def MarkedCount(): number',
  "  return get(g:, 'tree_marks', 1)", 'enddef',
  'export def GetRoot(): string', "  return get(g:, 'tree_root', '/project')", 'enddef',
  'export def MarkPatternView(): dict<bool>',
  "  return get(g:, 'tree_rows', {'a.txt': true})", 'enddef',
  'export def MarkPattern(pattern: string, unmark: bool = false): bool',
  '  g:mark_pattern = [pattern, unmark]', '  return true', 'enddef',
  'export def FilterFile(path: string, marked: bool = false): bool',
  '  g:tree_file = [path, marked]', '  return true', 'enddef',
  'export def FilterPaths(paths: list<string>): bool',
  '  g:tree_paths = paths', '  return true', 'enddef',
  'export def CanUndoMarks(): bool', "  return get(g:, 'undo_marks', false)", 'enddef',
  'export def CanRedoMarks(): bool', "  return get(g:, 'redo_marks', false)", 'enddef',
  'export def CanFilterBack(): bool', "  return get(g:, 'filter_back', false)", 'enddef',
  'export def CanFilterForward(): bool', "  return get(g:, 'filter_forward', false)", 'enddef',
  'export def CanCombineFilters(): bool', "  return get(g:, 'combine_filters', false)", 'enddef',
  'export def FilterRevision(): number', "  return get(g:, 'filter_revision', 0)", 'enddef',
  'export def MarkRevision(): number', "  return get(g:, 'mark_revision', 0)", 'enddef',
  'export def CanMarkFilter(): bool', "  return get(g:, 'can_mark_filter', false)", 'enddef',
  'export def FilterPattern(pattern: string, invert: bool = false): bool',
  '  g:filter_pattern_call = [pattern, invert]', '  return true', 'enddef',
  'export def YankFilter(reg: string, absolute: bool): bool',
  '  g:copied_paths = [reg, absolute]', "  return !get(g:, 'export_failed', false)", 'enddef',
  'export def FilteredQuickfix(): bool', '  g:exported_files = true',
  "  return !get(g:, 'export_failed', false)", 'enddef',
  'export def MarkFilter(mode: string): bool', '  g:marked_filter = mode',
  "  return !get(g:, 'mark_failed', false)", 'enddef',
  'export def CombineFilters(mode: string): bool', '  g:filter_action = mode',
  "  return !get(g:, 'combine_failed', false)", 'enddef',
  'export def FilterSource(): string',
  "  return get(g:, 'filter_source', '')", 'enddef'], TMP .. '/autoload/simpletree.vim')
for provider in ['simplecc', 'simplemulti', 'simpletree']
  execute 'source ' .. fnameescape(TMP .. '/autoload/' .. provider .. '.vim')
endfor
assert_false(Has('multi_redo'))
b:redoable = true
assert_true(Has('multi_redo'))
VimrcAction simple_multi_redo
assert_true(g:redone)
unlet b:redoable
assert_true(Has('tree_marked'))
assert_true(Has('motion_loclist'))
assert_false(Has('multi_linked'))
assert_true(Has('multi_references'))
VimrcAction simple_multi_writes
assert_equal('write', g:reference_kind)
assert_false(Has('multi_filter'))
assert_false(Has('multi_number'))
assert_false(Has('multi_template'))
assert_false(Has('multi_reselect'))
b:reselectable = true
assert_true(Has('multi_reselect'))
setlocal readonly
assert_false(Has('multi_reselect'))
setlocal noreadonly
VimrcAction simple_multi_reselect
assert_true(g:reselected)
unlet b:reselectable
b:selections = {count: 2, kind: 'vertical'}
assert_true(Has('multi_lines'))
assert_true(Has('multi_number'))
assert_true(Has('multi_template'))
assert_true(Has('edit_align'))
assert_false(Has('multi_increment'), 'cannot adjust vertical cursors')
assert_false(Has('multi_reorder_natural'))
VimrcAction simple_edit_sort_field
assert_equal('asc', g:descending)
VimrcAction simple_edit_sort_field_desc
assert_equal('desc', g:descending)
# Keep sibling actions available when undo is disabled.
var saved_undo = &l:undolevels
setlocal undolevels=-1
assert_false(Has('multi_number'))
assert_false(Has('multi_template'))
assert_false(Has('edit_align'))
assert_false(Has('edit_sort_field'))
assert_false(Has('edit_sort_field_desc'))
assert_true(Has('multi_lines'))
assert_true(Has('edit_unicode'))
try
  VimrcAction simple_edit_align
  assert_report('alignment must not run with undo disabled')
catch /Workbench action is unavailable/
endtry
assert_false(exists('g:aligned'))
&l:undolevels = saved_undo
assert_true(Has('multi_number'))
assert_true(Has('edit_align'))
for name in ['multi_filter', 'multi_extract', 'multi_split', 'multi_unique', 'multi_loclist', 'multi_upper', 'multi_swapcase']
  assert_false(Has(name), name)
endfor
b:selections = {count: 3}
assert_false(Has('multi_align'))
b:alignable = true
VimrcAction simple_multi_align
assert_equal('start', g:aligned_edge)
VimrcAction simple_multi_align_end
assert_equal('end', g:aligned_edge)
assert_false(Has('multi_transpose'))
b:transposable = true
VimrcAction simple_multi_transpose
assert_equal('columns', g:transpose)
VimrcAction simple_multi_transpose_inverse
assert_equal('inverse', g:transpose)
feedkeys(":VimrcAction simple_multi_sort_rows\<CR>2 natural\<CR>", 'xt')
assert_equal(['2 natural', false], g:row_sort)
feedkeys(":VimrcAction simple_multi_sort_rows_desc\<CR>-1|let g:injected=1\<CR>", 'xt')
assert_equal(['-1|let g:injected=1', true], g:row_sort)
VimrcAction simple_multi_unique_rows
assert_equal(['', false], g:unique_rows)
VimrcAction simple_multi_unique_rows_last
assert_equal(['', true], g:unique_rows)
feedkeys(":VimrcAction simple_multi_unique_column\<CR>2\<CR>", 'xt')
assert_equal(['2', false], g:unique_rows)
feedkeys(":VimrcAction simple_multi_unique_column_last\<CR>-2|let g:injected=1\<CR>", 'xt')
assert_equal(['-2|let g:injected=1', true], g:unique_rows)
VimrcAction simple_multi_repeated_rows
assert_equal(['', false], g:repeated_rows)
VimrcAction simple_multi_single_rows
assert_equal(['', true], g:repeated_rows)
feedkeys(":VimrcAction simple_multi_repeated_column\<CR>2\<CR>", 'xt')
assert_equal(['2', false], g:repeated_rows)
feedkeys(":VimrcAction simple_multi_single_column\<CR>-2|let g:injected=1\<CR>", 'xt')
assert_equal(['-2|let g:injected=1', true], g:repeated_rows)
feedkeys(":VimrcAction simple_multi_slice_rows\<CR>-2: 2\<CR>", 'xt')
assert_equal(['-2: 2', false], g:slice_rows)
feedkeys(":VimrcAction simple_multi_exclude_rows\<CR>odd 2|let g:injected=1\<CR>", 'xt')
assert_equal(['odd 2|let g:injected=1', true], g:slice_rows)
feedkeys(":VimrcAction simple_multi_count_rows\<CR>2 1\<CR>", 'xt')
assert_equal(['2 1', false], g:count_rows)
feedkeys(":VimrcAction simple_multi_exclude_count_rows\<CR>3: -1\<CR>", 'xt')
assert_equal(['3: -1', true], g:count_rows)
feedkeys(":VimrcAction simple_multi_count\<CR>:2\<CR>", 'xt')
assert_equal([':2', false], g:count_text)
feedkeys(":VimrcAction simple_multi_exclude_count\<CR>2|let g:injected=1\<CR>", 'xt')
assert_equal(['2|let g:injected=1', true], g:count_text)
VimrcAction simple_multi_repeated
assert_false(g:single)
VimrcAction simple_multi_single
assert_true(g:single)
assert_false(exists('g:injected'))
setlocal readonly
assert_false(Has('multi_repeated_column'))
assert_false(Has('multi_exclude_rows'))
assert_false(Has('multi_count_rows'))
assert_false(Has('multi_exclude_count'))
assert_false(Has('multi_single'))
assert_false(Has('multi_unique_column'))
assert_false(Has('multi_sort_rows'))
assert_false(Has('multi_align'))
assert_false(Has('multi_transpose_inverse'))
setlocal noreadonly
unlet b:alignable b:transposable
VimrcAction simple_multi_template
assert_true(g:template_prompted)
VimrcAction simple_multi_increment
assert_equal('', g:amount)
VimrcAction simple_multi_decrement
assert_equal('-1', g:amount)
assert_false(Has('multi_sort'))
assert_false(Has('multi_snake'), 'older SimpleMulti')
g:transforms = ['sort', 'snake']
b:orderable = 1
feedkeys(g:mapleader .. 'xT', 'xt')
assert_true(len(Lines()) >= 10)
assert_true(empty(filter(Lines(), (_, item) => item !~# 'SimpleMultiTransform')))
feedkeys(" camel\<CR>", 'xt')
assert_equal('camel', get(g:, 'transform', ''))
for name in ['snake', 'camel', 'pascal', 'kebab', 'constant']
  assert_true(Has('multi_' .. name))
  assert_true(g:VimrcWorkbenchAction('simple_multi_' .. name))
  assert_equal(name, g:transform)
endfor
setlocal readonly
assert_false(Has('multi_kebab'))
assert_false(Has('multi_increment'))
assert_false(Has('multi_decrement'))
assert_false(Has('multi_template'))
setlocal noreadonly
assert_true(Has('multi_sort'))
assert_true(Has('multi_reverse'))
VimrcAction simple_multi_reverse
assert_equal('reverse', g:transform)
b:orderable = 0
assert_false(Has('multi_sort'))
assert_false(Has('multi_reorder_right'))
b:orderable = 1
assert_true(Has('multi_reorder_right'))
assert_false(Has('multi_reorder_line_right'))
VimrcAction simple_multi_reorder_left
assert_equal(['rotate', '-1'], g:reorder)
b:orderable = 2
feedkeys(g:mapleader .. 'xo', 'xt')
assert_equal(9, len(Lines()))
feedkeys(" line natural desc\<CR>", 'xt')
assert_equal(['sort!', 'line natural'], g:reorder)
VimrcAction simple_multi_reorder_line_reverse
assert_equal(['reverse', 'line'], g:reorder)
VimrcAction simple_multi_reorder_line_left
assert_equal(['rotate', 'line -1'], g:reorder)
# The selection set can change while the action popup is open without
# changing the cursor, window, text or eligibility of this action.
VimrcActions simple_multi_reorder_right
assert_equal(1, len(Lines()))
b:simplemulti_revision = get(b:, 'simplemulti_revision', 0) + 1
feedkeys("\<CR>", 'xt')
assert_equal(['rotate', 'line -1'], g:reorder)
assert_equal([], popup_list())
setlocal undolevels=-1
assert_false(Has('multi_reorder_natural'))
assert_false(Has('multi_reorder_line_natural'))
assert_false(Has('multi_sort'))
assert_false(Has('multi_reverse'))
&l:undolevels = saved_undo
assert_true(Has('multi_loclist'))
VimrcAction simple_multi_swapcase
assert_equal('swapcase', g:transform)
assert_true(Has('multi_filter'))
assert_true(Has('multi_lines'))
assert_true(Has('multi_unique'))
assert_true(Has('multi_comment'))
feedkeys(":VimrcAction simple_multi_filter\<CR>needle\<CR>", 'xt')
assert_equal('needle', get(g:, 'filter_pattern', ''))
feedkeys(":VimrcAction simple_multi_extract\<CR>中\\zs.*|let g:injected=1\<CR>", 'xt')
assert_equal(['中\zs.*|let g:injected=1', false], get(g:, 'extraction', []))
assert_false(exists('g:injected'))
feedkeys(":VimrcAction simple_multi_split\<CR>_\\+\<CR>", 'xt')
assert_equal(['_\+', true], get(g:, 'extraction', []))
feedkeys(":VimrcAction simple_multi_slice\<CR>line -1\<CR>", 'xt')
assert_equal(['line -1', false], get(g:, 'slice', []))
feedkeys(":VimrcAction simple_multi_exclude\<CR>2:8:3\<CR>", 'xt')
assert_equal(['2:8:3', true], get(g:, 'slice', []))
# An input mapping can replace the active set without editing the buffer.
def ChangeSelections(): string
  b:simplemulti_revision = get(b:, 'simplemulti_revision', 0) + 1
  return 'stale'
enddef
cnoremap <expr> <F6> <SID>ChangeSelections()
b:transposable = true
for action in ['simple_multi_filter', 'simple_multi_split', 'simple_multi_extract',
    'simple_multi_unique_column', 'simple_multi_unique_column_last',
    'simple_multi_repeated_column', 'simple_multi_single_column',
    'simple_multi_slice_rows', 'simple_multi_exclude_rows',
    'simple_multi_count', 'simple_multi_exclude_count',
    'simple_multi_count_rows', 'simple_multi_exclude_count_rows',
    'simple_multi_slice', 'simple_multi_exclude', 'simple_multi_sort_rows', 'simple_multi_sort_rows_desc']
  feedkeys("\<F6>\<CR>", 't')
  try
    g:VimrcWorkbenchAction(action)
    assert_report('a selection change during input must cancel ' .. action)
  catch /输入期间源文件或选区已变化/
  endtry
endfor
cunmap <F6>
unlet b:transposable
assert_equal(['-1|let g:injected=1', true], g:row_sort)
assert_equal('needle', g:filter_pattern)
assert_equal(['_\+', true], g:extraction)
assert_equal(['2:8:3', true], g:slice)
setlocal readonly
assert_true(Has('multi_loclist'))
assert_false(Has('multi_lower'))
assert_false(Has('multi_reorder_right'))
assert_false(Has('multi_reorder_line_left'))
assert_true(Has('highlight_symbol'))
assert_true(Has('markdown_tasks'))
for name in ['multi_references', 'multi_comment', 'multi_filter', 'multi_lines', 'multi_unique', 'edit_unicode', 'pairs_change',
    'multi_extract', 'multi_split', 'multi_slice', 'multi_exclude', 'markdown_toggle_task', 'copy_paste']
  assert_false(Has(name), name)
endfor
setlocal noreadonly
b:simplepairs_disable = 1
assert_false(Has('pairs_change'))
b:vimrc_large_file = 1
assert_false(Has('multi_filter'))
assert_false(Has('finder_buffers_grep'))

unlet b:vimrc_large_file

# Filter actions require an actual tree in this tab and a nonempty source.
command! -bang SimpleTreeFilterQuickfix g:filter_source = <bang>0 ? 'location' : 'quickfix'
command! SimpleTreeClearFilter g:filter_source = ''
command! SimpleTreeFilterBack g:filter_action = 'back'
command! SimpleTreeFilterForward g:filter_action = 'forward'
command! -nargs=1 SimpleTreeFilterCombine g:filter_action = <q-args>
command! -nargs=? SimpleTreeMarkFilter g:marked_filter = <q-args>
command! -bang -nargs=? SimpleTreeYankFilter echo 'copy filter'
command! SimpleTreeFilteredQuickfix echo 'export filter'
command! -bang -nargs=1 SimpleTreeFilterPattern echo 'filter pattern'
g:can_mark_filter = true
assert_false(Has('tree_mark_filter_replace'))
assert_false(Has('tree_filter_copy'))
g:can_mark_filter = false
g:combine_filters = true
assert_false(Has('tree_filter_union'))
g:combine_filters = false
g:filter_back = true
assert_false(Has('tree_filter_back'))
command! -bang SimpleTreeFilterGit g:filter_source = <bang>0 ? 'staged' : 'git'
command! -bang SimpleTreeMarkVisible g:mark_action = <bang>0 ? 'invert' : 'mark'
command! -bang -nargs=1 SimpleTreeMarkPattern echo 'pattern'
assert_false(Has('tree_mark_pattern'))
command! SimpleTreeFilterMarked g:filter_source = 'marked'
command! SimpleTreeFilterBookmarks g:filter_source = 'bookmarks'
command! SimpleTreeMarkUndo g:mark_action = 'undo'
command! SimpleTreeMarkRedo g:mark_action = 'redo'
command! -bang SimpleTreeYankMarked g:mark_action = <bang>0 ? 'absolute' : 'relative'
command! -bang SimpleTreeMarkRegister g:mark_action = <bang>0 ? 'replace' : 'register'
command! SimpleTreeMarkIntersectRegister g:mark_action = 'intersect'
command! SimpleTreeMarkSubtractRegister g:mark_action = 'subtract'
command! -bang SimpleTreeMarkArgs g:mark_action = <bang>0 ? 'args-replace' : 'args-add'
command! -bang SimpleTreeFilterArgs g:filter_source = <bang>0 ? 'args-marked' : 'args'
command! -bang -nargs=1 SimpleTreeFilterFile echo 'file'
command! -bang SimpleTreeFilterRegister g:filter_source = <bang>0 ? 'register-marked' : 'register'
assert_false(Has('tree_filter_register'))
assert_false(Has('tree_filter_file'))
command! SimpleTreeMarkIntersectArgs g:mark_action = 'args-intersect'
command! SimpleTreeMarkSubtractArgs g:mark_action = 'args-subtract'
assert_false(Has('tree_mark_args'))
assert_false(Has('tree_yank_marked'))
assert_false(Has('tree_yank_absolute'))
assert_false(Has('tree_mark_register'))
assert_false(Has('tree_replace_register'))
assert_false(Has('tree_intersect_register'))
assert_false(Has('tree_subtract_register'))
assert_false(Has('tree_filter_marked'))
assert_false(Has('tree_filter_bookmarks'))
assert_false(Has('tree_mark_visible'))
assert_false(Has('tree_invert_visible'))
assert_false(Has('tree_filter_quickfix'))
assert_false(Has('tree_filter_git'))
var edit_window = win_getid()
new
setlocal buftype=nofile filetype=simpletree
var tree_window = win_getid()
assert_false(Has('tree_mark_filter_add'))
assert_false(Has('tree_filter_copy_absolute'))
assert_false(Has('tree_filter_pattern'))
assert_false(Has('tree_filter_export'))
g:can_mark_filter = true
for mode in ['add', 'replace', 'intersect', 'subtract', 'xor']
  assert_true(Has('tree_mark_filter_' .. mode))
  assert_true(g:VimrcWorkbenchAction('simple_tree_mark_filter_' .. mode))
  assert_equal(mode, g:marked_filter)
endfor
g:mark_failed = true
assert_false(g:VimrcWorkbenchAction('simple_tree_mark_filter_subtract'))
unlet g:mark_failed
assert_false(Has('tree_filter_intersect'))
g:combine_filters = true
for mode in ['union', 'intersect', 'subtract', 'xor']
  assert_true(Has('tree_filter_' .. mode))
  assert_true(g:VimrcWorkbenchAction('simple_tree_filter_' .. mode))
  assert_equal(mode, g:filter_action)
endfor
g:combine_failed = true
assert_false(g:VimrcWorkbenchAction('simple_tree_filter_intersect'))
unlet g:combine_failed
assert_true(Has('tree_filter_back'))
assert_false(Has('tree_filter_forward'))
VimrcAction simple_tree_filter_back
assert_equal('back', g:filter_action)
g:filter_forward = true
assert_false(Has('tree_mark_undo'))
assert_false(Has('tree_mark_redo'))
g:undo_marks = true
VimrcAction simple_tree_mark_undo
assert_equal('undo', g:mark_action)
g:redo_marks = true
g:tree_marks = 0
assert_false(Has('tree_mark_filter_intersect'))
assert_false(Has('tree_mark_filter_subtract'))
assert_true(Has('tree_mark_filter_xor'))
feedkeys(":VimrcAction simple_tree_filter_pattern\<CR>^src/.*|let g:injected=1\<CR>", 'xt')
assert_equal(['^src/.*|let g:injected=1', false], g:filter_pattern_call)
assert_false(exists('g:injected'))
feedkeys(":VimrcAction simple_tree_filter_exclude_pattern\<CR>test\<CR>", 'xt')
assert_equal(['test', true], g:filter_pattern_call)
autocmd CmdlineLeave * ++once g:filter_revision = 1
feedkeys("stale\<CR>", 't')
try
  g:VimrcWorkbenchAction('simple_tree_filter_pattern')
  assert_report('a filter change during input must cancel refinement')
catch /输入期间文件树已变化/
endtry
unlet g:filter_revision
assert_equal(['test', true], g:filter_pattern_call)
assert_true(g:VimrcWorkbenchAction('simple_tree_filter_copy'))
assert_equal(['', false], g:copied_paths)
assert_true(g:VimrcWorkbenchAction('simple_tree_filter_copy_absolute'))
assert_equal(['', true], g:copied_paths)
assert_true(g:VimrcWorkbenchAction('simple_tree_filter_export'))
assert_true(g:exported_files)
g:export_failed = true
assert_false(g:VimrcWorkbenchAction('simple_tree_filter_copy'))
assert_false(g:VimrcWorkbenchAction('simple_tree_filter_export'))
unlet g:export_failed
assert_false(Has('tree_replace_args'))
assert_false(Has('tree_filter_args'))
arglocal
argadd item.txt
VimrcAction simple_tree_filter_args
assert_equal('args', g:filter_source)
assert_false(Has('tree_filter_marked_args'))
assert_false(Has('tree_filter_marked_register'))
assert_false(Has('tree_filter_marked_file'))
VimrcAction simple_tree_filter_register
assert_equal('register', g:filter_source)
feedkeys(":VimrcAction simple_tree_filter_file\<CR>my list|let g:injected=1\<CR>", 'xt')
assert_equal(['my list|let g:injected=1', false], g:tree_file)
assert_false(exists('g:injected'))
VimrcAction simple_tree_mark_args
assert_equal('args-add', g:mark_action)
VimrcAction simple_tree_replace_args
assert_equal('args-replace', g:mark_action)
assert_false(Has('tree_intersect_args'))
assert_false(Has('tree_subtract_args'))
assert_false(Has('tree_filter_marked'))
assert_true(Has('tree_mark_pattern'))
assert_false(Has('tree_unmark_pattern'))
feedkeys(":VimrcAction simple_tree_mark_pattern\<CR>src/.*|let g:injected=1\<CR>", 'xt')
assert_equal(['src/.*|let g:injected=1', false], g:mark_pattern)
assert_false(exists('g:injected'))
def ChangeTreeRoot(): string
  g:tree_root = '/another'
  return 'stale'
enddef
cnoremap <expr> <F6> <SID>ChangeTreeRoot()
feedkeys("\<F6>\<CR>", 't')
try
  g:VimrcWorkbenchAction('simple_tree_mark_pattern')
  assert_report('a tree root change during input must cancel marking')
catch /输入期间文件树已变化/
endtry
cunmap <F6>
unlet g:tree_root
assert_equal(['src/.*|let g:injected=1', false], g:mark_pattern)
assert_false(Has('tree_yank_marked'))
assert_false(Has('tree_yank_absolute'))
VimrcAction simple_tree_mark_register
assert_equal('register', g:mark_action)
VimrcAction simple_tree_replace_register
assert_equal('replace', g:mark_action)
assert_false(Has('tree_intersect_register'))
assert_false(Has('tree_subtract_register'))
VimrcAction simple_tree_filter_bookmarks
assert_equal('bookmarks', g:filter_source)
unlet g:tree_marks
VimrcAction simple_tree_filter_marked_register
assert_equal('register-marked', g:filter_source)
feedkeys(":VimrcAction simple_tree_filter_marked_file\<CR>my list\<CR>", 'xt')
assert_equal(['my list', true], g:tree_file)
VimrcAction simple_tree_filter_marked_args
assert_equal('args-marked', g:filter_source)
VimrcAction simple_tree_intersect_args
assert_equal('args-intersect', g:mark_action)
VimrcAction simple_tree_subtract_args
assert_equal('args-subtract', g:mark_action)
# An asynchronous Git status decoration changes text but no paths.
autocmd CmdlineLeave * ++once call setline(1, 'M a.txt')
feedkeys("test_\<CR>", 't')
assert_true(g:VimrcWorkbenchAction('simple_tree_unmark_pattern'))
assert_equal('M a.txt', getline(1))
assert_equal(['test_', true], g:mark_pattern)
VimrcAction simple_tree_mark_visible
assert_equal('mark', g:mark_action)
# Both a local source and the tree itself can request a Git filter.
assert_true(Has('tree_filter_git'))
VimrcAction simple_tree_filter_git
assert_equal('git', g:filter_source)
win_gotoid(edit_window)
# A background refresh can change the visible files under the same root
# without modifying the source buffer or moving focus.
assert_false(Has('tree_mark_args'))
assert_false(Has('tree_intersect_args'))
assert_false(Has('tree_filter_args'))
assert_false(Has('tree_filter_marked_args'))
autocmd CmdlineLeave * ++once g:tree_rows = {'a.txt': true, 'b.txt': true}
feedkeys("changed\<CR>", 't')
try
  g:VimrcWorkbenchAction('simple_tree_unmark_pattern')
  assert_report('a changed tree view during input must cancel unmarking')
catch /输入期间文件树已变化/
endtry
unlet g:tree_rows
assert_equal(['test_', true], g:mark_pattern)
VimrcAction simple_tree_yank_marked
assert_equal('relative', g:mark_action)
VimrcAction simple_tree_yank_absolute
assert_equal('absolute', g:mark_action)
VimrcAction simple_tree_intersect_register
assert_equal('intersect', g:mark_action)
VimrcAction simple_tree_subtract_register
assert_equal('subtract', g:mark_action)
VimrcAction simple_tree_mark_redo
assert_equal('redo', g:mark_action)
VimrcAction simple_tree_filter_forward
assert_equal('forward', g:filter_action)
# The edit window stays unchanged while a background filter finishes.
VimrcActions simple_tree_filter_union
assert_equal(1, len(Lines()))
g:filter_revision = 1
feedkeys("\<CR>", 'xt')
assert_equal('forward', g:filter_action)
VimrcActions simple_tree_filter_union
feedkeys("\<CR>", 'xt')
assert_equal('union', g:filter_action)
g:marked_filter = 'original'
VimrcActions simple_tree_mark_filter_xor
g:mark_revision = 1
feedkeys("\<CR>", 'xt')
assert_equal('original', g:marked_filter)
VimrcActions simple_tree_mark_filter_xor
g:filter_revision += 1
feedkeys("\<CR>", 'xt')
assert_equal('original', g:marked_filter)
VimrcActions simple_tree_mark_filter_xor
feedkeys("\<CR>", 'xt')
assert_equal('xor', g:marked_filter)
g:exported_files = false
VimrcActions simple_tree_filter_export
g:filter_revision += 1
feedkeys("\<CR>", 'xt')
assert_false(g:exported_files)
VimrcActions simple_tree_filter_export
g:mark_revision += 1
feedkeys("\<CR>", 'xt')
assert_true(g:exported_files, 'an unrelated mark change does not replace the filtered paths')
VimrcAction simple_tree_filter_marked
assert_equal('marked', g:filter_source)
assert_true(Has('tree_clear_filter'))
VimrcAction simple_tree_invert_visible
assert_equal('invert', g:mark_action)
VimrcAction simple_tree_filter_staged
assert_equal('staged', g:filter_source)
VimrcAction simple_tree_clear_filter
g:simpleremote_status = 'connecting host'
assert_false(Has('tree_filter_git'))
unlet g:simpleremote_status
b:vimrc_remote_read = {generation: 1}
assert_false(Has('tree_filter_staged'))
unlet b:vimrc_remote_read
noautocmd new
noautocmd file test+ssh://host/a.md
assert_false(Has('tree_filter_git'))
assert_false(Has('tree_filter_staged'))
noautocmd bwipeout!
assert_true(Has('tree_filter_staged'))
setqflist([], 'f')
setloclist(0, [], 'f')
assert_false(Has('tree_filter_quickfix'))
assert_false(Has('tree_filter_locations'))
assert_false(Has('tree_clear_filter'))
setqflist([{bufnr: bufnr(), lnum: 1, text: 'qf'}])
assert_true(Has('tree_filter_quickfix'))
VimrcAction simple_tree_filter_quickfix
assert_equal('quickfix', get(g:, 'filter_source', ''))
assert_true(Has('tree_clear_filter'))
setloclist(0, getqflist())
VimrcAction simple_tree_filter_locations
assert_equal('location', get(g:, 'filter_source', ''))
VimrcAction simple_tree_clear_filter
assert_equal('', g:filter_source)
# The tree buffer can survive a close/reopen when another view displays
# it. A picker opened for the previous window must not filter the new one.
var picker = {tree: Args.TreeTarget(), rows: [{name: '/project/a'}], marked: 0}
assert_false(empty(picker.tree))
var tree_buffer = winbufnr(tree_window)
win_execute(tree_window, 'split')
win_execute(tree_window, 'close')
assert_match('文件树已变化', Args.FilterTree(picker))
assert_false(exists('g:tree_paths'))
picker.tree = Args.TreeTarget()
assert_match('已按', Args.FilterTree(picker))
assert_equal(['/project/a'], g:tree_paths)
win_execute(bufwinid(tree_buffer), 'close')
assert_false(Has('tree_yank_marked'))
assert_false(Has('tree_yank_absolute'))
assert_false(Has('tree_mark_register'))
assert_false(Has('tree_mark_undo'))
assert_false(Has('tree_mark_redo'))
assert_false(Has('tree_filter_marked'))
assert_false(Has('tree_filter_bookmarks'))
assert_false(Has('tree_filter_locations'))
assert_false(Has('tree_filter_quickfix'))
assert_false(Has('tree_filter_staged'))

# Global remote state is not enough to identify a local file's project.
mkdir(TMP .. '/.git', 'p')
writefile(['abc'], TMP .. '/local.txt')
command! SimpleGitProjectHunks g:hunks = true
command! SimpleGitGrepChanged g:grep_changed = true
execute 'edit! ' .. fnameescape(TMP .. '/local.txt')
assert_true(Has('git_project_hunks'))
assert_true(Has('git_grep_changed'))
VimrcAction simple_git_project_hunks
assert_true(get(g:, 'hunks', false))
# A new connection or a pending remote read can precede root-cache refresh.
g:simpleremote_status = 'connecting host'
assert_false(Has('git_project_hunks'))
assert_false(Has('git_grep_changed'))
try
  VimrcAction simple_git_grep_changed
  assert_report('local Git search ran during remote connection')
catch /unavailable/
endtry
assert_false(exists('g:grep_changed'))
unlet g:simpleremote_status
b:vimrc_remote_read = {generation: 1}
assert_false(Has('git_project_hunks'))
assert_false(Has('git_grep_changed'))
unlet b:vimrc_remote_read
assert_true(Has('git_grep_changed'))
command! -bang SimpleTerminalProject echo 'project'
writefile(['vim9script', 'g:terminal_loaded = true',
  'export def HasProject(root: string, workspace: dict<any>): bool',
  '  g:checked_root = root', '  return root ==# g:terminal_root && empty(workspace)', 'enddef',
  'export def Project(query: string, pick: bool): bool',
  '  g:terminal_action = [query, pick]', '  return true', 'enddef'], TMP .. '/autoload/simpleterminal.vim')
assert_false(Has('terminal_project'))
assert_false(exists('g:terminal_loaded'), 'catalog must not start terminal provider')
execute 'source ' .. fnameescape(TMP .. '/autoload/simpleterminal.vim')
g:terminal_root = TMP
def g:SimpleRemoteProjectRoot(path: string): string
  return '/remote'
enddef
g:simpleremote_workspace = {id: 1, root: '/remote', kind: 'ssh', target: 'test'}
doautocmd <nomodeline> BufEnter
assert_equal('/remote', g:VimrcCachedRoot())
assert_false(Has('git_project_hunks'))
assert_true(Has('terminal_project'))
assert_equal(TMP, g:checked_root)
VimrcAction simple_terminal_project
assert_equal(['', false], get(g:, 'terminal_action', []))
VimrcAction simple_terminal_project_pick
assert_equal(['', true], get(g:, 'terminal_action', []))
g:terminal_root = '/different'
assert_false(Has('terminal_project_pick'))
delfunction g:SimpleRemoteProjectRoot

# Only the matching live remote connection may reload a clean virtual file.
enew!
file remote:///src/a.md
setlocal buftype=acwrite filetype=markdown
command! SimpleRemoteReload echo 'reload'
command! SimpleRemoteCancelReload echo 'cancel'
g:simpleremote_workspace = {id: 2, root: '/src', kind: 'ssh', target: 'test'}
g:simpleremote_status = 'ready'
b:vimrc_remote = {path: '/src/a.md', uri: bufname(), generation: 1}
assert_false(Has('remote_reload'))
b:vimrc_remote.generation = 2
assert_true(Has('remote_reload'))
assert_false(Has('git_pick_status'))
assert_false(Has('finder_buffers_grep'))
setlocal modified
assert_false(Has('remote_reload'))
setlocal nomodified
b:vimrc_remote_write_state = {status: 'pending'}
assert_false(Has('remote_reload'))
unlet b:vimrc_remote_write_state
b:vimrc_remote_read = {reload: true, generation: 2}
assert_false(Has('remote_reload'))
assert_true(Has('remote_cancel_reload'))
g:simpleremote_status = 'disconnected'
assert_false(Has('remote_cancel_reload'))

delete(TMP, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
