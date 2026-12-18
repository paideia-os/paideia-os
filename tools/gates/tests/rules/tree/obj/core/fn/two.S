    .text
    .globl fx_fn_port
fx_fn_port:
    inb %dx, %al
    ret
    .globl fx_fn_quiet
fx_fn_quiet:
    ret
    .globl fx_fn_stray
fx_fn_stray:
    outb %al, %dx
    ret
