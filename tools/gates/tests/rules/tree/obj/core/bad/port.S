    .text
    .globl fx_bad_port
fx_bad_port:
    outb %al, %dx
    ret
