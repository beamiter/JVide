vim9script

import '../config/tasks/task_results.vim' as Results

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

# A log outside the project still refers to paths inside the current project.
# Strip SGR and CRLF, keep different diagnostics at the same location, and
# use the unsaved source for UTF-16 columns.
const LOG = 'build 输出.log'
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
execute IMPORT
const ROWS = getqflist()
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

const QF = getqflist(META)
setreg('"', ["\ufeff--> src/main.ts:2:3\r", 'src/main.ts:1:4 - warning: live'], 'V')
const INPUT = getreginfo('"')
JVideDiagnostics! @
assert_equal([[2, 3], [1, 8]], mapnew(getloclist(0), (_, row) => [row.lnum, row.col]))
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
execute 'cd ' .. fnameescape(START)
delete(DIR, 'rf')
if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit 1
endif
qall!
