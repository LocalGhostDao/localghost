package main

import (
	"context"
	"strings"
	"testing"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/anchor"
)

func TestFoundByMeaningPG(t *testing.T) {
	db := anchorTestDB(t)
	now := time.Date(2026, 12, 21, 20, 0, 0, 0, time.UTC)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	add := func(title, body string) {
		t.Helper()
		must(db.Exec("INSERT INTO memories (title, body, created_at, updated_at) VALUES ($1, $2, 1, 1)", title, body))
	}
	add("Lakka", "Went into the waves before breakfast.")
	add("Kiln", "The glaze timer is on the shelf — ș.")
	add("Gone", "The beach at night.")
	must(db.Exec("UPDATE memories SET tombstoned = TRUE WHERE title = 'Gone'"))
	vectors := func() string {
		t.Helper()
		rows, err := db.Query("SELECT coalesce(string_agg(title, ',' ORDER BY title), '') FROM memories WHERE emb IS NOT NULL")
		must(err)
		return *rows.Vals[0][0]
	}
	pass := func(e embedFunc) int {
		t.Helper()
		n, err := meaningPass(db, e, anchorQuiet)
		must(err)
		return n
	}
	if pass(meaningOf("")) != 0 || vectors() != "" {
		t.Fatal("vectors with no embedder")
	}
	e := meaningOf("m1")
	if n := pass(e); n != 2 || vectors() != "Kiln,Lakka" {
		t.Fatalf("%d %s", n, vectors())
	}
	if n := pass(e); n != 0 {
		t.Fatalf("made again: %d", n)
	}

	q := "where do I like to swim"
	ask := func(e embedFunc) []ctxItem {
		t.Helper()
		var cl []memCand
		if all, floor, ok := allNear(db, e, q); ok {
			cl = memoriesByID(db, closest(all, floor, meaningNear))
		}
		its, err := memoriesByBoth(db, memoryTerms(q), cl, now.UnixMilli(), 2)
		must(err)
		return its
	}
	its := ask(e)
	if len(its) != 1 || !strings.HasPrefix(its[0].Snippet, "Lakka") || !strings.Contains(its[0].Why, "shares none of your words") {
		t.Fatalf("%+v", its)
	}
	// edited: its vector is of what it used to say, and is not used until the next pass
	must(db.Exec("UPDATE memories SET body = 'The pottery is shut.' WHERE title = 'Lakka'"))
	if its := ask(e); len(its) != 0 {
		t.Fatalf("found by words it no longer has: %+v", its)
	}
	if n := pass(e); n != 1 {
		t.Fatalf("%d", n)
	}
	// another model: every vector is made again, and none is compared across the two
	m2 := meaningOf("m2")
	lastQuestion.text = ""
	if all, _, ok := allNear(db, m2, q); !ok || len(all) != 0 {
		t.Fatalf("compared across models: %v", all)
	}
	if n := pass(m2); n != 2 {
		t.Fatalf("%d", n)
	}
	lastQuestion.text = ""
}

func TestADecisionComesBackPG(t *testing.T) {
	db := anchorTestDB(t)
	now := time.Date(2026, 12, 21, 20, 0, 0, 0, time.UTC)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(setSetting(db, anchorUserKey, "ada"))
	must(setSetting(db, anchorTokenKey, testToken))
	s := &site{page: showcasePage([]string{"Kiln"}, nil), room: map[string]string{"": `{"decisions":[
		{"id":9,"topic":"data","what":"Postgres is where everything is kept.","why":"One thing to back up.","at":"2026-10-02T00:00:00Z"},
		{"id":8,"topic":"shipping","what":"Ship on Tuesdays.","why":"Nobody is there on a Friday."}],"more":0}`}}
	if _, err := anchorPass(context.Background(), db, s, now, anchorQuiet); err != nil {
		t.Fatal(err)
	}
	e := meaningOf("m1")
	if _, err := meaningPass(db, e, anchorQuiet); err != nil {
		t.Fatal(err)
	}
	q := "should I move it all over to sqlite?"
	ds := decisionItems(db, e, q)
	if len(ds) != 1 || ds[0].When != "2026-10-02" || !strings.Contains(ds[0].Snippet, "Why: One thing to back up.") {
		t.Fatalf("%+v", ds)
	}
	// once: the memory line of the same decision gives way to it, and the rule stands under it
	items := withDecision([]ctxItem{{Source: "memory", Snippet: "the same", mem: ds[0].mem}, {Source: "memory", Snippet: "another", mem: 999}, {Source: "news", Snippet: "n"}}, ds)
	block := formatContext(items)
	if strings.Contains(block, "the same") || !strings.Contains(block, "another") || strings.Count(block, "[2026-10-02, decision]") != 1 || !strings.HasSuffix(block, decisionRule) {
		t.Fatal(block)
	}
	if steps := strings.Join(chatSteps(items, nil, ""), "\n"); !strings.Contains(steps, "close to something you decided on 2 October 2026: Postgres is where") || strings.Contains(steps, "archive index") {
		t.Fatal(steps)
	}
	if strings.Contains(formatContext(items[:1]), decisionRule) {
		t.Fatal("the rule without a decision")
	}
	// nothing near: nothing said
	for _, q := range []string{"where can I swim", "hello", ""} {
		if ds := decisionItems(db, e, q); len(ds) != 0 {
			t.Fatalf("%q: %+v", q, ds)
		}
	}
	// one with no date says none
	if ds := decisionItems(db, e, "deploy it on friday?"); len(ds) != 1 || ds[0].When != "" {
		t.Fatalf("%+v", ds)
	}
	// no embedder: two of the question's words, not one
	down := meaningOf("")
	lastQuestion.text = ""
	if ds := decisionItems(db, down, "is postgres the one thing to keep"); len(ds) != 1 {
		t.Fatalf("%+v", ds)
	}
	if ds := decisionItems(db, down, "postgres is slow today"); len(ds) != 0 {
		t.Fatalf("one word was enough: %+v", ds)
	}
	// deleted by the person: not brought back
	must(db.Exec("UPDATE memories SET tombstoned = TRUE WHERE source_ref = $1", anchor.RefPrefix+"decision:9"))
	if ds := decisionItems(db, e, q); len(ds) != 0 {
		t.Fatalf("%+v", ds)
	}
	lastQuestion.text = ""
}
