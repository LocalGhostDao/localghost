package secd

import (
	"encoding/json"
	"strings"
	"testing"
	"time"
)

func TestAnchorSourceRow(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	read := func(j string) map[string]any {
		var m map[string]any
		if err := json.Unmarshal([]byte(j), &m); err != nil {
			t.Fatal(err)
		}
		return m
	}
	for _, c := range []struct {
		name, in, state, line string
		from                  int
	}{
		{"not linked", `{"user":""}`, "off", "not linked", 0},
		{"not read yet", `{"user":"ada","state":{}}`, "partial", "ada's showcase, not read yet", 2},
		{"the page alone", `{"user":"ada","memories":12,"state":{"at":1799999000}}`, "ready", "ada's showcase · 12 memories of your work", 2},
		{"with a key", `{"user":"ada","hasKey":true,"memories":60,"state":{"at":1799999000,"decisions":65,"leftOut":9}}`, "ready", "ada's showcase · 60 memories of your work", 2},
		{"the key refused", `{"user":"ada","hasKey":true,"memories":60,"state":{"at":1799999000,"room":"the key was refused"}}`, "partial", "ada's showcase · 60 memories of your work", 2},
	} {
		d := anchorSource(read(c.in), true, now)
		if d.State != c.state || d.Line != c.line || len(d.From) != c.from {
			t.Errorf("%s: %+v", c.name, d)
		}
	}
	if d := anchorSource(nil, false, now); d.State != "unknown" {
		t.Errorf("%+v", d)
	}
	d := anchorSource(read(`{"user":"ada","hasKey":true,"state":{"at":1799999000,"decisions":65,"leftOut":9}}`), true, now)
	if !strings.Contains(d.From[1].Role, "65 decisions") || !strings.Contains(d.From[1].Role, "9 about your machines") {
		t.Errorf("%q", d.From[1].Role)
	}
}

func TestGitHubSourceRow(t *testing.T) {
	now := time.Unix(1_800_000_000, 0)
	for _, c := range [][4]string{
		{`{"user":""}`, "off", "not linked", "give your name"},
		{`{"user":"ada","state":{}}`, "partial", "not read yet", ""},
		{`{"user":"ada","memories":1,"state":{"at":1799999000}}`, "ready", "ada's public commits · 1 memory of your work", "without a key"},
		{`{"user":"ada","memories":9,"state":{"at":1799999000,"why":"GitHub did not answer: x"}}`, "partial", "9 memories", "GitHub did not answer"},
	} {
		var m map[string]any
		if err := json.Unmarshal([]byte(c[0]), &m); err != nil {
			t.Fatal(err)
		}
		if d := githubSource(m, true, now); d.State != c[1] || !strings.Contains(d.Line, c[2]) || !strings.Contains(d.Detail, c[3]) {
			t.Errorf("%s: %+v", c[0], d)
		}
	}
	if d := githubSource(nil, false, now); d.State != "unknown" {
		t.Errorf("%+v", d)
	}
}
