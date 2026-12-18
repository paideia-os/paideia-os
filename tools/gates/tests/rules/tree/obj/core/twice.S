    .text
    .globl fx_twice
fx_twice:
    call fx_leaf_a
    call fx_leaf_a
    ret
