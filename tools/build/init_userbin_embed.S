# The tools init.elf embeds for src/user/rootfs_seed.pdx to write into /bin. 8-byte aligned: the
# seed reads them byte by byte, so page alignment would only pad init.elf. Assembled from the
# repository root after build-user.sh links the embedded ELFs (the IMAGES order).
.section .rodata.initbin, "a", @progbits

.balign 8
.global _init_ls_bin_start
_init_ls_bin_start:
.incbin "build/user/ls.elf"
.global _init_ls_bin_end
_init_ls_bin_end:

.balign 8
.global _init_cat_bin_start
_init_cat_bin_start:
.incbin "build/user/cat.elf"
.global _init_cat_bin_end
_init_cat_bin_end:

.balign 8
.global _init_ps_bin_start
_init_ps_bin_start:
.incbin "build/user/ps.elf"
.global _init_ps_bin_end
_init_ps_bin_end:

.balign 8
.global _init_pdx_produce_bin_start
_init_pdx_produce_bin_start:
.incbin "build/user/pdx_produce.elf"
.global _init_pdx_produce_bin_end
_init_pdx_produce_bin_end:

.balign 8
.global _init_pdx_consume_bin_start
_init_pdx_consume_bin_start:
.incbin "build/user/pdx_consume.elf"
.global _init_pdx_consume_bin_end
_init_pdx_consume_bin_end:

.balign 8
.global _init_kprobe_bin_start
_init_kprobe_bin_start:
.incbin "build/user/kprobe.elf"
.global _init_kprobe_bin_end
_init_kprobe_bin_end:
