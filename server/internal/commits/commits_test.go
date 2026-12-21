package commits

import (
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"testing"
	"time"
)

func page(total int, partial bool, items ...string) string {
	return fmt.Sprintf(`{"total_count":%d,"incomplete_results":%v,"items":[%s]}`, total, partial, strings.Join(items, ","))
}

func item(sha, repo, at, msg string) string {
	m, _ := json.Marshal(msg)
	return fmt.Sprintf(`{"sha":%q,"commit":{"message":%s,"author":{"date":%q,"name":"Ada","email":"ada@example.com"}},"repository":{"full_name":%q,"description":"A kiln.","private":false}}`, sha, m, at, repo)
}

func TestTheAddressHoldsTheNameAndTheDate(t *testing.T) {
	u := SearchURL("ada", time.Date(2026, 12, 1, 0, 0, 0, 0, time.UTC), 2)
	if u != "https://api.github.com/search/commits?order=desc&page=2&per_page=100&q=author%3Aada+author-date%3A%3E%3D2026-12-01T00%3A00%3A00Z&sort=author-date" {
		t.Fatal(u)
	}
	for s, ok := range map[string]bool{"ada": true, "Ada-L": true, "": false, "-ada": false, "ada-": false, "a--b": false, "ada org:x": false, "a/b": false, strings.Repeat("a", 40): false, "a": true} {
		if ValidUser(s) != ok {
			t.Errorf("%q: %v", s, !ok)
		}
	}
}

func TestADayOfCommits(t *testing.T) {
	cs, held, total, err := Parse(page(7, false,
		item("a", "ada/kiln", "2026-12-20T23:30:00.000+00:00", "Merge pull request #4 from ada/glaze\n\nGlaze timer\n\nlong text"),
		item("b", "ada/kiln", "2026-12-20T10:00:00Z", "Glaze timer\n\nThe body is not kept"),
		item("c", "ada/kiln", "2026-12-20T09:00:00Z", "Merge branch 'main' into glaze"),
		item("d", "ada/choir", "2026-12-20T11:00:00Z", "Sing\u202e louder\tnow"),
		item("d", "bob/choir", "2026-12-20T11:00:00Z", "Sing louder now"),
		item("e", "../etc", "2026-12-20T11:00:00Z", "x"),
		item("f", "ada/kiln", "yesterday", "x")))
	if err != nil || held != 7 || total != 7 || len(cs) != 4 {
		t.Fatalf("%v %d %d %v", cs, held, total, err)
	}
	loc := time.FixedZone("east", 3600) // half past eleven at night in London is the next day here
	its := Items(cs, "ada", "", loc)
	got := map[string]string{}
	for _, it := range its {
		got[it.Ref] = it.Title + "|" + it.Body
		if strings.Contains(it.Body, "example.com") {
			t.Fatal("an author's address was kept")
		}
	}
	if len(got) != 3 || got["github:day:2026-12-20"] != "What ada committed on 20 December 2026|ada/kiln: Glaze timer\nada/choir: Sing louder now" ||
		got["github:day:2026-12-21"] != "What ada committed on 21 December 2026|ada/kiln: Glaze timer (merged)" ||
		got["github:repos"] != "The public repositories ada is at work in|ada/kiln: A kiln. (last commit 21 December 2026)\nada/choir: A kiln. (last commit 20 December 2026)" {
		t.Fatalf("%q", got)
	}
	// in its own zone the commit and its merge are one line
	if its := Items(cs, "ada", "Ada", time.UTC); its[0].Body != "ada/kiln: Glaze timer (merged)\nada/choir: Sing louder now" {
		t.Fatalf("%q", its[0].Body)
	}
	if DayOf("github:day:2026-12-20") != "2026-12-20" || DayOf("github:day:x") != "" || DayOf("anchor:day:2026-12-20") != "" {
		t.Fatal("DayOf")
	}
}

func TestALongDayIsCut(t *testing.T) {
	var cs []Commit
	for i := 0; i < 20; i++ {
		cs = append(cs, Commit{SHA: fmt.Sprint(i), Repo: "ada/kiln", Subject: fmt.Sprintf("step %d", i), At: time.Unix(1_800_000_000+int64(i), 0)})
	}
	if b := Items(cs, "ada", "Ada", time.UTC)[0].Body; !strings.HasSuffix(b, "step 11 · and 8 more") {
		t.Fatal(b)
	}
}

func TestAnAnswerNotToBelieve(t *testing.T) {
	if _, _, _, err := Parse(page(9, true, item("a", "ada/kiln", "2026-12-20T10:00:00Z", "x"))); !errors.Is(err, ErrPartial) {
		t.Fatal(err)
	}
	for _, b := range []string{"", "<html>", `{"message":"Validation Failed"}`, "[]"} {
		if _, _, _, err := Parse(b); err == nil {
			t.Errorf("%q was believed", b)
		}
	}
}
