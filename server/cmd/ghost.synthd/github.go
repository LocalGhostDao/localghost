package main

// WHAT I COMMIT, the second source of the person's work (internal/commits reads it and says what
// is and is not taken). Off until they give their GitHub name in SETTINGS › YOUR BOX. Then every
// six hours the box asks GitHub's public commit search, with no key, for the commits of the last
// month (three months the first time), and keeps a memory of kind 'work' for each day that has
// some and one for the repositories. worksync.go keeps them in line.
//
// The month asked for is told again whole, so a commit that is gone from GitHub in that time (a
// repository made private, a history rewritten) is gone from the memories too. What is older was
// read when it was new and stays.

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/commits"
	"github.com/LocalGhostDao/localghost/server/internal/ctlsock"
	"github.com/LocalGhostDao/localghost/server/internal/egress"
	"github.com/LocalGhostDao/localghost/server/internal/hw"
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
)

const (
	githubUserKey  = "github_user"
	githubStateKey = "github_state"
	githubFirst    = 90 // days read the first time
	githubDays     = 30 // and after it
)

// githubState is how the last reading went.
type githubState struct {
	At      int64  `json:"at"`      // unix seconds of the last try
	OkAt    int64  `json:"okAt"`    // and of the last that was read
	Why     string `json:"why"`     // "" when it was read, else why not
	Commits int    `json:"commits"` // read the last time
}

type githubDoc struct {
	User     string      `json:"user"`
	Memories int         `json:"memories"`
	State    githubState `json:"state"`
}

// githubMu: the loop and a request from the phone never read it at once.
var githubMu sync.Mutex

func githubStatus(db *poltergres.ReadWrite) githubDoc {
	d := githubDoc{User: setting(db, githubUserKey), Memories: workCount(db, commits.RefPrefix)}
	_ = json.Unmarshal([]byte(setting(db, githubStateKey)), &d.State)
	return d
}

// githubRead is every commit since then, or why not; cut is set when there are more than the box
// reads, and then the oldest day read may be there in part.
func githubRead(ctx context.Context, client anchorFetch, user string, since time.Time) (cs []commits.Commit, cut bool, why string, err error) {
	got := 0
	for page := 1; page <= commits.MaxPages; page++ {
		f, ferr := client.GetKeyed(ctx, "github:commits", commits.SearchURL(user, since, page), "")
		if ferr != nil {
			return nil, false, "", ferr
		}
		switch {
		case f.Error != "":
			return nil, false, "GitHub did not answer: " + f.Error, nil
		case f.Status == 422:
			return nil, false, "GitHub knows no account of that name, or it keeps its commits to itself", nil
		case f.Status == 403 || f.Status == 429:
			return nil, false, "GitHub was asked too often from this address, tried again later", nil
		case f.Status != 200:
			return nil, false, "GitHub answered HTTP " + strconv.Itoa(f.Status), nil
		}
		some, held, total, perr := commits.Parse(f.Body)
		if perr != nil {
			return nil, false, perr.Error(), nil
		}
		cs, got = append(cs, some...), got+held
		if held < commits.PerPage || got >= total {
			return cs, false, "", nil
		}
	}
	return cs, true, "", nil
}

// githubPass reads the commits and brings the memories into line. It reports how many changed.
func githubPass(ctx context.Context, db *poltergres.ReadWrite, client anchorFetch, now time.Time, lg *slog.Logger) (int, error) {
	githubMu.Lock()
	defer githubMu.Unlock()
	user := setting(db, githubUserKey)
	if !commits.ValidUser(user) {
		return 0, nil
	}
	var st githubState
	_ = json.Unmarshal([]byte(setting(db, githubStateKey)), &st)
	st.At = now.Unix()
	loc := hw.LocalZone(db)
	back := githubFirst
	if st.OkAt > 0 {
		// a box that was locked for longer than the month asks for all it missed
		back = min(max(githubDays, int(now.Unix()-st.OkAt)/86400+2), githubFirst)
	}
	n := now.In(loc)
	first := time.Date(n.Year(), n.Month(), n.Day()-back, 0, 0, 0, 0, loc) // whole days, in the person's zone
	cs, cut, why, err := githubRead(ctx, client, user, first)
	if err != nil {
		return 0, err
	}
	// unlinked, or another name, while it was on its way: keep nothing
	if setting(db, githubUserKey) != user {
		return 0, nil
	}
	changed := 0
	if st.Why = why; why == "" {
		oldest := first.Format("2006-01-02")
		items := commits.Items(cs, user, setting(db, ownerKey), loc)
		if cut {
			// the last page may have stopped in the middle of its oldest day: that day is left
			// for a reading that has all of it
			part := ""
			for _, it := range items {
				if d := commits.DayOf(it.Ref); d != "" && (part == "" || d < part) {
					part = d
				}
			}
			keep := items[:0:0]
			for _, it := range items {
				if commits.DayOf(it.Ref) != part || part == "" {
					keep = append(keep, it)
				}
			}
			items, oldest = keep, dayAfter(part)
		}
		changed, err = workSync(db, commits.RefPrefix, "github.com", items, func(ref string) bool {
			d := commits.DayOf(ref)
			return d == "" || d >= oldest
		}, nil, now)
		if err != nil {
			return changed, err
		}
		st.OkAt, st.Commits = now.Unix(), len(cs)
	}
	b, _ := json.Marshal(st)
	if err := setSetting(db, githubStateKey, string(b)); err != nil {
		return changed, err
	}
	lg.Info("github commits read", "fn", "githubPass", "changed", changed, "commits", len(cs), "ok", why == "", "cut", cut)
	return changed, nil
}

func dayAfter(day string) string {
	t, err := time.Parse("2006-01-02", day)
	if err != nil {
		return day
	}
	return t.AddDate(0, 0, 1).Format("2006-01-02")
}

// githubForget unlinks: the name, and every memory that came from there but the ones the person
// rewrote.
func githubForget(db *poltergres.ReadWrite) error {
	githubMu.Lock()
	defer githubMu.Unlock()
	if err := db.Exec("DELETE FROM settings WHERE key IN ($1, $2)", githubUserKey, githubStateKey); err != nil {
		return err
	}
	return workForget(db, commits.RefPrefix)
}

// githubLink keeps the name; another name than before drops what the old one brought.
func githubLink(db *poltergres.ReadWrite, user string) error {
	user = strings.TrimPrefix(strings.TrimSpace(user), "@")
	if !commits.ValidUser(user) {
		return errors.New("the name is the one in the account's address: github.com/<name>")
	}
	if old := setting(db, githubUserKey); old != "" && !strings.EqualFold(old, user) {
		if err := githubForget(db); err != nil {
			return err
		}
	}
	githubMu.Lock()
	defer githubMu.Unlock()
	return setSetting(db, githubUserKey, user)
}

// githubCtl is `ghost-cli ghost.synthd github` and what secd asks: with nothing, how it stands;
// user= links it, now=1 reads it now, forget=1 unlinks it.
func githubCtl(mount string, lg *slog.Logger) func(json.RawMessage) (ctlsock.Response, error) {
	client := egress.New()
	return func(args json.RawMessage) (ctlsock.Response, error) {
		var a struct {
			User   string `json:"user"`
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
			if err := githubForget(db); err != nil {
				return ctlsock.Response{OK: false, Err: err.Error()}, nil
			}
			lg.Info("github unlinked", "fn", "githubCtl")
			read = false
		case a.User != "":
			if err := githubLink(db, a.User); err != nil {
				return ctlsock.Response{OK: false, Err: err.Error()}, nil
			}
			lg.Info("github linked", "fn", "githubCtl")
			read = true
		}
		if read {
			if _, err := githubPass(ctx, db, client, time.Now(), lg); err != nil {
				return ctlsock.Response{OK: false, Err: err.Error()}, nil
			}
		}
		data, _ := json.Marshal(githubStatus(db))
		return ctlsock.Response{OK: true, Data: data}, nil
	}
}
