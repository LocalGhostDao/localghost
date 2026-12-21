package shadow

import (
	"encoding/json"
	"strings"
	"testing"
)

func TestWithdrawFrom(t *testing.T) {
	data := `{"count":3,"sentences":[{"at":1,"where":"chat:4","text":"I have put two years into this."},{"at":2,"where":"voiced","text":"I already paid for it."},{"at":3,"where":"chat:9","text":"Too far in to stop."}]}`
	body := "three times, most recently: “Too far in to stop.” What is spent is spent."
	b, d, words := withdrawFrom(body, data, func(w string) bool { return w == "chat:9" }, func(s string) bool { return s == "I already paid for it." })
	if len(words) != 2 || strings.Contains(b, "Too far") || !strings.Contains(b, "“(deleted)”") {
		t.Fatalf("body %q words %q", b, words)
	}
	if strings.Contains(d, "Too far") || strings.Contains(d, "already paid") || !strings.Contains(d, "two years") || !strings.Contains(d, `"count":3`) {
		t.Fatalf("data %s", d)
	}
	// nothing of it from there: untouched, byte for byte
	if b, d, words := withdrawFrom(body, data, func(string) bool { return false }, func(string) bool { return false }); b != body || d != data || words != nil {
		t.Fatal("an observation with nothing to withdraw was rewritten")
	}
	if _, d, _ := withdrawFrom("b", "not json", func(string) bool { return true }, func(string) bool { return true }); d != "not json" {
		t.Fatal("data that is not JSON")
	}
}

// Everything shadowd wrote about a chat goes with the chat, and nothing of the chat beside it.
func TestForgetPG(t *testing.T) {
	db := fresh(t)
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	say(t, db, 1, "user", "I have put two  years into this, too late to stop now.", t0)
	say(t, db, 1, "assistant", "Great question! Keep going.", t0)
	say(t, db, 12, "user", "Another chat's words stay.", t0)
	obs := func(o Observation) {
		t.Helper()
		if first, err := Observe(db, o, t0); err != nil || !first {
			t.Fatalf("%+v: %v %v", o, first, err)
		}
	}
	obs(Observation{Detector: DetColdRead, Subject: "chat:1/msg:2", Title: "read cold", Body: "You asked: two years", Data: `{"question":"two years"}`})
	obs(Observation{Detector: DetColdRead, Subject: "chat:12/msg:3", Title: "read cold", Body: "the other chat"})
	sent, _ := json.Marshal(map[string]any{"count": 2, "sentences": []said{
		{At: 1, Where: "chat:12", Text: "Another chat's words stay."},
		{At: 2, Where: "chat:1", Text: "I have put two years into this, too late to stop now."}}})
	obs(Observation{Detector: DetSunkCost, Subject: "month:2026-11", Title: "spent", Body: "2 times, most recently: “I have put two years into this, too late to stop now.”", Data: string(sent)})
	obs(Observation{Detector: DetPraise, Subject: "month:2026-11", Title: "praise", Body: "began (“Great question!”).", Data: `{"answers":20,"example":"Great question!"}`})
	other, _ := json.Marshal(map[string]any{"otherSide": []map[string]any{{"chat": 1, "msg": 2, "question": "should I go on", "cold": "No reason given."}, {"chat": 12, "msg": 3, "question": "q", "cold": "kept"}}})
	obs(Observation{Detector: DetAgreement, Subject: "month:2026-11", Title: "sides", Body: "You asked: “should I go on”\nRead cold: No reason given.\n\nYou asked: “q”\nRead cold: kept", Data: string(other)})
	must(db.Exec("INSERT INTO shadow_reads (msg_id, chat_id, ts, cold) VALUES (2, 1, 1, 'cold words'), (3, 12, 1, 'other')"))

	must(Forget(db, "chat:1"))
	all := one(t, db, "SELECT string_agg(subject || title || body || data, '|') FROM shadow_observations") + one(t, db, "SELECT string_agg(title || body || link, '|') FROM notifications") + one(t, db, "SELECT string_agg(cold, '|') FROM shadow_reads")
	for _, gone := range []string{"two years", "Great question", "should I go on", "No reason given", "cold words", "chat:1/", "shadow:chat:1|"} {
		if strings.Contains(all, gone) {
			t.Errorf("%q is still there: %s", gone, all)
		}
	}
	for _, kept := range []string{"Another chat's words stay.", "chat:12/msg:3", "the other chat", "Read cold: kept", `"count":2`, "other"} {
		if !strings.Contains(all, kept) {
			t.Errorf("%q went with it: %s", kept, all)
		}
	}
	// a voice note's sentences are found by their words: the observation holds no id for them
	must(db.Exec("INSERT INTO journal_entries (source, ref, ts, title, body, created_at) VALUES ('ghost.voiced', 'voice:ab', 1, 'v', 'So. I am not allowed to go out on my own. Anyway.', 1)"))
	perm, _ := json.Marshal(map[string]any{"count": 1, "sentences": []said{{At: 1, Where: "voiced", Text: "I am not allowed to go out on my own."}}})
	obs(Observation{Detector: DetPermission, Subject: "month:2026-11", Title: "leave", Body: "“I am not allowed to go out on my own.”", Data: string(perm)})
	must(Forget(db, "voice:ab"))
	if s := one(t, db, "SELECT body || data FROM shadow_observations WHERE detector = $1", DetPermission); strings.Contains(s, "allowed") {
		t.Errorf("the voice note's words: %s", s)
	}
	// a mail: its mark, and the notification that announced it
	must(db.Exec("INSERT INTO notifications (service, kind, title, body, seen, options, created, link) VALUES ('ghost.noted','mail','Bob','the subject',FALSE,'',now(),'mail:7')"))
	obs(Observation{Detector: DetMail, Subject: "mail:7", Link: "mail:7", Title: "pressure", Body: "from Bob"})
	must(Forget(db, "mail:7"))
	if n := one(t, db, "SELECT (SELECT count(*) FROM shadow_observations WHERE subject = 'mail:7') + (SELECT count(*) FROM notifications WHERE link = 'mail:7')"); n != "0" {
		t.Errorf("%s left of the mail", n)
	}
	must(Forget(db, "chat:")) // nothing, and no error
	must(Forget(db, "chat:x"))
}

// The sweep clears what a deletion before Forget existed left, and leaves what is live.
func TestSweepPG(t *testing.T) {
	db := fresh(t)
	say(t, db, 5, "user", "still here", t0)
	for _, q := range []string{
		"INSERT INTO shadow_reads (msg_id, chat_id, ts, cold) VALUES (1, 4, 1, 'gone'), (2, 5, 1, 'live')",
		"INSERT INTO shadow_observations (detector, subject, ts, title, body) VALUES ('cold-read', 'chat:4/msg:1', 1, 't', 'gone'), ('cold-read', 'chat:5/msg:2', 1, 't', 'live'), ('mail', 'mail:3', 1, 't', 'gone')",
		`INSERT INTO shadow_observations (detector, subject, ts, title, body, data) VALUES ('sunk-cost', 'month:2026-11', 1, 't', 'said “old words”', '{"sentences":[{"at":1,"where":"chat:4","text":"old words"},{"at":2,"where":"noted","text":"a note"}]}')`,
		"INSERT INTO notifications (service, kind, title, body, seen, options, created, link) VALUES ('ghost.shadowd','observation','t','gone',FALSE,'',now(),'shadow:chat:4'), ('ghost.shadowd','observation','t','live',FALSE,'',now(),'shadow:chat:5')",
	} {
		if err := db.Exec(q); err != nil {
			t.Fatal(err)
		}
	}
	for i := 0; i < 2; i++ { // twice: the second changes nothing
		if err := Sweep(db); err != nil {
			t.Fatal(err)
		}
	}
	all := one(t, db, "SELECT string_agg(body || data, '|') FROM shadow_observations") + one(t, db, "SELECT string_agg(body, '|') FROM notifications") + one(t, db, "SELECT string_agg(cold, '|') FROM shadow_reads")
	if strings.Contains(all, "gone") || strings.Contains(all, "old words") || strings.Count(all, "live") != 3 || !strings.Contains(all, "a note") {
		t.Fatalf("%s", all)
	}
}
