package hw

import (
	"encoding/json"
	"fmt"
	"log/slog"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/apparedis"
	"github.com/LocalGhostDao/localghost/server/internal/outings"
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
	"github.com/LocalGhostDao/localghost/server/internal/tally"
)

// NotifStore is the per-account notification data model, living INSIDE the encrypted volume (Redis
// last-100 hot cache + Postgres durable history). Notifications are always PRODUCED by the daemons
// (synthd, shadowd, cued, ...) regardless of mute , mute only affects what the poller PUSHES, not what
// is stored. Every notification persists in Postgres with a seen flag and can be deleted forever; the
// in-app list reads the full history, the poller reads only the push window.
//
// Push model (Option A): a per-DEVICE cursor (highest id pushed to that device) is a high-water mark
// in Redis. On a poll, ghost.secd reads the last-100 newer than the cursor, advances the cursor past
// ALL of them (muted included), then drops the muted ones from the returned payload. So a muted
// notification is skipped from push and never pushed later (the cursor moved past it), but it remains
// in the store with its seen/delete state for the in-app list. This is why the cursor must advance
// over the full not-yet-pushed set BEFORE muted ones are removed.
//
// Shell-out to redis-cli / psql (no DB driver dependency), matching DataStore/MuteStore.
//
// Redis:  notifications:recent       LIST of JSON notifications (newest first), trimmed to 100
//         notifications:cursor:<dev>  highest pushed id for a device
// Postgres: notifications(id, service, kind, title, body, seen, created)
//
// NOT validated in CI; exercise on the box.

const recentKey = "notifications:recent"
const recentCap = 100

// Ask errors, surfaced by the answer endpoint so the app can tell a stale/duplicate answer from a bad one.
var (
	ErrNoNotif         = notifErr("no such notification")
	ErrNotAsk          = notifErr("notification is not an ask")
	ErrBadChoice       = notifErr("choice is not one of the offered options")
	ErrAlreadyAnswered = notifErr("ask already answered")
)

type notifErr string

func (e notifErr) Error() string { return string(e) }

type Notification struct {
	ID      int64  `json:"id"`
	Service string `json:"service"`
	Kind    string `json:"kind"` // e.g. "message", "alert" , lets the app render generic vs specific
	Title   string `json:"title"`
	Body    string `json:"body"`
	Seen    bool   `json:"seen"`
	// Ask fields. A notification with Options is an "ask" the user can answer (ghost.cued nominations
	// and confirmations); one without is passive. Answer is the chosen option once picked, Answered
	// its unix time (0 = still pending). The app renders Options as buttons and posts the choice back.
	Options  []string `json:"options,omitempty"`
	Answer   string   `json:"answer,omitempty"`
	Answered int64    `json:"answered,omitempty"`
	Created  int64    `json:"created"` // unix seconds
	// Link is where a tap takes the phone: "map:<day>" (that day lit on MAP), "memories:<id>"
	// (that memory), "memories:near", "memories", "news", "status" (Box Status); "" for none, and
	// the phone then goes by the service and kind.
	Link string `json:"link,omitempty"`
}

// NotifKeep is how long a notification is kept: a week, then it goes (PruneNotifications).
const NotifKeep = 7 * 24 * time.Hour

// IsAsk reports whether this notification expects an answer (it carries options).
func (n Notification) IsAsk() bool { return len(n.Options) > 0 }

type NotifStore struct {
	pgSocketFor func(slot int) string
	mu          sync.Mutex
	rw          map[int]*poltergres.ReadWrite // per-slot ghost_rw pg connection
	rd          map[int]*apparedis.ReadWrite  // per-slot ghost_rw redis connection
}

// FramesLatest reports the newest taken_at per media kind in the slot's frames table , the box-side
// "where was I" for the phone's sync. The app seeds its local cursor from this at sync start, so a
// killed/reinstalled app resumes from what the box ACTUALLY HAS instead of re-offering the whole
// camera roll. Zero values mean the table is empty (or predates the kind column) , the app then falls
// back to its local cursor.
func (s *NotifStore) FramesLatest(slot int) (photoTs, videoTs int64, err error) {
	c, err := s.pg(slot)
	if err != nil {
		return 0, 0, err
	}
	// Only frames whose taken time came from the CONTENT (exif) or the phone's explicit hint count
	// toward "where was I" , an mtime-derived taken_at is upload time, and a single such row would
	// report "latest = today" and make the phone fast-forward past its entire un-synced roll.
	rows, err := c.Query("SELECT kind, COALESCE(MAX(taken_at),0) FROM frames WHERE taken_src IN ('exif','hint') GROUP BY kind")
	if err != nil {
		return 0, 0, err
	}
	for _, v := range rows.Vals {
		if len(v) < 2 || v[0] == nil || v[1] == nil {
			continue
		}
		ts, perr := strconv.ParseInt(*v[1], 10, 64)
		if perr != nil {
			continue
		}
		switch *v[0] {
		case "photo":
			photoTs = ts
		case "video":
			videoTs = ts
		}
	}
	return photoTs, videoTs, nil
}

// FrameRow is one gallery entry , enough for the app to render a grid cell and ask for the thumb.
type FrameRow struct {
	Hash        string   `json:"hash"`
	TakenAt     int64    `json:"takenAt"`
	Kind        string   `json:"kind"`
	Bytes       int64    `json:"bytes"`
	Name        string   `json:"name,omitempty"`        // derived (date + tags) until a user rename exists
	Tags        []string `json:"tags,omitempty"`        // model + user tags; tombstoned removals excluded
	Place       string   `json:"place,omitempty"`       // reverse-geocoded hierarchy, "" until geo data lands
	Description string   `json:"description,omitempty"` // the caption's SCENE section
	Duration    float64  `json:"duration,omitempty"`    // a clip's running time in seconds; 0 for a still
	// The same tags grouped by category (people, place, object, activity, food, animal, vehicle,
	// nature, event, text, style; "other" for not-yet-categorised) , what the viewer groups by.
	TagsByCategory map[string][]string `json:"tagsByCategory,omitempty"`
}

// FramesList pages the archive newest-first: the frames after the cursor in (taken_at, hash)
// order, both descending, up to limit (pass 0 for the first page). The cursor is the last row
// of the page before: its takenAt, and its hash. The hash is what makes the order total: the
// cursor used to be the time alone ("strictly before"), so when a page ended inside a burst,
// the rest of the photos taken in that same second were never listed at all. A caller that
// sends no hash (an app from before 13 November 2026) gets the old rule.
func (s *NotifStore) FramesList(slot int, beforeTs int64, beforeHash string, limit int) ([]FrameRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if beforeTs <= 0 {
		beforeTs = 1 << 62
	}
	if limit <= 0 || limit > 200 {
		limit = 60
	}
	q := "SELECT " + frameCols + " FROM frames WHERE taken_at < $1 ORDER BY taken_at DESC, hash DESC LIMIT " + strconv.Itoa(limit)
	args := []any{strconv.FormatInt(beforeTs, 10)}
	if beforeHash != "" {
		q = "SELECT " + frameCols + " FROM frames WHERE taken_at < $1 OR (taken_at = $1 AND hash < $2) ORDER BY taken_at DESC, hash DESC LIMIT " + strconv.Itoa(limit)
		args = append(args, beforeHash)
	}
	rows, err := c.Query(q, args...)
	if err != nil {
		return nil, err
	}
	out := scanFrameRows(rows.Vals)
	attachTags(c, out)
	return out, nil
}

// frameCols is what a gallery row reads, in the order scanFrameRows expects.
const frameCols = "hash, taken_at, kind, bytes, display_name, place, description, duration_ms"

func scanFrameRows(vals [][]*string) []FrameRow {
	out := make([]FrameRow, 0, len(vals))
	for _, v := range vals {
		if len(v) < 4 || v[0] == nil {
			continue
		}
		r := FrameRow{Hash: *v[0]}
		if v[1] != nil {
			r.TakenAt, _ = strconv.ParseInt(*v[1], 10, 64)
		}
		if v[2] != nil {
			r.Kind = *v[2]
		}
		if v[3] != nil {
			r.Bytes, _ = strconv.ParseInt(*v[3], 10, 64)
		}
		if len(v) > 4 && v[4] != nil {
			r.Name = *v[4]
		}
		if len(v) > 5 && v[5] != nil {
			r.Place = *v[5]
		}
		if len(v) > 6 && v[6] != nil {
			r.Description = *v[6]
		}
		if len(v) > 7 && v[7] != nil {
			if ms, err := strconv.ParseInt(*v[7], 10, 64); err == nil && ms > 0 {
				r.Duration = float64(ms) / 1000
			}
		}
		out = append(out, r)
	}
	return out
}

// attachTags adds every row's tags in one query , per-row queries would be 60x the round trips
// for the same data. Tombstones ('user_removed') are how a correction outranks the model:
// excluded here, and the tag worker's NOT EXISTS keeps them from being re-inserted.
func attachTags(c *poltergres.ReadWrite, out []FrameRow) {
	if len(out) == 0 {
		return
	}
	in := "'" + out[0].Hash + "'"
	idx := map[string]int{out[0].Hash: 0}
	for i := 1; i < len(out); i++ {
		in += ",'" + out[i].Hash + "'" // hashes are our own validated hex , no quoting risk
		idx[out[i].Hash] = i
	}
	trows, terr := c.Query("SELECT hash, tag, coalesce(nullif(category, ''), 'other') FROM frame_tags WHERE source != 'user_removed' AND hash IN (" + in + ") ORDER BY created_at")
	if terr != nil {
		return
	}
	for _, v := range trows.Vals {
		if len(v) >= 3 && v[0] != nil && v[1] != nil && v[2] != nil {
			if i, ok := idx[*v[0]]; ok {
				out[i].Tags = append(out[i].Tags, *v[1])
				if out[i].TagsByCategory == nil {
					out[i].TagsByCategory = map[string][]string{}
				}
				out[i].TagsByCategory[*v[2]] = append(out[i].TagsByCategory[*v[2]], *v[1])
			}
		}
	}
}

// TagSet applies a user's tag correction. add: source 'user' (upsert over any tombstone , the user
// changed their mind, that wins too). remove: the row becomes a 'user_removed' TOMBSTONE rather than
// vanishing, so the model can never re-propose a tag a human explicitly rejected.
func (s *NotifStore) TagSet(slot int, hash, tag, action string) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	now := strconv.FormatInt(time.Now().UTC().Unix(), 10)
	switch action {
	case "add":
		return c.Exec(`INSERT INTO frame_tags (hash, tag, source, created_at) VALUES ($1,$2,'user',$3)
			ON CONFLICT (hash, tag) DO UPDATE SET source = 'user', created_at = EXCLUDED.created_at`,
			hash, tag, now)
	case "remove":
		return c.Exec(`INSERT INTO frame_tags (hash, tag, source, created_at) VALUES ($1,$2,'user_removed',$3)
			ON CONFLICT (hash, tag) DO UPDATE SET source = 'user_removed', created_at = EXCLUDED.created_at`,
			hash, tag, now)
	}
	return nil
}

// Stats plumbing , thin, typed access to the per-service ring buffers in Redis. Three keys per
// tracked target: stats:10s:<name> (600 entries), stats:1m:<name> (1440 = 24h), stats:24h:<name>
// (one computed-averages blob). Lists are LPUSH+LTRIM ring buffers: newest first, bounded forever.

func (s *NotifStore) StatsPush(slot int, key, entry string, max int) error {
	r, err := s.rds(slot)
	if err != nil {
		return err
	}
	if err := r.LPush(key, entry); err != nil {
		return err
	}
	return r.LTrim(key, 0, max-1)
}

func (s *NotifStore) StatsRange(slot int, key string, n int) ([]string, error) {
	r, err := s.rds(slot)
	if err != nil {
		return nil, err
	}
	return r.LRange(key, 0, n-1)
}

func (s *NotifStore) StatsSet(slot int, key, val string) error {
	r, err := s.rds(slot)
	if err != nil {
		return err
	}
	return r.Set(key, val)
}

func (s *NotifStore) StatsGet(slot int, key string) (string, bool, error) {
	r, err := s.rds(slot)
	if err != nil {
		return "", false, err
	}
	return r.Get(key)
}

// Chat reads , the API side of what ghost.synthd persists. Keyset pagination on (updated_at, id):
// stable under concurrent writes, no OFFSET scans. Search matches the title OR any message body ,
// parametrised, never spliced.

// ChatRow is one conversation in the list.
type ChatRow struct {
	ID        int64  `json:"id"`
	Title     string `json:"title"`
	CreatedAt int64  `json:"createdAt"`
	UpdatedAt int64  `json:"updatedAt"`
	Messages  int64  `json:"messages"`
}

// ChatsList returns up to limit chats, newest-updated first, strictly older than beforeUpdated
// (0 = from the top). q filters by title or content, case-insensitive.
func (s *NotifStore) ChatsList(slot int, limit int, beforeUpdated int64, q string) ([]ChatRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if limit <= 0 || limit > 100 {
		limit = 20
	}
	if beforeUpdated <= 0 {
		beforeUpdated = 1 << 62
	}
	sql := `SELECT c.id, c.title, c.created_at, c.updated_at,
	               (SELECT count(*) FROM chat_messages m WHERE m.chat_id = c.id) AS msgs
	        FROM chats c WHERE c.updated_at < $1`
	args := []any{strconv.FormatInt(beforeUpdated, 10)}
	if q != "" {
		sql += ` AND (c.title ILIKE $2 OR EXISTS (
		            SELECT 1 FROM chat_messages m WHERE m.chat_id = c.id AND m.content ILIKE $2))`
		args = append(args, "%"+q+"%")
	}
	sql += ` ORDER BY c.updated_at DESC, c.id DESC LIMIT ` + strconv.Itoa(limit)
	rows, err := c.Query(sql, args...)
	if err != nil {
		return nil, err
	}
	out := make([]ChatRow, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 5 || v[0] == nil {
			continue
		}
		var r ChatRow
		r.ID, _ = strconv.ParseInt(*v[0], 10, 64)
		if v[1] != nil {
			r.Title = *v[1]
		}
		if v[2] != nil {
			r.CreatedAt, _ = strconv.ParseInt(*v[2], 10, 64)
		}
		if v[3] != nil {
			r.UpdatedAt, _ = strconv.ParseInt(*v[3], 10, 64)
		}
		if v[4] != nil {
			r.Messages, _ = strconv.ParseInt(*v[4], 10, 64)
		}
		out = append(out, r)
	}
	return out, nil
}

// ChatMsg is one message in a conversation.
type ChatMsg struct {
	ID      int64  `json:"id"`
	Role    string `json:"role"`
	Content string `json:"content"`
	TS      int64  `json:"ts"`
	// Reasoning is the model's thinking beside an answer; Sources the web findings it drew on
	// (JSON as synthd saved it); State "writing" while the box is still producing it.
	Reasoning string          `json:"reasoning,omitempty"`
	Sources   json.RawMessage `json:"sources,omitempty"`
	State     string          `json:"state,omitempty"`
}

// ChatMessages returns up to limit messages for a chat, NEWEST first, strictly older than beforeID
// (0 = from the newest). The app reverses for display and passes the smallest id back to page.
func (s *NotifStore) ChatMessages(slot int, chatID int64, limit int, beforeID int64) ([]ChatMsg, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if limit <= 0 || limit > 200 {
		limit = 100
	}
	if beforeID <= 0 {
		beforeID = 1 << 62
	}
	rows, err := c.Query(
		`SELECT id, role, content, ts, reasoning, sources, state FROM chat_messages WHERE chat_id = $1 AND id < $2
		 ORDER BY id DESC LIMIT `+strconv.Itoa(limit),
		strconv.FormatInt(chatID, 10), strconv.FormatInt(beforeID, 10))
	if err != nil {
		// a volume whose schema has not gained the answer columns yet reads the old way
		rows, err = c.Query(
			`SELECT id, role, content, ts FROM chat_messages WHERE chat_id = $1 AND id < $2
			 ORDER BY id DESC LIMIT `+strconv.Itoa(limit),
			strconv.FormatInt(chatID, 10), strconv.FormatInt(beforeID, 10))
	}
	if err != nil {
		return nil, err
	}
	out := make([]ChatMsg, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 4 || v[0] == nil {
			continue
		}
		var m ChatMsg
		m.ID, _ = strconv.ParseInt(*v[0], 10, 64)
		if v[1] != nil {
			m.Role = *v[1]
		}
		if v[2] != nil {
			m.Content = *v[2]
		}
		if v[3] != nil {
			m.TS, _ = strconv.ParseInt(*v[3], 10, 64)
		}
		if len(v) >= 7 {
			if v[4] != nil {
				m.Reasoning = *v[4]
			}
			if v[5] != nil && json.Valid([]byte(*v[5])) {
				m.Sources = json.RawMessage(*v[5])
			}
			if v[6] != nil && *v[6] != "done" {
				m.State = *v[6]
			}
		}
		out = append(out, m)
	}
	return out, nil
}

// DatastoreHealth pings both datastores on the mounted slot and returns what a status surface
// should say. LIVE probes, not cached state: a wedged Postgres fails HERE, visibly, instead of
// surfacing as mystery query errors three features away. Empty string = healthy.
func (s *NotifStore) DatastoreHealth(slot int) (pgErr, redisErr string) {
	if c, err := s.pg(slot); err != nil {
		pgErr = err.Error()
	} else if err := c.Ping(); err != nil {
		pgErr = err.Error()
	}
	if r, err := s.rds(slot); err != nil {
		redisErr = err.Error()
	} else if err := r.Ping(); err != nil {
		redisErr = err.Error()
	}
	return pgErr, redisErr
}

// CursorSet stores a device's sync position , the box remembering where the phone was, so an app
// reinstall (which wipes the phone's local cursor) resumes instead of re-walking the whole roll.
func (s *NotifStore) CursorSet(slot int, device, kind string, ts, id int64) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	rows, err := c.Query(`INSERT INTO sync_cursors (device, kind, ts, id, updated_at) VALUES ($1,$2,$3,$4,extract(epoch from now())::bigint)
		ON CONFLICT (device, kind) DO UPDATE SET ts = GREATEST(sync_cursors.ts, EXCLUDED.ts),
		id = CASE WHEN EXCLUDED.ts >= sync_cursors.ts THEN EXCLUDED.id ELSE sync_cursors.id END,
		updated_at = EXCLUDED.updated_at
		RETURNING ts, id`,
		device, kind, strconv.FormatInt(ts, 10), strconv.FormatInt(id, 10))
	if err != nil {
		return err
	}
	// Mirror to Redis , the read fast path AND a live exercise of apparedis on a real feature.
	// Best effort: Postgres above is the durable truth; a Redis miss just means the next read
	// falls back and says so (the "src" field in the cursor response makes this visible).
	// MIRROR WHAT POSTGRES DECIDED, not what the phone sent: the upsert is monotonic (GREATEST),
	// the old Set was last-write-wins, so one backward report , a run that began from (0,0)
	// after a failed cursor fetch , rewound the fast path while the durable store stood still,
	// and the next run resumed from the rewound copy. Two stores, one value.
	mts, mid := ts, id
	if len(rows.Vals) == 1 && len(rows.Vals[0]) == 2 && rows.Vals[0][0] != nil && rows.Vals[0][1] != nil {
		mts, _ = strconv.ParseInt(*rows.Vals[0][0], 10, 64)
		mid, _ = strconv.ParseInt(*rows.Vals[0][1], 10, 64)
	}
	if rd, rerr := s.rds(slot); rerr == nil {
		if serr := rd.Set("sync:cursor:"+device+":"+kind, strconv.FormatInt(mts, 10)+":"+strconv.FormatInt(mid, 10)); serr != nil {
			slog.Warn("cursor redis mirror failed (postgres holds it)", "fn", "CursorSet", "err", serr)
		}
	}
	return nil
}

// cursorMirrorClear drops a device's Redis cursor keys so the next read takes the durable store's
// word. Every path that changes sync_cursors WITHOUT going through CursorSet must call this: the
// read side trusts a full Redis hit outright, so a stale mirror silently outvotes Postgres.
func (s *NotifStore) cursorMirrorClear(slot int, device string) {
	rd, err := s.rds(slot)
	if err != nil {
		return
	}
	if err := rd.Del("sync:cursor:"+device+":photo", "sync:cursor:"+device+":video"); err != nil {
		slog.Warn("cursor redis clear failed (stale mirror may answer next read)", "fn", "cursorMirrorClear", "device", device, "err", err)
	}
}

// CursorFull is a device's stored position for one kind , ms epoch + the last MediaStore id.
type CursorFull struct {
	TS  int64
	ID  int64
	Src string // which store answered: "redis" | "postgres"
}

// CursorGet returns the stored ts per kind for a device (ms epoch as stored by the app).
func (s *NotifStore) CursorGet(slot int, device string) (map[string]int64, error) {
	full, err := s.CursorGetFull(slot, device)
	if err != nil {
		return nil, err
	}
	out := map[string]int64{}
	for k, v := range full {
		out[k] = v.TS
	}
	return out, nil
}

// CursorGetFull returns ts AND id per kind , the tuple the phone resumes from. Src on each entry
// names which store answered ("redis" fast path, "postgres" fallback) , the deliberate visible
// roundtrip test of both datastores on a feature that actually matters.
func (s *NotifStore) CursorGetFull(slot int, device string) (map[string]CursorFull, error) {
	out := map[string]CursorFull{}
	// Redis first. Both kinds present = done; any miss falls through to Postgres for everything.
	if rd, rerr := s.rds(slot); rerr == nil {
		hit := 0
		for _, kind := range []string{"photo", "video"} {
			v, ok, gerr := rd.Get("sync:cursor:" + device + ":" + kind)
			if gerr != nil || !ok {
				continue
			}
			parts := strings.SplitN(v, ":", 2)
			if len(parts) != 2 {
				continue
			}
			ts, e1 := strconv.ParseInt(parts[0], 10, 64)
			id, e2 := strconv.ParseInt(parts[1], 10, 64)
			if e1 == nil && e2 == nil {
				out[kind] = CursorFull{TS: ts, ID: id, Src: "redis"}
				hit++
			}
		}
		if hit == 2 {
			return out, nil
		}
		out = map[string]CursorFull{} // partial redis view: take the durable store's word instead
	}
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query("SELECT kind, ts, id FROM sync_cursors WHERE device = '" + sanitizeIdent(device) + "'")
	if err != nil {
		return nil, err
	}
	for _, v := range rows.Vals {
		if len(v) >= 3 && v[0] != nil && v[1] != nil {
			n, _ := strconv.ParseInt(*v[1], 10, 64)
			var id int64
			if v[2] != nil {
				id, _ = strconv.ParseInt(*v[2], 10, 64)
			}
			out[*v[0]] = CursorFull{TS: n, ID: id, Src: "postgres"}
		}
	}
	return out, nil
}

// sanitizeIdent strips anything outside [a-z0-9_-] , device ids are ours, but defense costs a line.
func sanitizeIdent(s string) string {
	var b strings.Builder
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '_' || r == '-' {
			b.WriteRune(r)
		}
	}
	return b.String()
}

// FramesHave reports which of the given content hashes are already archived , the pre-upload
// existence check. The phone hashes a file locally (cheap) and skips the upload (expensive: a 4K
// video is hundreds of MB) for anything the box confirms. Input hashes are validated hex by the
// caller; this builds an IN list, capped, and returns the subset present.
func (s *NotifStore) FramesHave(slot int, hashes []string) (map[string]bool, error) {
	have := map[string]bool{}
	if len(hashes) == 0 {
		return have, nil
	}
	if len(hashes) > 200 {
		hashes = hashes[:200]
	}
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	in := "'" + strings.Join(hashes, "','") + "'" // caller validated: lowercase hex only, no quoting risk
	rows, err := c.Query("SELECT hash FROM frames WHERE hash IN (" + in + ")")
	if err != nil {
		return nil, err
	}
	for _, v := range rows.Vals {
		if len(v) > 0 && v[0] != nil {
			have[*v[0]] = true
		}
	}
	return have, nil
}

// FrameKinds says what each of the given frames is ("photo" or "video"), so the app can open a
// strip of hashes (On This Day, an outing's covers) in the right viewer. Unknown hashes are left
// out. At most 200; the caller has validated them to lowercase hex.
func (s *NotifStore) FrameKinds(slot int, hashes []string) (map[string]string, error) {
	out := map[string]string{}
	if len(hashes) == 0 {
		return out, nil
	}
	if len(hashes) > 200 {
		hashes = hashes[:200]
	}
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	in := "'" + strings.Join(hashes, "','") + "'" // caller validated: lowercase hex only, no quoting risk
	rows, err := c.Query("SELECT hash, kind FROM frames WHERE hash IN (" + in + ")")
	if err != nil {
		return nil, err
	}
	for _, v := range rows.Vals {
		if len(v) > 1 && v[0] != nil && v[1] != nil {
			out[*v[0]] = *v[1]
		}
	}
	return out, nil
}

// FrameThumbPath returns the on-volume path of a frame's thumbnail ("" if none , e.g. videos).
// FramePreviewPath , the big derived JPEG for the full-screen viewer (falls back to the thumb when
// a preview was never rendered).
func (s *NotifStore) FramePreviewPath(slot int, hash string) (string, error) {
	c, err := s.pg(slot)
	if err != nil {
		return "", err
	}
	rows, err := c.Query("SELECT preview_path, thumb_path FROM frames WHERE hash = $1", hash)
	if err != nil || len(rows.Vals) == 0 {
		return "", err
	}
	v := rows.Vals[0]
	if len(v) > 0 && v[0] != nil && *v[0] != "" {
		return *v[0], nil
	}
	if len(v) > 1 && v[1] != nil {
		return *v[1], nil
	}
	return "", nil
}

func (s *NotifStore) FrameThumbPath(slot int, hash string) (string, error) {
	c, err := s.pg(slot)
	if err != nil {
		return "", err
	}
	rows, err := c.Query("SELECT thumb_path FROM frames WHERE hash = $1", hash)
	if err != nil {
		return "", err
	}
	if len(rows.Vals) == 0 || len(rows.Vals[0]) == 0 || rows.Vals[0][0] == nil {
		return "", nil
	}
	return *rows.Vals[0][0], nil
}

func NewNotifStore(pgSocketFor func(slot int) string) *NotifStore {
	return &NotifStore{
		pgSocketFor: pgSocketFor,
		rw:          map[int]*poltergres.ReadWrite{},
		rd:          map[int]*apparedis.ReadWrite{},
	}
}

// pg returns (lazily building) the slot's ghost_rw poltergres client. NotifStore both reads and writes, so
// it uses the write role for everything , simpler than juggling two connections for a store whose
// reads and writes interleave constantly.
// DB is the slot's connection for the read helpers that take a Querier (news, rates, countries).
func (s *NotifStore) DB(slot int) (*poltergres.ReadWrite, error) { return s.pg(slot) }

// Cache is the slot's Redis, for the hot copies the phone reads first (hot.go).
func (s *NotifStore) Cache(slot int) (*apparedis.ReadWrite, error) { return s.rds(slot) }

func (s *NotifStore) pg(slot int) (*poltergres.ReadWrite, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if c, ok := s.rw[slot]; ok {
		return c, nil
	}
	mount := filepath.Dir(s.pgSocketFor(slot))
	cfg, err := LoadServicesConfig(mount)
	if err != nil {
		return nil, err
	}
	sockDir := s.pgSocketFor(slot)
	c := poltergres.NewReadWrite(sockDir, cfg.Postgres.Port, cfg.Postgres.RWUser, cfg.Postgres.RWPass, cfg.Postgres.Name)
	s.rw[slot] = c
	return c, nil
}

// rds returns (lazily building) the slot's ghost_rw redis client.
func (s *NotifStore) rds(slot int) (*apparedis.ReadWrite, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if c, ok := s.rd[slot]; ok {
		return c, nil
	}
	mount := filepath.Dir(s.pgSocketFor(slot))
	cfg, err := LoadServicesConfig(mount)
	if err != nil {
		return nil, err
	}
	c := apparedis.NewReadWrite(cfg.Redis.Port, cfg.Redis.RWUser, cfg.Redis.RWPass)
	s.rd[slot] = c
	return c, nil
}

// Produce stores a new notification: insert into Postgres (durable, returns the assigned id), then
// LPUSH the JSON onto the Redis last-100 list and trim. Called by the daemons; mute does NOT gate this
// (notifications are always produced and stored).
func (s *NotifStore) Produce(slot int, n Notification) error {
	id, err := s.insertPostgres(slot, n)
	if err != nil {
		return err
	}
	n.ID = id
	if n.Created == 0 {
		n.Created = time.Now().Unix()
	}
	blob, err := json.Marshal(n)
	if err != nil {
		return err
	}
	if err := s.redis(slot, "LPUSH", recentKey, string(blob)); err != nil {
		return err
	}
	return s.redis(slot, "LTRIM", recentKey, "0", strconv.Itoa(recentCap-1))
}

// PushBatch is what the poller calls: returns the notifications to push to `device` (those newer than
// the device cursor, with muted scopes removed), and advances the cursor past the FULL not-yet-pushed
// set (muted included) so muted ones are never pushed later. muted(service) decides per-service; a nil
// muted func means nothing is muted.
func (s *NotifStore) PushBatch(slot int, device string, muted func(service string) bool) ([]Notification, error) {
	cursor, _ := s.getCursor(slot, device) // 0 if unset
	// The rows come from Postgres, not the Redis list: framed's weekly highlight, shadowd's
	// observations and watchd's service alerts INSERT straight into the table and never touched
	// the list, so the phone never saw them. The list stays as Produce's cache; the table is the
	// truth and holds everything.
	recent, err := s.sinceID(slot, cursor, recentCap)
	if err != nil {
		if recent, err = s.readRecent(slot); err != nil {
			return nil, err
		}
	}

	// (2) not-yet-pushed = id > cursor. Track the max id across ALL of them for the cursor advance.
	var maxID int64 = cursor
	fresh := make([]Notification, 0, len(recent))
	for _, n := range recent {
		if n.ID <= cursor {
			continue
		}
		if n.ID > maxID {
			maxID = n.ID
		}
		fresh = append(fresh, n)
	}

	// (5) advance the cursor past everything fresh, BEFORE removing muted , so muted ones are passed
	// over (Option A: skipped from push, not delivered later).
	if maxID > cursor {
		if err := s.setCursor(slot, device, maxID); err != nil {
			return nil, err
		}
	}

	// (3) drop muted from the returned payload.
	out := make([]Notification, 0, len(fresh))
	for _, n := range fresh {
		if muted != nil && muted(n.Service) {
			continue
		}
		out = append(out, n)
	}
	return out, nil
}

// List returns the in-app notification history (newest first, up to limit), from Postgres , the full
// list regardless of mute or push cursor, with seen/delete and ask (options/answer) state.
func (s *NotifStore) List(slot int, limit int) ([]Notification, error) {
	if limit <= 0 || limit > 500 {
		limit = 100
	}
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query("SELECT id, service, kind, title, body, seen, "+
		"coalesce(options,''), coalesce(answer,''), coalesce(extract(epoch from answered)::bigint,0), "+
		"extract(epoch from created)::bigint, link "+
		"FROM notifications WHERE created >= to_timestamp($2) ORDER BY id DESC LIMIT $1", limit, time.Now().Add(-NotifKeep).Unix())
	if err != nil {
		return nil, err
	}
	res := make([]Notification, 0, len(rows.Vals))
	for _, r := range rows.Vals {
		if len(r) < 11 {
			continue
		}
		cell := func(i int) string {
			if r[i] == nil {
				return ""
			}
			return *r[i]
		}
		id, _ := strconv.ParseInt(cell(0), 10, 64)
		answered, _ := strconv.ParseInt(cell(8), 10, 64)
		created, _ := strconv.ParseInt(cell(9), 10, 64)
		n := Notification{
			ID: id, Service: cell(1), Kind: cell(2), Title: cell(3), Body: cell(4),
			Seen: cell(5) == "t", Answer: cell(7), Answered: answered, Created: created, Link: cell(10),
		}
		if o := cell(6); o != "" {
			_ = json.Unmarshal([]byte(o), &n.Options) // options is a JSON array; ignore if malformed
		}
		res = append(res, n)
	}
	return res, nil
}

// Answer records the user's choice for an ask. It fetches the stored options for that id, rejects a
// choice that is not one of them (and rejects answering a non-ask or an already-answered one), then
// writes answer + answered. Postgres is the source of truth for answered state, same as seen; the
// Redis push cache is not rewritten (the ask was already pushed, and the app reads answered state
// from the list). Returns ErrNotAsk / ErrBadChoice / ErrAlreadyAnswered for the endpoint to surface.
func (s *NotifStore) Answer(slot int, id int64, choice string) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	rows, err := c.Query(
		"SELECT coalesce(options,''), coalesce(answer,'') FROM notifications WHERE id = $1", id)
	if err != nil {
		return err
	}
	if len(rows.Vals) == 0 {
		return ErrNoNotif
	}
	optionsJSON, prevAnswer := "", ""
	if r := rows.Vals[0]; len(r) >= 2 {
		if r[0] != nil {
			optionsJSON = *r[0]
		}
		if r[1] != nil {
			prevAnswer = *r[1]
		}
	}
	if optionsJSON == "" {
		return ErrNotAsk
	}
	var options []string
	if json.Unmarshal([]byte(optionsJSON), &options) != nil || len(options) == 0 {
		return ErrNotAsk
	}
	if prevAnswer != "" {
		return ErrAlreadyAnswered
	}
	valid := false
	for _, o := range options {
		if o == choice {
			valid = true
			break
		}
	}
	if !valid {
		return ErrBadChoice
	}
	return c.Exec("UPDATE notifications SET answer = $1, answered = now() WHERE id = $2", choice, id)
}

// MarkSeen sets the seen flag on a notification (the app calls this when it is viewed).
func (s *NotifStore) MarkSeen(slot int, id int64) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	return c.Exec("UPDATE notifications SET seen = TRUE WHERE id = $1", id)
}

// Delete removes a notification forever (Postgres). It stays in the Redis last-100 until it ages out
// of the window; the poller filters deleted ids out by virtue of the cursor having passed them, and
// the in-app list reads Postgres, so a deleted one is gone from the list immediately.
func (s *NotifStore) Delete(slot int, id int64) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	return c.Exec("DELETE FROM notifications WHERE id = $1", id)
}

// PruneNotifications deletes what is older than a week (NotifKeep), from Postgres and from the
// Redis list of the last hundred. Returns how many rows went.
func (s *NotifStore) PruneNotifications(slot int, now time.Time) (int, error) {
	c, err := s.pg(slot)
	if err != nil {
		return 0, err
	}
	rows, err := c.Query("WITH gone AS (DELETE FROM notifications WHERE created < to_timestamp($1) RETURNING 1) SELECT count(*) FROM gone",
		now.Add(-NotifKeep).Unix())
	if err != nil {
		return 0, err
	}
	n := 0
	if len(rows.Vals) == 1 && rows.Vals[0][0] != nil {
		n, _ = strconv.Atoi(*rows.Vals[0][0])
	}
	// the Redis list is Produce's cache: what is left of it past a week goes too
	if recent, err := s.readRecent(slot); err == nil {
		cut := now.Add(-NotifKeep).Unix()
		keep := 0
		for _, r := range recent {
			if r.Created >= cut || r.Created == 0 {
				keep++
			}
		}
		switch {
		case keep == 0 && len(recent) > 0:
			_ = s.redis(slot, "DEL", recentKey)
		case keep < len(recent):
			_ = s.redis(slot, "LTRIM", recentKey, "0", strconv.Itoa(keep-1))
		}
	}
	return n, nil
}

// --- helpers ---

// sinceID is the notifications with id > after, oldest first, at most limit, from Postgres.
func (s *NotifStore) sinceID(slot int, after int64, limit int) ([]Notification, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query("SELECT id, service, kind, title, body, coalesce(options,''), extract(epoch from created)::bigint, link "+
		"FROM notifications WHERE id > $1 ORDER BY id LIMIT $2", after, limit)
	if err != nil {
		return nil, err
	}
	res := make([]Notification, 0, len(rows.Vals))
	for _, r := range rows.Vals {
		if len(r) < 8 || r[0] == nil {
			continue
		}
		cell := func(i int) string {
			if r[i] == nil {
				return ""
			}
			return *r[i]
		}
		id, _ := strconv.ParseInt(cell(0), 10, 64)
		created, _ := strconv.ParseInt(cell(6), 10, 64)
		n := Notification{ID: id, Service: cell(1), Kind: cell(2), Title: cell(3), Body: cell(4), Created: created, Link: cell(7)}
		if o := cell(5); o != "" {
			_ = json.Unmarshal([]byte(o), &n.Options)
		}
		res = append(res, n)
	}
	return res, nil
}

func (s *NotifStore) readRecent(slot int) ([]Notification, error) {
	c, err := s.rds(slot)
	if err != nil {
		return nil, err
	}
	items, err := c.LRange(recentKey, 0, -1)
	if err != nil {
		return nil, fmt.Errorf("read recent: %w", err)
	}
	var res []Notification
	for _, line := range items {
		var n Notification
		if json.Unmarshal([]byte(line), &n) == nil {
			res = append(res, n)
		}
	}
	return res, nil
}

func (s *NotifStore) getCursor(slot int, device string) (int64, error) {
	c, err := s.rds(slot)
	if err != nil {
		return 0, err
	}
	v, ok, err := c.Get(cursorKey(device))
	if err != nil || !ok || v == "" {
		return 0, err
	}
	id, perr := strconv.ParseInt(v, 10, 64)
	if perr != nil {
		return 0, nil
	}
	return id, nil
}

// MoveDevice follows a phone to its new certificate (a device key rotation, secd rekey.go): its
// notification push position, its photo and video sync positions and its name move from the old
// device key to the new one, so the rotation re-sends nothing and the devices screen still knows
// the phone. Frames and voice notes keep the key they arrived under (that is their provenance).
func (s *NotifStore) MoveDevice(slot int, from, to string) error {
	if from == "" || to == "" || from == to {
		return nil
	}
	if cur, err := s.getCursor(slot, from); err == nil && cur > 0 {
		if have, _ := s.getCursor(slot, to); cur > have {
			if err := s.setCursor(slot, to, cur); err != nil {
				return err
			}
		}
	}
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	if err := c.Exec(`INSERT INTO sync_cursors (device, kind, ts, id, updated_at)
		SELECT $1, kind, ts, id, updated_at FROM sync_cursors WHERE device = $2
		ON CONFLICT (device, kind) DO UPDATE SET
			ts = GREATEST(sync_cursors.ts, EXCLUDED.ts),
			id = CASE WHEN EXCLUDED.ts >= sync_cursors.ts THEN EXCLUDED.id ELSE sync_cursors.id END`, to, from); err != nil {
		return err
	}
	if err := c.Exec("DELETE FROM sync_cursors WHERE device = $1", from); err != nil {
		return err
	}
	if err := c.Exec(`INSERT INTO device_names (device, name, model, first_seen, stable_id)
		SELECT $1, name, model, first_seen, stable_id FROM device_names WHERE device = $2
		ON CONFLICT (device) DO NOTHING`, to, from); err != nil {
		return err
	}
	if err := c.Exec("DELETE FROM device_names WHERE device = $1", from); err != nil {
		return err
	}
	s.cursorMirrorClear(slot, from)
	s.cursorMirrorClear(slot, to)
	return nil
}

func (s *NotifStore) setCursor(slot int, device string, id int64) error {
	return s.redis(slot, "SET", cursorKey(device), strconv.FormatInt(id, 10))
}

func cursorKey(device string) string { return "notifications:cursor:" + device }

func (s *NotifStore) insertPostgres(slot int, n Notification) (int64, error) {
	created := n.Created
	if created == 0 {
		created = time.Now().Unix()
	}
	// options is stored as a JSON array of choices (empty string when this is not an ask). A freshly
	// produced ask is always pending: answer='' answered NULL.
	optionsJSON := ""
	if len(n.Options) > 0 {
		b, err := json.Marshal(n.Options)
		if err != nil {
			return 0, fmt.Errorf("marshal options: %w", err)
		}
		optionsJSON = string(b)
	}
	c, err := s.pg(slot)
	if err != nil {
		return 0, err
	}
	rows, err := c.Query(
		"INSERT INTO notifications (service, kind, title, body, seen, options, created, link) "+
			"VALUES ($1,$2,$3,$4, FALSE, $5, to_timestamp($6), $7) RETURNING id",
		n.Service, n.Kind, n.Title, n.Body, optionsJSON, created, n.Link)
	if err != nil {
		return 0, err
	}
	if len(rows.Vals) == 0 || len(rows.Vals[0]) == 0 || rows.Vals[0][0] == nil {
		return 0, fmt.Errorf("insert returned no id")
	}
	id, err := strconv.ParseInt(*rows.Vals[0][0], 10, 64)
	if err != nil {
		return 0, fmt.Errorf("bad id: %w", err)
	}
	return id, nil
}

// redis runs a fire-and-forget write via the native ghost_rw client.
func (s *NotifStore) redis(slot int, args ...string) error {
	c, err := s.rds(slot)
	if err != nil {
		return err
	}
	_, err = c.Do(args...)
	return err
}

// ChatRename sets a conversation's title. The one WRITE in the otherwise read-only chats surface
// secd exposes , justified the same way the tag override was: a title the PERSON chose outranks the
// derived one, permanently (synthd's auto-titling only ever fills empty titles, so a rename sticks).
// Returns whether a row actually changed, so the endpoint can appear-down on a bogus id instead of
// answering ok about nothing.
func (s *NotifStore) ChatRename(slot int, chatID int64, title string) (bool, error) {
	db, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	rows, err := db.Query(
		"UPDATE chats SET title = $1, updated_at = (extract(epoch from now())*1000)::bigint WHERE id = $2 RETURNING id",
		title, chatID)
	if err != nil {
		return false, err
	}
	return len(rows.Vals) > 0, nil
}

// ChatDelete removes a conversation and its messages. Deletion is the person's call and it is
// REAL: rows gone, not flagged , the box stores conversations for the person, not about them.
// Messages first, then the chat, so a failure between the two leaves an empty chat (visible,
// deletable again) rather than orphaned messages under a missing chat.
func (s *NotifStore) ChatDelete(slot int, chatID int64) (bool, error) {
	db, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	if err := db.Exec("DELETE FROM chat_messages WHERE chat_id = $1", chatID); err != nil {
		return false, err
	}
	rows, err := db.Query("DELETE FROM chats WHERE id = $1 RETURNING id", chatID)
	if err != nil {
		return false, err
	}
	// The transcript's copy in the journal goes too. It used to stay: the next distil pass made
	// memories from the deleted chat, and the read-again pass quoted it (audit run 2). What was
	// already made from it stays, as with a deleted voice note: a memory is the person's to
	// keep or delete on MEMORIES, and one whose record is gone is marked as such there. The
	// sentences the read-again pass copied out of this transcript are removed.
	ref := "chat:" + strconv.FormatInt(chatID, 10)
	if err := db.Exec("DELETE FROM journal_entries WHERE source = 'ghost.noted' AND ref = $1", ref); err != nil {
		return len(rows.Vals) > 0, err
	}
	if err := db.Exec(`UPDATE memories SET meta = jsonb_set(meta, '{doubt}', (meta->'doubt') - 'found')
		WHERE meta IS NOT NULL AND jsonb_exists(meta, 'doubt') AND meta->'doubt'->>'ref' = $1`, ref); err != nil {
		return len(rows.Vals) > 0, err
	}
	if err := unquoteFacts(db, ref); err != nil {
		return len(rows.Vals) > 0, err
	}
	// the days that named this chat are told again without it (synthd's pass sees the words
	// taken back and drops the model's text)
	return len(rows.Vals) > 0, nil
}

// unquoteFacts removes, from every person's facts made from ref, the sentence the read-again
// pass copied out of that record. The doubt stays, in the box's own words.
func unquoteFacts(db *poltergres.ReadWrite, ref string) error {
	rows, err := db.Query("SELECT id, meta::text FROM memories WHERE kind = 'person' AND meta IS NOT NULL AND position($1 in meta::text) > 0", ref)
	if err != nil {
		return err
	}
	for _, v := range rows.Vals {
		if len(v) < 2 || v[0] == nil || v[1] == nil {
			continue
		}
		var meta map[string]any
		if json.Unmarshal([]byte(*v[1]), &meta) != nil {
			continue
		}
		facts, _ := meta["facts"].([]any)
		changed := false
		for _, f := range facts {
			fm, ok := f.(map[string]any)
			if !ok || fm["ref"] != ref {
				continue
			}
			if d, _ := fm["doubt"].(string); d != "" && d != factDoubtPlain {
				fm["doubt"] = factDoubtPlain
				changed = true
			}
		}
		if !changed {
			continue
		}
		mb, _ := json.Marshal(meta)
		if err := db.Exec("UPDATE memories SET meta = $2::jsonb WHERE id = $1", *v[0], string(mb)); err != nil {
			return err
		}
	}
	return nil
}

// factDoubtPlain is a fact's doubt with nothing quoted (ghost.synthd writes the same words
// when the model gave no sentence).
const factDoubtPlain = "the record does not say this"

// GeoPoint is one photo location for the map overlay.
type GeoPoint struct {
	Hash    string  `json:"hash"`
	Lat     float64 `json:"lat"`
	Lon     float64 `json:"lon"`
	TakenAt int64   `json:"taken_at"`
	Place   string  `json:"place"`
}

// FramesGeo returns GPS-bearing frames inside a bounding box (or everything geotagged when the box
// is the whole world), newest first, capped. The map overlay's data: dots, not imagery.
func (s *NotifStore) FramesGeo(slot int, minLat, maxLat, minLon, maxLon float64, limit int) ([]GeoPoint, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if limit <= 0 || limit > 5000 {
		limit = 5000
	}
	rows, err := c.Query(
		"SELECT hash, lat, lon, taken_at, place FROM frames WHERE has_gps AND lat BETWEEN $1 AND $2 AND lon BETWEEN $3 AND $4 ORDER BY taken_at DESC LIMIT "+strconv.Itoa(limit),
		minLat, maxLat, minLon, maxLon)
	if err != nil {
		return nil, err
	}
	out := make([]GeoPoint, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 5 || v[0] == nil {
			continue
		}
		g := GeoPoint{Hash: *v[0]}
		if v[1] != nil {
			g.Lat, _ = strconv.ParseFloat(*v[1], 64)
		}
		if v[2] != nil {
			g.Lon, _ = strconv.ParseFloat(*v[2], 64)
		}
		if v[3] != nil {
			g.TakenAt, _ = strconv.ParseInt(*v[3], 10, 64)
		}
		if v[4] != nil {
			g.Place = *v[4]
		}
		out = append(out, g)
	}
	return out, nil
}

// FramesSearch matches frames whose PLACE hierarchy, display name, or tags contain every term ,
// "waterfall vancouver island" finds a photo tagged waterfall whose place mentions Vancouver
// Island, in any combination across the three surfaces. AND semantics per term, ILIKE per surface,
// newest first. This is the location-and-tags search; free-prose search stays with ghost.searchd.
func (s *NotifStore) FramesSearch(slot int, q string, limit int) ([]FrameRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if limit <= 0 || limit > 200 {
		limit = 60
	}
	terms := strings.Fields(strings.TrimSpace(q))
	if len(terms) > 8 {
		terms = terms[:8]
	}
	if len(terms) == 0 {
		return nil, nil
	}
	sql := `SELECT f.hash, f.taken_at, f.kind, f.bytes, f.display_name, f.place, f.description, f.duration_ms FROM frames f WHERE true`
	args := []any{}
	for i, t := range terms {
		sql += ` AND (f.place ILIKE $` + strconv.Itoa(i+1) +
			` OR f.display_name ILIKE $` + strconv.Itoa(i+1) +
			` OR EXISTS (SELECT 1 FROM frame_tags ft WHERE ft.hash = f.hash AND ft.source <> 'user_removed' AND ft.tag ILIKE $` + strconv.Itoa(i+1) + `))`
		args = append(args, "%"+t+"%")
	}
	sql += ` ORDER BY f.taken_at DESC LIMIT ` + strconv.Itoa(limit)
	rows, err := c.Query(sql, args...)
	if err != nil {
		return nil, err
	}
	// the same row as the paged list, tags included: a result opened from the search used to
	// show "none yet" for tags it plainly matched on
	out := scanFrameRows(rows.Vals)
	attachTags(c, out)
	return out, nil
}

// MemoryRow is one distilled memory for the app's MEMORIES screen.
type MemoryRow struct {
	ID        int64           `json:"id"`
	Title     string          `json:"title"`
	Body      string          `json:"body"`
	Kind      string          `json:"kind"`
	Source    int64           `json:"source_chat,omitempty"`
	CreatedAt int64           `json:"created_at"`
	Meta      json.RawMessage `json:"meta,omitempty"` // kind='outing': the structured detail synthd computed
	// Ref is what the memory was made from, when it was a day or an outing ("day:2026-10-03",
	// "outing:2026-09-28"): the memory's own page opens that day from it.
	Ref string `json:"ref,omitempty"`
	// Edited says the person wrote or rewrote it (kind=user from birth, or an edit by hand):
	// its words stand as written, and the phone shows them in ink rather than the box's grey.
	Edited bool `json:"edited,omitempty"`
	// Anchor says the person marked it as one of the few memories their life hangs on
	// (memories.anchored_at). Front says it is on today's front page, what every chat starts from.
	Anchor bool `json:"anchor,omitempty"`
	Front  bool `json:"front,omitempty"`
}

// MemoryLink is one neighbour of a memory, for its page: the other memory, and why the box keeps
// the two together (memory_links.why: part, names, place, written, month).
type MemoryLink struct {
	ID        int64  `json:"id"`
	Title     string `json:"title"`
	Kind      string `json:"kind"`
	Why       string `json:"why"`
	Ref       string `json:"ref,omitempty"`
	Anchor    bool   `json:"anchor,omitempty"`
	CreatedAt int64  `json:"created_at"`
}

// FrontPageKey is the setting ghost.synthd keeps today's front page in ({day, sig, ids, text}):
// the opening every chat starts from. Emptied here whenever the person changes what it could be
// made of (an anchor set or lifted, a memory edited or deleted), so the next chat chooses again.
const FrontPageKey = "front_page"

// DayRow is one prebuilt day summary (ghost.synthd's day_summaries) as the app reads it.
type DayRow struct {
	Day       string          `json:"day"`
	Title     string          `json:"title"`
	Summary   string          `json:"summary"`
	WrittenBy string          `json:"writtenBy"`
	BuiltAt   int64           `json:"builtAt"`
	Facts     json.RawMessage `json:"facts,omitempty"` // the sheet: photos, covers, places, tags, the route, health, notes
}

// DayOne is one day's summary row, or an empty row (Day set, Summary "") when none is built yet.
func (s *NotifStore) DayOne(slot int, day string) (DayRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return DayRow{}, err
	}
	rows, err := c.Query("SELECT day, title, summary, written_by, built_at, facts::text FROM day_summaries WHERE day = $1", day)
	if err != nil {
		return DayRow{}, err
	}
	out := DayRow{Day: day}
	if len(rows.Vals) == 1 && len(rows.Vals[0]) >= 6 {
		v := rows.Vals[0]
		if v[1] != nil {
			out.Title = *v[1]
		}
		if v[2] != nil {
			out.Summary = *v[2]
		}
		if v[3] != nil {
			out.WrittenBy = *v[3]
		}
		if v[4] != nil {
			out.BuiltAt, _ = strconv.ParseInt(*v[4], 10, 64)
		}
		if v[5] != nil && json.Valid([]byte(*v[5])) {
			out.Facts = json.RawMessage(*v[5])
		}
	}
	return out, nil
}

// CheckedIn: the day's check-in is in the journal (noted has taken it from its inbox).
func (s *NotifStore) CheckedIn(slot int, day string) (bool, error) {
	c, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	rows, err := c.Query("SELECT 1 FROM journal_entries WHERE source = 'ghost.noted' AND title = $1 LIMIT 1", "Daily check-in "+day)
	if err != nil {
		return false, err
	}
	return len(rows.Vals) > 0, nil
}

// DaysList returns day summaries newest first, before a day (exclusive; "" = the newest), up to limit.
func (s *NotifStore) DaysList(slot int, before string, limit int) ([]DayRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if limit <= 0 || limit > 400 {
		limit = 60
	}
	q := "SELECT day, title, summary, written_by, built_at, facts::text FROM day_summaries WHERE summary <> ''"
	args := []any{}
	if before != "" {
		q += " AND day < $1"
		args = append(args, before)
	}
	rows, err := c.Query(q+" ORDER BY day DESC LIMIT "+strconv.Itoa(limit), args...)
	if err != nil {
		return nil, err
	}
	out := make([]DayRow, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 6 || v[0] == nil {
			continue
		}
		d := DayRow{Day: *v[0]}
		if v[1] != nil {
			d.Title = *v[1]
		}
		if v[2] != nil {
			d.Summary = *v[2]
		}
		if v[3] != nil {
			d.WrittenBy = *v[3]
		}
		if v[4] != nil {
			d.BuiltAt, _ = strconv.ParseInt(*v[4], 10, 64)
		}
		if v[5] != nil && json.Valid([]byte(*v[5])) {
			d.Facts = json.RawMessage(*v[5])
		}
		out = append(out, d)
	}
	return out, nil
}

// memoryCols is what the memory rows are read with, in memoryRows' order.
const memoryCols = "SELECT id, title, body, kind, COALESCE(source_chat,0), created_at, meta::text, COALESCE(source_ref,''), user_edited, (anchored_at IS NOT NULL) FROM memories WHERE NOT tombstoned "

// MemoriesList returns live (non-tombstoned) memories, newest first, the whole ones (a trip,
// a lone outing, a person, a distilled fact) before the parts (an outing or a day folded under
// a trip, meta.part_of), so a feed cut at the limit keeps every trip and loses old parts first.
// Until 10 October 2026 the order was the clock alone and the limit 200, and a trip from June
// fell off the feed once two hundred newer days and outings had been written: it "disappeared".
// MemoriesPartsOf is the parts of one whole, for its page. The anchors come before everything:
// the person marked them, so no limit may cut them and no newer day may sit above them. The rows
// on today's front page are marked (Front), so the phone can say what every chat starts from.
func (s *NotifStore) MemoriesList(slot int, limit int) ([]MemoryRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if limit <= 0 || limit > 2000 {
		limit = 600
	}
	rows, err := c.Query(memoryCols + "ORDER BY (anchored_at IS NULL), (meta IS NOT NULL AND jsonb_exists(meta, 'part_of')), created_at DESC LIMIT " + strconv.Itoa(limit))
	if err != nil {
		return nil, err
	}
	return s.markFront(slot, memoryRows(rows)), nil
}

// markFront marks the rows that are on today's front page (FrontPageKey's ids).
func (s *NotifStore) markFront(slot int, out []MemoryRow) []MemoryRow {
	if len(out) == 0 {
		return out
	}
	if v, gerr := s.GetSetting(slot, FrontPageKey); gerr == nil && v != "" {
		var fp struct {
			IDs []int64 `json:"ids"`
		}
		if json.Unmarshal([]byte(v), &fp) == nil && len(fp.IDs) > 0 {
			on := make(map[int64]bool, len(fp.IDs))
			for _, id := range fp.IDs {
				on[id] = true
			}
			for i := range out {
				out[i].Front = on[out[i].ID]
			}
		}
	}
	return out
}

// MemoryByID is one live memory, for its page: the page used to find its row by reading the
// whole feed, which is cut at a limit, so a day folded under an old trip or month (the rows the
// cut loses first) opened as "not on the box any more". Empty when there is no such live memory.
func (s *NotifStore) MemoryByID(slot int, id int64) ([]MemoryRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query(memoryCols+"AND id = $1", id)
	if err != nil {
		return nil, err
	}
	return s.markFront(slot, memoryRows(rows)), nil
}

// MemoryByRef is the live whole a part names in meta.part_of ("trip:2026-09-12",
// "outing:2026-09-28", "month:2026-08"), for the part's page; empty when there is none.
func (s *NotifStore) MemoryByRef(slot int, ref string) ([]MemoryRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query(memoryCols+"AND source_ref = $1 AND kind IN ('trip','outing','month','day') ORDER BY id LIMIT 1", ref)
	if err != nil {
		return nil, err
	}
	return s.markFront(slot, memoryRows(rows)), nil
}

// MemoriesPartsOf is the memories folded under one whole (meta.part_of = ref: a trip's outings
// and days), oldest first, for the whole's page.
func (s *NotifStore) MemoriesPartsOf(slot int, ref string) ([]MemoryRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query(memoryCols+"AND meta IS NOT NULL AND meta->>'part_of' = $1 ORDER BY created_at ASC LIMIT 400", ref)
	if err != nil {
		return nil, err
	}
	return memoryRows(rows), nil
}

// memoryRows reads memoryCols' rows. The ref is given for the kinds the app files by it (a day,
// an outing, a trip); a chat's ref stays the box's own.
func memoryRows(rows *poltergres.Rows) []MemoryRow {
	out := make([]MemoryRow, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 6 || v[0] == nil {
			continue
		}
		var m MemoryRow
		if len(v) > 6 && v[6] != nil && json.Valid([]byte(*v[6])) {
			m.Meta = json.RawMessage(*v[6])
		}
		m.ID, _ = strconv.ParseInt(*v[0], 10, 64)
		if v[1] != nil {
			m.Title = *v[1]
		}
		if v[2] != nil {
			m.Body = *v[2]
		}
		if v[3] != nil {
			m.Kind = *v[3]
		}
		if v[4] != nil {
			m.Source, _ = strconv.ParseInt(*v[4], 10, 64)
		}
		if v[5] != nil {
			m.CreatedAt, _ = strconv.ParseInt(*v[5], 10, 64)
		}
		if len(v) > 7 && v[7] != nil && (strings.HasPrefix(*v[7], "day:") || strings.HasPrefix(*v[7], "outing:") || strings.HasPrefix(*v[7], "trip:") || strings.HasPrefix(*v[7], "month:")) {
			m.Ref = *v[7]
		}
		if len(v) > 8 && v[8] != nil {
			m.Edited = *v[8] == "t" || *v[8] == "true"
		}
		if len(v) > 9 && v[9] != nil {
			m.Anchor = *v[9] == "t" || *v[9] == "true"
		}
		out = append(out, m)
	}
	return out
}

// TasteJSON is what synthd last wrote about what the person likes to photograph (settings
// 'synthd_taste'), raw; "" when no pass has run yet.
func (s *NotifStore) TasteJSON(slot int) (string, error) {
	c, err := s.pg(slot)
	if err != nil {
		return "", err
	}
	rows, err := c.Query("SELECT value FROM settings WHERE key = 'synthd_taste'")
	if err != nil {
		return "", err
	}
	if len(rows.Vals) == 1 && rows.Vals[0][0] != nil {
		return *rows.Vals[0][0], nil
	}
	return "", nil
}

// SpotsNear is the GeoNames points within about km of (lat, lon) that a taste can point at:
// spots (S), parks (K), physical features (F) and villages (P/PPL). Bounded; the ranking in
// internal/outings does the rest.
func (s *NotifStore) SpotsNear(slot int, lat, lon, km float64) ([]outings.Spot, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	return QuerySpotsNear(c, lat, lon, km)
}

// Querier is anything that runs a parameterised query , a ReadWrite or a ReadOnly connection ,
// so synthd (its own connection) and secd (NotifStore's) share one copy of the geo SQL.
type Querier interface {
	Query(sql string, args ...any) (*poltergres.Rows, error)
}

// QuerySpotsNear is SpotsNear over any connection.
func QuerySpotsNear(c Querier, lat, lon, km float64) ([]outings.Spot, error) {
	dLat := km / 111.0
	cosLat := math.Cos(lat * math.Pi / 180)
	if cosLat < 0.05 {
		cosLat = 0.05
	}
	dLon := km / (111.0 * cosLat)
	rows, err := c.Query(`
		SELECT name, fcode, lat, lon, country, admin1 FROM geo_points
		WHERE lat BETWEEN $1 AND $2 AND lon BETWEEN $3 AND $4
		  AND (kind IN ('S','K','F') OR (kind = 'P' AND fcode = 'PPL'))
		LIMIT 3000`, lat-dLat, lat+dLat, lon-dLon, lon+dLon)
	if err != nil {
		return nil, err
	}
	out := make([]outings.Spot, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 6 || v[0] == nil || v[1] == nil || v[2] == nil || v[3] == nil {
			continue
		}
		sp := outings.Spot{Name: *v[0], FCode: *v[1]}
		sp.Lat, _ = strconv.ParseFloat(*v[2], 64)
		sp.Lon, _ = strconv.ParseFloat(*v[3], 64)
		if v[4] != nil {
			sp.Country = *v[4]
		}
		if v[5] != nil {
			sp.Admin1 = *v[5]
		}
		out = append(out, sp)
	}
	return out, nil
}

// PhotoCellsNear counts the person's geotagged photos within about km of (lat, lon) on a ~1 km
// grid (two decimals of a degree), so "have I photographed near this spot" is a lookup in a small
// map rather than a query per candidate. The key is "lat2,lon2" as the grid rounds it.
func (s *NotifStore) PhotoCellsNear(slot int, lat, lon, km float64) (map[[2]int]int, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	return QueryPhotoCellsNear(c, lat, lon, km)
}

// QueryPhotoCellsNear is PhotoCellsNear over any connection.
func QueryPhotoCellsNear(c Querier, lat, lon, km float64) (map[[2]int]int, error) {
	dLat := km / 111.0
	cosLat := math.Cos(lat * math.Pi / 180)
	if cosLat < 0.05 {
		cosLat = 0.05
	}
	dLon := km / (111.0 * cosLat)
	rows, err := c.Query(`
		SELECT round(lat::numeric, 2)::text, round(lon::numeric, 2)::text, count(*)::text FROM frames
		WHERE has_gps AND lat BETWEEN $1 AND $2 AND lon BETWEEN $3 AND $4
		GROUP BY 1, 2`, lat-dLat, lat+dLat, lon-dLon, lon+dLon)
	if err != nil {
		return nil, err
	}
	out := map[[2]int]int{}
	for _, v := range rows.Vals {
		if len(v) < 3 || v[0] == nil || v[1] == nil || v[2] == nil {
			continue
		}
		la, _ := strconv.ParseFloat(*v[0], 64)
		lo, _ := strconv.ParseFloat(*v[1], 64)
		n, _ := strconv.Atoi(*v[2])
		out[[2]int{int(math.Round(la * 100)), int(math.Round(lo * 100))}] += n
	}
	return out, nil
}

// PhotosNearFunc turns the grid into the lookup Rank wants: the photos in the cell of a point and
// its eight neighbours , a kilometre, give or take the grid.
func PhotosNearFunc(cells map[[2]int]int) func(lat, lon float64) int {
	return func(lat, lon float64) int {
		la, lo := int(math.Round(lat*100)), int(math.Round(lon*100))
		n := 0
		for dy := -1; dy <= 1; dy++ {
			for dx := -1; dx <= 1; dx++ {
				n += cells[[2]int{la + dy, lo + dx}]
			}
		}
		return n
	}
}

// MemoryTombstone soft-deletes a memory: the row stays (so re-distillation of the same source chat
// cannot resurrect it , shadowd skips chats that already have memory rows, tombstoned included),
// but it leaves every list and every retrieval. The person's deletion outranks the model, forever.
func (s *NotifStore) MemoryTombstone(slot int, id int64) (bool, error) {
	c, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	rows, err := c.Query("UPDATE memories SET tombstoned = TRUE, anchored_at = NULL, emb = NULL, updated_at = (extract(epoch from now())*1000)::bigint WHERE id = $1 AND NOT tombstoned RETURNING id", id)
	if err != nil {
		return false, err
	}
	if len(rows.Vals) == 0 {
		return false, nil
	}
	// its neighbourhood lets go of it now, not at the next pass: a link left pointing at a
	// deleted memory is a reference to something the person took back. The front page is
	// chosen again for the same reason.
	if err := c.Exec("DELETE FROM memory_links WHERE a = $1 OR b = $1", id); err != nil {
		return true, err
	}
	_ = s.SetSetting(slot, FrontPageKey, "")
	return true, nil
}

// MemoryAnchor sets or lifts the person's mark on a memory: one of the few their life hangs on.
// This is the only place the mark is written (a merge of two rows for one person carries it
// across, consolidate.go, and that is all the passes ever do with it): "the model can guess, the
// clustering can spot correlations, but the final call has to come from the person whose life it
// is". False when there is no such live memory.
func (s *NotifStore) MemoryAnchor(slot int, id int64, on bool) (bool, error) {
	c, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	q := "UPDATE memories SET anchored_at = NULL WHERE id = $1 AND NOT tombstoned RETURNING id"
	args := []any{id}
	if on {
		q = "UPDATE memories SET anchored_at = COALESCE(anchored_at, $2) WHERE id = $1 AND NOT tombstoned RETURNING id"
		args = append(args, time.Now().UnixMilli())
	}
	rows, err := c.Query(q, args...)
	if err != nil {
		return false, err
	}
	if len(rows.Vals) == 0 {
		return false, nil
	}
	_ = s.SetSetting(slot, FrontPageKey, "")
	return true, nil
}

// MemoryOpen is the person opening a memory's page: the memory is touched (touched_at, which
// the weight reads through the neighbourhood, so its neighbours are warmer for it too), and its
// neighbours come back, the anchors first, then the newest: the company it keeps, and why.
func (s *NotifStore) MemoryOpen(slot int, id int64) ([]MemoryLink, bool, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, false, err
	}
	hit, err := c.Query("UPDATE memories SET touched_at = $2 WHERE id = $1 AND NOT tombstoned RETURNING id", id, time.Now().UnixMilli())
	if err != nil {
		return nil, false, err
	}
	if len(hit.Vals) == 0 {
		return nil, false, nil
	}
	// its links, then the memories at the other ends in one batched lookup (docs/DATA.md: a
	// screen reads one table, or one table and one batched lookup, never a join)
	lrows, err := c.Query("SELECT a, b, why FROM memory_links WHERE a = $1 OR b = $1", id)
	if err != nil {
		return nil, true, err
	}
	why := map[string]string{}
	others := make([]string, 0, len(lrows.Vals))
	self := strconv.FormatInt(id, 10)
	for _, v := range lrows.Vals {
		if len(v) < 3 || v[0] == nil || v[1] == nil {
			continue
		}
		other := *v[0]
		if other == self {
			other = *v[1]
		}
		if _, err := strconv.ParseInt(other, 10, 64); err != nil || other == self {
			continue
		}
		if _, seen := why[other]; !seen {
			others = append(others, other)
		}
		if v[2] != nil {
			why[other] = *v[2]
		} else {
			why[other] = ""
		}
	}
	if len(others) == 0 {
		return []MemoryLink{}, true, nil
	}
	rows, err := c.Query(`SELECT id, title, kind, id::text, COALESCE(source_ref,''), (anchored_at IS NOT NULL), created_at
		FROM memories WHERE id = ANY($1::bigint[]) AND NOT tombstoned
		ORDER BY (anchored_at IS NULL), created_at DESC LIMIT 60`, "{"+strings.Join(others, ",")+"}")
	if err != nil {
		return nil, true, err
	}
	out := make([]MemoryLink, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 7 || v[0] == nil {
			continue
		}
		var l MemoryLink
		l.ID, _ = strconv.ParseInt(*v[0], 10, 64)
		if v[1] != nil {
			l.Title = *v[1]
		}
		if v[2] != nil {
			l.Kind = *v[2]
		}
		if v[3] != nil {
			l.Why = why[*v[3]]
		}
		if v[4] != nil && (strings.HasPrefix(*v[4], "day:") || strings.HasPrefix(*v[4], "outing:") || strings.HasPrefix(*v[4], "trip:") || strings.HasPrefix(*v[4], "month:")) {
			l.Ref = *v[4]
		}
		if v[5] != nil {
			l.Anchor = *v[5] == "t" || *v[5] == "true"
		}
		if v[6] != nil {
			l.CreatedAt, _ = strconv.ParseInt(*v[6], 10, 64)
		}
		out = append(out, l)
	}
	return out, true, nil
}

// MemoryAdd inserts a user-authored memory. kind='user', user_edited from birth , the model never
// touches it.
func (s *NotifStore) MemoryAdd(slot int, title, body string) (int64, error) {
	c, err := s.pg(slot)
	if err != nil {
		return 0, err
	}
	now := time.Now().UnixMilli()
	rows, err := c.Query(
		"INSERT INTO memories (title, body, kind, created_at, updated_at, user_edited) VALUES ($1,$2,'user',$3,$3,TRUE) RETURNING id",
		title, body, now)
	if err != nil || len(rows.Vals) == 0 || rows.Vals[0][0] == nil {
		return 0, err
	}
	id, _ := strconv.ParseInt(*rows.Vals[0][0], 10, 64)
	return id, nil
}

// MemoryEdit updates a memory's text and marks it user_edited , from then on re-distillation may
// never overwrite it. The person's version IS the memory.
func (s *NotifStore) MemoryEdit(slot int, id int64, title, body string) (bool, error) {
	c, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	rows, err := c.Query(
		"UPDATE memories SET title=$1, body=$2, user_edited=TRUE, updated_at=$3 WHERE id=$4 AND NOT tombstoned RETURNING id",
		title, body, time.Now().UnixMilli(), id)
	if err != nil {
		return false, err
	}
	if len(rows.Vals) > 0 {
		_ = s.SetSetting(slot, FrontPageKey, "") // the page may quote the old words; choose again
	}
	return len(rows.Vals) > 0, nil
}

// DaySummary is what framed knows about one day , the prefill data for the daily check-in ("how
// are you feeling and why") and anything else that wants "what did today look like" in one row.
type DaySummary struct {
	Photos          int      `json:"photos"`
	Videos          int      `json:"videos"`
	Places          []string `json:"places,omitempty"`
	First           int64    `json:"first,omitempty"` // earliest capture, unix seconds
	Last            int64    `json:"last,omitempty"`
	Notes           []string `json:"notes,omitempty"` // journal entry titles from today (all sources)
	Steps           int      `json:"steps,omitempty"`
	SleepMinutes    int      `json:"sleep_minutes,omitempty"`
	ExerciseMinutes int      `json:"exercise_minutes,omitempty"`
	// Suggested feelings , GUESSES from the day's shape, strongest first. The app ticks the first
	// two before the person looks (Vlad asked for that on 29 Sep 2026: fewer taps), marks them as
	// the box's guess, and writes them into the check-in as "Preselected:" so a guess left standing
	// can be told from a feeling picked. The heuristics are plain and stated in DayContext: short
	// sleep suggests tired, a long sleep rested, real movement energised, somewhere green or by
	// water calm, many photos or places curious, a short night and a long day stressed.
	Suggested []string `json:"suggested,omitempty"`
}

// DayContext summarizes one day from frames + journal. start/end are unix seconds bounding the day
// in the CALLER's timezone , the box does not guess where the person woke up.
func (s *NotifStore) DayContext(slot int, start, end int64) (DaySummary, error) {
	c, err := s.pg(slot)
	if err != nil {
		return DaySummary{}, err
	}
	return DayContextFrom(c, start, end)
}

// DayContextFrom is DayContext over any connection (the Postgres-backed tests use it).
func DayContextFrom(c *poltergres.ReadWrite, start, end int64) (DaySummary, error) {
	var out DaySummary
	var err error
	rows, err := c.Query(
		"SELECT kind, COALESCE(place,''), taken_at FROM frames WHERE taken_at >= $1 AND taken_at < $2 ORDER BY taken_at ASC LIMIT 2000",
		start, end)
	if err != nil {
		return out, err
	}
	for _, v := range rows.Vals {
		if len(v) < 3 || v[0] == nil || v[2] == nil {
			continue
		}
		ts, _ := strconv.ParseInt(*v[2], 10, 64)
		if out.First == 0 || ts < out.First {
			out.First = ts
		}
		if ts > out.Last {
			out.Last = ts
		}
		switch *v[0] {
		case "photo":
			out.Photos++
		case "video":
			out.Videos++
		}
		if v[1] != nil && *v[1] != "" {
			dup := false
			for _, p := range out.Places {
				if p == *v[1] {
					dup = true
					break
				}
			}
			if !dup && len(out.Places) < 5 {
				out.Places = append(out.Places, *v[1])
			}
		}
	}
	// the person's own notes: not framed's per-photo lines, tallyd's health line or a chat's
	// title, which are the box talking to itself and were filling the check-in's "why" box
	if jrows, jerr := c.Query(
		"SELECT title FROM journal_entries WHERE ts >= $1 AND ts < $2 AND title <> '' "+
			"AND source NOT IN ('ghost.framed','ghost.tallyd') AND title NOT LIKE 'conversation:%' AND title NOT LIKE 'Daily check-in%' ORDER BY ts ASC LIMIT 8",
		start, end); jerr == nil {
		for _, v := range jrows.Vals {
			if len(v) >= 1 && v[0] != nil {
				out.Notes = append(out.Notes, *v[0])
			}
		}
	}
	// Health for the day. The phone sends its LOCAL midnight as start; the health rows carry the
	// phone's local day. Formatting the start in UTC named yesterday anywhere east of Greenwich
	// (Greece, London in summer), so the check-in showed the wrong day's steps. The day is the
	// one the start falls in at the phone's offset, which the middle of the window gives without
	// knowing the zone: local midnight plus twelve hours is that day at noon in UTC ± 14 h.
	dayStr := time.Unix(start+(end-start)/2, 0).UTC().Format("2006-01-02")
	if hrows, herr := c.Query("SELECT metric, value FROM health_metrics WHERE day = $1", dayStr); herr == nil {
		for _, v := range hrows.Vals {
			if len(v) < 2 || v[0] == nil || v[1] == nil {
				continue
			}
			val, _ := strconv.ParseFloat(*v[1], 64)
			switch *v[0] {
			case "steps":
				out.Steps = int(val)
			case "sleep_minutes":
				out.SleepMinutes = int(val)
			case "exercise_minutes":
				out.ExerciseMinutes = int(val)
			}
		}
	}
	// Suggestions , transparent heuristics over the day's shape, strongest first: the app ticks the
	// first two before the person looks (marked as the box's guess, one tap to untick) and offers
	// the rest first in the list. Each rule is one line and says what it reads.
	sug := func(f string) {
		for _, s := range out.Suggested {
			if s == f {
				return
			}
		}
		if len(out.Suggested) < 4 {
			out.Suggested = append(out.Suggested, f)
		}
	}
	if out.SleepMinutes > 0 && out.SleepMinutes < 360 {
		sug("tired") // under six hours of sleep
	}
	if out.SleepMinutes >= 450 {
		sug("rested") // seven and a half hours or more
	}
	if out.ExerciseMinutes >= 30 || out.Steps >= 9000 {
		sug("energised") // real movement
	}
	if out.Steps >= 20000 {
		sug("tired") // a very long day on foot
	}
	for _, p := range out.Places {
		lp := strings.ToLower(p)
		hit := false
		for _, w := range []string{"park", "trail", "falls", "beach", "forest", "lake", "bay", "mount", "garden", "harbour", "harbor", "cove"} {
			if strings.Contains(lp, w) {
				hit = true
				break
			}
		}
		if hit {
			sug("calm") // somewhere green or by water
			break
		}
	}
	if out.Photos >= 25 || len(out.Places) >= 3 {
		sug("curious") // many photos, or several places: a day out looking at things
	}
	if out.SleepMinutes > 0 && out.SleepMinutes < 360 && out.Steps >= 12000 {
		sug("stressed") // short night, long day
	}
	return out, nil
}

// HealthSeries is one metric's daily values over a window , the stats screen's food.
type HealthSeries struct {
	Metric string    `json:"metric"`
	Days   []string  `json:"days"`
	Values []float64 `json:"values"`
}

// HealthStats returns every daily metric's series for the last n days, oldest first per series.
// The HEALTH screen asks for ten years once and cuts its own windows (a week, a month, a year)
// from the answer, so n reaches 3660; 30 when unsaid.
func (s *NotifStore) HealthStats(slot int, n int) ([]HealthSeries, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if n <= 0 {
		n = 30
	}
	if n > 3660 {
		n = 3660
	}
	since := time.Now().AddDate(0, 0, -n).Format("2006-01-02")
	rows, err := c.Query(
		"SELECT metric, day, value FROM health_metrics WHERE day >= $1 ORDER BY metric, day ASC", since)
	if err != nil {
		return nil, err
	}
	out := []HealthSeries{}
	for _, v := range rows.Vals {
		if len(v) < 3 || v[0] == nil || v[1] == nil || v[2] == nil {
			continue
		}
		val, _ := strconv.ParseFloat(*v[2], 64)
		if len(out) == 0 || out[len(out)-1].Metric != *v[0] {
			out = append(out, HealthSeries{Metric: *v[0]})
		}
		last := &out[len(out)-1]
		last.Days = append(last.Days, *v[1])
		last.Values = append(last.Values, val)
	}
	return out, nil
}

// HealthDay is one day as the box holds it: its metrics, and the heart rate's five-minute
// samples between the bounds the phone gives (the phone knows which hours its day spans).
type HealthDay struct {
	Day     string             `json:"day"`
	Metrics map[string]float64 `json:"metrics"`
	Samples [][2]float64       `json:"samples"` // [unix seconds, beats per minute], in time order
}

// HealthDay returns the day's metrics and its heart rate samples from from to to (unix seconds).
func (s *NotifStore) HealthDay(slot int, day string, from, to int64) (HealthDay, error) {
	out := HealthDay{Day: day, Metrics: map[string]float64{}, Samples: [][2]float64{}}
	c, err := s.pg(slot)
	if err != nil {
		return out, err
	}
	rows, err := c.Query("SELECT metric, value FROM health_metrics WHERE day = $1 ORDER BY metric", day)
	if err != nil {
		return out, err
	}
	for _, v := range rows.Vals {
		if len(v) < 2 || v[0] == nil || v[1] == nil {
			continue
		}
		val, _ := strconv.ParseFloat(*v[1], 64)
		out.Metrics[*v[0]] = val
	}
	if to > from {
		rows, err = c.Query("SELECT ts, value FROM health_samples WHERE metric = 'heart_rate' AND ts >= $1 AND ts < $2 ORDER BY ts", from, to)
		if err != nil {
			return out, err
		}
		for _, v := range rows.Vals {
			if len(v) < 2 || v[0] == nil || v[1] == nil {
				continue
			}
			ts, _ := strconv.ParseFloat(*v[0], 64)
			val, _ := strconv.ParseFloat(*v[1], 64)
			out.Samples = append(out.Samples, [2]float64{ts, val})
		}
	}
	return out, nil
}

// GeoCluster is one aggregated map point: a grid cell's centroid, how many frames fell in it, and
// (when the cell holds exactly one) that frame's hash so the app can open it.
type GeoCluster struct {
	// ONE FIELD PER LINE, ON PURPOSE. This was Lat and Lon declared together under one
	// json:"lat,omitempty" tag , two fields sharing one tag, so both were named "lat", and
	// encoding/json resolves a duplicate
	// name at the same nesting level by dropping EVERY field that carries it. No error, no
	// warning: every LOD cell and the /newest answer left the box as {"n":1,"hash":...} with no
	// coordinates at all, the phone read NaN, and the map drew nothing while the counter said
	// "N photos". The handler's own log said points=12 because it counts the slice, not what the
	// JSON carried. No omitempty on coordinates either: 0.0 is a real latitude (the equator) and
	// a dropped key is indistinguishable from "the box has no idea".
	Lat     float64 `json:"lat"`
	Lon     float64 `json:"lon"`
	N       int     `json:"n"`
	Hash    string  `json:"hash,omitempty"`
	TakenAt int64   `json:"takenAt,omitempty"`
}

// geoLevelPrecision , four LOD tiers. The map picks by zoom; POSTGRES does the aggregation, so a
// world view ships a few hundred rows instead of 50,000 points the canvas then has to overdraw.
// Level 3 is raw frames (already bbox-limited by the client's viewport at that zoom).
func geoLevelPrecision(level int) float64 {
	switch level {
	case 0:
		return 1.0 // continent , ~110km cells
	case 1:
		return 0.1 // region , ~11km
	case 2:
		return 0.01 // town , ~1.1km
	default:
		return 0 // raw
	}
}

// FramesGeoLOD returns aggregated map points for a bbox at one of four levels. Level 3 returns
// individual frames (hash included) so tapping opens the photo; lower levels return cell centroids
// with counts. The 100m-clump problem solves itself at level 3 plus deep zoom , the cells vanish
// and the individual dots spread.
func (s *NotifStore) FramesGeoLOD(slot, level int, minLat, maxLat, minLon, maxLon float64, limit int) ([]GeoCluster, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	// HARD CEILING 500 , the two-person archive froze the phone: 43k points into a Compose
	// canvas is not a map, it is a hang. Clusters are ordered biggest-first so the 500 you get
	// are the 500 that matter; raw tier keeps newest-first. The app never needs its own guard
	// because the API is incapable of flooding it.
	// 800, reasoned rather than random: the app fetches a 2x-viewport margin, so ~a quarter of
	// delivered points are on screen at once at cluster tiers, while a dense in-view hike can
	// still show up to 800 raw points , enough for any trail's shape, comfortably under what
	// Compose redraws smoothly at 60fps on mid-range hardware.
	if limit <= 0 || limit > 800 {
		limit = 800
	}
	// ADAPTIVE LOD , the Google-maps feel in two rules. Rule one: if the viewport holds few
	// enough real points, return them ALL, raw , this is what preserves the SHAPE of a hike
	// (a trail's photos are dozens of points, and truncating them makes a line into confetti).
	// Rule two: otherwise pick the cluster grid FROM THE VIEWPORT , span divided into ~24 cells
	// across, snapped to a precision ladder , so every zoom step splits clusters naturally and
	// continuously. The client's level parameter survives as a hint only; the viewport knows
	// better than the client's four fixed tiers ever did.
	// BBOX SANITISER , the world-view margin fetch pushes the app's inverse-Mercator past its
	// domain and NaN/Inf arrive here; NaN in a BETWEEN kills the query and an appears-down
	// answer reads as "no photos anywhere". Comparisons with NaN are false, so the clamp
	// pattern below catches NaN AND out-of-range in one move: anything not provably inside
	// becomes the world edge.
	if !(minLat >= -90) {
		minLat = -90
	}
	if !(maxLat <= 90) {
		maxLat = 90
	}
	if !(minLon >= -180) {
		minLon = -180
	}
	if !(maxLon <= 180) {
		maxLon = 180
	}
	if !(minLat < maxLat) {
		minLat, maxLat = -90, 90
	}
	if !(minLon < maxLon) {
		minLon, maxLon = -180, 180
	}
	span := maxLat - minLat
	if lonSpan := maxLon - minLon; lonSpan > span {
		span = lonSpan
	}
	var rawCount int64
	if rows, qerr := c.Query(
		"SELECT count(*) FROM frames WHERE has_gps AND lat BETWEEN $1 AND $2 AND lon BETWEEN $3 AND $4",
		minLat, maxLat, minLon, maxLon); qerr == nil && len(rows.Vals) == 1 && rows.Vals[0][0] != nil {
		rawCount, _ = strconv.ParseInt(*rows.Vals[0][0], 10, 64)
	}
	prec := 0.0
	if rawCount > int64(limit) {
		want := span / 24.0
		prec = 5.0
		for _, p := range []float64{5, 2, 1, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01, 0.005, 0.002, 0.001} {
			prec = p
			if p <= want {
				break
			}
		}
	}
	_ = geoLevelPrecision(level) // the old fixed ladder, kept for reference; viewport wins
	if prec == 0 {
		rows, qerr := c.Query(
			"SELECT lat, lon, hash, taken_at FROM frames WHERE has_gps AND lat BETWEEN $1 AND $2 AND lon BETWEEN $3 AND $4 ORDER BY taken_at DESC LIMIT "+strconv.Itoa(limit),
			minLat, maxLat, minLon, maxLon)
		if qerr != nil {
			return nil, qerr
		}
		out := make([]GeoCluster, 0, len(rows.Vals))
		for _, v := range rows.Vals {
			if len(v) < 4 || v[0] == nil || v[1] == nil {
				continue
			}
			g := GeoCluster{N: 1}
			g.Lat, _ = strconv.ParseFloat(*v[0], 64)
			g.Lon, _ = strconv.ParseFloat(*v[1], 64)
			if v[2] != nil {
				g.Hash = *v[2]
			}
			if v[3] != nil {
				g.TakenAt, _ = strconv.ParseInt(*v[3], 10, 64)
			}
			out = append(out, g)
		}
		return out, nil
	}
	// prec goes in as a FORMATTED LITERAL, not a bind param: it is a server-computed value from
	// a fixed ladder (no user input, no injection surface), and a float parameter inside a
	// GROUP BY expression is exactly the kind of thing a driver can send untyped and postgres
	// can refuse. One less way for this query to fail silently.
	precLit := strconv.FormatFloat(prec, 'f', -1, 64)
	rows, err := c.Query(`
		SELECT avg(lat), avg(lon), count(*), min(hash), max(taken_at)
		FROM frames
		WHERE has_gps AND lat BETWEEN $1 AND $2 AND lon BETWEEN $3 AND $4
		GROUP BY floor(lat/`+precLit+`), floor(lon/`+precLit+`)
		ORDER BY count(*) DESC LIMIT `+strconv.Itoa(limit),
		minLat, maxLat, minLon, maxLon)
	if err != nil {
		return nil, err
	}
	out := make([]GeoCluster, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 5 || v[0] == nil || v[1] == nil || v[2] == nil {
			continue
		}
		var g GeoCluster
		g.Lat, _ = strconv.ParseFloat(*v[0], 64)
		g.Lon, _ = strconv.ParseFloat(*v[1], 64)
		nn, _ := strconv.Atoi(*v[2])
		g.N = nn
		if nn == 1 && v[3] != nil {
			g.Hash = *v[3]
		}
		if v[4] != nil {
			g.TakenAt, _ = strconv.ParseInt(*v[4], 10, 64)
		}
		out = append(out, g)
	}
	return out, nil
}

// NewestGeoFrame returns the most recent geotagged frame , the map's opening view centres here.
func (s *NotifStore) NewestGeoFrame(slot int) (GeoCluster, error) {
	c, err := s.pg(slot)
	if err != nil {
		return GeoCluster{}, err
	}
	rows, err := c.Query("SELECT lat, lon, hash, taken_at FROM frames WHERE has_gps ORDER BY taken_at DESC LIMIT 1")
	if err != nil || len(rows.Vals) == 0 {
		return GeoCluster{}, err
	}
	v := rows.Vals[0]
	g := GeoCluster{N: 1}
	if len(v) >= 4 {
		if v[0] != nil {
			g.Lat, _ = strconv.ParseFloat(*v[0], 64)
		}
		if v[1] != nil {
			g.Lon, _ = strconv.ParseFloat(*v[1], 64)
		}
		if v[2] != nil {
			g.Hash = *v[2]
		}
		if v[3] != nil {
			g.TakenAt, _ = strconv.ParseInt(*v[3], 10, 64)
		}
	}
	return g, nil
}

// DaemonKV is one row of a daemon's drill-in summary. Key marks the rows a person wants first
// (what the daemon is doing, what is waiting, what is wrong); the phone shows those and folds the
// rest behind "more".
type DaemonKV struct {
	K   string `json:"k"`
	V   string `json:"v"`
	Key bool   `json:"key,omitempty"`
}

// KeyRows is the rows marked Key, in their order; when none is marked, the first n rows.
func KeyRows(kv []DaemonKV, n int) []DaemonKV {
	out := make([]DaemonKV, 0, n)
	for _, r := range kv {
		if r.Key {
			out = append(out, r)
		}
	}
	if len(out) == 0 && len(kv) > 0 {
		if n > len(kv) {
			n = len(kv)
		}
		out = append(out, kv[:n]...)
	}
	return out
}

// DaemonSummary , the per-daemon screens' feed. Each daemon's domain summarized from ITS OWN
// tables (rule 1 in DATA.md: single writer, single reader-of-record). All flat SELECTs.
func (s *NotifStore) DaemonSummary(slot int, name string) ([]DaemonKV, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	return DaemonSummaryFrom(c, name), nil
}

// DaemonSummaryFrom is DaemonSummary over any connection (the Postgres-backed tests use it).
func DaemonSummaryFrom(c *poltergres.ReadWrite, name string) []DaemonKV {
	one := func(q string, args ...any) string {
		rows, qerr := c.Query(q, args...)
		if qerr != nil || len(rows.Vals) == 0 || len(rows.Vals[0]) == 0 || rows.Vals[0][0] == nil {
			return "0"
		}
		return *rows.Vals[0][0]
	}
	kv := []DaemonKV{}
	add := func(k, v string) { kv = append(kv, DaemonKV{K: k, V: v}) }
	key := func(k, v string) { kv = append(kv, DaemonKV{K: k, V: v, Key: true}) }
	switch name {
	case "ghost.framed":
		key("frames archived", one("SELECT count(*) FROM frames"))
		add("photos", one("SELECT count(*) FROM frames WHERE kind = 'photo'"))
		add("videos", one("SELECT count(*) FROM frames WHERE kind = 'video'"))
		add("geotagged", one("SELECT count(*) FROM frames WHERE has_gps"))
		// WHERE THE MAP'S GAPS ARE. "geotagged 8k of 40k" is a number; which formats and which
		// date sources are missing their fix is a diagnosis. One row per format: fixed/total,
		// so a phone shooting HEIC or a video lane without a moov parser names itself here.
		if rows, qerr := c.Query(
			`SELECT coalesce(nullif(mime,''),'(unknown)'), count(*) FILTER (WHERE has_gps), count(*)
			 FROM frames GROUP BY 1 ORDER BY 3 DESC LIMIT 8`); qerr == nil {
			for _, v := range rows.Vals {
				if len(v) == 3 && v[0] != nil && v[1] != nil && v[2] != nil {
					add("gps "+*v[0], *v[1]+" of "+*v[2])
				}
			}
		}
		if rows, qerr := c.Query(
			`SELECT taken_src, count(*) FROM frames GROUP BY 1 ORDER BY 2 DESC`); qerr == nil {
			parts := make([]string, 0, len(rows.Vals))
			for _, v := range rows.Vals {
				if len(v) == 2 && v[0] != nil && v[1] != nil {
					parts = append(parts, *v[0]+" "+*v[1])
				}
			}
			if len(parts) > 0 {
				add("taken_at from", strings.Join(parts, ", "))
			}
		}
		add("placed", one("SELECT count(*) FROM frames WHERE place <> ''"))
		add("named", one("SELECT count(*) FROM frames WHERE display_name <> ''"))
		add("described", one("SELECT count(*) FROM frames WHERE description <> ''"))
		// THE STOCK-TAKE, as framed's start-up Converge sees it: at the latest stage means derived
		// by the newest pipeline, previewed, described, titled and tagged. The pipeline version
		// is read from the rows (the max any row carries), so this line cannot claim a version
		// nothing has reached.
		key("pipeline", "v"+one("SELECT coalesce(max(pipe_ver),0) FROM frames")+
			" · at latest stage "+one(`SELECT count(*) FROM frames f WHERE kind IN ('photo','video')
			  AND pipe_ver >= (SELECT coalesce(max(pipe_ver),0) FROM frames)
			  AND preview_path <> '' AND thumb_path <> '' AND description <> '' AND display_name <> ''
			  AND EXISTS (SELECT 1 FROM frame_tags t WHERE t.hash = f.hash AND t.source <> 'user_removed')`)+
			" of "+one("SELECT count(*) FROM frames WHERE kind IN ('photo','video')"))
		key("behind", "no preview "+one("SELECT count(*) FROM frames WHERE kind IN ('photo','video') AND (preview_path = '' OR thumb_path = '')")+
			" · undescribed "+one("SELECT count(*) FROM frames WHERE kind IN ('photo','video') AND description = ''")+
			" · untitled "+one("SELECT count(*) FROM frames WHERE kind IN ('photo','video') AND display_name = ''")+
			" · untagged "+one(`SELECT count(*) FROM frames f WHERE kind IN ('photo','video')
			  AND NOT EXISTS (SELECT 1 FROM frame_tags t WHERE t.hash = f.hash AND t.source <> 'user_removed')`))
		add("videos described", one("SELECT count(*) FROM frames WHERE kind = 'video' AND description <> ''")+
			" of "+one("SELECT count(*) FROM frames WHERE kind = 'video'"))
		add("tagged", one("SELECT count(DISTINCT hash) FROM frame_tags WHERE source <> 'user_removed'"))
		key("caption queue", one("SELECT count(*) FROM search.jobs WHERE kind = 'caption' AND attempts < 5"))
		add("captions exhausted", one("SELECT count(*) FROM search.jobs WHERE kind = 'caption' AND attempts >= 5"))
		add("track points", one("SELECT count(*) FROM location_points"))
		// the last day's points by how the phone took them (via: the quarter-hour fix, another
		// app's fix, the app opening), and the newest one's age: "is the trail still coming"
		if rows, qerr := c.Query(
			`SELECT via, count(*) FROM location_points WHERE ts >= extract(epoch from now())::bigint - 86400 GROUP BY via ORDER BY 2 DESC`); qerr == nil {
			names := map[string]string{"w": "quarter-hour", "p": "other apps' fixes", "a": "app opened", "": "unmarked"}
			parts := make([]string, 0, len(rows.Vals))
			for _, v := range rows.Vals {
				if len(v) == 2 && v[0] != nil && v[1] != nil {
					name := names[*v[0]]
					if name == "" {
						name = *v[0]
					}
					parts = append(parts, *v[1]+" "+name)
				}
			}
			if len(parts) > 0 {
				add("trail, last 24 h", strings.Join(parts, " · "))
			} else {
				add("trail, last 24 h", "no points")
			}
		}
		if ago := one("SELECT coalesce(extract(epoch from now())::bigint - max(ts), -1) FROM location_points"); ago != "-1" && ago != "0" {
			if n, err := strconv.ParseInt(ago, 10, 64); err == nil && n >= 0 {
				key("newest track point", fmt.Sprintf("%d min ago", n/60))
			}
		}
		add("geo places loaded", one("SELECT count(*) FROM geo_points"))
		if ts := one("SELECT to_char(to_timestamp(max(taken_at)), 'YYYY-MM-DD HH24:MI') FROM frames"); ts != "0" && ts != "" {
			key("newest capture", ts)
		}
		if ents, derr := os.ReadDir("/var/lib/ghost/backup"); derr == nil {
			seals, latest := 0, ""
			for _, e := range ents {
				if strings.HasSuffix(e.Name(), ".tar.seal") {
					seals++
					if e.Name() > latest {
						latest = e.Name()
					}
				}
			}
			if seals > 0 {
				add("backups on disk", strconv.Itoa(seals))
				add("latest backup", latest)
			} else {
				add("backups", "directory present, none written yet")
			}
		} else {
			add("backups", "idle , no key (ghost.restore keygen)")
		}
	case "ghost.noted":
		key("journal entries", one("SELECT count(*) FROM journal_entries"))
		add("from noted", one("SELECT count(*) FROM journal_entries WHERE source = 'ghost.noted'"))
		add("from framed", one("SELECT count(*) FROM journal_entries WHERE source = 'ghost.framed'"))
		add("from tallyd", one("SELECT count(*) FROM journal_entries WHERE source = 'ghost.tallyd'"))
		key("awaiting distillation", one("SELECT count(*) FROM journal_entries WHERE NOT distilled"))
	case "ghost.synthd":
		nowS := time.Now().Unix()
		ago := func(ts string) string {
			n, err := strconv.ParseInt(ts, 10, 64)
			if err != nil || n <= 0 {
				return "never"
			}
			d := time.Duration(nowS-n) * time.Second
			switch {
			case d < time.Minute:
				return "just now"
			case d < time.Hour:
				return fmt.Sprintf("%d min ago", int(d.Minutes()))
			case d < 48*time.Hour:
				return fmt.Sprintf("%d h ago", int(d.Hours()))
			}
			return fmt.Sprintf("%d days ago", int(d.Hours())/24)
		}
		// THE LAST PASS, as synthd wrote it at its end (SynthStatus): when, and what it did. A pass
		// older than half an hour is a key row with a word of warning: the loop runs every ten
		// minutes while the box is unlocked.
		st, hasStatus := LoadSynthStatus(c)
		switch {
		case !hasStatus:
			key("last pass", "none yet (the first runs ten minutes after unlock)")
		default:
			line := ago(strconv.FormatInt(st.At, 10))
			if nowS-st.At > 1800 {
				line += " , LATE (every 10 minutes while unlocked)"
			}
			if did := synthDid(st.Pass); did != "" {
				line += " · " + did
			} else {
				line += " · nothing to do"
			}
			key("last pass", line)
		}
		// THE MEMORIES, by what they are
		key("memories (live)", one("SELECT count(*) FROM memories WHERE NOT tombstoned")+
			" · people "+one("SELECT count(*) FROM memories WHERE kind = 'person' AND NOT tombstoned")+
			" · trips "+one("SELECT count(*) FROM memories WHERE kind = 'trip' AND NOT tombstoned")+
			" · outings "+one("SELECT count(*) FROM memories WHERE kind = 'outing' AND NOT tombstoned")+
			" · days "+one("SELECT count(*) FROM memories WHERE kind = 'day' AND NOT tombstoned")+
			" · months "+one("SELECT count(*) FROM memories WHERE kind = 'month' AND NOT tombstoned")+
			" · distilled "+one("SELECT count(*) FROM memories WHERE kind = 'distilled' AND NOT tombstoned")+
			" · about me "+one("SELECT count(*) FROM memories WHERE kind = 'me' AND NOT tombstoned")+
			" · places "+one("SELECT count(*) FROM memories WHERE kind = 'place' AND NOT tombstoned")+
			" · noticed "+one("SELECT count(*) FROM memories WHERE kind = 'insight' AND NOT tombstoned")+
			" · work "+one("SELECT count(*) FROM memories WHERE kind = 'work' AND NOT tombstoned"))
		add("yours (user-made)", one("SELECT count(*) FROM memories WHERE kind = 'user' AND NOT tombstoned")+
			" · edited by hand "+one("SELECT count(*) FROM memories WHERE user_edited AND NOT tombstoned")+
			" · deleted "+one("SELECT count(*) FROM memories WHERE tombstoned"))
		// FOUND BY MEANING: how many have a vector (synthd's meaning pass)
		add("found by meaning", one("SELECT count(*) FROM memories WHERE emb IS NOT NULL AND NOT tombstoned")+" of "+one("SELECT count(*) FROM memories WHERE NOT tombstoned")+" memories")
		// WHAT IS KEPT TOGETHER: the links between memories (synthd's linking pass), the anchors
		// (the person's marks, never the box's), and how many memories today's front page leads with
		add("kept together", one("SELECT count(*) FROM memory_links")+" links"+
			" · anchors "+one("SELECT count(*) FROM memories WHERE anchored_at IS NOT NULL AND NOT tombstoned")+" (marked by you)"+
			" · on today's front page "+one("SELECT coalesce((SELECT jsonb_array_length((value::jsonb)->'ids') FROM settings WHERE key = 'front_page' AND value LIKE '{%'), 0)"))
		key("distill queue", one("SELECT count(*) FROM journal_entries WHERE NOT distilled")+
			" entries waiting · "+one("SELECT count(*) FROM journal_entries WHERE distilled")+" read")
		// WRITTEN BY THE MODEL: the outings and trips with prose, the days the model told
		add("written by the model", "outings "+one("SELECT count(*) FROM memories WHERE kind = 'outing' AND NOT tombstoned AND coalesce(meta->>'prose','') <> ''")+
			" of "+one("SELECT count(*) FROM memories WHERE kind = 'outing' AND NOT tombstoned")+
			" · trips "+one("SELECT count(*) FROM memories WHERE kind = 'trip' AND NOT tombstoned AND coalesce(meta->>'prose','') <> ''")+
			" of "+one("SELECT count(*) FROM memories WHERE kind = 'trip' AND NOT tombstoned")+
			" · people "+one("SELECT count(*) FROM memories WHERE kind = 'person' AND NOT tombstoned AND coalesce(meta->>'prose','') <> ''")+
			" of "+one("SELECT count(*) FROM memories WHERE kind = 'person' AND NOT tombstoned")+
			" · days "+one("SELECT count(*) FROM day_summaries WHERE written_by = 'model'")+
			" of "+one("SELECT count(*) FROM day_summaries"))
		add("days told", one("SELECT count(*) FROM day_summaries")+" · newest "+one("SELECT coalesce(max(day),'none') FROM day_summaries")+
			" · oldest "+one("SELECT coalesce(min(day),'none') FROM day_summaries")+
			" · folded under a trip, an outing or a month "+one("SELECT count(*) FROM memories WHERE kind IN ('day','outing') AND NOT tombstoned AND meta IS NOT NULL AND jsonb_exists(meta, 'part_of')"))
		// CONSOLIDATION: the merging and folding run every pass; the model writes the people once a day
		{
			line := "people written by the model " + one("SELECT count(*) FROM memories WHERE kind = 'person' AND NOT tombstoned AND coalesce(meta->>'prose','') <> ''") +
				" · with facts from the chats and check-ins " + one("SELECT count(*) FROM memories WHERE kind = 'person' AND NOT tombstoned AND meta IS NOT NULL AND jsonb_exists(meta, 'facts')") +
				" · with other names " + one("SELECT count(*) FROM memories WHERE kind = 'person' AND NOT tombstoned AND meta IS NOT NULL AND jsonb_exists(meta, 'aliases')")
			if hasStatus && st.ConsolidatedDay != "" {
				line += " · last daily writing " + st.ConsolidatedDay
			} else {
				line += " · daily writing not yet (needs the GPU)"
			}
			add("consolidation", line)
		}
		// READ AGAIN: memories checked against the records they came from (verify.go)
		{
			doubtedFacts := one("SELECT coalesce(sum((SELECT count(*) FROM jsonb_array_elements(meta->'facts') f WHERE coalesce(f->>'doubt','') <> '')), 0) FROM memories WHERE kind = 'person' AND NOT tombstoned AND meta IS NOT NULL AND jsonb_typeof(meta->'facts') = 'array'")
			line := "distilled memories read again " + one("SELECT count(*) FROM memories WHERE kind = 'distilled' AND NOT tombstoned AND meta IS NOT NULL AND jsonb_exists(meta, 'verified_at')") +
				" of " + one("SELECT count(*) FROM memories WHERE kind = 'distilled' AND NOT tombstoned") +
				" · in doubt " + one("SELECT count(*) FROM memories WHERE kind = 'distilled' AND NOT tombstoned AND meta IS NOT NULL AND jsonb_exists(meta, 'doubt')") +
				" · people's facts in doubt " + doubtedFacts
			add("read again", line)
		}
		// WIKIPEDIA, in the database once imported: a key row while it is importing, downloading or failed
		if hasStatus {
			wk := st.Wiki
			switch wk.State {
			case "ready":
				v := wk.Name + " · " + humanCount(wk.Articles) + " articles, " + humanCount(wk.Redirects) + " redirects, in Postgres"
				if wk.Answers > 0 {
					v += fmt.Sprintf(" · answered %d question%s since start", wk.Answers, plural(wk.Answers))
				}
				add("wikipedia", v)
			case "importing":
				pct := 0.0
				if wk.Total > 0 {
					pct = 100 * float64(wk.Next) / float64(wk.Total)
				}
				left := ""
				if wk.Left > 0 {
					left = " · about " + leftText(wk.Left) + " to go"
				}
				key("wikipedia", fmt.Sprintf("importing %s: %.0f%% of the file read, %s articles and %s redirects in so far%s", wk.File, pct, humanCount(wk.Articles), humanCount(wk.Redirects), left))
			case "downloading":
				key("wikipedia", fmt.Sprintf("downloading, %.1f GB so far of about 50 (%s); imported into the database once it is here", float64(wk.Downloading)/(1<<30), wk.File))
			case "failed":
				key("wikipedia", "the import stopped: "+wk.Error+" (tried again every minute)")
			case "locked":
				add("wikipedia", "the database is locked")
			default:
				add("wikipedia", "none on the box (sudo ./tools/update.sh wiki fetches the file, about 50 GB; it is imported into the database and then removed)")
			}
		}
		add("about note", func() string {
			if one("SELECT coalesce(value,'') FROM settings WHERE key = 'about_me'") == "0" {
				return "not written yet"
			}
			if one("SELECT count(*) FROM settings WHERE key = 'about_me_distilled' AND value = $1", AboutHash(one("SELECT value FROM settings WHERE key = 'about_me'"))) == "1" {
				return "made into memories · name " + one("SELECT coalesce(value,'(none)') FROM settings WHERE key = 'owner_name'")
			}
			return "changed, memories not made yet (needs the GPU)"
		}())
		add("chats answered", one("SELECT count(*) FROM chats")+" chats · "+one("SELECT count(*) FROM chat_messages WHERE role = 'assistant'")+" answers")
		// THE NEWS the phone fetches for the box: the feeds and their health (a feed that has
		// failed three times in a row is a key row: the person wants to know it stopped), the
		// entries, the stories, the last digest.
		key("news", one("SELECT count(*) FROM news_feeds WHERE enabled")+" feeds, "+
			one("SELECT count(*) FROM news_feeds WHERE enabled AND last_ok >= $1", nowS-3*3600)+" answered in the last 3 h · "+
			one("SELECT count(*) FROM news_items WHERE published >= $1", nowS-7*86400)+" entries this week · "+
			one("SELECT count(*) FROM news_stories WHERE last_seen >= $1", nowS-86400)+" stories today · last digest "+
			ago(one("SELECT coalesce(max(at),0) FROM news_digests")))
		if rows, qerr := c.Query("SELECT name, enabled, last_fetch, last_ok, last_status, last_items, failures FROM news_feeds ORDER BY name"); qerr == nil {
			for _, v := range rows.Vals {
				if len(v) < 7 || v[0] == nil {
					continue
				}
				enabled := v[1] != nil && (*v[1] == "t" || *v[1] == "true")
				status, items, fails := "", "0", 0
				if v[4] != nil {
					status = *v[4]
				}
				if v[5] != nil {
					items = *v[5]
				}
				if v[6] != nil {
					fails, _ = strconv.Atoi(*v[6])
				}
				lastFetch, lastOK := "0", "0"
				if v[2] != nil {
					lastFetch = *v[2]
				}
				if v[3] != nil {
					lastOK = *v[3]
				}
				val := "off"
				switch {
				case !enabled:
				case lastFetch == "0":
					val = "not fetched yet"
				case status == "ok":
					val = "ok " + ago(lastOK) + " · " + items + " entries"
				default:
					val = status + " (" + strconv.Itoa(fails) + " in a row) · last ok " + ago(lastOK)
				}
				kv = append(kv, DaemonKV{K: "feed " + *v[0], V: val, Key: enabled && lastFetch != "0" && status != "ok" && fails >= 3})
			}
		}
	case "ghost.searchd":
		key("caption jobs pending", one("SELECT count(*) FROM search.jobs WHERE kind = 'caption' AND attempts < 5"))
		add("caption jobs exhausted", one("SELECT count(*) FROM search.jobs WHERE kind = 'caption' AND attempts >= 5"))
		key("tag jobs pending", one("SELECT count(*) FROM search.jobs WHERE kind = 'tag' AND attempts < 5"))
		key("embed jobs pending", one("SELECT count(*) FROM search.jobs WHERE kind = 'embed_text' AND attempts < 5"))
		add("other jobs pending", one("SELECT count(*) FROM search.jobs WHERE kind NOT IN ('caption','tag','embed_text') AND attempts < 5"))
		key("indexed chunks", one("SELECT count(*) FROM search.chunks"))
		add("tags written", one("SELECT count(*) FROM frame_tags WHERE source <> 'user_removed'"))
	case "ghost.tallyd":
		// THE RATES the phone fetches for the box: the ECB's day, the BTC index and its making,
		// the rank list's age. Key rows: a glance says whether the numbers are current.
		if snap, rerr := RatesNow(c); rerr == nil {
			if snap.FXDay != "" {
				key("ECB rates", snap.FXDay+" · "+strconv.Itoa(len(snap.FX))+" currencies")
			} else {
				key("ECB rates", "none yet (the phone fetches them hourly while it is on)")
			}
			if len(snap.Index) == 0 {
				key("index", "none yet")
			}
			// BTC and ETH as key rows; the rest is one line (Box Status' DATA FEEDS panel has
			// every exchange, the history's progress and the delays)
			for _, sym := range []string{"BTC", "ETH"} {
				if r, ok := snap.Index[sym]; ok {
					d := time.Since(time.Unix(r.At, 0)).Truncate(time.Minute)
					key(sym+" index", fmt.Sprintf("%s USD · %d venues (%s) · spread %.2f%% · %s ago", strconv.FormatFloat(r.Price, 'f', 2, 64), r.N, r.Used, 100*r.Spread, d))
				}
			}
			if len(snap.Index) > 0 {
				add("symbols priced", fmt.Sprintf("%d of %d followed", len(snap.Index), len(tally.Symbols(c))))
			}
			if snap.Days > 0 || snap.FXDays > 0 {
				add("daily history", fmt.Sprintf("%d days of crypto closes · %d days of ECB rates", snap.Days, snap.FXDays))
			}
			if p, ok := tally.LoadProgress(c); ok {
				for _, h := range p.History {
					name := map[string]string{"1m": "every minute", "1h": "every hour"}[h.Res]
					v := fmt.Sprintf("%.0f%% of the window held", 100*h.Covered)
					if h.Walking > 0 {
						v += fmt.Sprintf(" · %d of %d markets still walking back", h.Walking, h.Markets)
					}
					add(name, v)
				}
			}
			if st, merr := tally.MarketNow(c, time.Now()); merr == nil && st.Value > 0 {
				key("market index", fmt.Sprintf("%s %.1f (%+.2f%% today) · %d constituents, %d priced live · weights of %s · %d days", st.Code, st.Value, st.DayChange, st.Constituents, st.Priced, st.Month, st.Days))
			} else if len(snap.Index) > 0 {
				add("market index", "none yet: the rank list's first day sets the constituents")
			}
			if len(snap.Ranks) > 0 {
				d := time.Since(time.Unix(snap.RanksAt, 0)).Truncate(time.Minute)
				src := snap.Source
				if src == "coinbase-ranks" {
					src = "Coinbase"
				}
				add("top coins", fmt.Sprintf("%d from %s · %s ago", len(snap.Ranks), src, d))
			} else {
				add("top coins", "none yet")
			}
		}
		key("health days", one("SELECT count(DISTINCT day) FROM health_metrics"))
		key("metrics rows", one("SELECT count(*) FROM health_metrics"))
		add("high-res samples", one("SELECT count(*) FROM health_samples"))
		if d := one("SELECT min(day) FROM health_metrics"); d != "0" {
			add("earliest day", d)
		}
	case "ghost.shadowd":
		// the chat keeps its times in milliseconds; these lines compared them with seconds until
		// 21 November 2026 and counted every message ever sent as this week's
		add("charter", "names what it sees and stops: the box's own conduct first, then yours, then the mail's")
		key("your messages (7d)", one("SELECT count(*) FROM chat_messages WHERE role = 'user' AND ts >= (extract(epoch from now())::bigint - 7*86400) * 1000"))
		add("prior 7d", one("SELECT count(*) FROM chat_messages WHERE role = 'user' AND ts >= (extract(epoch from now())::bigint - 14*86400) * 1000 AND ts < (extract(epoch from now())::bigint - 7*86400) * 1000"))
		add("days you talked (14d)", one("SELECT count(DISTINCT to_char(to_timestamp(ts / 1000),'YYYY-MM-DD')) FROM chat_messages WHERE role = 'user' AND ts >= (extract(epoch from now())::bigint - 14*86400) * 1000"))
		key("answers looked at", one("SELECT count(*) FROM shadow_reads"))
		add("read cold", one("SELECT count(*) FROM shadow_reads WHERE cold <> ''"))
		add("where the cold read differed", one("SELECT count(*) FROM shadow_reads WHERE verdict = 'no'"))
		key("observations (30d)", one("SELECT count(*) FROM shadow_observations WHERE ts >= extract(epoch from now())::bigint - 30*86400"))
		add("of them made while muted", one("SELECT count(*) FROM shadow_observations WHERE muted AND ts >= extract(epoch from now())::bigint - 30*86400"))
		add("settings changed", one("SELECT count(*) FROM shadow_config WHERE what <> 'reset'"))
		add("detectors", "seventeen over fourteen of the catalogue's thirty patterns; the rest are listed as not built, each with its reason (docs/SHADOW.md)")
	case "ghost.cued":
		add("charter", "surfaces reflections from your life , offerings, not homework")
		add("episodes to draw from", one("SELECT count(*) FROM memories WHERE kind = 'episode' AND NOT tombstoned"))
		key("last reflection", one("SELECT coalesce(value,'never') FROM settings WHERE key = 'cued_reflected'"))
	case "ghost.voiced":
		// What the daemon did since it started (questions asked aloud, notes transcribed) is put
		// ahead of these by secd from the daemon's own count; a question leaves no row here.
		add("charter", "your own voice, heard on the box: a note is kept with its words, a question is heard and forgotten")
		key("voice notes", one("SELECT count(*) FROM voice_notes"))
		add("transcribed", one("SELECT count(*) FROM voice_notes WHERE status = 'done'"))
		add("waiting", one("SELECT count(*) FROM voice_notes WHERE status = 'pending'"))
		add("failed", one("SELECT count(*) FROM voice_notes WHERE status = 'failed'"))
		add("audio kept", one("SELECT to_char(coalesce(sum(duration_ms), 0) / 3600000.0, 'FM999990.0') || ' hours' FROM voice_notes"))
		add("languages heard", one(`SELECT coalesce(string_agg(l || ' ' || n, ' · ' ORDER BY n DESC, l), 'none yet')
			FROM (SELECT lang AS l, count(*) AS n FROM voice_notes WHERE status = 'done' AND lang <> '' GROUP BY lang) x`))
		add("speech model", one("SELECT coalesce((SELECT model FROM voice_notes WHERE status = 'done' AND model <> '' ORDER BY transcribed_at DESC LIMIT 1), 'none used yet')"))
		add("where it runs", "on the CPU: the card's memory is the chat model's. A note waits its turn at low priority; a question asked aloud goes first")
	case "ghost.oracled":
		key("role", "the only daemon that talks to the model; everyone else asks it")
		add("queue + model state", "see Box Status sparklines (stats sampler)")
	default:
		add("note", "no drill-in for this daemon yet")
	}
	return kv
}

// GetSetting / SetSetting , the shared settings KV (single row per key).
func (s *NotifStore) GetSetting(slot int, key string) (string, error) {
	c, err := s.pg(slot)
	if err != nil {
		return "", err
	}
	rows, err := c.Query("SELECT value FROM settings WHERE key = $1", key)
	if err != nil || len(rows.Vals) == 0 || rows.Vals[0][0] == nil {
		return "", err
	}
	return *rows.Vals[0][0], nil
}

func (s *NotifStore) SetSetting(slot int, key, value string) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	return c.Exec("INSERT INTO settings (key, value) VALUES ($1,$2) ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value", key, value)
}

// CheckinDoneToday , did a daily check-in land in the journal for this date.
func (s *NotifStore) CheckinDoneToday(slot int, day string) (bool, error) {
	c, err := s.pg(slot)
	if err != nil {
		return false, err
	}
	rows, err := c.Query(
		"SELECT 1 FROM journal_entries WHERE source = 'ghost.noted' AND title LIKE 'Daily check-in%' AND body LIKE '%' || $1 || '%' LIMIT 1", day)
	if err != nil {
		return false, err
	}
	return len(rows.Vals) > 0, nil
}

// CheckinRow is one past daily check-in, parsed back out of its journal entry.
type CheckinRow struct {
	Day      string `json:"day"`
	Feelings string `json:"feelings"`
	Why      string `json:"why,omitempty"`
	// Preselected: the feelings the app ticked from the day's shape before the person looked (the
	// "Preselected:" line), kept so a later look at the moods can tell a guess left standing from a
	// feeling picked.
	Preselected string `json:"preselected,omitempty"`
	// Voice: the note recorded with the check-in (the "Voice: <id>" line), with its transcript once
	// ghost.voiced has one.
	Voice *VoiceNote `json:"voice,omitempty"`
	// Voices: every note said to the check-in, in the order said: the one recorded with it first,
	// then the ones added through the day (kind checkin, the same day). Voice is the first of them.
	Voices []VoiceNote `json:"voices,omitempty"`
}

// CheckinHistory , past check-ins, newest first. The check-in is a journal entry by design (one
// write path, full sovereignty); this parses the structured text back into rows for the strip and
// the "yesterday you felt" continuity line.
func (s *NotifStore) CheckinHistory(slot, n int) ([]CheckinRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	if n <= 0 || n > 90 {
		n = 30
	}
	rows, err := c.Query(
		"SELECT body FROM journal_entries WHERE source = 'ghost.noted' AND title LIKE 'Daily check-in%' ORDER BY ts DESC LIMIT " + strconv.Itoa(n))
	if err != nil {
		return nil, err
	}
	out := make([]CheckinRow, 0, len(rows.Vals))
	voiceOf := map[int]string{}
	var ids []string
	for _, v := range rows.Vals {
		if len(v) == 0 || v[0] == nil {
			continue
		}
		r, voiceID := ParseCheckin(*v[0])
		if r.Day != "" {
			if voiceID != "" {
				voiceOf[len(out)] = voiceID
				ids = append(ids, voiceID)
			}
			out = append(out, r)
		}
	}
	if len(ids) > 0 {
		notes := voiceByIDs(c, ids)
		for i, id := range voiceOf {
			if n, ok := notes[id]; ok {
				nn := n
				out[i].Voice = &nn
			} else {
				// uploaded later than the check-in text, or deleted: the id alone says a note was made
				out[i].Voice = &VoiceNote{ID: id, Status: "missing"}
			}
		}
	}
	// the notes added to the check-in through the day (kind checkin, that day), after the first
	days := make([]string, 0, len(out))
	for _, r := range out {
		days = append(days, r.Day)
	}
	added := voiceOfDays(c, "checkin", days)
	for i := range out {
		if out[i].Voice != nil {
			out[i].Voices = append(out[i].Voices, *out[i].Voice)
		}
		for _, n := range added[out[i].Day] {
			if out[i].Voice == nil || n.ID != out[i].Voice.ID {
				out[i].Voices = append(out[i].Voices, n)
			}
		}
		if out[i].Voice == nil && len(out[i].Voices) > 0 {
			first := out[i].Voices[0]
			out[i].Voice = &first
		}
	}
	return out, nil
}

func isHex32(s string) bool {
	if len(s) != 32 {
		return false
	}
	for _, c := range s {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') {
			return false
		}
	}
	return true
}

// ParseCheckin reads a check-in's journal text back into its row and the id of its voice note.
func ParseCheckin(body string) (CheckinRow, string) {
	var r CheckinRow
	voiceID := ""
	for _, line := range strings.Split(body, "\n") {
		line = strings.TrimSpace(line)
		switch {
		case strings.HasPrefix(line, "Daily check-in "):
			r.Day = strings.TrimPrefix(line, "Daily check-in ")
		case strings.HasPrefix(line, "Feeling: "):
			r.Feelings = strings.TrimPrefix(line, "Feeling: ")
		case strings.HasPrefix(line, "Why: "):
			r.Why = strings.TrimPrefix(line, "Why: ")
		case strings.HasPrefix(line, "Preselected: "):
			r.Preselected = strings.TrimPrefix(line, "Preselected: ")
		case strings.HasPrefix(line, "Voice: "):
			if f := strings.Fields(strings.TrimPrefix(line, "Voice: ")); len(f) > 0 && isHex32(strings.ToLower(f[0])) {
				voiceID = strings.ToLower(f[0])
			}
		}
	}
	return r, voiceID
}

// FrameOriginalPath , the untouched archived original and its mime, for the full-quality viewer.
func (s *NotifStore) FrameOriginalPath(slot int, hash string) (string, string, error) {
	c, err := s.pg(slot)
	if err != nil {
		return "", "", err
	}
	rows, err := c.Query("SELECT archive_path, mime FROM frames WHERE hash = $1", hash)
	if err != nil || len(rows.Vals) == 0 {
		return "", "", err
	}
	v := rows.Vals[0]
	p, m := "", ""
	if len(v) > 0 && v[0] != nil {
		p = *v[0]
	}
	if len(v) > 1 && v[1] != nil {
		m = *v[1]
	}
	return p, m, nil
}

// ResetSyncCursors zeroes THIS device's sync cursors , the app then re-offers its entire library
// from the beginning, and hash dedup archives only what the box lacks. Per-device by design: one
// phone rewinding does not touch another's progress.
func (s *NotifStore) ResetSyncCursors(slot int, device string) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	if err := c.Exec("DELETE FROM sync_cursors WHERE device = $1", device); err != nil {
		return err
	}
	// The mirror too , this deleted the Postgres rows and left the Redis keys, and CursorGetFull
	// reads Redis FIRST and stops on a full hit, so "reset sync" reset nothing anyone could see:
	// the next run asked for its cursor, the fast path answered the old position, and the whole
	// library stayed un-offered. Two stores, one delete.
	s.cursorMirrorClear(slot, device)
	return nil
}

// DeviceRow , what the box honestly knows about one enrolled phone: which device key, when it
// last reported sync progress, and how far its photo and video cursors have walked (the cursor
// ts IS the taken_at of the newest item that device has offered, so it answers "last picture"
// and "last video" exactly).
type DeviceRow struct {
	Device    string `json:"device"`
	Frames    int64  `json:"frames"`
	Name      string `json:"name"`
	Model     string `json:"model"`
	FirstSeen int64  `json:"firstSeen"`
	UpdatedAt int64  `json:"updatedAt"`
	PhotoTS   int64  `json:"photoTs"`
	VideoTS   int64  `json:"videoTs"`
	This      bool   `json:"thisDevice"`
}

// DevicesInfo returns one row per device that has ever reported a cursor.
func (s *NotifStore) DevicesInfo(slot int) ([]DeviceRow, error) {
	c, err := s.pg(slot)
	if err != nil {
		return nil, err
	}
	rows, err := c.Query(`
		SELECT c.device,
		       max(c.updated_at),
		       coalesce(max(c.ts) FILTER (WHERE c.kind = 'photo'), 0),
		       coalesce(max(c.ts) FILTER (WHERE c.kind = 'video'), 0),
		       coalesce(min(n.name), ''), coalesce(min(n.model), ''), coalesce(min(n.first_seen), 0),
		       coalesce((SELECT count(*) FROM frames f WHERE f.device = c.device), 0)
		FROM sync_cursors c LEFT JOIN device_names n ON n.device = c.device
		GROUP BY c.device ORDER BY max(c.updated_at) DESC`)
	if err != nil {
		return nil, err
	}
	out := make([]DeviceRow, 0, len(rows.Vals))
	for _, v := range rows.Vals {
		if len(v) < 4 || v[0] == nil {
			continue
		}
		var d DeviceRow
		d.Device = *v[0]
		if v[1] != nil {
			d.UpdatedAt, _ = strconv.ParseInt(*v[1], 10, 64)
		}
		if v[2] != nil {
			d.PhotoTS, _ = strconv.ParseInt(*v[2], 10, 64)
		}
		if v[3] != nil {
			d.VideoTS, _ = strconv.ParseInt(*v[3], 10, 64)
		}
		if len(v) > 4 && v[4] != nil {
			d.Name = *v[4]
		}
		if len(v) > 5 && v[5] != nil {
			d.Model = *v[5]
		}
		if len(v) > 6 && v[6] != nil {
			d.FirstSeen, _ = strconv.ParseInt(*v[6], 10, 64)
		}
		if len(v) > 7 && v[7] != nil {
			d.Frames, _ = strconv.ParseInt(*v[7], 10, 64)
		}
		out = append(out, d)
	}
	return out, nil
}

// DeviceNameSet records what a phone calls itself (model), what the person calls it (name), and
// its stable id. THE ADOPTION: when a stable id arrives on a NEW certificate, the phone has been
// reinstalled , the box recognises it, inherits the old name, MIGRATES ITS SYNC CURSORS (taking
// the furthest position of each kind) and retires the old row. A reinstall therefore resumes
// where it left off instead of re-offering the whole library, and the devices screen shows one
// phone rather than a graveyard of certificates.
//
// Trust note: a stable-id claim can only be made by an already-enrolled device (valid client
// cert, issued through the paired-QR + PIN flow), and every enrolled device already sees the
// same archive , so the claim moves cursor bookkeeping, never access.
func (s *NotifStore) DeviceNameSet(slot int, device, name, model, stableID string) error {
	c, err := s.pg(slot)
	if err != nil {
		return err
	}
	if stableID != "" {
		rows, qerr := c.Query(
			"SELECT device, name FROM device_names WHERE stable_id = $1 AND device <> $2 LIMIT 1", stableID, device)
		if qerr == nil && len(rows.Vals) == 1 && rows.Vals[0][0] != nil {
			old := *rows.Vals[0][0]
			if name == "" && rows.Vals[0][1] != nil {
				name = *rows.Vals[0][1]
			}
			if err := c.Exec(`INSERT INTO sync_cursors (device, kind, ts, id, updated_at)
				SELECT $1, kind, ts, id, updated_at FROM sync_cursors WHERE device = $2
				ON CONFLICT (device, kind) DO UPDATE SET
					ts = GREATEST(sync_cursors.ts, EXCLUDED.ts),
					id = CASE WHEN EXCLUDED.ts >= sync_cursors.ts THEN EXCLUDED.id ELSE sync_cursors.id END`,
				device, old); err != nil {
				return err
			}
			if err := c.Exec("DELETE FROM sync_cursors WHERE device = $1", old); err != nil {
				return err
			}
			if err := c.Exec("DELETE FROM device_names WHERE device = $1", old); err != nil {
				return err
			}
			// The migration wrote Postgres only: clear both devices' mirrors so the adopted
			// position is what the next read sees, not whatever Redis last heard from either.
			s.cursorMirrorClear(slot, old)
			s.cursorMirrorClear(slot, device)
		}
	}
	return c.Exec(`INSERT INTO device_names (device, name, model, first_seen, stable_id)
		VALUES ($1,$2,$3,extract(epoch from now())::bigint,$4)
		ON CONFLICT (device) DO UPDATE SET
			name = CASE WHEN EXCLUDED.name <> '' THEN EXCLUDED.name ELSE device_names.name END,
			model = CASE WHEN EXCLUDED.model <> '' THEN EXCLUDED.model ELSE device_names.model END,
			stable_id = CASE WHEN EXCLUDED.stable_id <> '' THEN EXCLUDED.stable_id ELSE device_names.stable_id END`,
		device, name, model, stableID)
}

// leftText says a span in the coarsest unit that fits: "40 minutes", "3 hours", "2 days".
func leftText(secs int64) string {
	switch {
	case secs < 3600:
		m := (secs + 59) / 60
		return fmt.Sprintf("%d minute%s", m, plural(int(m)))
	case secs < 48*3600:
		h := (secs + 1799) / 3600
		return fmt.Sprintf("%d hour%s", h, plural(int(h)))
	default:
		d := (secs + 43199) / 86400
		return fmt.Sprintf("%d day%s", d, plural(int(d)))
	}
}

// synthDid is a pass's work in a line: "distilled 3 · outings 1 · trips 1", "" when it did nothing.
func synthDid(pass map[string]int) string {
	order := []string{"about", "checkins", "named", "distilled", "outings", "folded", "trips", "people", "places", "insights", "prose", "confirmed", "doubted", "days", "daysByModel", "months", "links", "meaning"}
	names := map[string]string{"months": "months", "links": "links redrawn", "meaning": "given a vector", "about": "note", "checkins": "check-in facts", "named": "renamed", "distilled": "distilled", "outings": "outings",
		"folded": "people merged", "trips": "trips", "people": "people written", "places": "places", "insights": "noticed", "prose": "written",
		"confirmed": "read again, confirmed", "doubted": "read again, in doubt", "days": "days", "daysByModel": "days by the model"}
	var parts []string
	for _, k := range order {
		if n := pass[k]; n > 0 {
			parts = append(parts, fmt.Sprintf("%s %d", names[k], n))
		}
	}
	return strings.Join(parts, " · ")
}

// humanCount: 19707096 → "19.7 million", 1234 → "1,234".
func humanCount(n int64) string {
	switch {
	case n >= 1000000:
		return strconv.FormatFloat(float64(n)/1e6, 'f', 1, 64) + " million"
	case n >= 1000:
		s := strconv.FormatInt(n, 10)
		var b strings.Builder
		for i, r := range s {
			if i > 0 && (len(s)-i)%3 == 0 {
				b.WriteByte(',')
			}
			b.WriteRune(r)
		}
		return b.String()
	}
	return strconv.FormatInt(n, 10)
}

func plural(n int) string {
	if n == 1 {
		return ""
	}
	return "s"
}
