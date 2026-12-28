vim9script

# A private ripgrep stream keeps replace previews independent of searches,
# quickfix history and the current window. Only one scan owns the callbacks.
const FILE_BYTES = 5 * 1024 * 1024
const LOAD_BYTES = 32 * 1024 * 1024
const OUTPUT_BYTES = 16 * 1024 * 1024
const PREVIEW_BYTES = 4 * 1024 * 1024
const LINE_BYTES = 20000
var active: dict<any> = {}

def Finish(s: dict<any>, phase: string, reason: string = '')
  if s isnot active
    return
  endif
  active = {}
  for timer in [s.timer, s.step]
    if timer >= 0
      timer_stop(timer)
    endif
  endfor
  if type(s.job) == v:t_job && job_status(s.job) ==# 'run'
    job_stop(s.job, 'kill')
  endif
  var rows = phase ==# 'done' || phase ==# 'limited' ? s.rows : []
  sort(rows, (a, b) => a.path ==# b.path ? a.lnum - b.lnum : (a.path <# b.path ? -1 : 1))
  s.Done({phase: phase, reason: reason, rows: rows, skipped: s.skipped})
enddef

def g:VimrcStopReplaceScan()
  if !empty(active)
    Finish(active, 'cancelled')
  endif
enddef

def File(s: dict<any>, path: string, info: dict<any>): dict<any>
  var buf = get(info, 'bufnr', 0)
  if stridx(path, s.prefix) != 0 || path =~# '[[:cntrl:]]' || resolve(path) !=# path
      || getftype(path) !=# 'file' || !filereadable(path) || filewritable(path) != 1
      || (buf > 0 && (!info.listed || getbufvar(buf, '&buftype') !=# ''
        || getbufvar(buf, '&binary') || getbufvar(buf, '&readonly') || !getbufvar(buf, '&modifiable')
        || getbufvar(buf, '&undolevels') < 0 || getbufvar(buf, 'vimrc_large_file', 0)
        || info.linecount >= 100000
        || index(['', 'utf-8'], getbufvar(buf, '&fileencoding')) < 0))
    s.skipped += 1
    return {}
  endif
  var size = getfsize(path)
  if size < 0 || size >= s.maxfile
    s.skipped += 1
    return {}
  endif
  return {path: path, buf: buf, tick: get(info, 'changedtick', -1), size: size, mtime: getftime(path)}
enddef

# Build a safe Vim regex pattern for regex / case-insensitive / whole-word
# project replacements. Captures use \1..\9 (and $1..$9 in replacement), never
# Vim's \= expression evaluation.
def SafeRegexReplacement(text: string): string
  # Escape backslashes, & and ~ first, then restore $1..$9 and \1..\9 backrefs.
  var out = ''
  var i = 0
  var n = strlen(text)
  while i < n
    var ch = text[i]
    if ch ==# '$' && i + 1 < n && text[i + 1] =~# '[0-9]'
      out ..= (text[i + 1] ==# '0' ? '&' : '\' .. text[i + 1])
      i += 2
    elseif ch ==# '\' && i + 1 < n && text[i + 1] =~# '[1-9]'
      out ..= '\' .. text[i + 1]
      i += 2
    elseif ch ==# '\' || ch ==# '&' || ch ==# '~'
      out ..= '\' .. ch
      i += 1
    else
      out ..= ch
      i += 1
    endif
  endwhile
  return out
enddef

def BuildVimPattern(s: dict<any>): string
  var prefix = s.ignore_case ? '\c' : '\C'
  var body = s.regex ? '\v' .. s.needle : '\V' .. escape(s.needle, '\')
  if s.word
    return prefix .. (s.regex ? '\v<(' .. s.needle .. ')>' : '\<' .. body .. '\>')
  endif
  return prefix .. body
enddef

def Add(s: dict<any>, file: dict<any>, lnum: number, before: string)
  if strlen(before) >= LINE_BYTES || before =~# '[\r\n]'
    s.skipped += 1
    return
  endif
  var after = ''
  var hits = 0
  var first = -1
  if !s.regex && !s.ignore_case && !s.word
    var pos = stridx(before, s.needle)
    if pos < 0
      return
    endif
    # Measure expansion before allocating any replacement strings. Never feed
    # replacement text to :substitute, where \=, &, ~ and backrefs have meaning.
    hits = count(before, s.needle)
    var bytes = strlen(before) + hits * (strlen(s.replacement) - strlen(s.needle))
    if bytes >= LINE_BYTES
      s.skipped += 1
      return
    endif
    var parts: list<string> = []
    var start = 0
    first = pos
    while pos >= 0
      add(parts, strpart(before, start, pos - start))
      start = pos + strlen(s.needle)
      pos = stridx(before, s.needle, start)
    endwhile
    add(parts, strpart(before, start))
    after = join(parts, s.replacement)
  else
    var pat = s.vim_pattern
    first = match(before, pat)
    if first < 0
      return
    endif
    var pos = first
    while pos >= 0
      hits += 1
      var end_pos = matchend(before, pat, pos)
      if end_pos <= pos
        break
      endif
      pos = match(before, pat, end_pos)
    endwhile
    var repl = s.regex ? s.safe_repl : escape(s.replacement, '\&~')
    after = substitute(before, pat, repl, 'g')
    if after ==# before || strlen(after) >= LINE_BYTES
      if strlen(after) >= LINE_BYTES
        s.skipped += 1
      endif
      return
    endif
  endif
  s.preview += strlen(before) + strlen(after)
  if len(s.rows) >= 1000 || s.preview > PREVIEW_BYTES
    Finish(s, 'limited', '预览达到行数或大小上限')
    return
  endif
  if !has_key(s.files, file.path)
    s.files[file.path] = true
    s.load += file.buf > 0 ? 0 : file.size
    if len(s.files) > 100 || s.load > LOAD_BYTES
      Finish(s, 'limited', '预览达到文件数量或总大小上限')
      return
    endif
  endif
  add(s.rows, extend(copy(file), {lnum: lnum, before: before, after: after,
    count: hits, col: first + 1}))
enddef

def SkipFile(s: dict<any>)
  # Discard earlier rows too, e.g. when rg detects a binary NUL near EOF.
  if len(s.rows) > s.begin
    remove(s.rows, s.begin, -1)
  endif
  s.file = {}
  s.skipped += 1
enddef

def Record(s: dict<any>, record: string)
  var event = json_decode(record)
  var data = event.data
  if event.type ==# 'begin'
    var path = get(data.path, 'text', '')
    var info = get(s.buffers, path, {})
    # Dirty buffers shadow *all* disk matches, including removed lines.
    s.file = get(info, 'changed', false) ? {} : File(s, path, info)
    s.begin = len(s.rows)
  elseif event.type ==# 'match' && !empty(s.file)
    var file = s.file
    if !has_key(data.lines, 'text')
      SkipFile(s)
      return
    endif
    var line = substitute(data.lines.text, '\r\?\n$', '', '')
    if data.line_number == 1
      line = substitute(line, '^\%uFEFF', '', '')
    endif
    if file.buf > 0 && getbufline(file.buf, data.line_number) !=# [line]
      s.skipped += 1
      return
    endif
    Add(s, file, data.line_number, line)
  elseif event.type ==# 'end'
    if !empty(s.file) && type(get(data, 'binary_offset', v:null)) == v:t_number
      SkipFile(s)
    endif
    s.file = {}
  endif
enddef

def Output(s: dict<any>, message: string)
  if s isnot active
    return
  endif
  s.output += strlen(message)
  if s.output > OUTPUT_BYTES
    Finish(s, 'limited', 'ripgrep 输出过多')
    return
  endif
  var records = split(s.pending .. message, "\n", true)
  s.pending = remove(records, -1)
  if strlen(s.pending) > 1024 * 1024
    Finish(s, 'limited', 'ripgrep 单条记录过大')
    return
  endif
  for record in records
    if strlen(record) > 1024 * 1024
      Finish(s, 'limited', 'ripgrep 单条记录过大')
      return
    endif
    try
      Record(s, record)
    catch
      Finish(s, 'failed', '无法解析 ripgrep 输出')
      return
    endtry
    if s isnot active
      return
    endif
  endfor
enddef

def Complete(s: dict<any>, code: any = v:null)
  if s isnot active
    return
  endif
  if type(code) == v:t_number
    s.exit = code
  else
    s.closed = true
    if !empty(s.pending)
      Output(s, "\n")
    endif
  endif
  if s.closed && type(s.exit) == v:t_number
    if s.exit == 0 || s.exit == 1
      Finish(s, 'done')
    else
      Finish(s, 'failed', 'ripgrep 搜索失败 ' .. trim(substitute(s.stderr, '[[:cntrl:]]', ' ', 'g')))
    endif
  endif
enddef

def Disk(s: dict<any>)
  var argv = ['rg', '--no-config', '--json', '--hidden',
    s.ignore_case ? '--ignore-case' : '--case-sensitive',
    '--encoding', 'none', '--max-filesize', string(s.maxfile - 1)]
  if !s.regex
    add(argv, '--fixed-strings')
  endif
  if s.word
    add(argv, '--word-regexp')
  endif
  if !empty(s.glob)
    extend(argv, ['--glob', s.glob])
  endif
  for dir in ['.git', '.hg', '.svn', 'node_modules', 'target']
    extend(argv, ['--glob', '!**/' .. dir .. '/**'])
  endfor
  extend(argv, ['--', s.needle, s.root])
  try
    s.job = job_start(argv, {
      cwd: s.root, in_io: 'null', out_io: 'pipe', err_io: 'pipe', out_mode: 'raw', err_mode: 'raw',
      out_cb: (_, text) => Output(s, text),
      err_cb: (_, text) => {
        s.stderr = strcharpart(s.stderr .. text, 0, 512)
      },
      close_cb: (_) => Complete(s),
      exit_cb: (_, code) => Complete(s, code),
    })
    if job_status(s.job) ==# 'fail'
      Finish(s, 'failed', '无法启动 ripgrep')
    endif
  catch
    Finish(s, 'failed', '无法启动 ripgrep')
  endtry
enddef

# Scan only modified open buffers ourselves. Yield between slices and avoid
# materialising a whole project or a list of every individual occurrence.
def Memory(s: dict<any>)
  if s isnot active
    return
  endif
  if empty(s.dirty)
    Disk(s)
    return
  endif
  var file = s.dirty[0]
  if getbufvar(file.buf, 'changedtick', -1) != file.tick
    Finish(s, 'failed', '缓冲区已变化，请重新搜索')
    return
  endif
  var total = s.buffers[file.path].linecount
  var bytes = 0
  for line in getbufline(file.buf, s.next, s.next + 1023)
    if stridx(line, "\n") >= 0
      SkipFile(s)
      s.next = total + 1
      break
    endif
    Add(s, file, s.next, line)
    if s isnot active
      return
    endif
    s.next += 1
    bytes += strlen(line)
    if bytes >= 65536
      break
    endif
  endfor
  if s.next > total
    remove(s.dirty, 0)
    s.next = 1
    s.begin = len(s.rows)
  endif
  s.step = timer_start(1, (_) => Memory(s))
enddef

def g:VimrcScanReplacements(root: string, needle: string, replacement: string, Done: func,
    options: dict<any> = {})
  g:VimrcStopReplaceScan()
  var is_regex = !!get(options, 'regex', false)
  var ignore_case = !!get(options, 'ignore_case', false)
  var whole_word = !!get(options, 'word', false)
  var raw_glob: any = get(options, 'glob', '')
  var glob_filter = type(raw_glob) == v:t_string ? trim(raw_glob) : ''
  var s: dict<any> = {
    root: root, prefix: root .. '/', needle: needle, replacement: replacement, Done: Done,
    regex: is_regex, ignore_case: ignore_case, word: whole_word, glob: glob_filter,
    vim_pattern: '', safe_repl: '',
    timer: -1, step: -1, job: v:null, pending: '', stderr: '', exit: v:null, closed: false,
    preview: 0, output: 0, load: 0, skipped: 0, buffers: {}, dirty: [], files: {}, next: 1,
    rows: [], file: {}, begin: 0,
  }
  active = s
  var threshold: any = get(g:, 'vimrc_large_file_bytes', 0)
  s.maxfile = type(threshold) == v:t_number && threshold > 0 ? min([threshold, FILE_BYTES]) : FILE_BYTES
  if empty(needle) || needle =~# '[\r\n]' || replacement =~# '[\r\n]'
      || (!is_regex && !ignore_case && needle ==# replacement)
      || strlen(needle) >= LINE_BYTES || strlen(replacement) >= LINE_BYTES
    Finish(s, 'failed', '请输入不同的单行搜索词和替换内容')
    return
  elseif !empty(glob_filter) && (glob_filter[0] ==# '-' || glob_filter =~# '[[:cntrl:]]' || strlen(glob_filter) > 512)
    Finish(s, 'failed', '路径 glob 过滤格式无效')
    return
  elseif root !~# '^/' || root =~# '/$' || !isdirectory(root) || resolve(root) !=# root
    Finish(s, 'failed', '项目目录无效')
    return
  elseif !executable('rg') || !has('job') || !has('channel') || !has('timers')
    Finish(s, 'failed', '项目替换需要 ripgrep、+job、+channel 和 +timers')
    return
  endif
  if is_regex || ignore_case || whole_word
    s.vim_pattern = BuildVimPattern(s)
    if is_regex
      s.safe_repl = SafeRegexReplacement(replacement)
      try
        match('', s.vim_pattern)
      catch
        Finish(s, 'failed', '正则表达式无效')
        return
      endtry
    endif
  endif
  for info in getbufinfo({bufloaded: 1})
    if stridx(info.name, s.prefix) != 0
      continue
    endif
    s.buffers[info.name] = info
    var rel = strpart(info.name, strlen(s.prefix))
    if info.changed && rel !~# '\(^\|/\)\(\.git\|\.hg\|\.svn\|node_modules\|target\)/'
        && (empty(glob_filter) || rel =~# glob2regpat(glob_filter)
          || fnamemodify(rel, ':t') =~# glob2regpat(glob_filter))
      var file = File(s, info.name, info)
      if !empty(file)
        add(s.dirty, file)
      endif
    endif
  endfor
  var timeout: any = get(g:, 'vimrc_replace_timeout', 15000)
  s.timer = timer_start(type(timeout) == v:t_number && timeout > 0 ? timeout : 15000,
    (_) => Finish(s, 'failed', '替换搜索超时'))
  s.step = timer_start(1, (_) => Memory(s))
enddef

def g:VimrcConfigureReplaceScan()
  g:VimrcStopReplaceScan()
  augroup vimrc_replace_scan
    autocmd!
    autocmd VimLeavePre * call g:VimrcStopReplaceScan()
  augroup END
enddef

g:VimrcConfigureReplaceScan()
