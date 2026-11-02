ENTRY(_start)
SECTIONS
{
	. = 0x40080000;
	.text : { KEEP(*(.text.boot)) *(.text*) }
	.rodata : { *(.rodata*) }
	.data : { *(.data*) }
	.bss (NOLOAD) : {
		*(.bss*) *(COMMON)
		. = ALIGN(4096);
		_page = .; . += 4096;
		. = ALIGN(16);
		. += 16384; _user_stack_top = .;
		. += 16384; _kernel_stack_top = .;
	}
	/DISCARD/ : { *(.eh_frame*) *(.comment*) *(.note*) }
}
