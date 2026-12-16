// The reference for softfloat_test.fc: the same operands, computed by the processor.
// Run it on amd64 with `go run scripts/softfloat_ref.go` and copy the sums into the test.
package main

import (
	"fmt"
	"math"
)

const top = 1 << 63

var state uint64

func next() uint64 {
	state ^= state << 13
	state ^= state >> 7
	state ^= state << 17
	return state * 0x2545F4914F6CDD1D
}

// pattern gives any number, and often one at an edge: special exponents, few bits set.
func pattern(wide bool, near uint64) uint64 {
	f, most, size := uint64(23), uint64(255), uint64(31)
	if wide {
		f, most, size = 52, 2047, 63
	}
	r := next()
	m := next() & (1<<f - 1)
	e := next() & most
	switch r & 7 {
	case 0:
		e = 0
	case 1:
		e = most
		if r&8 != 0 {
			m = 0
		}
	case 2:
		m = 0
	case 3:
		m = (1<<f - 1) ^ (1 << (r >> 8 % 20))
	case 4: // close to the other operand
		e = (near>>f + (r>>8)&3 - 1) & most
	case 5:
		e = most/2 + (r>>8)&127 - 40
	case 6:
		m, e = 0, (r>>8)&1
	}
	return (r >> 63 << size) | e<<f | m
}

var sum uint64

func add(v uint64) { sum = (sum ^ v) * 0x100000001B3; sum ^= sum >> 29 }
func add64(v float64) {
	if v != v {
		add(1)
	} else {
		add(math.Float64bits(v))
	}
}
func add32(v float32) {
	if v != v {
		add(1)
	} else {
		add(uint64(math.Float32bits(v)))
	}
}
func yes(b bool) {
	if b {
		add(2)
	} else {
		add(3)
	}
}

func main() {
	state = 88172645463325252
	for i := 0; i < 300000; i++ {
		p := pattern(true, 0)
		q := pattern(true, p)
		a, b := math.Float64frombits(p), math.Float64frombits(q)
		add64(a + b)
		add64(a - b)
		add64(a * b)
		add64(a / b)
		yes(a == b)
		yes(a < b)
		yes(a <= b)
		add32(float32(a))
		add(uint64(int64(a)))
		add(uint64(int64(int32(a))))
		n := next() >> (next() & 63)
		add64(float64(int64(n)))
		add32(float32(int64(n)))
	}
	fmt.Printf("%#x\n", sum)
	sum = 0
	for i := 0; i < 300000; i++ {
		p := pattern(false, 0)
		q := pattern(false, p)
		a, b := math.Float32frombits(uint32(p)), math.Float32frombits(uint32(q))
		add32(a + b)
		add32(a - b)
		add32(a * b)
		add32(a / b)
		yes(a == b)
		yes(a < b)
		yes(a <= b)
		add64(float64(a))
		add(uint64(int64(a)))
		add(uint64(int64(int32(a))))
	}
	fmt.Printf("%#x\n", sum)
	programs()
}

// programs computes the functions of highmir/floats/floats.fc for their inputs.
func programs() {
	b := math.Float64bits
	f := math.Float64frombits
	ar := func(x, y int64) uint64 {
		a, c := float64(x), float64(y)
		q := a / c
		m := q * q
		m = m + 0.1
		return b(m - c)
	}
	fmt.Printf("arith %#x %#x %#x %#x\n", ar(7, 3), ar(1, 3), ar(5, 0), ar(0, 0))
	si := func(x, y int64) uint32 {
		a, c := float32(x), float32(y)
		m := (a + c)
		m = m * 0.5
		d := m / c
		return math.Float32bits(d - a)
	}
	fmt.Printf("single %#x %#x %#x %#x\n", si(3, 7), si(16777217, 3), si(1<<62, -1), si(0, 0))
	na := func(x, y uint64) uint64 { a, c := f(x), f(y); m := (a - c); m = m * c; return b(float64(float32(m))) }
	fmt.Printf("nan %#x %#x %#x %#x\n", na(0x7ff0000000000000, 0x7ff0000000000000), na(0x7ff4000000000000, 0x3ff0000000000000), na(0x3ff0000000000000, 0xfff8000012345678), na(0x4008000000000000, 0x3ff0000000000001))
	ti := func(x uint64) int64 { a := f(x); return int64(a) ^ int64(int32(a)) }
	fmt.Printf("toint %#x %#x %#x %#x\n", uint64(ti(0xC01E000000000000)), uint64(ti(0x7ff8000000000000)), uint64(ti(0x41E0000000000000)), uint64(ti(0xfff0000000000000)))
	se := func(n int) uint64 {
		s, k := 0.0, 1.0
		for i := 0; i < n; i++ {
			s += 1 / k
			k++
		}
		return b(s - float64(float32(s)))
	}
	fmt.Printf("series %#x %#x %#x\n", se(10), se(100), se(3))
}
