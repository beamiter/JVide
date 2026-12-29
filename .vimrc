vim9script

# JVide can be loaded via a symlink at ~/.vimrc or directly with vim -u.
if v:version < 901
  echoerr '[JVide] Vim 9.1 or newer is required'
  finish
endif

g:jvide_root = fnamemodify(resolve(expand('<sfile>:p')), ':h')
g:vimrc_root = g:jvide_root

# Consume the launcher's fixed-width review records before starting any jobs.
var hunk_digests = $JVIDE_HUNK_DIGESTS
var match_ranges = $JVIDE_MATCH_RANGES
var match_lengths = $JVIDE_MATCH_LENGTHS
unlet! $JVIDE_HUNK_DIGESTS $JVIDE_MATCH_RANGES $JVIDE_MATCH_LENGTHS

# The launcher selects this checkout for one editor. Do not force that
# choice into nested tools, git editors or plugin subprocesses.
if !empty($JTERM_VIM9_VIMRC) && resolve($JTERM_VIM9_VIMRC) ==# resolve(expand('<sfile>:p'))
  if $VIMINIT ==# "execute 'source ' . fnameescape($JTERM_VIM9_VIMRC)"
    unlet $VIMINIT
  endif
  unlet $JTERM_VIM9_VIMRC
endif

# Vim may shorten an absolute argument or buffer name to a relative one.
# A leading ~ left in argv() is literal. Shell and :args home expansion
# already took place before Vim stored the argument.
def g:JVideArgumentPath(file: string): string
  if file ==# '' || file =~# '^\a[[:alnum:]+.-]*://'
    return file
  endif
  return fnamemodify(file[0] ==# '~' ? './' .. file : file, ':p')
enddef

# The launcher's +command runs after Vim has opened its -O/-o/-p windows.
# A single buffer can appear at several different argument positions. Match
# the window's argument index, never a filename pattern or just the buffer.
def g:JVideOpenLayout(positions: list<list<number>>)
  var visible: dict<bool> = {}
  for win in getwininfo()
    if arglistid(win.winnr, win.tabnr) != 0 || !empty(getbufvar(win.bufnr, '&buftype'))
      continue
    endif
    var index = str2nr(trim(win_execute(win.winid, 'echo argidx()')))
    if index < 0 || index >= len(positions) || index >= argc()
        || g:JVideArgumentPath(bufname(win.bufnr)) !=# g:JVideArgumentPath(argv(index))
      continue
    endif
    visible[string(index)] = true
    var [row, column] = positions[index]
    if row > 0 && column > 0
      win_execute(win.winid, [$'call cursor({row}, {column})', 'normal! zvzz'])
    endif
  endfor
  # Vim silently limits -p to 'tabpagemax' and -o/-O to the screen size.
  # Leave these limits in place and keep the full list available to :next.
  if len(visible) < len(positions)
    g:VimrcWarn($'已显示 {len(visible)}/{len(positions)} 个视图，完整文件列表见 :args')
  endif
enddef

# After BufWinEnter, :next can replace the first nonblank of line 1 with
# the last position in a repeated file. Correct just that native move.
var first_line: list<number> = []
# The argument picker can finish this correction synchronously after
# :argument returns, before it places a more specific preview selection.
def g:JVideFinishArgument()
  var expected = first_line
  first_line = []
  if !empty(expected) && mode() ==# 'n' && arglistid() == 0
      && expected[: 4] == [win_getid(), bufnr(), b:changedtick, argidx(), line('.')]
      && (line('.') != 1 || col('.') != expected[5])
    cursor(1, expected[5])
    normal! zvzz
  endif
enddef

# The launcher passes absolute paths except for ./~ names kept literal
# for netrw. Remember their base across :cd and :VimrcReload.
if !exists('g:jvide_argument_cwd')
  g:jvide_argument_cwd = getcwd()
endif

# Check original argv so :args and :argdelete cannot redirect positions.
def g:JVideOriginalArgument(i: number, path: string, start: number): bool
  if start <= 0 || argc() != len(v:argv) - start || i < 0 || i >= argc()
    return false
  endif
  var raw = v:argv[start + i]
  var original = fnamemodify(stridx(raw, './~') == 0 ? g:jvide_argument_cwd .. '/' .. raw : raw, ':p')
  if path ==# original
    return true
  endif
  # Vim may reuse the first buffer name when a later argument is a
  # symlink to that file. Recheck both paths before using the address.
  try
    return filereadable(path) && filereadable(original) && resolve(path) ==# resolve(original)
  catch
    return false
  endtry
enddef

def LocateArgument()
  if arglistid() != 0 || !empty(&buftype) || empty(bufname())
    return
  endif
  var i = argidx()
  var start = index(v:argv, '--') + 1
  var path = g:JVideArgumentPath(argv(i))
  if !g:JVideOriginalArgument(i, path, start)
    g:jvide_argument_points = {}
    unlet! g:jvide_search_hits g:jvide_git_hunks g:jvide_match_ranges g:jvide_match_lengths
  elseif g:JVideArgumentPath(bufname()) ==# path && has_key(g:jvide_argument_points, string(i))
    var [row, column] = remove(g:jvide_argument_points, string(i))
    cursor(row, column)
    normal! zvzz
    if v:vim_did_enter && line('.') == 1 && (col('.') == 1 || col('.') == matchend(getline(1), '^\s*') + 1)
      first_line = [win_getid(), bufnr(), b:changedtick, i, line('''"'), col('.')]
      autocmd! jvide_argument_points SafeState * ++once call g:JVideFinishArgument()
    endif
  endif
  if empty(g:jvide_argument_points)
    autocmd! jvide_argument_points BufWinEnter
    unlet g:jvide_argument_points
  endif
enddef

def g:JVideOpenArguments(points: dict<list<number>>)
  # Retain unvisited positions across :VimrcReload.
  g:jvide_argument_points = points
  augroup jvide_argument_points
    autocmd!
    autocmd BufWinEnter * call LocateArgument()
  augroup END
  LocateArgument()
enddef

# A search result has a fixed address in the picker, even after :next
# has consumed its one-time startup point. Git and ripgrep supply line
# counts and checksums for selecting complete ranges in local previews.
def g:JVideOpenMatches(hits: list<list<number>>, layout: number, counts: list<number> = [])
  g:jvide_search_hits = hits
  unlet! g:jvide_git_hunks g:jvide_match_ranges g:jvide_match_lengths
  if !empty(counts) && len(counts) == len(hits) && strlen(hunk_digests) == 16 * len(hits)
      && hunk_digests !~# '[^0-9a-f]'
    g:jvide_git_hunks = {counts: counts, digests: hunk_digests}
  elseif empty(counts) && strlen(match_ranges) == 22 * len(hits) && match_ranges !~# '[^0-9a-f]'
    g:jvide_match_ranges = match_ranges
    if strlen(match_lengths) == 6 * len(hits) && match_lengths !~# '[^0-9a-f]'
      g:jvide_match_lengths = match_lengths
    endif
  endif
  hunk_digests = ''
  match_ranges = ''
  match_lengths = ''
  # A delayed install prompt can otherwise consume review keystrokes.
  # Explicit installation preferences still apply, as does :SimpleCCInstall.
  if !exists('g:simplecc_prompt_install')
    g:simplecc_prompt_install = 0
  endif
  if layout
    g:JVideOpenLayout(hits)
  else
    var points: dict<list<number>> = {}
    for i in range(len(hits))
      points[string(i)] = hits[i]
    endfor
    g:JVideOpenArguments(points)
  endif
enddef

# Apply a structured startup position after restoring the normal Vim marks.
# Ignore inherited or malformed data and never evaluate the supplied filename.
if !empty($JVIDE_OPEN_AT)
  var start = $JVIDE_OPEN_AT
  unlet $JVIDE_OPEN_AT
  def Locate()
    try
      var point: any = json_decode(start)
      if type(point) == v:t_list && len(point) == 3 && type(point[0]) == v:t_string
          && type(point[1]) == v:t_number && type(point[2]) == v:t_number
          && point[1] >= 1 && point[1] <= line('$') && point[2] >= 1 && point[2] <= 2147483647
          && empty(&buftype) && !empty(bufname()) && resolve(g:JVideArgumentPath(bufname())) ==# point[0]
        cursor(point[1], point[2])
        normal! zvzz
      endif
    catch /^Vim/
      # A malformed location must not keep the editor from starting.
    endtry
  enddef
  if !v:vim_did_enter
    autocmd VimEnter * ++once call Locate()
  endif
endif
execute 'source ' .. fnameescape(g:jvide_root .. '/config/init.vim')

# Only --diagnostics treats stdin as a build log. Protect it before the
# first read, even with personal StdinRead hooks or 'eventignore'. The
# startup callback restores the modeline count before opening source files.
if !v:vim_did_enter && exists('g:jvide_diagnostic_cwd')
  b:jvide_build_directory = g:jvide_diagnostic_cwd
  unlet g:jvide_diagnostic_cwd
  g:jvide_log_modelines = &modelines
  set modelines=0
  setlocal nomodeline noswapfile noundofile
endif

# Ordinary multi-file launches may have neither a layout nor any initial
# line numbers, so no JVideOpen* callback is guaranteed. Follow the review
# default after loading personal settings and before SimpleCC's VimEnter.
if !v:vim_did_enter && !exists('g:simplecc_prompt_install')
  var first_file = index(v:argv, '--') + 1
  if first_file > 0 && len(v:argv) - first_file > 1
    g:simplecc_prompt_install = 0
  endif
endif
