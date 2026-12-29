vim9script

import '../config/tasks/task_results.vim' as Results
import '../config/tasks/test_runs.vim' as Tests

set nomore hidden
const DIR = tempname()
const ROOT = DIR .. '/work #中文'
const MAIN = ROOT .. '/src/main.ts'
const FRAME = ROOT .. '/src/main.ts:10'
const OTHER = ROOT .. '-other'
mkdir(ROOT .. '/.git', 'p')
mkdir(ROOT .. '/src')
mkdir(OTHER)
writefile(['disk', 'second'], MAIN)
writefile(['first', 'second'], FRAME)
writefile(['shared'], ROOT .. '/shared.py')
writefile(['outside'], OTHER .. '/bad.py')
system('ln -s ' .. shellescape(OTHER) .. ' ' .. shellescape(ROOT .. '/link'))
assert_equal(0, v:shell_error)
const START = getcwd()
execute 'cd ' .. fnameescape(DIR)
execute 'edit ' .. fnameescape(MAIN)
setline(1, '中🙂x')
cursor(2, 3)
const SOURCE = [win_getid(), bufnr(), getpos('.'), b:changedtick, getcwd()]
const META = {id: 0, changedtick: 0, winid: 0}
setqflist([], ' ', {title: 'old quickfix', items: [{bufnr: bufnr(), lnum: 1}]})
setloclist(0, [], ' ', {title: 'old locations', items: [{bufnr: bufnr(), lnum: 2}]})
const INITIAL_LOCAL = getloclist(0, META)
setreg('"', ['keep this register'], 'V')
const INITIAL_REG = getreginfo('"')

def Display(location: bool): list<string>
  var fields = {winid: 0, qfbufnr: 0, size: 0}
  var info = location ? getloclist(0, fields) : getqflist(fields)
  var panel = getwininfo(info.winid)[0]
  var lines = getbufline(info.qfbufnr, 1, '$')
  assert_equal(info.size, len(lines))
  for line in lines
    assert_true(strwidth(line) <= panel.width - panel.textoff, line)
  endfor
  return lines
enddef

# A log outside the project still refers to paths inside the current project.
# Strip SGR and CRLF, keep different diagnostics at the same location, and
# use the unsaved source for UTF-16 columns.
const LOG = 'build 输出 #%|.log'
const IMPORT = 'JVideDiagnostics ' .. fnameescape(LOG)
const WARNING = 'src/main.ts:2:3: warning: check | let g:injected = 1'
const PYTHON = 'File "src/main.ts:10", line 2, in run'
writefile([
  "\ufeff\e[31msrc/main.ts(1,4): error TS1\e[0m\r",
  "src/main.ts(1,4): note:\tdetail\r",
  'src/main.ts(1,4): note: detail',
  '  ' .. PYTHON .. "\r",
  WARNING .. "\r",
  'link/bad.py:1: error: escaped',
  '../work #中文-other/bad.py:1: error: sibling',
  OTHER .. '/bad.py:1: error: prefix',
  'src/main.ts:1:2: trailing NUL' .. "\n",
  "src/main.ts:1:2: \e[2Jcursor control",
  "src/main.ts:1:2: bad UTF-8 \xff",
  'src/main.ts:1:2: ' .. repeat('x', 8192),
  'File "src/main.ts", line 0',
  'File "src/main.ts", line 2147483648',
], LOG)
assert_equal([fnameescape(LOG)], getcompletion('JVideDiagnostics bui', 'cmdline'))
assert_equal([fnameescape(LOG)], getcompletion('JVideDiagnostics! build\ 输', 'cmdline'))
execute IMPORT
const ROWS = getqflist()
const RENDERED = Display(false)
assert_match('^E src/main.ts \+|1:8| error TS1$', RENDERED[0])
assert_match('^I src/main.ts \+|1:8| detail$', RENDERED[1])
assert_match('^W src/main.ts \+|2:3| check | let', RENDERED[3])
assert_equal('', &quickfixtextfunc)
assert_equal([
  [MAIN, 1, 8, 'E', 'error TS1'],
  [MAIN, 1, 8, 'I', 'note: detail'],
  [FRAME, 2, 1, '', PYTHON],
  [MAIN, 2, 3, 'W', 'warning: check | let g:injected = 1'],
], mapnew(ROWS, (_, row) => [fnamemodify(bufname(row.bufnr), ':p'), row.lnum, row.col, row.type, row.text]))
assert_false(bufloaded(FRAME))
assert_false(exists('g:injected'))
assert_equal('old quickfix', getqflist({nr: 1, title: 0}).title)
assert_equal({vimrc: 'terminal', root: ROOT, cwd: ROOT}, getqflist({context: 0}).context)
assert_equal(INITIAL_LOCAL, getloclist(0, META))
assert_equal(INITIAL_REG, getreginfo('"'))
cclose

# A shell launched below the project can still refer to sibling sources.
const RELATIVE = Results.Diagnostics(ROOT, ROOT .. '/src', [
  '../shared.py:1: note: parent', 'main.ts:2:3: current',
  '../../work #中文-other/bad.py:1: escaped', '../link/bad.py:1: escaped',
])
assert_equal([ROOT .. '/shared.py', MAIN], mapnew(RELATIVE, (_, row) => row.filename))

# Rust and JS runner frames often come from a shell below the project.
# V8 uses UTF-16 units, including for a bare path with no function name.
const RUST = ROOT .. '/src/单价 test.rs'
const JS = ROOT .. '/src/单价 (test)+.ts'
const URI = 'file://' .. DIR .. '/work%20%23%E4%B8%AD%E6%96%87/src/'
const URL = URI .. '%E5%8D%95%E4%BB%B7%20(test)+.ts'
const PANIC = "thread 'tests::price' (312) panicked at 单价 test.rs:2:4:"
const OLD = "thread 'main' panicked at 'unexpected price', 单价 test.rs:1:2"
const VITEST = '❯ 单价 (test)+.ts:1:4'
const JEST = 'at Object.toBe (' .. JS .. ':1:4)'
const NODE = 'at async ' .. URL .. ':1:4'
writefile(['price', 'cost'], RUST)
writefile(['文🙂x'], JS)

# GCC emits EL immediately after each colour change. Clang uses SGR alone.
# Neither cursor movement nor a standalone erase sequence is a colour.
const CFILE = ROOT .. '/src/单价 test.c'
writefile(['int main(void) { int x; return missing; }'], CFILE)
const GCC = "\e[01m\e[K单价 test.c:1:32:\e[m\e[K \e[01;31m\e[Kerror: \e[m\e[K"
const CLANG = "\e[1m单价 test.c:1:22: \e[0m\e[0;1;35mwarning: \e[0m\e[1munused 'x'\e[0m"
const COMPILE = Results.Diagnostics(ROOT, ROOT .. '/src', [
  GCC .. "‘\e[01m\e[Kmissing\e[m\e[K’ undeclared\r",
  '单价 test.c:1:32: error: ‘missing’ undeclared',
  CLANG, "\e[01m\e[K单价 test.c:1:32:\e[m\e[K \e[01;36m\e[Knote: \e[m\e[Ksee here",
  "\e[K单价 test.c:1:1: error: erase", GCC .. "\e[2Kfull erase", GCC .. "\e[3Cmove",
  "\e[1m\e[K../link/bad.py:1:32:\e[m\e[K error: outside",
])
assert_equal([
  [CFILE, 1, 32, 'E', 'error: ‘missing’ undeclared'],
  [CFILE, 1, 22, 'W', "warning: unused 'x'"],
  [CFILE, 1, 32, 'I', 'note: see here'],
], mapnew(COMPILE, (_, row) => [row.filename, row.lnum, row.col, row.type, row.text]))
assert_false(bufloaded(CFILE))

# A rustc header belongs only to the immediately following primary span.
# Invalid lines and spans outside the project must break the association.
const ARROW = '  --> 单价 test.rs:2:4'
const CARGO = Results.Diagnostics(ROOT, ROOT .. '/src', [
  "\e[1m\e[91merror[E0308]\e[0m\e[1m: mismatched types\e[0m\r",
  " \e[1m\e[94m--> \e[0m单价 test.rs:2:4\r", 'error[E0308]: mismatched types', ARROW,
  'warning: unused import', ARROW, 'error: missing lifetime', ARROW,
  'error: stale', 'warning: new', ' --> 单价 test.rs:1:3',
  ' --> 单价 test.rs:1:2', 'error: stale', ' --> ../link/bad.py:1:2', ARROW,
  'error: colon in name', ' --> main.ts:10:2:3',
  'error: invalid column', ' --> 单价 test.rs:1:0',
  'error: overflow', ' --> 单价 test.rs:2147483648:2',
])
assert_equal([
  [RUST, 2, 4, 'E', 'error[E0308]: mismatched types'],
  [RUST, 2, 4, 'W', 'warning: unused import'],
  [RUST, 2, 4, 'E', 'error: missing lifetime'],
  [RUST, 1, 3, 'W', 'warning: new'],
  [RUST, 1, 2, '', '单价 test.rs:1:2'],
  [RUST, 2, 4, '', '单价 test.rs:2:4'],
  [FRAME, 2, 3, 'E', 'error: colon in name'],
], mapnew(CARGO, (_, row) => [row.filename, row.lnum, row.col, row.type, row.text]))
for gap in ['', ' |', '   Compiling example', "\e[2J", repeat('x', 8193),
    "error: bad \xff", 'error[E30]: bad code', 'warning:', 'prefix error: message']
  const stale = Results.Diagnostics(ROOT, ROOT .. '/src', ['error: wrong', gap, ARROW])
  assert_equal([['', '单价 test.rs:2:4']], mapnew(stale, (_, row) => [row.type, row.text]))
endfor

# With pytest --tb=short only the failing frame gets the E summary, even
# when several frames appear consecutively. --tb=line repeats the message.
const PYFILE = ROOT .. '/shared.py'
const SHORT = Results.Diagnostics(ROOT, ROOT, [
  'shared.py:1: in test_price', '    check()',
  "\e[1m\e[31mshared.py\e[0m:2: in check", "    \e[94massert\e[0m 1 == 2",
  "\e[31mE   assert 1 == 2\e[0m", 'E    +  where 1 = cost()',
  'shared.py:3: in test_one_line', '    def test_one_line(): assert False',
  '                         ^^^^^^^^^^^^', 'E   assert False',
  'shared.py:4: in test_no_source', 'E   RuntimeError: oops',
  'E   RuntimeError: failure', PYFILE .. ':5: RuntimeError: failure',
  'shared.py:6: in interrupted', '    call()', '', 'E   wrong',
  'shared.py:7: in unrelated', '    link/bad.py:9: in helper', 'E   outside',
  'shared.py:8: in invalid', "    \e[2J", 'E   wrong',
  'shared.py:9: in invalid_error', "E   invalid\e[2J",
])
assert_equal([
  [1, '', 'in test_price'], [2, 'E', 'in check: assert 1 == 2'],
  [3, 'E', 'in test_one_line: assert False'], [4, 'E', 'in test_no_source: RuntimeError: oops'],
  [5, 'E', 'RuntimeError: failure'], [6, '', 'in interrupted'],
  [7, '', 'in unrelated'], [8, '', 'in invalid'], [9, '', 'in invalid_error'],
], mapnew(SHORT, (_, row) => [row.lnum, row.type, row.text]))
assert_false(bufloaded(PYFILE))

# Indexed logs use the physical location line, not the message line. The
# first occurrence wins even if a watcher reprints identical diagnostics.
const MIXED = [
  'running tests', 'error[E0308]: mismatch', ARROW, 'error[E0308]: mismatch', ARROW,
  '  --> ../link/bad.py:1:2', '../shared.py:5: in test_price', '    check()', 'E   failed',
  '', CLANG, '../shared.py:5: in test_price', 'E   failed', CLANG,
]
const INDEXED = Results.Diagnostics(ROOT, ROOT .. '/src', MIXED, true)
assert_equal([{log_line: 3}, {log_line: 7}, {log_line: 11}], mapnew(INDEXED, (_, row) => row.user_data))
assert_equal(Results.Diagnostics(ROOT, ROOT .. '/src', MIXED),
  mapnew(INDEXED, (_, row) => filter(copy(row), (key, _) => key !=# 'user_data')))

const FRAMES = Results.Diagnostics(ROOT, ROOT .. '/src', [
  "  \e[31m" .. PANIC .. "\e[0m\r", PANIC, OLD,
  VITEST, JEST, NODE, 'at run (' .. URL .. ':1:3)',
  'at main.ts:1:4', 'at main.ts:10:2:3', URL .. ':1:4', URI .. 'main.ts%3A10:2',
  URI .. 'main.ts:10:2:3',
])
assert_equal([
  [RUST, 2, 4, 'E', PANIC],
  [RUST, 1, 2, 'E', OLD],
  [JS, 1, 8, '', VITEST],
  [JS, 1, 8, '', JEST],
  [JS, 1, 8, '', NODE],
  [JS, 1, 1, '', 'at run (' .. URL .. ':1:3)'],
  [MAIN, 1, 8, '', 'at main.ts:1:4'],
  [FRAME, 2, 3, '', 'at main.ts:10:2:3'],
  [JS, 1, 8, '', URL .. ':1:4'],
  [FRAME, 2, 1, '', URI .. 'main.ts%3A10:2'],
  [FRAME, 2, 3, '', URI .. 'main.ts:10:2:3'],
], mapnew(FRAMES, (_, row) => [row.filename, row.lnum, row.col, row.type, row.text]))
const FAILURES = Tests.Failures({id: 28, root: ROOT, phase: 'failed', lines: [NODE, JEST],
  test: {runner: 'jest'}})
assert_equal([{filename: JS, lnum: 1, col: 8, type: 'E', text: NODE,
  user_data: {task_id: 28, log_line: 2}}], FAILURES)
assert_false(bufloaded(JS))
assert_false(bufloaded(RUST))
assert_equal([], Results.Diagnostics(ROOT, ROOT, [
  'at run (link/bad.py:1:1)', 'at ' .. URI .. '../link/bad.py:1:1',
  '❯ ' .. OTHER .. '/bad.py:1:1', "thread 'main' panicked at link/bad.py:1:2:",
  'at ' .. substitute(URL, '^file://', 'file://remote', '') .. ':1:4',
  'at ' .. URI .. 'main%00.ts:1:4', 'at ' .. URI .. 'main.ts?version:1:4',
  'at ' .. URI .. 'main.ts#x:1:4', 'at ' .. URI .. 'main.ts%:1:4',
  'at ' .. URI .. 'main%2fts:1:4', 'at ' .. URI .. 'main%1b.ts:1:4',
  'at ' .. URI .. '%ff.ts:1:4', 'at src/main.ts:0:2', '❯ src/main.ts:1:0',
  'at src/main.ts:1:4)', 'at ' .. URI .. 'main%252ets:1:4',
  URI .. 'main%00.ts:1:4', URI .. '%2e%2e/link/bad.py:1:2',
  'at src/main.ts:2147483648:1', 'at src/main.ts:1:2147483648',
  "src/main.ts:1:4: \u009bC1", "src/main.ts:1:4: \xed\xa0\x80",
  "src/main.ts:1:4: \xf4\x90\x80\x80",
]))

const QF = getqflist(META)
setreg('"', ["\ufeff--> src/main.ts:2:3\r", 'src/main.ts:1:4 - warning: live'], 'V')
const INPUT = getreginfo('"')
JVideDiagnostics! @
assert_equal([[2, 3], [1, 8]], mapnew(getloclist(0), (_, row) => [row.lnum, row.col]))
assert_equal('W src/main.ts|1:8| live', Display(true)[1])
const LOCATION_WIN = getloclist(0, {winid: 0}).winid
assert_match('窗口诊断 1/2.*\[l \]l', g:JVideDiagnosticsStatus(LOCATION_WIN, 80))
vsplit
assert_notmatch('跳转', g:JVideDiagnosticsStatus(LOCATION_WIN, 80))
close
assert_equal('old locations', getloclist(0, {nr: 1, title: 0}).title)
assert_equal(INPUT, getreginfo('"'))
assert_equal(QF, getqflist(META))
lclose

def Reject(command: string)
  var quickfix = getqflist(META)
  var local = getloclist(0, META)
  var register = getreginfo('"')
  execute command
  assert_equal(quickfix, getqflist(META), command)
  assert_equal(local, getloclist(0, META), command)
  assert_true(register ==# getreginfo('"'), command)
enddef

# A final newline is not an extra log line. A blank 2001st line in a
# longer log must not be mistaken for readfile()'s end-of-file marker.
writefile(repeat([''], 1999) + [WARNING], LOG)
execute IMPORT
assert_equal(1, len(getqflist()))
assert_notequal(QF.id, getqflist(META).id)
cclose
writefile(['', WARNING], LOG, 'a')
Reject(IMPORT)
writefile([WARNING, repeat('x', 2097152)], LOG)
Reject(IMPORT)
writefile([WARNING], LOG)
system('ln -s ' .. shellescape(LOG) .. ' linked.log')
assert_equal(0, v:shell_error)
Reject('JVideDiagnostics linked.log')
Reject('JVideDiagnostics! missing.log')
Reject('JVideDiagnostics')
Reject('JVideDiagnostics +')
setreg('"', [WARNING] + repeat([''], 2000), 'V')
Reject('JVideDiagnostics! @')
setreg('"', [WARNING, repeat('x', 2097152)], 'V')
Reject('JVideDiagnostics @')
setreg('"', ['link/bad.py:1:1: denied', 'missing.py:1:2: unknown'], 'V')
Reject('JVideDiagnostics! @')
b:vimrc_remote_read = {pending: 1}
Reject(IMPORT)
unlet b:vimrc_remote_read
assert_equal(SOURCE, [win_getid(), bufnr(), getpos('.'), b:changedtick, getcwd()])
assert_true(&modified)
assert_equal('中🙂x', getline(1))
assert_equal(['disk', 'second'], readfile(MAIN))

# Keep the original filenames, messages, byte columns and startup-log
# metadata. Only the rendered list gets short, unambiguous path labels.
const PATHS = mapnew(['付款', '退款', '共同前缀甲', '共同前缀乙'],
  (_, name) => 'services/orders/team/implementation/' .. name .. '/src/单价.py')
for path in PATHS
  mkdir(fnamemodify(ROOT .. '/' .. path, ':h'), 'p')
  writefile(['one', 'second'], ROOT .. '/' .. path)
endfor
const FULL = 'error[E0308]: ' .. repeat('订单数量不符', 20)
const DIAGNOSTICS = Results.Diagnostics(ROOT, ROOT, mapnew(PATHS, (_, path) => path .. ':2:3: ' .. FULL), true)
const SPEC = {title: 'build log', items: DIAGNOSTICS, context: {vimrc: 'terminal', root: ROOT, cwd: ROOT}}
assert_true(g:VimrcPublishResults(false, SPEC))
const ORIGINAL = getqflist()
const WIDE = Display(false)
assert_match('^E 付款/src/单价.py \+|2:3| \[E0308\]: 订单.*…$', WIDE[0])
assert_match('^E 退款/src/单价.py', WIDE[1])
assert_false(has_key(SPEC, 'quickfixtextfunc'))
assert_equal(FULL, ORIGINAL[0].text)
assert_equal({log_line: 2}, ORIGINAL[1].user_data)
assert_false(bufloaded(ORIGINAL[0].bufnr))
cclose
vertical copen 40
const NARROW = Display(false)
assert_match('^E 付款.*单价.py|2:3| \[E0308\]', NARROW[0])
assert_match('^E 退款.*单价.py|2:3| \[E0308\]', NARROW[1])
assert_notequal(NARROW[2], NARROW[3])
assert_equal(ORIGINAL, getqflist())
assert_false(bufloaded(ORIGINAL[1].bufnr))
silent cc 2
assert_equal([ROOT .. '/' .. PATHS[1], 2, 3], [expand('%:p'), line('.'), col('.')])
cclose
assert_true(g:VimrcPublishResults(true, SPEC))
lclose
vertical lopen 40
assert_equal(NARROW, Display(true))
silent ll 1
assert_equal([ROOT .. '/' .. PATHS[0], 2, 3], [expand('%:p'), line('.'), col('.')])
lclose

# A different provider uses native formatting. Returning to history restores
# its own rendering, including after a reload or a change of directory.
assert_true(g:VimrcPublishResults(false, {items: DIAGNOSTICS, context: {vimrc: 'task'}}))
assert_equal('', getqflist({quickfixtextfunc: 0}).quickfixtextfunc)
silent colder
assert_equal(WIDE, Display(false))
cclose
execute 'source ' .. fnameescape(g:vimrc_root .. '/.vimrc')
execute 'cd ' .. fnameescape(ROOT .. '/src')
copen
assert_equal(WIDE, Display(false))
cclose

def g:CustomResults(info: dict<any>): list<string>
  return repeat(['personal display'], info.end_idx - info.start_idx + 1)
enddef
&quickfixtextfunc = 'g:CustomResults'
assert_true(g:VimrcPublishResults(true, SPEC))
assert_equal('', getloclist(0, {quickfixtextfunc: 0}).quickfixtextfunc)
assert_equal(repeat(['personal display'], len(PATHS)), Display(true))
assert_equal('g:CustomResults', &quickfixtextfunc)
lclose
set quickfixtextfunc&
assert_true(g:VimrcPublishResults(false, extend(copy(SPEC), {quickfixtextfunc: g:CustomResults})))
assert_equal(repeat(['personal display'], len(PATHS)), Display(false))
cclose
g:jterm_vim9_bridge_loaded = true
assert_true(g:VimrcPublishResults(false, SPEC))
assert_equal('', getqflist({quickfixtextfunc: 0}).quickfixtextfunc)
unlet g:jterm_vim9_bridge_loaded
cclose

execute 'cd ' .. fnameescape(START)
delete(DIR, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
