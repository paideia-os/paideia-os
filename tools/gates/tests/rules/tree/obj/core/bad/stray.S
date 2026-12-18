    .text
    .globl fx_stray
fx_stray:
    outb %al, %dx
    movq fx_shared(%rip), %rax
    ret
