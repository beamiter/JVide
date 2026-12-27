vim9script

set nocompatible nomore hidden
var root = fnamemodify(expand('<sfile>:p:h'), ':h')
execute 'set runtimepath^=' .. fnameescape(root)
g:simplegit_auto_enable = 0
g:simplegit_watch = 0
runtime plugin/simplegit.vim
runtime plugin/simplemulti.vim

var repo = tempname() .. ' repo/'
var entries = [{path: 'sample', xy: '??'}]

def Search(query: string, literal: bool = false): list<dict<any>>
  return simplegit#grep#Collect(repo, entries, query, literal).items
enddef

def WaitForList()
  for _ in range(250)
    if !empty(getqflist())
      return
    endif
    sleep 20m
  endfor
  throw 'timeout waiting for changed-file search: ' .. execute('messages')
enddef

try
  mkdir(repo, 'p')
  system('git -C ' .. shellescape(repo) .. ' init -q')
  assert_equal(0, v:shell_error)
  var file = repo .. 'sample'
  var text = "a\ufeffb TODO TODO"
  # Only the first BOM is metadata. A CR in a mixed file is source text.
  writefile(["\ufeff" .. text .. "\r", 'TODO', "last\r"], file, 'b')
  assert_equal([], Search('ab'))
  assert_equal([], Search('ab', true))
  assert_equal([text .. "\r", 'TODO', "last\r"], simplegit#grep#DiskLines(file, 3))
  assert_equal([2], mapnew(Search('TODO$'), (_, r) => r.lnum))
  assert_equal([[0, 4]], Search('^TODO')[0].user_data.matches)
  var rows = Search('TODO')
  assert_equal(2, len(rows))
  assert_equal([7, 11], [rows[0].col, rows[0].end_col])
  assert_equal([[6, 10], [11, 15]], rows[0].user_data.matches)
  assert_equal(rows, Search('TODO', true))

  # In a DOS file, strip just one CR per terminated line, keeping any
  # extra CR and the unterminated last line as data.
  writefile(["\ufeff\ufeffa\r", "b\r\r", 'c'], file, 'b')
  assert_equal(["\ufeffa", "b\r", 'c'], simplegit#grep#DiskLines(file, 3))
  writefile(["a\r", "b\r", ''], file, 'b')
  assert_equal(['a', 'b'], simplegit#grep#DiskLines(file, 2))
  assert_true(len(simplegit#grep#DiskLines(file, 1)) > 1)
  writefile(["a\r", "b\r\nTODO", ''], file, 'b')
  assert_equal(1, simplegit#grep#Collect(repo, entries, 'TODO', false).skipped)
  writefile([''], file, 'b')
  assert_equal([], simplegit#grep#DiskLines(file, 0))

  # Literal batches must never join adjacent lines into a false hit.
  writefile(['TO', 'DO'] + repeat(['todo'], 252) + ['x', 'TODO', 'TODO', 'xTODO'], file)
  set ignorecase
  assert_equal([256, 257, 258], mapnew(Search('TODO', true), (_, r) => r.lnum))
  assert_equal(255, len(Search('TODO')))
  set noignorecase
  assert_equal([256, 257], mapnew(Search('^TODO$'), (_, r) => r.lnum))
  assert_true(Search('^')[0].user_data.truncated)
  writefile(['TODO', "binary\nline"], file)
  assert_equal({items: [], skipped: 1}, simplegit#grep#Collect(repo, entries, 'TODO', true))

  # Exercise real Git, quickfix and SimpleMulti before this file is loaded.
  writefile(["\ufeff" .. text .. "\r", "中文 TODO\r", ''], file, 'b')
  execute 'edit ' .. fnameescape(repo .. 'origin')
  simplegit#Enable()
  SimpleGitGrepChanged TODO
  WaitForList()
  assert_equal(2, len(getqflist()))
  assert_false(bufloaded(file))
  cfirst
  assert_equal([file, 1, 7], [expand('%:p'), line('.'), col('.')])
  assert_true(simplemulti#FromQuickfix())
  assert_equal(['TODO', 'TODO', 'TODO'], simplemulti#SelectionTexts())
  SimpleMultiReplace ok
  assert_equal(["a\ufeffb ok ok", '中文 ok'], getline(1, '$'))
  undo
  assert_equal([text, '中文 TODO'], getline(1, '$'))

  # A loaded, unsaved change remains authoritative across read batches.
  setline(1, repeat(['x'], 257) + ['中文 TODO TODO'])
  rows = Search('TODO', true)
  assert_equal(1, len(rows))
  assert_equal([bufnr(), 258, 8], [rows[0].bufnr, rows[0].lnum, rows[0].col])
  assert_equal([[7, 11], [12, 16]], rows[0].user_data.matches)
catch
  assert_report(v:exception .. ' at ' .. v:throwpoint)
finally
  simplegit#Disable()
  delete(repo, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, root .. '/tests/changed-search-errors.log')
  cquit 1
endif
qall!
