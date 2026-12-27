vim9script

set nocompatible encoding=utf-8 hidden nomore
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

assert_false(simplemulti#Slice('odd'))
assert_false(exists('b:simplemulti_state'))
assert_equal(['even'], getcompletion('SimpleMultiSlice e', 'cmdline'))
assert_equal(['line'], getcompletion('SimpleMultiSlice! l', 'cmdline'))
assert_equal(['even', 'odd'], sort(getcompletion('SimpleMultiSlice line ', 'cmdline')))

# Select the second nonempty field of each row. The source cursor and
# selection primary need not point to the same place.
const SOURCE = ['1,alpha,中', '2,beta', '3', '4,,delta,🇨🇳']
setline(1, SOURCE)
&l:undolevels = &l:undolevels
SimpleMultiSearch .\+
SimpleMultiExtract! ,
assert_true(simplemulti#FocusAt(2, 3, simplemulti#SelectionSnapshot().revision))
cursor(1, 1)
@/ = 'keep search'
setreg('"', 'keep register')
const POS = getcurpos()
const TICK = b:changedtick
const SEQ = undotree().seq_cur
const ALL = simplemulti#SelectionSnapshot().items
SimpleMultiSlice line 2
assert_equal(['alpha', 'beta', 'delta'], simplemulti#SelectionTexts())
assert_equal({kind: 'ranges', count: 3, primary: 2}, simplemulti#Summary())
assert_equal(POS, getcurpos())
assert_equal(TICK, b:changedtick)
assert_equal(SEQ, undotree().seq_cur)
assert_equal('keep search', @/)
assert_equal('keep register', getreg('"'))
SimpleMultiAll
SimpleMultiUndo
assert_equal(ALL, simplemulti#SelectionSnapshot().items)
assert_equal(5, simplemulti#Summary().primary)
SimpleMultiSlice! line 2
assert_equal(['1', '中', '2', '3', '4', '🇨🇳'], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
SimpleMultiUndo
SimpleMultiSlice line 2
SimpleMultiTransform upper
assert_equal(['1,ALPHA,中', '2,BETA', '3', '4,,DELTA,🇨🇳'], getline(1, '$'))
silent undo
doautocmd <nomodeline> TextChanged
assert_equal(SOURCE, getline(1, '$'))

# Ranges include both endpoints. Negative indices count from each group's
# end, and a missing index on a shorter row contributes no selection.
enew!
set ignorecase nomagic
setline(1, ['a b c d', 'e f g', 'h'])
SimpleMultiSearch \k
for [spec, expected] in [
    ['odd', 'aceg'], ['even', 'bdfh'], ['line odd', 'acegh'],
    ['line even', 'bdf'], ['line -1', 'dgh'], ["line\t-2", 'cf'],
    ['line -2:', 'cdfgh'], ['line 2:-2', 'bcf'], ['line +02', 'bf'],
    ['2:8:3', 'beh'], ['2::3', 'beh'], ['::3', 'adg'], [':3', 'abc'],
    ['-4:-2:2', 'eg'], ['-1', 'h'], ['7:12', 'gh'],
    ['2::9223372036854775807', 'b'], ['-9223372036854775808:2', 'ab']]
  assert_true(simplemulti#Slice(spec), spec)
  assert_equal(expected, join(simplemulti#SelectionTexts(), ''), spec)
  SimpleMultiUndo
endfor
SimpleMultiSlice! 2:7:2
assert_equal('acegh', join(simplemulti#SelectionTexts(), ''))
SimpleMultiUndo

# Invalid arguments and no-op refinements do not consume history.
var snapshot = simplemulti#SelectionSnapshot()
for spec in ['', 'line', 'line line 1', 'line ODD', '0', '-0', '1:0', '0:2',
    '2:1', '-1:-2', '1::0', '1:3:-1', '1:2:', '1:2:3:4', "1\n2", '1 2',
    '9223372036854775808', '-9223372036854775809', 'line 1::99999999999999999999']
  assert_false(simplemulti#Slice(spec), spec)
  assert_false(simplemulti#Slice(spec, true), spec)
endfor
SimpleMultiSlice 1|let g:injected = 1
assert_false(exists('g:injected'))
assert_false(simplemulti#Slice('line 5'))
assert_false(simplemulti#Slice('-9'))
assert_false(simplemulti#Slice(':', true))
assert_true(simplemulti#Slice(':'))
setlocal readonly
assert_false(simplemulti#Slice('even'))
setlocal noreadonly nomodifiable
assert_false(simplemulti#Slice('even'))
setlocal modifiable
g:simplemulti_max_selections = 2
assert_false(simplemulti#Slice('odd'))
g:simplemulti_max_selections = 1000
assert_equal(snapshot, simplemulti#SelectionSnapshot())
SimpleMultiUndo
assert_equal({}, simplemulti#Summary())

# A wrapped word session is sliced in file order. All must not bring
# skipped words back, even after narrowing to a single item.
enew!
set magic
setline(1, ['tag tag', 'tag tag'])
cursor(2, 5)
simplemulti#SelectNext(3)
SimpleMultiSlice even
SimpleMultiAll
SimpleMultiNumber
assert_equal(['tag 1', 'tag 2'], getline(1, '$'))
SimpleMultiSearch tag
SimpleMultiSlice -1
SimpleMultiAll
assert_equal([2], simplemulti#SelectionLines())

# Reject the entire set even when the slice excludes the empty cursor.
enew!
setline(1, ['word', 'word', 'other'])
cursor(1, 1)
SimpleMultiNext
SimpleMultiBelow
snapshot = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Slice('1'))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
setline(1, 'stale')
assert_false(simplemulti#Slice('even'))
assert_equal({}, simplemulti#Summary())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
