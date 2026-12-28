vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim

def Start(lines: list<string>)
  enew!
  setline(1, lines)
  &l:undolevels = &l:undolevels
  SimpleMultiSearch \m[^=,;]\+
enddef

assert_false(simplemulti#Count('1'))
assert_false(simplemulti#CountRows('1'))
assert_false(simplemulti#CanCountRows())
assert_false(exists('b:simplemulti_state'))
assert_equal(['2', '2:', '2:3'], getcompletion('SimpleMultiCount! 2', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiCountRows 2: ', 'cmdline'))

# Keep every member including the first. Case, composed characters and
# combining accents are compared byte for byte, independent of 'ignorecase'.
const TEXT = ['红,蓝,红,黄,Blue', '蓝,红,黄,blue,🇨🇳', "红,黄,é,e\u0301,🇨🇳"]
Start(TEXT)
const TICK = b:changedtick
const SEQ = undotree().seq_cur
const ALL = simplemulti#SelectionSnapshot().items
assert_true(simplemulti#FocusAt(3, ALL[-1].col, simplemulti#SelectionSnapshot().revision))
cursor(1, 1)
const POS = getcurpos()
@/ = 'preserved'
setreg('"', 'unchanged')
SimpleMultiCount 02:003
assert_equal(['蓝', '黄', '蓝', '黄', '🇨🇳', '黄', '🇨🇳'], simplemulti#SelectionTexts())
assert_equal(7, simplemulti#Summary().primary)
const FILTERED = simplemulti#SelectionSnapshot().items
SimpleMultiAll
assert_equal(FILTERED, simplemulti#SelectionSnapshot().items)
SimpleMultiUndo
assert_equal(ALL, simplemulti#SelectionSnapshot().items)
const BEFORE = simplemulti#SelectionSnapshot()
const INVALID = ['', ' ', '0', '00', '0:2', ':0', '1:0', '-1', '+1', '1:+3', '3:2', ':',
  '2:3:1', '::', '1::', '1.0', '0x2', 'odd', '２', '٢', "1\n", "1\u00a0", '1 :2',
  '9223372036854775808', ':9223372036854775808', '-9223372036854775808', '1|let g:bad=1']
for spec in INVALID
  assert_false(simplemulti#Count(spec), spec)
  assert_false(simplemulti#Count(spec, true), spec)
endfor
SimpleMultiCount 1|let g:bad=1
assert_false(exists('g:bad'))
assert_false(simplemulti#Count('2 3'))
assert_false(simplemulti#Count('5:'))
assert_false(simplemulti#Count(':4', true))
assert_true(simplemulti#Count('1:9223372036854775807'))
assert_true(simplemulti#Count('9223372036854775807', true))
assert_equal(BEFORE, simplemulti#SelectionSnapshot())
SimpleMultiRedo
assert_equal(FILTERED, simplemulti#SelectionSnapshot().items)
SimpleMultiUndo
SimpleMultiCount! 2:3
assert_equal(['红', '红', 'Blue', '红', 'blue', '红', 'é', "e\u0301"], simplemulti#SelectionTexts())
assert_equal(1, simplemulti#Summary().primary)
assert_false(simplemulti#CanRedoSelection())
assert_true(simplemulti#Count(" \t04:\t "))
assert_equal(repeat(['红'], 4), simplemulti#SelectionTexts())
assert_equal([TEXT, TICK, SEQ, POS], [getline(1, '$'), b:changedtick, undotree().seq_cur, getcurpos()])
assert_equal(['preserved', 'unchanged'], [@/, getreg('"')])

# Removing a candidate changes its group's total. All stays within the
# new subset until a selection undo restores the previous provider.
Start(['a,a,a,b,b'])
SimpleMultiRemove
SimpleMultiCount 2
SimpleMultiAll
assert_equal(['a', 'a', 'b', 'b'], simplemulti#SelectionTexts())
SimpleMultiUndo
SimpleMultiAll
assert_equal(['a', 'a', 'a', 'b', 'b'], simplemulti#SelectionTexts())
setlocal readonly
assert_false(simplemulti#Count('2'))
setlocal noreadonly
setline(1, 'stale')
assert_false(simplemulti#Count('2'))
enew!
setline(1, ['word', 'other'])
SimpleMultiNext
SimpleMultiBelow
const MIXED = simplemulti#SelectionSnapshot()
assert_false(simplemulti#Count('1'))
assert_false(simplemulti#Count('2', true))
assert_equal(MIXED, simplemulti#SelectionSnapshot())

# Count rows, not fields. A value that appears in different columns on
# one line contributes only its chosen key to the group total.
const ROWS = ['甲=apple,A;1', 'skip', '乙=梨,B;2', '丙=banana,A;3', '丁=kiwi,B;4',
  '戊=pear,A;5', '己=A,C;6']
Start(ROWS)
SimpleMultiSlice line 2:
assert_true(simplemulti#CanCountRows())
assert_equal(['1', '2', '3'], getcompletion('SimpleMultiCountRows 2:3 ', 'cmdline'))
assert_equal(['-1', '-2', '-3'], getcompletion('SimpleMultiCountRows! :2 -', 'cmdline'))
assert_equal(['+2'], getcompletion('SimpleMultiCountRows 3: +2', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiCountRows 2:1 ', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiCountRows 2 1 ', 'cmdline'))
assert_true(simplemulti#FocusAt(4, 12, simplemulti#SelectionSnapshot().revision))
cursor(3, 5)
const FOCUS = getcurpos()
const RECORDS = simplemulti#SelectionSnapshot().items
SimpleMultiCountRows! :2 -2
assert_equal(['apple', 'A', '1', 'banana', 'A', '3', 'pear', 'A', '5'], simplemulti#SelectionTexts())
assert_equal(5, simplemulti#Summary().primary)
assert_equal(FOCUS, getcurpos())
SimpleMultiUndo
const FULL = simplemulti#SelectionSnapshot()
assert_equal(RECORDS, FULL.items)
for arg in INVALID + ['1 2 3', '3: 0', '2: -4', '2 2:3']
  assert_false(simplemulti#CountRows(arg), arg)
  assert_false(simplemulti#CountRows(arg, true), arg)
endfor
assert_false(simplemulti#CountRows('2'))
assert_true(simplemulti#CountRows('1'))
assert_equal(FULL, simplemulti#SelectionSnapshot())
SimpleMultiRedo
assert_equal([1, 4, 6], simplemulti#SelectionLines())
SimpleMultiUndo
assert_true(simplemulti#CountRows(" \t02\t+02 "))
assert_equal(1, simplemulti#Summary().primary)
assert_equal(FOCUS, getcurpos())
SimpleMultiAll
SimpleMultiTemplate [{text}]
assert_equal([ROWS[0], 'skip', '乙=[梨],[B];[2]', ROWS[3], '丁=[kiwi],[B];[4]', ROWS[5], ROWS[6]],
  getline(1, '$'))
silent undo
assert_equal(ROWS, getline(1, '$'))

# Row tuples cannot collapse across a field boundary or include gaps.
Start(['a,bc', 'ab,c', 'a:b,c', 'a,b:c', 'a;bc', 'ab;c', 'A,bc', 'a;bc'])
SimpleMultiCountRows 2
assert_equal([2, 6], simplemulti#SelectionLines())
SimpleMultiUndo
SimpleMultiCountRows 3:
assert_equal([1, 5, 8], simplemulti#SelectionLines())

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
