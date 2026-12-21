package main

import (
	"math"
	"strings"
	"testing"
	"time"
)

// meaningOf is a stand-in embedder: a few directions, each pulled by words that mean the thing, so
// two texts can be close and share none.
func meaningOf(model string) embedFunc {
	about := [][]string{{"sea", "swim", "beach", "waves"}, {"database", "postgres", "store data", "sqlite"}, {"kiln", "glaze", "pottery"}, {"release", "ship", "deploy"}}
	return func(texts []string, _ time.Duration) ([][]float32, string) {
		if model == "" {
			return nil, ""
		}
		out := make([][]float32, len(texts))
		for i, t := range texts {
			v, low := make([]float32, len(about)+1), strings.ToLower(t)
			v[len(about)] = 0.1
			for d, ws := range about {
				for _, w := range ws {
					if strings.Contains(low, w) {
						v[d]++
					}
				}
			}
			out[i] = v
		}
		return out, model
	}
}

func TestAVectorInABytePerNumber(t *testing.T) {
	a, b := make([]float32, 768), make([]float32, 768)
	for i := range a {
		a[i] = float32(math.Sin(float64(i) * 1.7))
		b[i] = a[i] + float32(math.Cos(float64(i)*0.9))*0.8
	}
	var d, na, nb float64
	for i := range a {
		d, na, nb = d+float64(a[i]*b[i]), na+float64(a[i]*a[i]), nb+float64(b[i]*b[i])
	}
	want := d / math.Sqrt(na*nb)
	got, ok := closeness(a, packVec(b))
	if !ok || math.Abs(got-want) > 0.002 {
		t.Fatalf("%v, want %v", got, want)
	}
	if n := len(packVec(b)); n != 1024 {
		t.Fatalf("%d characters", n)
	}
	for _, bad := range []string{"", "!!", packVec(b[:700]), packVec(make([]float32, 768))} {
		if _, ok := closeness(a, bad); ok {
			t.Errorf("%.10q was compared", bad)
		}
	}
}

func TestTwoOrdersPutTogether(t *testing.T) {
	c := func(ids ...int64) (out []memCand) {
		for _, id := range ids {
			out = append(out, memCand{id: id})
		}
		return out
	}
	order := func(cs []memCand) (ids []int64) {
		for _, x := range cs {
			ids = append(ids, x.id)
		}
		return ids
	}
	same := func(a, b []int64) bool {
		if len(a) != len(b) {
			return false
		}
		for i := range a {
			if a[i] != b[i] {
				return false
			}
		}
		return true
	}
	for _, x := range []struct {
		words, meaning []memCand
		want           []int64
	}{
		{c(1, 2, 3), nil, []int64{1, 2, 3}},        // the embedder down: the words' own order
		{nil, c(7, 8), []int64{7, 8}},              // no word in common
		{c(1, 2, 3), c(9), []int64{1, 9, 2, 3}},    // the best of each before the middle of either
		{c(1, 2, 3), c(3, 9), []int64{3, 1, 2, 9}}, // found both ways leads
		{c(1, 2), c(1, 2), []int64{1, 2}},          // and nothing twice
	} {
		if got := order(fuseMemories(x.words, x.meaning)); !same(got, x.want) {
			t.Errorf("%v, want %v", got, x.want)
		}
	}
}

func TestWhatCountsAsClose(t *testing.T) {
	few := []near{{id: 1, sim: 0.7}, {id: 2, sim: 0.39}}
	if f := closeFloor(few); f != meaningFloor || len(closest(few, f, 8)) != 1 {
		t.Fatal(f)
	}
	// a question that is a little close to everything: only what stands out counts
	var vague []near
	for i := 0; i < 100; i++ {
		vague = append(vague, near{id: int64(i), sim: 0.45 + float64(i%5)*0.01})
	}
	vague = append([]near{{id: 500, sim: 0.8}}, vague...)
	if got := closest(vague, closeFloor(vague), 8); len(got) != 1 || got[0].id != 500 {
		t.Fatalf("%v", got)
	}
}
