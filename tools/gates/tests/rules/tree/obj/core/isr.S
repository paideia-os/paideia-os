    .text
    .globl fx_isr
fx_isr:
    call fx_leaf_a
    call fx_leaf_b
    ret
