package oracled

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// a fake llama-server whose --help lists the given flags, the way the real one prints them
func fakeHelpBin(t *testing.T, flags ...string) string {
	t.Helper()
	bin := filepath.Join(t.TempDir(), "llama-server")
	var b strings.Builder
	b.WriteString("#!/bin/sh\n[ \"$1\" = --help ] || exit 2\ncat <<'EOF'\n----- common params -----\n\n")
	for _, f := range flags {
		b.WriteString("-x,    " + f + " N                    some words about it\n")
	}
	b.WriteString("EOF\nexit 0\n")
	if err := os.WriteFile(bin, []byte(b.String()), 0o755); err != nil {
		t.Fatal(err)
	}
	return bin
}

func TestMemoryArgsAddsWhatTheBuildKnows(t *testing.T) {
	bin := fakeHelpBin(t, "--cache-ram", "--ctx-checkpoints", "--kv-unified")
	extra := []string{"--threads", "4", "-c", "65536", "--parallel", "4"}
	add, skipped := memoryArgs(bin, extra)
	if got := strings.Join(add, " "); got != "--cache-ram 1024 --ctx-checkpoints 2 --kv-unified" {
		t.Fatalf("added %q", got)
	}
	if len(skipped) != 0 {
		t.Fatalf("skipped %v", skipped)
	}
}

// a flag the binary doesn't know would stop the server from starting
func TestMemoryArgsLeavesOutWhatTheBuildDoesNotKnow(t *testing.T) {
	bin := fakeHelpBin(t, "--ctx-checkpoints")
	add, skipped := memoryArgs(bin, []string{"--parallel", "4"})
	if got := strings.Join(add, " "); got != "--ctx-checkpoints 2" {
		t.Fatalf("added %q", got)
	}
	if got := strings.Join(skipped, " "); got != "--cache-ram --kv-unified" {
		t.Fatalf("skipped %q", got)
	}
}

func TestMemoryArgsConfHasTheLastWord(t *testing.T) {
	bin := fakeHelpBin(t, "--cache-ram", "--ctx-checkpoints", "--kv-unified")
	add, _ := memoryArgs(bin, []string{"--cache-ram", "4096", "--ctx-checkpoints=8", "--no-kv-unified", "--parallel", "4"})
	if len(add) != 0 {
		t.Fatalf("added %v over the conf", add)
	}
}

// one slot gains nothing from a unified cache
func TestMemoryArgsNoUnifiedCacheForOneSlot(t *testing.T) {
	bin := fakeHelpBin(t, "--cache-ram", "--ctx-checkpoints", "--kv-unified")
	for _, extra := range [][]string{nil, {"--parallel", "1"}, {"-np", "4", "-np", "1"}} {
		add, _ := memoryArgs(bin, extra)
		if hasArg(add, "--kv-unified") {
			t.Fatalf("%v: added --kv-unified", extra)
		}
	}
}

// a help it cannot read adds nothing
func TestMemoryArgsUnreadableHelp(t *testing.T) {
	bin := filepath.Join(t.TempDir(), "llama-server")
	if err := os.WriteFile(bin, []byte("#!/bin/sh\nexit 127\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	add, _ := memoryArgs(bin, []string{"--parallel", "4"})
	if len(add) != 0 {
		t.Fatalf("added %v", add)
	}
	if add, _ := memoryArgs(filepath.Join(t.TempDir(), "missing"), nil); len(add) != 0 {
		t.Fatalf("added %v for a missing binary", add)
	}
}

// an engine update is asked again
func TestHelpFlagsAskedAgainAfterAnUpdate(t *testing.T) {
	bin := fakeHelpBin(t, "--ctx-checkpoints")
	if knowsFlag(helpFlags(bin), "--cache-ram") {
		t.Fatal("old build knows --cache-ram")
	}
	newer := fakeHelpBin(t, "--ctx-checkpoints", "--cache-ram")
	data, _ := os.ReadFile(newer)
	if err := os.WriteFile(bin, data, 0o755); err != nil {
		t.Fatal(err)
	}
	later := time.Now().Add(time.Minute)
	_ = os.Chtimes(bin, later, later)
	if !knowsFlag(helpFlags(bin), "--cache-ram") {
		t.Fatal("the updated build was not asked again")
	}
}

func TestKnowsFlagWholeFlagsOnly(t *testing.T) {
	help := "-cram,  --cache-ram-x N   no\n       --kv-unified, -kvu   yes\n"
	if knowsFlag(help, "--cache-ram") {
		t.Fatal("matched a longer flag")
	}
	if !knowsFlag(help, "--kv-unified") {
		t.Fatal("missed --kv-unified")
	}
}

func TestParallelOf(t *testing.T) {
	for _, c := range []struct {
		args []string
		want int
	}{
		{nil, 1},
		{[]string{"--parallel", "4"}, 4},
		{[]string{"--parallel=3"}, 3},
		{[]string{"-np", "4", "--parallel", "2"}, 2},
		{[]string{"--parallel"}, 1},
	} {
		if got := parallelOf(c.args); got != c.want {
			t.Fatalf("%v: %d, want %d", c.args, got, c.want)
		}
	}
}
