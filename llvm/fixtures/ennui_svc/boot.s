	.section .text.boot,"ax"
	.global _start
_start:
	msr daifset, #15
	mrs x0, sctlr_el1
	bic x0, x0, #2
	msr sctlr_el1, x0
	isb
	mrs x0, cpacr_el1
	orr x0, x0, #(3 << 20)
	msr cpacr_el1, x0
	isb
	ldr x0, =vectors
	msr vbar_el1, x0
	ldr x0, =_kernel_stack_top
	mov sp, x0
	ldr x0, =_user_stack_top
	msr sp_el0, x0
	ldr x0, =mehfn.Entry
	msr elr_el1, x0
	msr spsr_el1, xzr
	mov x0, xzr
	eret
	.balign 2048
vectors:
	.rept 8
	.balign 128
	b failed
	.endr
	.balign 128
	b user_svc
	.rept 7
	.balign 128
	b failed
	.endr
user_svc:
	mrs x9, esr_el1
	lsr x9, x9, #26
	cmp x9, #0x15
	b.ne failed
	cmp x8, #6
	b.eq create
	cmp x8, #7
	b.eq map
	cmp x8, #5
	b.eq close
	cmp x8, #0
	b.eq exit
	b failed
create:
	cmp x0, #4096
	b.ne failed
	mov x0, #1
	mov x3, #0
	eret
map:
	cmp x0, #1
	b.ne failed
	cmp x3, #2
	b.ne failed
	ldr x0, =_page
	mov x3, #0
	eret
close:
	cmp x0, #1
	b.ne failed
	mov x0, #0
	mov x3, #0
	eret
exit:
	cmp x0, #42
	b.ne failed
	ldr x9, =_page
	ldr x9, [x9, #32]
	cmp x9, #42
	b.ne failed
	ldr x9, =passed_text
	b print
failed:
	ldr x9, =failed_text
print:
	ldr x10, =0x09000000
1:
	ldrb w11, [x9], #1
	cbz w11, 2f
	strb w11, [x10]
	b 1b
2:
	wfe
	b 2b
passed_text: .asciz "PASS\n"
failed_text: .asciz "FAIL\n"
	.section .note.GNU-stack,"",%progbits
