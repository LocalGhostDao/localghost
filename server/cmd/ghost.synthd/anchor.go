package main

// WHAT I WORK ON, AND HOW, from the person's Anchor Terminal account (internal/anchor reads it
// and says what is and is not taken). Off until the person links it in SETTINGS › YOUR BOX. Then
// every six hours the box asks for their public showcase and, when it holds a key, for the
// decisions standing in their room, and keeps what they say as memories of kind 'work'.
//
// worksync.go has the rules for what becomes of a memory when the page changes. One is this page's
// own: a day of work that is no longer on it stays, since the page shows only the newest lines
// and an old day is not a deleted one.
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
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
)

const (
	anchorUserKey  = "anchor_user"  // the account's name; "" is unlinked
	anchorTokenKey = "anchor_token" // the key, when there is one; never read back
	anchorStateKey = "anchor_state" // anchorState, how the last reading went
	anchorPages    = 20             // pages of decisions read at most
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
	d.Memories = workCount(db, anchor.RefPrefix)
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

// anchorSync brings the memories into line with what was read of the account.
func anchorSync(db *poltergres.ReadWrite, items []anchor.Item, scope anchorScope, now time.Time) (int, error) {
	return workSync(db, anchor.RefPrefix, "anchorterminal.com", items, scope.covers, func(ref, have, read string) string {
		if d := anchor.DayOf(ref); d != "" && d == scope.oldest {
			return anchor.MergeDay(have, read) // the first day the page shows may be there in part
		}
		return read
	}, now)
}

// anchorForget unlinks: the key, the name, and every memory that came from there but the ones
// the person rewrote, which are theirs.
func anchorForget(db *poltergres.ReadWrite) error {
	anchorMu.Lock()
	defer anchorMu.Unlock()
	if err := db.Exec("DELETE FROM settings WHERE key IN ($1, $2, $3)", anchorUserKey, anchorTokenKey, anchorStateKey); err != nil {
		return err
	}
	return workForget(db, anchor.RefPrefix)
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
		read := asked(a.Now)
		switch {
		case asked(a.Forget):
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
