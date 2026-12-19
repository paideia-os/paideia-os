# The user images build.sh embeds in kernel .rodata, where src/kernel/boot/witness/bin_seeds.pdx
# seeds them into tmpfs. Page-aligned so the seed copies whole pages. Assembled from the repository
# root, after tools/build/build-user.sh and the satellite step have written build/user.
.section .rodata.userbin, "a", @progbits
.balign 4096
.global _shell_bin_start
_shell_bin_start:
.incbin "build/user/shell.elf"
.global _shell_bin_end
_shell_bin_end:
.balign 4096
.global _init_bin_start
_init_bin_start:
.incbin "build/user/init.elf"
.global _init_bin_end
_init_bin_end:
.balign 4096
.global _child_hello_bin_start
_child_hello_bin_start:
.incbin "build/user/child_hello.elf"
.global _child_hello_bin_end
_child_hello_bin_end:
.balign 4096
.global _true_bin_start
_true_bin_start:
.incbin "build/user/true.elf"
.global _true_bin_end
_true_bin_end:
.balign 4096
.global _compositor_selftest_bin_start
_compositor_selftest_bin_start:
.incbin "build/user/compositor_selftest.elf"
.global _compositor_selftest_bin_end
_compositor_selftest_bin_end:
.balign 4096
.global _echo_server_bin_start
_echo_server_bin_start:
.incbin "build/user/echo_server.elf"
.global _echo_server_bin_end
_echo_server_bin_end:
.balign 4096
.global _echo_client_bin_start
_echo_client_bin_start:
.incbin "build/user/echo_client.elf"
.global _echo_client_bin_end
_echo_client_bin_end:
.balign 4096
.global _acpi_supervisor_bin_start
_acpi_supervisor_bin_start:
.incbin "build/user/acpi_supervisor.elf"
.global _acpi_supervisor_bin_end
_acpi_supervisor_bin_end:
.balign 4096
.global _audio_supervisor_bin_start
_audio_supervisor_bin_start:
.incbin "build/user/audio_supervisor.elf"
.global _audio_supervisor_bin_end
_audio_supervisor_bin_end:
.balign 4096
.global _elevate_broker_daemon_bin_start
_elevate_broker_daemon_bin_start:
.incbin "build/user/elevate_broker_daemon.elf"
.global _elevate_broker_daemon_bin_end
_elevate_broker_daemon_bin_end:
.balign 4096
.global _keyd_bin_start
_keyd_bin_start:
.incbin "build/user/keyd.elf"
.global _keyd_bin_end
_keyd_bin_end:
.balign 4096
.global _ls_bin_start
_ls_bin_start:
.incbin "build/user/ls.elf"
.global _ls_bin_end
_ls_bin_end:
.balign 4096
.global _cat_bin_start
_cat_bin_start:
.incbin "build/user/cat.elf"
.global _cat_bin_end
_cat_bin_end:
.balign 4096
.global _ps_bin_start
_ps_bin_start:
.incbin "build/user/ps.elf"
.global _ps_bin_end
_ps_bin_end:
.balign 4096
.global _rm_bin_start
_rm_bin_start:
.incbin "build/user/rm.elf"
.global _rm_bin_end
_rm_bin_end:
.balign 4096
.global _mv_bin_start
_mv_bin_start:
.incbin "build/user/mv.elf"
.global _mv_bin_end
_mv_bin_end:
.balign 4096
.global _cp_bin_start
_cp_bin_start:
.incbin "build/user/cp.elf"
.global _cp_bin_end
_cp_bin_end:
.balign 4096
.global _mkdir_bin_start
_mkdir_bin_start:
.incbin "build/user/mkdir.elf"
.global _mkdir_bin_end
_mkdir_bin_end:
.balign 4096
.global _touch_bin_start
_touch_bin_start:
.incbin "build/user/touch.elf"
.global _touch_bin_end
_touch_bin_end:
.balign 4096
.global _dmesg_bin_start
_dmesg_bin_start:
.incbin "build/user/dmesg.elf"
.global _dmesg_bin_end
_dmesg_bin_end:
.balign 4096
.global _mkfs_pdxfs_bin_start
_mkfs_pdxfs_bin_start:
.incbin "build/user/mkfs.pdxfs.elf"
.global _mkfs_pdxfs_bin_end
_mkfs_pdxfs_bin_end:
.balign 4096
.global _mount_pdxfs_bin_start
_mount_pdxfs_bin_start:
.incbin "build/user/mount.pdxfs.elf"
.global _mount_pdxfs_bin_end
_mount_pdxfs_bin_end:
.balign 4096
.global _umount_pdxfs_bin_start
_umount_pdxfs_bin_start:
.incbin "build/user/umount.pdxfs.elf"
.global _umount_pdxfs_bin_end
_umount_pdxfs_bin_end:
.balign 4096
.global _cspace_probe_bin_start
_cspace_probe_bin_start:
.incbin "build/user/cspace_probe.elf"
.global _cspace_probe_bin_end
_cspace_probe_bin_end:
.balign 4096
