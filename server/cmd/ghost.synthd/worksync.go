package main

// THE MEMORIES OF THE PERSON'S WORK, whichever account they were read from (anchor.go, github.go):
// how they are kept in line with what was read. The rules are the same for both:
//
//	it changed there      the memory changes with it
//	it is gone from there the memory goes, if this reading covered it
//	deleted on the box    it stays deleted, whatever the account goes on saying
//	edited on the box     the person's words stand
//	an anchor             it stays even when what it was made from is gone
//	unlinked              everything goes but what the person edited

import (
	"context"
	"encoding/json"
	"log/slog"
	"strconv"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/anchor"
	"github.com/LocalGhostDao/localghost/server/internal/commits"
	"github.com/LocalGhostDao/localghost/server/internal/egress"
	"github.com/LocalGhostDao/localghost/server/internal/hw"
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
)

const workEvery = 6 * time.Hour // how often an account is read

// workSync brings the memories whose refs begin with prefix into line with items. covers says
// whether this reading can tell that a ref is no longer there; merge is what a memory's body
// becomes, given what the box has and what was read.
func workSync(db *poltergres.ReadWrite, prefix, from string, items []anchor.Item, covers func(ref string) bool, merge func(ref, have, read string) string, now time.Time) (int, error) {
	rows, err := db.Query("SELECT id, source_ref, title, body, (user_edited OR tombstoned), (anchored_at IS NOT NULL) FROM memories WHERE source_ref LIKE $1", prefix+"%")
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
		meta, _ := json.Marshal(map[string]any{"from": from, "url": it.URL, "by": it.By})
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
			if merge != nil {
				it.Body = merge(it.Ref, k.body, it.Body)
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
		if seen[ref] || k.theirs || k.anchored || !covers(ref) {
			continue
		}
		if err := db.Exec("DELETE FROM memories WHERE id = $1 AND NOT user_edited AND NOT tombstoned AND anchored_at IS NULL", k.id); err != nil {
			return changed, err
		}
		changed++
	}
	if changed > 0 {
		_ = setSetting(db, hw.FrontPageKey, "") // one of them may be an anchor on the page
	}
	return changed, nil
}

func workCount(db *poltergres.ReadWrite, prefix string) int {
	rows, err := db.Query("SELECT count(*) FROM memories WHERE source_ref LIKE $1 AND NOT tombstoned", prefix+"%")
	if err != nil || len(rows.Vals) != 1 {
		return 0
	}
	n, _ := strconv.Atoi(str(rows.Vals[0][0]))
	return n
}

// workForget drops what an account brought, but for what the person rewrote.
func workForget(db *poltergres.ReadWrite, prefix string) error {
	if err := db.Exec("DELETE FROM memories WHERE source_ref LIKE $1 AND (NOT user_edited OR tombstoned)", prefix+"%"); err != nil { // the anchors too: unlinking is the person taking all of it back
		return err
	}
	return setSetting(db, hw.FrontPageKey, "")
}

// workDay is the day a memory of work is of, "" for one that is not a day's.
func workDay(ref string) string {
	if d := anchor.DayOf(ref); d != "" {
		return d
	}
	return commits.DayOf(ref)
}

// workSource is where a memory of work was read, in the words a chat's trail uses.
func workSource(ref string) string {
	if len(ref) >= len(commits.RefPrefix) && ref[:len(commits.RefPrefix)] == commits.RefPrefix {
		return "read from your public commits on GitHub"
	}
	return "read from your Anchor Terminal account"
}

// asked is whether a control command's switch is on, however it was typed.
func asked(v any) bool {
	return v != nil && v != false && v != "" && v != "0" && v != "false" && v != 0.0
}

// workLoop reads each linked account when it is due.
func workLoop(ctx context.Context, mount string, lg *slog.Logger) {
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
		read := func(name, user string, at int64, pass func(context.Context) error) {
			if user == "" || !egress.Due(at, workEvery, time.Now()) {
				return
			}
			pctx, cancel := context.WithTimeout(ctx, 4*time.Minute)
			defer cancel()
			if err := pass(pctx); err != nil {
				lg.Warn("account not read, tried again", "fn", "workLoop", "account", name, "err", err)
			}
		}
		a := anchorStatus(db)
		read("anchor terminal", a.User, a.State.At, func(c context.Context) error {
			_, err := anchorPass(c, db, client, time.Now(), lg)
			return err
		})
		g := githubStatus(db)
		read("github", g.User, g.State.At, func(c context.Context) error {
			_, err := githubPass(c, db, client, time.Now(), lg)
			return err
		})
	}
}
