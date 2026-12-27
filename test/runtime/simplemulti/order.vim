vim9script

set nocompatible encoding=utf-8 hidden nomore ignorecase nomagic
const ROOT = fnamemodify(resolve(expand('<sfile>:p')), ':h:h')
execute 'set runtimepath^=' .. fnameescape(ROOT)
runtime plugin/simplemulti.vim
runtime plugin/simplemulti.vim

assert_false(simplemulti#CanReorder())
assert_false(simplemulti#Sort())
assert_false(simplemulti#Reverse())
assert_false(simplemulti#Rotate())
assert_false(exists('b:simplemulti_state'))
assert_equal(['line', 'natural'], sort(getcompletion('SimpleMultiSort ', 'cmdline')))
assert_equal(['natural'], getcompletion('SimpleMultiSort! line n', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiSort natural ', 'cmdline'))
assert_equal(['line'], getcompletion('SimpleMultiReverse l', 'cmdline'))
assert_equal(['line'], getcompletion('SimpleMultiRotate l', 'cmdline'))
assert_equal([], getcompletion('SimpleMultiRotate line ', 'cmdline'))

setreg('"', 'keep')
@/ = 'original'
const SOURCE = ['  x12|x2; x002', 'unchanged', "\tx11, x9!"]
setline(1, SOURCE)
&l:undolevels = &l:undolevels
g:changes = 0
autocmd User SimpleMultiChanged g:changes += 1

# Sorting, reversing and rotating all move the whole selected values.
# Unequal groups take their own modulo, and a tie keeps file order
# regardless of sort direction. Check each batch with one native undo.
for [command, wanted] in [
    ['Sort', ['  x002|x11; x12', "\tx2, x9!"]],
    ['Sort!', ['  x9|x2; x12', "\tx11, x002!"]],
    ['Sort line', ['  x002|x12; x2', "\tx11, x9!"]],
    ['Sort! line', ['  x2|x12; x002', "\tx9, x11!"]],
    ['Sort natural', ['  x2|x002; x9', "\tx11, x12!"]],
    ['Sort! natural', ['  x12|x11; x9', "\tx2, x002!"]],
    ['Sort line natural', ['  x2|x002; x12', "\tx9, x11!"]],
    ['Sort! line natural', ['  x12|x2; x002', "\tx11, x9!"]],
    ['Reverse', ['  x9|x11; x002', "\tx2, x12!"]],
    ['Reverse line', ['  x002|x2; x12', "\tx9, x11!"]],
    ['Rotate', ['  x9|x12; x2', "\tx002, x11!"]],
    ['Rotate -2', ['  x002|x11; x9', "\tx12, x2!"]],
    ['Rotate line', ['  x002|x12; x2', "\tx9, x11!"]],
    ['Rotate line -1', ['  x2|x002; x12', "\tx9, x11!"]],
    ['Rotate line +002', ['  x2|x002; x12', "\tx11, x9!"]],
    ['Rotate 9223372036854775807', ['  x11|x9; x12', "\tx2, x002!"]],
    ['Rotate -9223372036854775808', ['  x11|x9; x12', "\tx2, x002!"]]]
  cursor(3, 7)
  SimpleMultiSearch \m\Cx\d\+
  assert_true(simplemulti#CanReorder())
  assert_true(simplemulti#CanReorder(true))
  g:changes = 0
  execute 'SimpleMulti' .. command
  assert_equal([wanted[0], 'unchanged', wanted[1]], getline(1, '$'), command)
  if wanted[0] ==# SOURCE[0] && wanted[1] ==# SOURCE[2]
    assert_equal(0, g:changes)
    assert_true(simplemulti#CanReorder())
    SimpleMultiClear
    continue
  endif
  assert_equal(1, g:changes, command)
  assert_equal({}, simplemulti#Summary())
  assert_false(simplemulti#CanUndoSelection())
  silent undo
  doautocmd <nomodeline> TextChanged
  assert_equal(SOURCE, getline(1, '$'), command)
endfor
autocmd! User SimpleMultiChanged

# Keep punctuation and ignored fields intact after a per-row refinement.
enew!
setline(1, ['id1,猫,😀,é', 'id2,solo', 'id3,中,,🇨🇳'])
SimpleMultiSearch \m.\+
SimpleMultiExtract! ,
SimpleMultiSlice line 2:
assert_true(simplemulti#Rotate("line\t-1"))
assert_equal(['id1,😀,é,猫', 'id2,solo', 'id3,🇨🇳,,中'], getline(1, '$'))

# Multiple number runs, case, punctuation and integers beyond 64 bits.
enew!
const SMALLER = 'v' .. repeat('9', 80)
const LARGER = 'v1' .. repeat('0', 80)
setline(1, join([LARGER, 'v2x10', 'v_2', 'v00', 'v02x9', SMALLER,
  'v-3', 'v0', 'V2', 'v2x09', 'v10x2', 'v2x2'], ' '))
SimpleMultiSearch \m\S\+
assert_true(simplemulti#Sort('natural'))
assert_equal(join(['V2', 'v-3', 'v00', 'v0', 'v2x2', 'v02x9', 'v2x09',
  'v2x10', 'v10x2', SMALLER, LARGER, 'v_2'], ' '), getline(1))
SimpleMultiSearch \m\S\+
assert_true(simplemulti#Sort('natural', true))
assert_equal(join(['v_2', LARGER, SMALLER, 'v10x2', 'v2x10', 'v02x9',
  'v2x09', 'v2x2', 'v00', 'v0', 'v-3', 'V2'], ' '), getline(1))

# Vim's digit regex can span composing marks and a second digit run.
setline(1, '猫123 猫9️⃣11 猫09️⃣2 猫9️⃣02 猫9')
SimpleMultiSearch \m\S\+
SimpleMultiSort natural
assert_equal('猫9 猫09️⃣2 猫9️⃣02 猫9️⃣11 猫123', getline(1))

# Normal-mode counts rotate in either direction.
enew!
setline(1, 'a b c d')
SimpleMultiSearch \k
feedkeys("3\<Plug>(simplemulti-rotate-right)", 'xt')
assert_equal('b c d a', getline(1))
SimpleMultiSearch \k
feedkeys("2\<Plug>(simplemulti-rotate-left)", 'xt')
assert_equal('d a b c', getline(1))

# A rotation of adjacent unequal selections can leave identical bytes.
enew!
setline(1, 'aaa')
assert_true(simplemulti#SelectRanges([
  {lnum: 1, col: 2, length: 2}, {lnum: 1, col: 1, length: 1}]))
var snapshot = simplemulti#SelectionSnapshot()
var tick = b:changedtick
assert_false(simplemulti#Reverse())
assert_false(simplemulti#Rotate())
assert_false(simplemulti#Transform('reverse'))
assert_false(simplemulti#Sort('', true))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
assert_equal(tick, b:changedtick)

# Invalid options, counts, complete rotations, stable ties and unavailable
# edits must preserve text, selection history and the undo sequence.
enew!
setline(1, 'x02 x2 x002')
SimpleMultiSearch \m\S\+
snapshot = simplemulti#SelectionSnapshot()
tick = b:changedtick
var seq = undotree().seq_cur
assert_false(simplemulti#Sort('natural'))
assert_false(simplemulti#Sort('line natural', true))
for bad in ['LINE', 'natural line', 'line line', 'line extra', "line\n", '1|let g:injected = 1']
  assert_false(simplemulti#Sort(bad), bad)
  assert_false(simplemulti#Reverse(bad), bad)
  assert_false(simplemulti#Rotate(bad), bad)
endfor
for count in ['0', '-0', '3', 'line -006', '0x10', '3.1', '+', '++1',
    '1 2', '2 line', '9223372036854775808', 'line -9223372036854775809']
  assert_false(simplemulti#Rotate(count), count)
endfor
SimpleMultiRotate 1|let g:injected = 1
assert_false(exists('g:injected'))
setlocal readonly
assert_false(simplemulti#CanReorder())
assert_false(simplemulti#Rotate())
setlocal noreadonly nomodifiable
assert_false(simplemulti#Reverse())
setlocal modifiable undolevels=-1
assert_false(simplemulti#Sort())
setlocal undolevels=1000
g:simplemulti_max_selections = 2
assert_false(simplemulti#CanReorder(true))
assert_false(simplemulti#Reverse('line'))
g:simplemulti_max_selections = 1000
assert_true(simplemulti#CanUndoSelection())
assert_equal('x02 x2 x002', getline(1))
assert_equal(snapshot, simplemulti#SelectionSnapshot())
assert_equal(tick, b:changedtick)
assert_equal(seq, undotree().seq_cur)

# Eligibility requires at least one nontrivial group and no empty cursor.
enew!
setline(1, ['one', 'two'])
SimpleMultiSearch \m\k\+
assert_true(simplemulti#CanReorder())
assert_false(simplemulti#CanReorder(true))
assert_false(simplemulti#Reverse('line'))
assert_true(simplemulti#Reverse())
assert_equal(['two', 'one'], getline(1, '$'))
enew!
setline(1, ['one one', 'one'])
cursor(1, 5)
simplemulti#SelectNext(2)
assert_equal([1, 2, 1], mapnew(simplemulti#GetState().items, (_, item) => item.lnum))
assert_true(simplemulti#CanReorder(true))
assert_false(simplemulti#Rotate('line'))
enew!
setline(1, ['one one', 'two'])
cursor(1, 1)
SimpleMultiNext
SimpleMultiBelow
snapshot = simplemulti#SelectionSnapshot()
assert_equal(3, len(snapshot.items))
assert_false(simplemulti#CanReorder())
assert_false(simplemulti#CanReorder(true))
assert_false(simplemulti#Rotate())
assert_equal(snapshot, simplemulti#SelectionSnapshot())
SimpleMultiClear
SimpleMultiSearch \m\k\+
setline(2, 'stale')
assert_false(simplemulti#CanReorder())
assert_false(simplemulti#Sort())
assert_equal(['one one', 'stale'], getline(1, '$'))
assert_equal('keep', getreg('"'))
assert_equal('original', @/)

if !empty(v:errors)
  writefile(v:errors, '/dev/stderr')
  cquit
endif
qall!
