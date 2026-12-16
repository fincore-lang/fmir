// Go versions of the High-MIR samples in samples.fc, for stage A8.
// The program reads the lines of `fmir samples` and compares each result:
//
//	fmir samples | go run a1_samples.go
//
// A failed contract, an overflow with the trap rule and an index out of range are panics.
package main

import (
	"bufio"
	"fmt"
	"os"
)

func require(ok bool) {
	if !ok {
		panic("contract")
	}
}

func low3(a, _ uint8) uint8 { require(a < 8); return addTrap(a, 8) }

func toLow3(a, _ uint8) uint8 { require(a < 8); return a }

func minU8(a, b uint8) uint8 {
	if a < b {
		return a
	}
	return b
}

func minSub(a, b uint8) uint8 {
	if !(a <= b) {
		return subTrap(a, subTrap(a, b))
	}
	return a
}

func maxU8(a, b uint8) uint8 {
	if minU8(a, b) == a {
		return b
	}
	return a
}

func sizeClass(a, _ uint8) uint8 {
	if a < 16 {
		if a == 0 {
			return 0
		}
		return 1
	}
	if 128 <= a {
		return 3
	}
	return 2
}

func clamp10(a, b uint8) uint8 { return minU8(maxU8(a, 10), b) }
func addWrap(a, b uint8) uint8 { return a + b }
func subWrap(a, b uint8) uint8 { return a - b }
func mulWrap(a, b uint8) uint8 { return a * b }
func addTrap(a, b uint8) uint8 { require(int(a)+int(b) <= 255); return a + b }
func subTrap(a, b uint8) uint8 { require(a >= b); return a - b }
func mulTrap(a, b uint8) uint8 { require(int(a)*int(b) <= 255); return a * b }

func swapDiff(a, b uint8) uint8 {
	var t [2]uint8
	t[0] = b
	t[1] = a
	return t[0] - t[1]
}

func oneHot(a, b uint8) uint8 {
	var t [4]uint8
	t[a] = 9
	return t[b]
}

func distanceTo(a, b uint8) uint8 {
	require(b <= a)
	r := a - b
	require(r <= a)
	return r
}

func inWindow(a, b uint8) uint8 {
	end := b + 16
	return bit((b <= a && a < end) || (b <= a && end < b))
}

func mustDiffer(a, b uint8) uint8 { require(b != a && b != 0); return b }

func maxEven(a, b uint8) uint8 {
	t := [1]uint8{a}
	if a < b {
		t[0] = b
	}
	r := a
	if a < b {
		r = t[0]
	}
	require(a <= r && r != 100)
	return r
}

func triangle(a, _ uint8) uint8 {
	require(a <= 20)
	if a == 0 {
		return 0
	}
	return addTrap(triangle(a-1, 0), a)
}

func flags(a, b uint8) uint8 {
	self := a != 0
	var t [3]bool
	t[b] = self
	r := (t[2] != true) == self
	require(r == self || r)
	return bit(r)
}

func bit(b bool) uint8 {
	if b {
		return 1
	}
	return 0
}

var table = map[string]func(a, b uint8) uint8{
	"min": minU8, "min_sub": minSub, "low3": low3, "to_low3": toLow3, "size_class": sizeClass,
	"clamp10": clamp10, "add_wrap": addWrap, "add_trap": addTrap, "sub_wrap": subWrap,
	"sub_trap": subTrap, "mul_wrap": mulWrap, "mul_trap": mulTrap, "swap_diff": swapDiff,
	"one_hot": oneHot, "distance_to": distanceTo, "in_window": inWindow,
	"must_differ": mustDiffer, "max_even": maxEven, "triangle": triangle, "flags": flags,
}

func run(f func(a, b uint8) uint8, a, b uint8) (out string) {
	defer func() {
		if recover() != nil {
			out = "trap"
		}
	}()
	return fmt.Sprint(f(a, b))
}

func main() {
	cases, bad := 0, 0
	seen := map[string]bool{}
	in := bufio.NewScanner(os.Stdin)
	for in.Scan() {
		var name, want string
		var a, b uint8
		if _, err := fmt.Sscan(in.Text(), &name, &a, &b, &want); err != nil || table[name] == nil {
			fmt.Println("bad line:", in.Text())
			bad++
			continue
		}
		cases++
		seen[name] = true
		if got := run(table[name], a, b); got != want {
			fmt.Println(name, a, b, "want", want, "got", got)
			bad++
		}
	}
	fmt.Println("samples:", len(seen), "cases:", cases, "failed:", bad)
	if bad != 0 || len(seen) != len(table) {
		os.Exit(1)
	}
}
