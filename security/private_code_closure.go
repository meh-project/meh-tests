// private_code_closure inventories dependencies, not constant-time acceptance.
// References through constant tables are followed as well as direct calls.
package main

import (
	"bufio"
	"fmt"
	"os"
	"regexp"
	"sort"
	"strings"
)

type node struct {
	function                                          bool
	refs                                              map[string]bool
	branches, selects, addresses, divisions, indirect int
}

var symbol = regexp.MustCompile(`@(?:"[^"]+"|[-a-zA-Z$._0-9]+)`)
var indirectCall = regexp.MustCompile(`\b(call|invoke)\b[^@]*%[-a-zA-Z$._0-9]+\(`)
var division = regexp.MustCompile(`\b(sdiv|udiv|srem|urem)\b`)

func main() {
	if len(os.Args) != 2 {
		fmt.Fprintln(os.Stderr, "usage: private_code_closure optimised.ll")
		os.Exit(2)
	}
	f, err := os.Open(os.Args[1])
	if err != nil {
		panic(err)
	}
	defer f.Close()
	nodes := map[string]*node{}
	current := ""
	s := bufio.NewScanner(f)
	s.Buffer(make([]byte, 4096), 4*1024*1024)
	for s.Scan() {
		line := s.Text()
		if strings.HasPrefix(line, "define ") || strings.HasPrefix(line, "@") {
			current = symbol.FindString(line)
			if current == "" {
				continue
			}
			nodes[current] = &node{function: strings.HasPrefix(line, "define "), refs: map[string]bool{}}
		}
		if current == "" {
			continue
		}
		n := nodes[current]
		for _, ref := range symbol.FindAllString(line, -1) {
			if ref != current {
				n.refs[ref] = true
			}
		}
		if strings.Contains(line, "br i1 ") || strings.Contains(line, "switch ") {
			n.branches++
		}
		if strings.Contains(line, "select ") {
			n.selects++
		}
		if strings.Contains(line, "getelementptr ") {
			n.addresses++
		}
		if division.MatchString(line) {
			n.divisions++
		}
		if indirectCall.MatchString(line) {
			n.indirect++
		}
		if line == "}" || !n.function {
			current = ""
		}
	}
	if err := s.Err(); err != nil {
		panic(err)
	}
	roots := []string{
		"@mehfn.crypto.RSASignSHA256",
		"@mehfn.crypto.RSASignSHA384",
		"@mehfn.crypto.RSASignSHA512",
		"@mehfn.crypto.RSASignPSSSHA256WithSalt",
		"@mehfn.crypto.RSASignPSSWithSalt",
		"@mehfn.crypto.ECDSASignSHA256",
		"@mehfn.crypto.rsaPrivateOperation",
		"@mehfn.crypto.ecdsaPrivateSign",
		"@mehfn.crypto.Ed25519Sign",
		"@mehfn.crypto.MLDSA44SignInternal",
		"@mehfn.crypto.MLDSA44SignWithContext",
		"@mehfn.crypto.MLDSA65SignInternal",
		"@mehfn.crypto.MLDSA65SignWithContext",
		"@mehfn.crypto.MLDSA87SignInternal",
		"@mehfn.crypto.MLDSA87SignWithContext",
		"@mehfn.crypto.MLKEM768Decapsulate",
		"@mehfn.crypto.MLKEM1024Decapsulate",
		"@mehfn.crypto.p256PrivateMultiply",
		"@mehfn.crypto.edPrivateMultiply",
		// Guard-page growth is an implicit native signal callback, not an IR call.
		"@mehfn.coroStackGrowthSignal",
	}
	seen := map[string]bool{}
	var visit func(string)
	visit = func(name string) {
		if seen[name] {
			return
		}
		seen[name] = true
		// The native stack-growth shim calls back into generated Meh code.
		// Keep it visible even though that edge is absent from the LLVM module.
		if name == "@meh_morestack" {
			visit("@mehfn.coroMorestack")
		}
		if n := nodes[name]; n != nil {
			for ref := range n.refs {
				visit(ref)
			}
		}
	}
	for _, root := range roots {
		if nodes[root] == nil {
			panic("missing review root: " + root)
		}
		visit(root)
	}
	names := make([]string, 0, len(seen))
	for name := range seen {
		names = append(names, name)
	}
	sort.Strings(names)
	fmt.Println("symbol\tkind\tbranches\tselects\taddresses\tdivisions\tindirect_calls\treferences")
	for _, name := range names {
		n := nodes[name]
		if n == nil {
			fmt.Printf("%s\texternal\t0\t0\t0\t0\t0\t\n", name)
			continue
		}
		if !n.function {
			continue
		}
		refs := make([]string, 0, len(n.refs))
		for ref := range n.refs {
			refs = append(refs, ref)
		}
		sort.Strings(refs)
		fmt.Printf("%s\tfunction\t%d\t%d\t%d\t%d\t%d\t%s\n", name, n.branches, n.selects, n.addresses, n.divisions, n.indirect, strings.Join(refs, ","))
	}
}
