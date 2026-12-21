package main

// WHAT I WORK ON, AND HOW, from the person's Anchor Terminal account (internal/anchor reads it
// and says what is and is not taken). Off until the person links it in SETTINGS › YOUR BOX. Then
// every six hours the box asks for their public showcase and, when it holds a key, for the
// decisions standing in their room, and keeps what they say as memories of kind 'work'.
//
//	the page changed      the memory changes with it
//	taken off the page    the memory goes; a day of work stays, since the page shows only the
//	                      newest lines and an old day is not a deleted one
//	deleted on the box    it stays deleted, whatever the page goes on saying
//	edited on the box     the person's words stand
//	an anchor             it stays even when its page is gone
//	unlinked              everything goes but what the person edited
//
// The box asks for itself, whatever network the phone is on, because the key is the box's: it is
// kept in the vault, never read back, and never goes to the phone (an invite code typed there is
// swapped for a key here).

import (
	"context"
	"encoding/json"
	"log/slog"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/anchor"
	"github.com/LocalGhostDao/localghost/server/internal/ctlsock"
	"github.com/LocalGhostDao/localghost/server/internal/egress"
	"github.com/LocalGhostDao/localghost/server/internal/hw"
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
)

const (
	anchorUserKey  = "anchor_user"  // the account's name; "" is unlinked
	anchorTokenKey = "anchor_token" // the key, when there is one; never read back
	anchorStateKey = "anchor_state" // anchorState, how the last reading went
	anchorEvery    = 6 * time.Hour
	anchorPages    = 20 // pages of decisions read at most
)

// anchorState is how the last reading went, for the phone and for Box Status.
type anchorState struct {
	At        int64  `json:"at"`        // unix seconds of the last try
	OkAt      int64  `json:"okAt"`      // and of the last one that read the showcase
	Showcase  string `json:"showcase"`  // "" when it was read, else why not
	Room      string `json:"room"`      // "" when it was read or there is no key, else why not
	Decisions int    `json:"decisions"` // read from the room
	LeftOut   int    `json:"leftOut"`   // decisions left there for their topic
}

// anchorDoc is what the phone is told: never the key, only that there is one.
type anchorDoc struct {
	User     string      `json:"user"`
	HasKey   bool        `json:"hasKey"`
	Memories int         `json:"memories"`
	State    anchorState `json:"state"`
}

// anchorFetch is the part of egress.Client this needs (a fake in the tests).
type anchorFetch interface {
	GetKeyed(ctx context.Context, id, url, bearer string) (egress.Fetched, error)
	PostJSON(ctx context.Context, id, url string, body []byte) (egress.Fetched, error)
}

// anchorMu: the loop and a request from the phone never read the account at once.
var anchorMu sync.Mutex

func anchorStatus(db *poltergres.ReadWrite) anchorDoc {
	d := anchorDoc{User: setting(db, anchorUserKey), HasKey: setting(db, anchorTokenKey) != ""}
	_ = json.Unmarshal([]byte(setting(db, anchorStateKey)), &d.State)
	if rows, err := db.Query("SELECT count(*) FROM memories WHERE source_ref LIKE 'anchor:%' AND NOT tombstoned"); err == nil && len(rows.Vals) == 1 {
		d.Memories, _ = strconv.Atoi(str(rows.Vals[0][0]))
	}
	return d
}

// anchorWhy is a fetch that did not bring what was asked for, in words. "" when it did.
func anchorWhy(f egress.Fetched, what string) string {
	switch {
	case f.Error != "":
		return "anchorterminal.com did not answer: " + f.Error
	case f.Status == 200:
		return ""
	case f.Status == 401 || f.Status == 403:
		return "the key was refused: it was unlinked, or it is one that does not reach the room"
	case f.Status == 404:
		return "there is no published " + what + " there"
	case f.Status == 409:
		return "the room is locked with a key only your own machines hold, so there is nothing here to read"
	case f.Status == 429:
		return "asked too often, tried again later"
	}
	return "it answered HTTP " + strconv.Itoa(f.Status)
}

// anchorPass reads the account and brings the memories into line with it. It reports how many
// changed.
func anchorPass(ctx context.Context, db *poltergres.ReadWrite, client anchorFetch, now time.Time, lg *slog.Logger) (int, error) {
	anchorMu.Lock()
	defer anchorMu.Unlock()
	user := setting(db, anchorUserKey)
	if !anchor.ValidUser(user) {
		return 0, nil
	}
	var st anchorState
	_ = json.Unmarshal([]byte(setting(db, anchorStateKey)), &st)
	st.At, st.Showcase, st.Room = now.Unix(), "", ""
	owner := setting(db, ownerKey)

	var items []anchor.Item
	scope := anchorScope{}
	f, err := client.GetKeyed(ctx, "anchor:showcase", anchor.ShowcaseURL(user), "") // the public page: no key goes with it
	if err != nil {
		return 0, err
	}
	if st.Showcase = anchorWhy(f, "showcase"); st.Showcase == "" {
		sc, perr := anchor.ParseShowcase(f.Body, user)
		if perr != nil {
			st.Showcase = perr.Error()
		} else {
			items = append(items, anchor.FromShowcase(sc, owner)...)
			scope.showcase, scope.oldest, st.OkAt = true, anchor.OldestDay(sc), now.Unix()
		}
	}
	if token := setting(db, anchorTokenKey); token != "" {
		ds, why, err := anchorDecisions(ctx, client, token)
		if err != nil {
			return 0, err
		}
		if st.Room = why; why == "" {
			its, left := anchor.FromDecisions(ds, owner)
			items = append(items, its...)
			scope.room, st.Decisions, st.LeftOut = true, len(ds), left
		}
	} else {
		st.Decisions, st.LeftOut = 0, 0
	}
	// unlinked, or linked to another account, while the pages were on their way: keep nothing
	if setting(db, anchorUserKey) != user {
		return 0, nil
	}
	changed, err := anchorSync(db, items, scope, now)
	if err != nil {
		return changed, err
	}
	b, _ := json.Marshal(st)
	if err := setSetting(db, anchorStateKey, string(b)); err != nil {
		return changed, err
	}
	if changed > 0 {
		_ = setSetting(db, hw.FrontPageKey, "") // one of them may be an anchor on the page
	}
	// what was read is the person's: counts here, never words
	lg.Info("anchor terminal read", "fn", "anchorPass", "changed", changed, "items", len(items), "showcaseOk", st.Showcase == "", "roomOk", st.Room == "", "decisions", st.Decisions, "leftOut", st.LeftOut)
	return changed, nil
}

// anchorDecisions reads every page of the room's standing decisions; why is set when one could
// not be read, and then none count: half a room must not look like decisions withdrawn.
func anchorDecisions(ctx context.Context, client anchorFetch, token string) ([]anchor.Decision, string, error) {
	var all []anchor.Decision
	before := int64(0)
	for page := 0; page < anchorPages; page++ {
		f, err := client.GetKeyed(ctx, "anchor:room", anchor.DecisionsURL(before), token)
		if err != nil {
			return nil, "", err
		}
		if why := anchorWhy(f, "room"); why != "" {
			return nil, why, nil
		}
		ds, more, perr := anchor.ParseDecisions(f.Body)
		if perr != nil {
			return nil, perr.Error(), nil
		}
		low := before
		for _, d := range ds {
			if d.ID > 0 && (low == 0 || d.ID < low) {
				low = d.ID
			}
		}
		all = append(all, ds...)
		if !more || len(ds) == 0 {
			return all, "", nil
		}
		if low == before {
			return nil, "the room's pages did not follow one another", nil
		}
		before = low
	}
	return nil, "the room is longer than the box reads", nil
}

// anchorScope is which parts were read this time: only what was read can say a memory is gone.
type anchorScope struct {
	showcase bool
	room     bool
	oldest   string // the first day the page's log still shows
}

// covers is whether this reading can say that ref is no longer there.
func (s anchorScope) covers(ref string) bool {
	if strings.HasPrefix(ref, anchor.RefPrefix+"decision:") {
		return s.room
	}
	if strings.HasPrefix(ref, anchor.RefPrefix+"week:") {
		return false // a week's update leaves the page after ten days; the week was still had
	}
	if d := anchor.DayOf(ref); d != "" {
		return s.showcase && s.oldest != "" && d > s.oldest
	}
	return s.showcase
}

// anchorSync brings the memories into line with what was read.
func anchorSync(db *poltergres.ReadWrite, items []anchor.Item, scope anchorScope, now time.Time) (int, error) {
	rows, err := db.Query("SELECT id, source_ref, title, body, (user_edited OR tombstoned), (anchored_at IS NOT NULL) FROM memories WHERE source_ref LIKE 'anchor:%'")
	if err != nil {
		return 0, err
	}
	type kept struct {
		id, title, body string
		theirs          bool // edited or deleted by the person: not touched
		anchored        bool
	}
	have := map[string]kept{}
	for _, v := range rows.Vals {
		if len(v) < 6 || v[0] == nil || v[1] == nil {
			continue
		}
		have[*v[1]] = kept{id: *v[0], title: str(v[2]), body: str(v[3]), theirs: str(v[4]) == "t", anchored: str(v[5]) == "t"}
	}
	changed := 0
	seen := map[string]bool{}
	for _, it := range items {
		if seen[it.Ref] {
			continue
		}
		seen[it.Ref] = true
		meta, _ := json.Marshal(map[string]any{"from": "anchorterminal.com", "url": it.URL, "by": it.By})
		at := it.At
		if at == 0 {
			at = now.UnixMilli()
		}
		k, ok := have[it.Ref]
		switch {
		case !ok:
			err = db.Exec("INSERT INTO memories (title, body, kind, source_ref, created_at, updated_at, meta) VALUES ($1,$2,$3,$4,$5,$6,$7::jsonb)",
				it.Title, it.Body, anchor.Kind, it.Ref, at, now.UnixMilli(), string(meta))
		case k.theirs:
			continue
		default:
			if d := anchor.DayOf(it.Ref); d != "" && d == scope.oldest {
				it.Body = anchor.MergeDay(k.body, it.Body)
			}
			if it.Title == k.title && it.Body == k.body {
				continue
			}
			err = db.Exec("UPDATE memories SET title = $2, body = $3, updated_at = $4, meta = $5::jsonb WHERE id = $1 AND NOT user_edited AND NOT tombstoned",
				k.id, it.Title, it.Body, now.UnixMilli(), string(meta))
		}
		if err != nil {
			return changed, err
		}
		changed++
	}
	for ref, k := range have {
		if seen[ref] || k.theirs || k.anchored || !scope.covers(ref) {
			continue
		}
		if err := db.Exec("DELETE FROM memories WHERE id = $1 AND NOT user_edited AND NOT tombstoned AND anchored_at IS NULL", k.id); err != nil {
			return changed, err
		}
		changed++
	}
	return changed, nil
}

// anchorForget unlinks: the key, the name, and every memory that came from there but the ones
// the person rewrote, which are theirs.
func anchorForget(db *poltergres.ReadWrite) error {
	anchorMu.Lock()
	defer anchorMu.Unlock()
	if err := db.Exec("DELETE FROM settings WHERE key IN ($1, $2, $3)", anchorUserKey, anchorTokenKey, anchorStateKey); err != nil {
		return err
	}
	if err := db.Exec("DELETE FROM memories WHERE source_ref LIKE 'anchor:%' AND (NOT user_edited OR tombstoned)"); err != nil {
		return err
	}
	return setSetting(db, hw.FrontPageKey, "")
}

// anchorLink keeps the account's name and, when one was given, its key. An invite code is swapped
// for a key first, by the box. why is what stopped it, for the person.
func anchorLink(ctx context.Context, db *poltergres.ReadWrite, client anchorFetch, user, key string) (why string, err error) {
	user, key = strings.TrimPrefix(strings.TrimSpace(user), "@"), strings.TrimSpace(key)
	old := setting(db, anchorUserKey)
	if user == "" {
		user = old
	}
	if !anchor.ValidUser(user) {
		return "the account's name is the one in its address: anchorterminal.com/u/<name>/", nil
	}
	if key != "" {
		kind, bad := anchor.KeyKind(key)
		if bad != "" {
			return bad, nil
		}
		if kind == "invite" {
			f, ferr := client.PostJSON(ctx, "anchor:link", anchor.LinkURL(), anchor.LinkBody(key))
			if ferr != nil {
				return "", ferr
			}
			if key = ""; f.Status >= 200 && f.Status < 300 {
				key = anchor.TokenFrom(f.Body)
			}
			if key == "" {
				if f.Error != "" || f.Status == 0 {
					return "anchorterminal.com did not answer: " + f.Error, nil
				}
				return "the invite code was not taken (HTTP " + strconv.Itoa(f.Status) + "): each works once, for an hour", nil
			}
		}
	}
	if old != "" && !strings.EqualFold(old, user) {
		// another account's memories and key do not stay under this one's name
		if err := anchorForget(db); err != nil {
			return "", err
		}
	}
	anchorMu.Lock()
	defer anchorMu.Unlock()
	if err := setSetting(db, anchorUserKey, user); err != nil {
		return "", err
	}
	if key != "" {
		return "", setSetting(db, anchorTokenKey, key)
	}
	return "", nil
}

// anchorLoop reads the account when it is due.
func anchorLoop(ctx context.Context, mount string, lg *slog.Logger) {
	client := egress.New()
	t := time.NewTicker(5 * time.Minute) // the look at the clock, not the reading
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
		}
		db := chatStore(mount)
		if db == nil {
			continue
		}
		if d := anchorStatus(db); d.User == "" || !egress.Due(d.State.At, anchorEvery, time.Now()) {
			continue
		}
		pctx, cancel := context.WithTimeout(ctx, 4*time.Minute)
		if _, err := anchorPass(pctx, db, client, time.Now(), lg); err != nil {
			lg.Warn("anchor terminal not read, tried again", "fn", "anchorLoop", "err", err)
		}
		cancel()
	}
}

// anchorCtl is `ghost-cli ghost.synthd anchor` and what secd asks: with nothing, how it stands;
// user= and key= link it, now=1 reads it now, forget=1 unlinks it. The key is never in an answer.
func anchorCtl(mount string, lg *slog.Logger) func(json.RawMessage) (ctlsock.Response, error) {
	client := egress.New()
	return func(args json.RawMessage) (ctlsock.Response, error) {
		var a struct {
			User   string `json:"user"`
			Key    string `json:"key"`
			Now    any    `json:"now"`
			Forget any    `json:"forget"`
		}
		_ = json.Unmarshal(args, &a)
		db := chatStore(mount)
		if db == nil {
			return ctlsock.Response{OK: false, Err: "no database (box locked?)"}, nil
		}
		ctx, cancel := context.WithTimeout(context.Background(), 100*time.Second)
		defer cancel()
		on := func(v any) bool { return v != nil && v != false && v != "" && v != "0" && v != "false" && v != 0.0 }
		read := on(a.Now)
		switch {
		case on(a.Forget):
			if err := anchorForget(db); err != nil {
				return ctlsock.Response{OK: false, Err: err.Error()}, nil
			}
			lg.Info("anchor terminal unlinked", "fn", "anchorCtl")
			read = false
		case a.User != "" || a.Key != "":
			why, err := anchorLink(ctx, db, client, a.User, a.Key)
			if err != nil {
				return ctlsock.Response{OK: false, Err: err.Error()}, nil
			}
			if why != "" {
				return ctlsock.Response{OK: false, Err: why}, nil
			}
			lg.Info("anchor terminal linked", "fn", "anchorCtl", "withKey", a.Key != "")
			read = true
		}
		if read {
			if _, err := anchorPass(ctx, db, client, time.Now(), lg); err != nil {
				return ctlsock.Response{OK: false, Err: err.Error()}, nil
			}
		}
		data, _ := json.Marshal(anchorStatus(db))
		return ctlsock.Response{OK: true, Data: data}, nil
	}
}
