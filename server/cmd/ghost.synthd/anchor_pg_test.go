package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/anchor"
	"github.com/LocalGhostDao/localghost/server/internal/egress"
	"github.com/LocalGhostDao/localghost/server/internal/hw"
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
)

const testToken = "agt_0123456789012345678901234567890123456789abc"

// site is anchorterminal.com, scripted: the page, the room's pages, and what each request carried.
type site struct {
	page   string
	status int
	room   map[string]string // by the address's end
	asked  []string          // "address|bearer"
	invite string            // the answer to a swap
}

func (s *site) GetKeyed(_ context.Context, _, url, bearer string) (egress.Fetched, error) {
	s.asked = append(s.asked, url+"|"+bearer)
	if strings.Contains(url, "/u/") {
		st := s.status
		if st == 0 {
			st = 200
		}
		return egress.Fetched{Status: st, Body: s.page}, nil
	}
	if b, ok := s.room[strings.TrimPrefix(url, anchor.Host+"/api/v1/me/memory")]; ok {
		return egress.Fetched{Status: 200, Body: b}, nil
	}
	return egress.Fetched{Status: 401, Body: `{"error":"signed-out"}`}, nil
}

func (s *site) PostJSON(_ context.Context, _, url string, body []byte) (egress.Fetched, error) {
	s.asked = append(s.asked, "POST "+url+"|"+string(body))
	if s.invite == "" {
		return egress.Fetched{Status: 410, Body: `{"error":"used"}`}, nil
	}
	return egress.Fetched{Status: 200, Body: s.invite}, nil
}

func anchorTestDB(t *testing.T) *poltergres.ReadWrite {
	t.Helper()
	dir := os.Getenv("GHOST_PG_SOCKET_DIR")
	if dir == "" {
		t.Skip("GHOST_PG_SOCKET_DIR not set; no Postgres to test against")
	}
	port, _ := strconv.Atoi(os.Getenv("GHOST_PG_PORT"))
	user, name := os.Getenv("GHOST_PG_USER"), "lgtest_"+strings.ToLower(t.Name())
	admin := poltergres.NewReadWrite(dir, port, user, "", "postgres")
	_ = admin.ExecSimple("DROP DATABASE IF EXISTS " + name + " WITH (FORCE)")
	if err := admin.ExecSimple("CREATE DATABASE " + name); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = admin.ExecSimple("DROP DATABASE IF EXISTS " + name + " WITH (FORCE)") })
	db := poltergres.NewReadWrite(dir, port, user, "", name)
	if _, err := hw.ConvergeSchema(db, anchorQuiet); err != nil {
		t.Fatal(err)
	}
	return db
}

var anchorQuiet = slog.New(slog.NewTextHandler(io.Discard, nil))

// showcase is a page with these projects and log lines ("2026-12-21 text").
func showcasePage(projects []string, log []string) string {
	p := map[string]any{"kind": "showcase", "username": "ada", "name": "Ada Example", "bio": "Builds small machines."}
	var ps, ls []map[string]any
	for i, n := range projects {
		ps = append(ps, map[string]any{"name": n, "description": n + " does a thing.", "page": fmt.Sprintf("https://www.anchorterminal.com/projects/id%06d/x/", i)})
	}
	for _, l := range log {
		ls = append(ls, map[string]any{"at": l[:10] + "T12:00:00Z", "text": l[11:], "kind": "work"})
	}
	p["projects"], p["log"] = ps, map[string]any{"lines": ls}
	b, _ := json.Marshal(p)
	return string(b)
}

func memsOf(t *testing.T, db *poltergres.ReadWrite) map[string]string {
	t.Helper()
	rows, err := db.Query("SELECT source_ref, title || ' | ' || body FROM memories WHERE kind = 'work' AND NOT tombstoned")
	if err != nil {
		t.Fatal(err)
	}
	out := map[string]string{}
	for _, v := range rows.Vals {
		out[*v[0]] = *v[1]
	}
	return out
}

func TestAnchorAccountIntoMemoriesPG(t *testing.T) {
	db := anchorTestDB(t)
	ctx, now := context.Background(), time.Date(2026, 12, 21, 20, 0, 0, 0, time.UTC)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	pass := func(s *site) int {
		t.Helper()
		n, err := anchorPass(ctx, db, s, now, anchorQuiet)
		must(err)
		return n
	}
	s := &site{page: showcasePage([]string{"Kiln", "Choir", "Boat"}, []string{"2026-12-21 glazed", "2026-12-20 sang", "2026-12-19 bought clay"})}

	// not linked: nothing is asked for
	if pass(s) != 0 || len(s.asked) != 0 {
		t.Fatalf("unlinked, and asked %v", s.asked)
	}
	// an invite code is swapped by the box, and the key is not in anything the phone is told
	s.invite = `{"token":"` + testToken + `","keep":{}}`
	if why, err := anchorLink(ctx, db, s, "@ada", "inv_abcdef"); err != nil || why != "" {
		t.Fatalf("%q %v", why, err)
	}
	s.room = map[string]string{
		"":          `{"decisions":[{"id":9,"topic":"shipping","what":"Small steps.","why":"Read.","at":"2026-12-01T00:00:00Z"},{"id":8,"topic":"homelab","what":"The router."}],"more":1}`,
		"?before=8": `{"decisions":[{"id":3,"topic":"voice","what":"Plain words."}],"more":0}`,
	}
	s.asked = nil
	first := pass(s)
	m := memsOf(t, db)
	if first != len(m) || m["anchor:decision:9"] == "" || m["anchor:decision:3"] == "" || m["anchor:decision:8"] != "" || m["anchor:day:2026-12-21"] == "" || m["anchor:project:id000002"] == "" {
		t.Fatalf("%d: %v", first, m)
	}
	if want := anchor.Host + "/u/ada/index.json|"; s.asked[0] != want {
		t.Fatalf("the public page was asked for with a key: %q", s.asked[0])
	}
	if len(s.asked) != 3 || !strings.HasSuffix(s.asked[1], "|"+testToken) {
		t.Fatalf("%v", s.asked)
	}
	d := anchorStatus(db)
	if b, _ := json.Marshal(d); strings.Contains(string(b), "agt_") || !d.HasKey || d.Memories != len(m) || d.State.Decisions != 3 || d.State.LeftOut != 1 || d.State.Showcase+d.State.Room != "" {
		t.Fatalf("%s", b)
	}
	if pass(s) != 0 {
		t.Fatal("the same page again changed something")
	}

	// the person's hand: one edited, one deleted, one marked
	must(db.Exec("UPDATE memories SET body = 'mine now', user_edited = TRUE WHERE source_ref = 'anchor:project:id000000'"))
	must(db.Exec("UPDATE memories SET tombstoned = TRUE WHERE source_ref = 'anchor:project:id000001'"))
	must(db.Exec("UPDATE memories SET anchored_at = 5 WHERE source_ref = 'anchor:project:id000002'"))
	// and the page moves on: every project gone from it, the log's window past the 19th, a line
	// of the 20th out of the window, the 21st rewritten; a decision withdrawn
	s.page = showcasePage(nil, []string{"2026-12-21 glazed twice", "2026-12-20 rested"})
	s.room = map[string]string{"": `{"decisions":[{"id":9,"topic":"shipping","what":"Smaller steps.","why":"","at":"2026-12-01T00:00:00Z"}],"more":0}`}
	pass(s)
	m = memsOf(t, db)
	if !strings.HasSuffix(m["anchor:project:id000000"], "mine now") || m["anchor:project:id000002"] == "" || m["anchor:project:id000001"] != "" || m["anchor:projects"] != "" {
		t.Fatalf("the person's own marks: %v", m)
	}
	if !strings.HasSuffix(m["anchor:day:2026-12-21"], "| glazed twice") || !strings.HasSuffix(m["anchor:day:2026-12-20"], "| rested\nsang") || m["anchor:day:2026-12-19"] == "" {
		t.Fatalf("the days: %v", m)
	}
	if !strings.Contains(m["anchor:decision:9"], "Smaller") || m["anchor:decision:3"] != "" {
		t.Fatalf("the decisions: %v", m)
	}

	// neither answers: nothing is taken for gone, and the state says why
	before := len(m)
	s.status, s.room = 404, nil
	if pass(s) != 0 || len(memsOf(t, db)) != before {
		t.Fatal("a page that did not answer emptied the memories")
	}
	if d := anchorStatus(db); !strings.Contains(d.State.Showcase, "no published showcase") || !strings.Contains(d.State.Room, "key was refused") {
		t.Fatalf("%+v", d.State)
	}
	// a room whose pages go round and round is not read, and withdraws nothing
	s.status, s.room = 0, map[string]string{"": `{"decisions":[{"id":9,"what":"x"}],"more":5}`, "?before=9": `{"decisions":[{"id":9,"what":"x"}],"more":5}`}
	pass(s)
	if !strings.Contains(memsOf(t, db)["anchor:decision:9"], "Smaller") {
		t.Fatal("half a room was believed")
	}

	// unlinked: all of it goes but the person's own words
	must(anchorForget(db))
	if m := memsOf(t, db); len(m) != 1 || m["anchor:project:id000000"] == "" {
		t.Fatalf("after unlinking: %v", m)
	}
	if d := anchorStatus(db); d.User != "" || d.HasKey || setting(db, anchorTokenKey) != "" {
		t.Fatalf("%+v", d)
	}
}

func TestAnchorLinkRefusesPG(t *testing.T) {
	db := anchorTestDB(t)
	ctx, s := context.Background(), &site{}
	for _, c := range [][3]string{{"", "", "account's name"}, {"a/../b", "", "account's name"}, {"ada", "lnk_abcdef", "link code"}, {"ada", "hunter2", "a key begins"}, {"ada", "inv_abcdef", "was not taken"}} {
		if why, err := anchorLink(ctx, db, s, c[0], c[1]); err != nil || !strings.Contains(why, c[2]) {
			t.Errorf("%v: %q %v", c, why, err)
		}
	}
	if setting(db, anchorUserKey) != "" {
		t.Fatal("a refused link was kept")
	}
	// another account does not inherit this one's key
	if why, err := anchorLink(ctx, db, s, "ada", testToken); why != "" || err != nil {
		t.Fatal(why, err)
	}
	if why, err := anchorLink(ctx, db, s, "grace", ""); why != "" || err != nil {
		t.Fatal(why, err)
	}
	if setting(db, anchorTokenKey) != "" || setting(db, anchorUserKey) != "grace" {
		t.Fatal("the key went with the wrong name")
	}
}

// What the account says is brought when a question touches it, says where it is from, and is not
// on the page every chat starts from until the person marks it.
func TestWorkInAChatPG(t *testing.T) {
	db := anchorTestDB(t)
	now := time.Date(2026, 12, 21, 20, 0, 0, 0, time.UTC)
	if err := setSetting(db, anchorUserKey, "ada"); err != nil {
		t.Fatal(err)
	}
	long := strings.Repeat("Another line of work with nothing to do with it. ", 6)
	if _, err := anchorPass(context.Background(), db, &site{page: showcasePage([]string{"Night Kiln"}, []string{"2026-12-21 " + long, "2026-12-21 Fixed the glaze timer."})}, now, anchorQuiet); err != nil {
		t.Fatal(err)
	}
	got, err := memoriesFor(db, []string{"glaze"}, now.UnixMilli())
	if err != nil || len(got) == 0 || !strings.Contains(sanitize(got[0]).Snippet, "Fixed the glaze timer.") || !strings.Contains(got[0].Why, "Anchor Terminal") {
		t.Fatalf("%+v %v", got, err)
	}
	if p := frontPageFor(db, now); strings.Contains(p, "Kiln") {
		t.Fatalf("on the front page unmarked: %s", p)
	}
	if err := db.Exec("UPDATE memories SET anchored_at = 1 WHERE source_ref = 'anchor:projects'"); err != nil {
		t.Fatal(err)
	}
	_ = setSetting(db, hw.FrontPageKey, "")
	if p := frontPageFor(db, now); !strings.Contains(p, "Night Kiln") {
		t.Fatalf("marked, and not on it: %s", p)
	}
	// a day's work is linked to the box's own day
	if err := db.Exec("INSERT INTO memories (title, body, kind, source_ref, created_at, updated_at) VALUES ('Monday', 'd', 'day', 'day:2026-12-21', 1, 1)"); err != nil {
		t.Fatal(err)
	}
	if _, _, err := linkPass(db, time.UTC, anchorQuiet); err != nil {
		t.Fatal(err)
	}
	if rows, err := db.Query("SELECT why FROM memory_links"); err != nil || len(rows.Vals) != 1 || *rows.Vals[0][0] != linkWritten {
		t.Fatalf("links: %v %v", rows, err)
	}
}
