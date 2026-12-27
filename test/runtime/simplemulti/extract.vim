vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase smartcase
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

assert_false(simplemulti#Extract('x'))
assert_false(exists('b:simplemulti_state'))

# Imported spans may have a primary independent of the source caret.
# Anchors are local, even when two spans share a line. Preserve the
# reviewed subset across SelectAll, including after a selection undo.
const SOURCE = ['中 api_one api_two api_skip', 'api_三', 'api_z9']
setline(1, SOURCE)
&l:undolevels = &l:undolevels
cursor(1, 5)
@/ = 'keep search'
setreg('"', 'keep register')
const POS = getcurpos()
const TICK = b:changedtick
const SEQ = undotree().seq_cur
assert_true(simplemulti#SelectRanges([
  {lnum: 1, col: 13, length: 7}, {lnum: 2, col: 1, length: 7},
  {lnum: 1, col: 5, length: 7}, {lnum: 3, col: 1, length: 6}], {lnum: 2, col: 1}))
const INITIAL = simplemulti#SelectionSnapshot()
SimpleMultiExtract ^api_\zs.\+$
assert_equal(['one', 'two', '三', 'z9'], simplemulti#SelectionTexts())
assert_equal({kind: 'ranges', count: 4, primary: 3}, simplemulti#Summary())
assert_equal(POS, getcurpos())
assert_equal(TICK, b:changedtick)
assert_equal(SEQ, undotree().seq_cur)
assert_equal('keep search', @/)
assert_equal('keep register', getreg('"'))
var snapshot = simplemulti#SelectionSnapshot()
SimpleMultiExtract ^.\+$
SimpleMultiAll
assert_equal(snapshot, simplemulti#SelectionSnapshot())
SimpleMultiUndo
assert_equal(INITIAL.items, simplemulti#SelectionSnapshot().items)
assert_equal(3, simplemulti#Summary().primary)
SimpleMultiExtract ^api_\zs[a-z]\+\ze\d*$
SimpleMultiAll
SimpleMultiTransform upper
assert_equal(['中 api_ONE api_TWO api_skip', 'api_三', 'api_Z9'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(SOURCE, getline(1, '$'))

# Repeated matches respect the original start and word boundaries.
enew!
setline(1, ['aAa AbC 12a', 'a1a2a3'])
SimpleMultiSearch \S\+
SimpleMultiExtract ^a
assert_equal(['a', 'A', 'a'], simplemulti#SelectionTexts())
SimpleMultiUndo
SimpleMultiExtract \%#=1A
assert_equal(['A', 'A'], simplemulti#SelectionTexts())
SimpleMultiUndo
SimpleMultiExtract \<a
assert_equal(['a', 'A', 'a'], simplemulti#SelectionTexts())
SimpleMultiUndo
SimpleMultiExtract \d
assert_equal(['1', '2', '1', '2', '3'], simplemulti#SelectionTexts())

# Split at every delimiter. Skip empty fragments, retain unbroken
# selections, preserve all delimiters and leave external text alone.
enew!
setline(1, ['[,,a,中,,b,] x,y [,,,]', "[😀,e\u0301] [last]"])
&l:undolevels = &l:undolevels
cursor(2, 2)
SimpleMultiSearch \[\zs[^]]\+\ze\]
var parent = simplemulti#SelectionSnapshot()
SimpleMultiExtract! ,
assert_equal(['a', '中', 'b', '😀', "e\u0301", 'last'], simplemulti#SelectionTexts())
assert_equal(4, simplemulti#Summary().primary)
SimpleMultiUndo
assert_equal(parent.items, simplemulti#SelectionSnapshot().items)
SimpleMultiExtract! ,\+
SimpleMultiNumber
assert_equal(['[,,1,2,,3,] x,y [,,,]', '[4,5] [6]'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal('[,,a,中,,b,] x,y [,,,]', getline(1))

# A long line can discard multiple validated prefixes. All exported
# positions must remain absolute byte columns, including on the next row.
enew!
var prefix = repeat('中', 50000)
var gap = repeat('文', 5000)
var row = prefix .. 'id:一 ' .. gap .. 'id:二 id:三'
setline(1, [row, 'id:四'])
SimpleMultiSearch id:.
assert_equal(['id:一', 'id:二', 'id:三', 'id:四'], simplemulti#SelectionTexts())
SimpleMultiExtract ^id:\zs.
assert_equal(['一', '二', '三', '四'], simplemulti#SelectionTexts())
assert_equal([150004, 165011, 165018, 4],
  mapnew(simplemulti#SelectionSnapshot().items, (_, item) => item.col))
SimpleMultiNumber
assert_equal([prefix .. 'id:1 ' .. gap .. 'id:2 id:3', 'id:4'], getline(1, '$'))

# Trimming a validated prefix must never turn half a flag or a combining
# mark into an editable span. Complete adjacent flags stay independent.
enew!
var tail = "🇨🇳🇨🇭🇯🇵e\u0301"
setline(1, prefix .. 'x' .. tail)
var anchor = {lnum: 1, col: strlen(prefix) + 1, length: 1}
var first = anchor.col + 1
assert_true(simplemulti#SelectRanges([anchor, {lnum: 1, col: first, length: strlen(tail)}]))
snapshot = simplemulti#SelectionSnapshot()
for pattern in ['🇨', '🇭', '🇯']
  assert_false(simplemulti#Extract(pattern))
  assert_false(simplemulti#Extract(pattern, true))
  assert_equal(snapshot, simplemulti#SelectionSnapshot())
endfor
for [offset, length] in [[0, 4], [4, 4], [8, 4], [20, 4], [24, 1], [25, 2]]
  assert_false(simplemulti#SelectRanges([anchor, {lnum: 1, col: first + offset, length: length}]))
  assert_equal(snapshot, simplemulti#SelectionSnapshot())
endfor
SimpleMultiExtract 🇨🇳\|🇨🇭\|🇯🇵
assert_equal(['🇨🇳', '🇨🇭', '🇯🇵'], simplemulti#SelectionTexts())
SimpleMultiReplace X
assert_equal(prefix .. "xXXXe\u0301", getline(1))

# Adjacent delimiters can leave a valid gap on either side even though
# their shared boundary splits a character. Reject the entire operation.
for [cluster, part, pattern] in [
    ['🇨🇳', '🇨', '🇨\|🇳'], ['👍🏽', '👍', '👍\|🏽'], ['👩‍💻', '👩', '👩\|‍\|💻'],
    ['நி', 'ந', 'ந\|ி'], ['কি', 'ক', 'ক\|ি'], ['का', 'क', 'क\|ा']]
  enew!
  setline(1, 'a' .. cluster .. 'b')
  SimpleMultiSearch .\+
  snapshot = simplemulti#SelectionSnapshot()
  assert_false(simplemulti#Extract(pattern, true), pattern)
  assert_false(simplemulti#Extract(part), part)
  assert_equal(snapshot, simplemulti#SelectionSnapshot())
  assert_true(simplemulti#Extract(cluster, true), cluster)
  assert_equal(['a', 'b'], simplemulti#SelectionTexts())
endfor

# A late invalid hit cancels the entire change. The split mode also
# bounds dense inputs with many delimiters but few surviving fragments.
enew!
setline(1, ['a,b,c', '👍🏽'])
SimpleMultiSearch \S\+
snapshot = simplemulti#SelectionSnapshot()
for pattern in ['', '\(', '\%V', '\n', '^', 'a\|$', 'a\|👍']
  assert_false(simplemulti#Extract(pattern), pattern)
  assert_false(simplemulti#Extract(pattern, true), pattern)
  assert_equal(snapshot, simplemulti#SelectionSnapshot(), pattern)
endfor
assert_false(simplemulti#Extract('missing'))
assert_false(simplemulti#Extract('.*\S', true))
g:simplemulti_max_selections = 2
assert_false(simplemulti#Extract('\a'))
assert_false(simplemulti#Extract(',', true))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
g:simplemulti_max_selections = 1000
setlocal readonly
assert_false(simplemulti#Extract('a'))
setlocal noreadonly
assert_equal(snapshot, simplemulti#SelectionSnapshot())
SimpleMultiUndo
assert_equal({}, simplemulti#Summary())
SimpleMultiBelow
snapshot = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Extract('\S'))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
SimpleMultiClear
setline(1, repeat(',', 350000))
:1SimpleMultiSearch ,\+
snapshot = simplemulti#SelectionSnapshot()
assert_match('More than 1000 matches', execute('SimpleMultiExtract! ,'))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
setline(1, 'edited')
assert_false(simplemulti#Extract(','))
assert_equal({}, simplemulti#Summary())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
