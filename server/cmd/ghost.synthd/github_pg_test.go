package main

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/commits"
	"github.com/LocalGhostDao/localghost/server/internal/egress"
)

// hub is GitHub's commit search, scripted.
type hub struct {
	status int
	body   func(page int) string
	asked  []string
}

func (h *hub) GetKeyed(_ context.Context, _, url, bearer string) (egress.Fetched, error) {
	h.asked = append(h.asked, url+"|"+bearer)
	st := h.status
	if st == 0 {
		st = 200
	}
	page := 1
	if _, p, ok := strings.Cut(url, "&page="); ok {
		fmt.Sscanf(p, "%d", &page)
	}
	return egress.Fetched{Status: st, Body: h.body(page)}, nil
}

func (h *hub) PostJSON(context.Context, string, string, []byte) (egress.Fetched, error) {
	panic("nothing is ever sent to GitHub")
}

// commitPage is a page of commits, each "2026-12-20T10:00:00Z repo subject".
func commitPage(total int, cs ...string) string {
	var items []map[string]any
	for i, c := range cs {
		f := strings.SplitN(c, " ", 3)
		items = append(items, map[string]any{"sha": fmt.Sprintf("%s-%d", c, i), "commit": map[string]any{"message": f[2], "author": map[string]any{"date": f[0]}}, "repository": map[string]any{"full_name": f[1]}})
	}
	b, _ := json.Marshal(map[string]any{"total_count": total, "incomplete_results": false, "items": items})
	return string(b)
}

func TestCommitsIntoMemoriesAndTheDayPG(t *testing.T) {
	db := anchorTestDB(t)
	ctx, now := context.Background(), time.Date(2026, 12, 21, 20, 0, 0, 0, time.UTC)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(setSetting(db, "local_tz", "UTC"))
	pass := func(h *hub, at time.Time) int {
		t.Helper()
		n, err := githubPass(ctx, db, h, at, anchorQuiet)
		must(err)
		return n
	}
	page := commitPage(3, "2026-12-20T10:00:00Z ada/kiln Glaze timer", "2026-12-19T10:00:00Z ada/kiln Shelf", "2026-10-01T10:00:00Z ada/choir Sing")
	h := &hub{body: func(int) string { return page }}
	if pass(h, now) != 0 || len(h.asked) != 0 {
		t.Fatal("unlinked, and asked")
	}
	if githubLink(db, "ada org:x") == nil {
		t.Fatal("a search in place of a name")
	}
	must(githubLink(db, "@ada"))
	pass(h, now)
	if len(h.asked) != 1 || !strings.HasSuffix(h.asked[0], "|") || !strings.Contains(h.asked[0], "2026-09-22T00%3A00%3A00Z") {
		t.Fatalf("three months, no key: %v", h.asked)
	}
	m := memsOf(t, db)
	if len(m) != 4 || !strings.HasSuffix(m["github:day:2026-12-20"], "| ada/kiln: Glaze timer") {
		t.Fatalf("%v", m)
	}

	// a day later: a month is asked for; the 19th is gone from GitHub, October is older than that
	page = commitPage(1, "2026-12-20T10:00:00Z ada/kiln Glaze timer")
	pass(h, now.AddDate(0, 0, 1))
	if m = memsOf(t, db); m["github:day:2026-12-19"] != "" || m["github:day:2026-10-01"] == "" || !strings.Contains(h.asked[1], "2026-11-22T") {
		t.Fatalf("%v %v", h.asked, m)
	}
	// an answer that is not one takes nothing away and says why
	for _, c := range []struct {
		status    int
		body, why string
	}{{403, "{}", "asked too often"}, {422, "{}", "knows no account"}, {500, "", "HTTP 500"}, {200, `{"total_count":0,"incomplete_results":true,"items":[]}`, "only a part"}, {200, "<html>", "could not be read"}} {
		if n := pass(&hub{status: c.status, body: func(int) string { return c.body }}, now); n != 0 || len(memsOf(t, db)) != len(m) || !strings.Contains(githubStatus(db).State.Why, c.why) {
			t.Fatalf("%+v: %d %+v", c, n, githubStatus(db))
		}
	}

	// THE DAY. The box knows something of the 20th; the work colours it, and alone does not make one
	noon := time.Date(2026, 12, 20, 12, 0, 0, 0, time.UTC)
	if f := gatherDayFacts(db, t.TempDir(), "2026-12-20"); !f.empty() || f.hasSignal() || len(f.Committed) != 1 {
		t.Fatalf("%+v", f)
	}
	must(db.Exec("INSERT INTO journal_entries (source, ref, ts, created_at, title, body) VALUES ('ghost.noted', 'n1', $1, $1, 'Clay came', 'x')", noon.Unix()))
	must(db.Exec("INSERT INTO memories (title, body, kind, source_ref, created_at, updated_at) VALUES ('w', $1, 'work', 'anchor:day:2026-12-20', 1, 1)", "Kiln: fixed the timer.\nKiln: wrote it down."))
	f := gatherDayFacts(db, t.TempDir(), "2026-12-20")
	if f.empty() || len(f.Logged) != 2 {
		t.Fatalf("%+v", f)
	}
	if tm := dayTemplate(f); !strings.Contains(tm, "At work, as your agents wrote it down: Kiln: fixed the timer; Kiln: wrote it down. You committed to ada/kiln: Glaze timer.") {
		t.Fatal(tm)
	}
	if s := strings.Join(f.sheet(), "\n"); !strings.Contains(s, "as an agent wrote it down (not where you were): Kiln: fixed the timer.") || !strings.Contains(s, "Code you committed that day, by repository: ada/kiln: Glaze timer") {
		t.Fatal(s)
	}
	// more work the same day is not words taken back; the work deleted is
	old, _ := json.Marshal(f)
	must(db.Exec("UPDATE memories SET body = 'Kiln: all of it, told anew.' WHERE source_ref = 'anchor:day:2026-12-20'"))
	if wordsTakenBack(string(old), gatherDayFacts(db, t.TempDir(), "2026-12-20")) {
		t.Fatal("a day that grew was taken for one taken back")
	}
	must(githubForget(db))
	if !wordsTakenBack(string(old), gatherDayFacts(db, t.TempDir(), "2026-12-20")) {
		t.Fatal("the commits were unlinked and the day may still quote them")
	}
	if m := memsOf(t, db); len(m) != 1 || githubStatus(db).User != "" {
		t.Fatalf("%v", m)
	}
}

// More commits than the box reads: the oldest day it saw may be there in part, so it is left, and
// nothing older is taken for gone.
func TestMoreCommitsThanTheBoxReadsPG(t *testing.T) {
	db := anchorTestDB(t)
	now := time.Date(2026, 12, 21, 20, 0, 0, 0, time.UTC)
	if err := setSetting(db, "local_tz", "UTC"); err != nil {
		t.Fatal(err)
	}
	if err := githubLink(db, "ada"); err != nil {
		t.Fatal(err)
	}
	if err := db.Exec("INSERT INTO memories (title, body, kind, source_ref, created_at, updated_at) VALUES ('w', 'whole', 'work', 'github:day:2026-12-16', 1, 1), ('w', 'gone', 'work', 'github:day:2026-12-18', 1, 1)"); err != nil {
		t.Fatal(err)
	}
	days := []string{"", "2026-12-21", "2026-12-20", "2026-12-19", "2026-12-17", "2026-12-16"}
	h := &hub{body: func(page int) string {
		var cs []string
		for i := 0; i < commits.PerPage; i++ {
			cs = append(cs, fmt.Sprintf("%sT10:00:%02dZ ada/kiln step %d of %d", days[page], i%60, i, page))
		}
		return commitPage(9000, cs...)
	}}
	if _, err := githubPass(context.Background(), db, h, now, anchorQuiet); err != nil {
		t.Fatal(err)
	}
	m := memsOf(t, db)
	if len(h.asked) != commits.MaxPages || !strings.HasSuffix(m["github:day:2026-12-16"], "whole") || m["github:day:2026-12-18"] != "" || m["github:day:2026-12-17"] == "" {
		t.Fatalf("%d asked, %v", len(h.asked), m)
	}
}
