vim9script

set nocompatible nomore hidden encoding=utf-8
const ROOT = fnamemodify(expand('<sfile>:p:h'), ':h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
g:simplegit_auto_enable = 0
g:simplegit_watch = 0
runtime plugin/simplegit.vim
runtime plugin/simplemulti.vim

const REPO = tempname() .. ' repo/'
const FILE = REPO .. 'source.txt'
const NEEDLE = '星🌐'
const PREFIX = repeat("中e\u0301", 800)
const GAP = repeat('😀', 320)
const ORIGINAL = PREFIX .. NEEDLE .. GAP .. NEEDLE .. '尾'
const FIRST = strlen(PREFIX)
const SECOND = FIRST + strlen(NEEDLE .. GAP)
const ENTRIES = [{path: 'source.txt', xy: '??'}]

def Search(pattern: string, literal: bool = true): list<dict<any>>
  return simplegit#grep#Collect(REPO, ENTRIES, pattern, literal).items
enddef

def Rejected(row: dict<any>, start: any, preview: string)
  var invalid = deepcopy(row)
  invalid.user_data.excerpt_start = start
  invalid.text = preview
  setqflist([], ' ', {items: [invalid]})
  assert_false(simplemulti#FromQuickfix())
  assert_equal([NEEDLE, NEEDLE], simplemulti#SelectionTexts())
enddef

try
  mkdir(REPO, 'p')
  system('git -C ' .. shellescape(REPO) .. ' init -q')
  assert_equal(0, v:shell_error)
  writefile([ORIGINAL], FILE)
  execute 'edit ' .. fnameescape(REPO .. 'origin')
  simplegit#Enable()
  execute 'SimpleGitGrepChanged! ' .. NEEDLE
  for _ in range(250)
    if !empty(getqflist())
      break
    endif
    sleep 20m
  endfor
  assert_equal(1, len(getqflist()))
  var row = getqflist()[0]
  var data = row.user_data
  assert_equal(ORIGINAL, data.line)
  assert_equal([[FIRST, FIRST + 7], [SECOND, SECOND + 7]], data.matches)
  assert_equal([FIRST + 1, FIRST + 8], [row.col, row.end_col])
  assert_equal(repeat("中e\u0301", 4) .. NEEDLE .. repeat('😀', 246), row.text)
  assert_equal(strpart(ORIGINAL, data.excerpt_start, strlen(row.text)), row.text)
  assert_equal(256, strchars(row.text, true))
  assert_equal(data, Search(NEEDLE, false)[0].user_data)
  assert_false(bufloaded(FILE))
  cfirst
  assert_equal([FILE, 1, FIRST + 1], [expand('%:p'), line('.'), col('.')])
  assert_true(simplemulti#FromQuickfix())
  assert_equal([NEEDLE, NEEDLE], simplemulti#SelectionTexts())
  SimpleMultiReplace NEW
  assert_equal(PREFIX .. 'NEW' .. GAP .. 'NEW尾', getline(1))
  undo
  assert_equal(ORIGINAL, getline(1))

  # Stale text outside the preview must still invalidate the entire import.
  setline(1, ORIGINAL .. '!')
  assert_false(simplemulti#FromQuickfix())
  setline(1, ORIGINAL)
  assert_true(simplemulti#FromQuickfix())
  Rejected(row, data.excerpt_start, row.text .. '!')
  for off in [-1, '1', true, FIRST + 1, v:numbermax]
    Rejected(row, off, row.text)
  endfor
  Rejected(row, FIRST + 3, '🌐')
  Rejected(row, FIRST - 6, "中e\u0301")
  Rejected(row, FIRST - 5, strpart(ORIGINAL, FIRST - 5, 12))
  Rejected(row, FIRST, strpart(ORIGINAL, FIRST, 6))
  setloclist(0, [], ' ', {items: [row]})
  SimpleMultiClear
  assert_true(simplemulti#FromQuickfix(true))
  assert_equal([NEEDLE, NEEDLE], simplemulti#SelectionTexts())

  # Long lines beyond the snapshot cap remain useful for navigation.
  var full = repeat('x', 65532) .. 'last'
  setline(1, [full, 'y' .. full, repeat('z', 5000) .. repeat('last', 257),
    repeat('z', 5000) .. repeat('last', 256)])
  var results = Search('last')
  assert_equal(4, len(results))
  assert_equal(full, results[0].user_data.line)
  assert_equal([[65532, 65536]], results[0].user_data.matches)
  assert_equal(65534, results[1].col)
  assert_equal(256, len(results[-1].user_data.matches))
  for result in results[1 : 2]
    assert_equal({vimrc_grep: true, truncated: true}, result.user_data)
    assert_match('last', result.text)
    setqflist([], ' ', {items: [result]})
    assert_false(simplemulti#FromQuickfix())
  endfor
  assert_true(Search('$', false)[0].user_data.truncated)
  setline(1, 'a' .. repeat("\u0301", 4000) .. 'mark')
  var combined = Search('mark')[0]
  assert_match('mark$', combined.text)
  assert_true(strlen(combined.text) <= 1024)
  setqflist([], ' ', {items: [combined]})
  assert_true(simplemulti#FromQuickfix())
  assert_equal(['mark'], simplemulti#SelectionTexts())

  # The first 128 complete lines exactly fill the 8 MiB snapshot budget.
  # The last one keeps a real jump and an excerpt, never a partial range.
  setline(1, repeat([full], 129))
  results = Search('last')
  assert_equal(129, len(results))
  assert_equal([[65532, 65536]], results[-2].user_data.matches)
  assert_equal([129, 65533, 65537], [results[-1].lnum, results[-1].col, results[-1].end_col])
  assert_equal('xxxxxxxxlast', results[-1].text)
  assert_equal({vimrc_grep: true, truncated: true}, results[-1].user_data)
catch
  assert_report(v:exception .. ' at ' .. v:throwpoint)
finally
  simplegit#Disable()
  delete(REPO, 'rf')
endtry
if !empty(v:errors)
  writefile(v:errors, ROOT .. '/tests/long-search-errors.log')
  cquit 1
endif
qall!
