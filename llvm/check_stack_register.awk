# Generated Darwin x86-64 code may read r15, but must never allocate it.
# Native context-switch assembly is deliberately outside this check.
{
	line = $0
	sub(/#.*/, "", line)
	if (line !~ /^[ \t]+[a-z]/) next
	if (line !~ /%r15([bwd])?/) next
	op = $1
	if (op ~ /^(cmp|test|push|bt)[bwlq]?$/) next
	if (line ~ /%r15([bwd])?[ \t]*$/ || op ~ /^xchg/) {
		print "stack-limit register written: " $0 > "/dev/stderr"
		bad = 1
	}
}
END { exit bad }
