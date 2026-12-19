package oracled

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// HOST MEMORY THE ENGINE HOLDS ON TOP OF THE MODEL.
//
// On 19 Dec 2026 the Gemma llama-server on xyntai held 10.3 GB of RssAnon with the model itself on
// the GPU and nothing in swap. Nothing was leaking: llama-server keeps two capped buffers in host
// RAM. Gemma 4 uses sliding-window attention, and for those layers llama-server saves "context
// checkpoints" so it can roll a conversation back, up to 8 per slot at a couple of hundred MB each,
// so about 5 to 6 GB with --parallel 4. On top of that is the prompt cache, which defaults to 8 GiB
// in builds that have --cache-ram. These caps bring it to about 1.5 to 2 GB, at the cost of
// recomputing a long conversation a little more often after an edit or a regeneration.
//
// And with -c 65536 --parallel 4 every slot gets a quarter of the context (16,384 tokens).
// --kv-unified lets one conversation use the whole context while the other slots are idle.
//
// A flag the binary does not know stops llama-server from starting, so each one is added only when
// the binary's own --help lists it, and never when conf/ghost.oracled.conf's extraArgs already
// says something about it (the conf comes last and is the person's choice).
var memoryDefaults = []struct {
	flag   string
	value  string // "" for a switch
	unless []string
	need   func(extra []string) bool // nil: always wanted
}{
	{flag: "--cache-ram", value: "1024", unless: []string{"--cache-ram", "-cram"}},
	{flag: "--ctx-checkpoints", value: "2", unless: []string{"--ctx-checkpoints", "--swa-checkpoints"}},
	{flag: "--kv-unified", unless: []string{"--kv-unified", "-kvu", "--no-kv-unified", "-no-kvu"}, need: func(extra []string) bool {
		return parallelOf(extra) > 1
	}},
}

// memoryArgs: the memory flags to add for this binary and this conf, and what was left out and why
// (for the log). Asks the binary's --help once per binary file (helpFlags caches it).
func memoryArgs(bin string, extra []string) (add []string, skipped []string) {
	help := helpFlags(bin)
	for _, d := range memoryDefaults {
		if mentions(extra, d.unless) {
			continue // the conf decides
		}
		if d.need != nil && !d.need(extra) {
			continue
		}
		if help == "" || !knowsFlag(help, d.flag) {
			skipped = append(skipped, d.flag)
			continue
		}
		add = append(add, d.flag)
		if d.value != "" {
			add = append(add, d.value)
		}
	}
	return add, skipped
}

// mentions: any of the flags appears in args, alone or as flag=value.
func mentions(args, flags []string) bool {
	for _, a := range args {
		for _, f := range flags {
			if a == f || strings.HasPrefix(a, f+"=") {
				return true
			}
		}
	}
	return false
}

// parallelOf: the --parallel (-np) value in args, the last one winning the way llama's parser
// does; 1 when it is not there (llama-server's own default picks its slots itself, and a single
// slot gains nothing from a unified cache).
func parallelOf(args []string) int {
	n := 1
	for i, a := range args {
		v := ""
		switch {
		case (a == "--parallel" || a == "-np") && i+1 < len(args):
			v = args[i+1]
		case strings.HasPrefix(a, "--parallel="):
			v = strings.TrimPrefix(a, "--parallel=")
		default:
			continue
		}
		if p, err := strconv.Atoi(v); err == nil {
			n = p
		}
	}
	return n
}

// knowsFlag: the help text lists the flag as a flag (followed by a space, a comma or the end of the
// line), so --cache-ram is not found in --cache-ram-something.
func knowsFlag(help, flag string) bool {
	for rest := help; ; {
		i := strings.Index(rest, flag)
		if i < 0 {
			return false
		}
		end := i + len(flag)
		before := i == 0 || strings.ContainsRune(" \t\n,", rune(rest[i-1]))
		after := end == len(rest) || strings.ContainsRune(" \t\n,=", rune(rest[end]))
		if before && after {
			return true
		}
		rest = rest[end:]
	}
}

var helpCache struct {
	sync.Mutex
	key  string
	text string
}

// helpFlags: llama-server --help for this binary, cached by path, size and modification time, so an
// engine update is asked again. Run from the binary's own folder with that folder on
// LD_LIBRARY_PATH: a build that ships its libraries beside it prints nothing at all when run from
// anywhere else. "" when it could not be read, and then no flag is added.
func helpFlags(bin string) string {
	fi, err := os.Stat(bin)
	if err != nil {
		return ""
	}
	key := bin + "|" + strconv.FormatInt(fi.Size(), 10) + "|" + fi.ModTime().String()
	helpCache.Lock()
	defer helpCache.Unlock()
	if helpCache.key == key {
		return helpCache.text
	}
	ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
	defer cancel()
	dir := filepath.Dir(bin)
	cmd := exec.CommandContext(ctx, bin, "--help")
	cmd.Dir = dir
	lib := dir
	if old := os.Getenv("LD_LIBRARY_PATH"); old != "" {
		lib += ":" + old
	}
	cmd.Env = append(os.Environ(), "LD_LIBRARY_PATH="+lib)
	out, _ := cmd.CombinedOutput() // some builds exit non-zero after printing the help
	helpCache.key, helpCache.text = key, string(out)
	return helpCache.text
}
