# keyd_entropy_fill(out, qwords) -> 0, or 1 when the CPU offers neither RDSEED nor RDRAND or both
# keep failing. Assembly because paideia-as does not encode either instruction yet (U1605).
# RDSEED first: its output is the conditioned entropy source, not a DRBG (Intel DRNG guide 5.2.2);
# RDRAND, with the guide's ten retries, only when RDSEED is absent or exhausted.
	.text
	.globl keyd_entropy_fill
	.type keyd_entropy_fill, @function
keyd_entropy_fill:
	push %rbx
	mov %rdi, %r8
	mov %rsi, %r9
	xor %eax, %eax
	cpuid
	xor %r10d, %r10d
	cmp $7, %eax
	jb 1f
	mov $7, %eax
	xor %ecx, %ecx
	cpuid
	mov %ebx, %r10d                 # leaf 7 EBX bit 18: RDSEED
1:	mov $1, %eax
	xor %ecx, %ecx
	cpuid
	mov %ecx, %r11d                 # leaf 1 ECX bit 30: RDRAND
	bt $18, %r10d
	jnc .Lkeyd_rand
.Lkeyd_seed:
	test %r9, %r9
	jz .Lkeyd_ok
	mov $100, %ecx
2:	rdseed %rax
	jc 3f
	pause
	dec %ecx
	jnz 2b
	jmp .Lkeyd_rand
3:	mov %rax, (%r8)
	add $8, %r8
	dec %r9
	jmp .Lkeyd_seed
.Lkeyd_rand:
	bt $30, %r11d
	jnc .Lkeyd_fail
.Lkeyd_rand_next:
	test %r9, %r9
	jz .Lkeyd_ok
	mov $10, %ecx
4:	rdrand %rax
	jc 5f
	dec %ecx
	jnz 4b
	jmp .Lkeyd_fail
5:	mov %rax, (%r8)
	add $8, %r8
	dec %r9
	jmp .Lkeyd_rand_next
.Lkeyd_ok:
	xor %eax, %eax
	jmp .Lkeyd_out
.Lkeyd_fail:
	mov $1, %eax
.Lkeyd_out:
	xor %edx, %edx
	pop %rbx
	ret
	.size keyd_entropy_fill, . - keyd_entropy_fill
	.section .note.GNU-stack,"",@progbits
