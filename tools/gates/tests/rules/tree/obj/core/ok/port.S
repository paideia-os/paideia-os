    .text
    .globl fx_port
fx_port:
    inb %dx, %al
    movq fx_state(%rip), %rax
    movq fx_shared(%rip), %rax
    ret
