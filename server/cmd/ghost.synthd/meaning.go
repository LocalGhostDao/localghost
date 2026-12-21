package main

// MEMORIES FOUND BY WHAT THEY MEAN. A question was matched against the memories by its words, so
// "how do I like to work" found only the ones with those words in them. Every memory now has a
// vector too, made by ghost.searchd's embedder (it runs on the box, like every model here), and a
// question finds the memories whose vectors lie closest to its own.
//
// Beside the words, not instead of them: a name or a number is found by its letters, a thought by
// its meaning, and the two lists are put together by rank (fuseMemories). When the embedder is
// not there the words do the whole job, as they always did.
//
// The vector is kept in memories.emb as {"m": the model, "h": a hash of the words it was made
// from, "q": the vector in one signed byte a number, base64}. A thousand bytes a memory instead of
// ten thousand, at a loss far under what separates a match from the rest. It counts only while the
// hash is the hash of the words now standing: an edited memory is found by its words until the
// next pass, never by what it used to say. Deleting a memory deletes its vector with it.

import (
	"crypto/md5"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"log/slog"
	"math"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/LocalGhostDao/localghost/server/internal/anchor"
	"github.com/LocalGhostDao/localghost/server/internal/ctlsock"
	"github.com/LocalGhostDao/localghost/server/internal/poltergres"
)

const (
	meaningBatch   = 16              // memories in one call to the embedder
	meaningPerPass = 512             // and in one pass
	meaningTime    = 2 * time.Minute // a pass's whole time
	meaningText    = 1200            // bytes of a memory that are read; the embedder's own input is bounded too
	meaningWait    = 2 * time.Second // how long a chat waits for its question's vector
	meaningNear    = 8               // the closest memories considered for a question

	// WHAT COUNTS AS CLOSE. Not measured on the box yet: `ghost-cli ghost.synthd recall q="…"`
	// prints the scores to set these by. Too high finds nothing more than the words do; too low
	// brings memories that have nothing to do with the question.
	meaningFloor  = 0.40 // under this similarity nothing is close, however far the rest are
	meaningSpread = 2.0  // and it must stand this many deviations above how the question sits to all of them
	meaningEnough = 40   // memories needed before that spread says anything
)

// memVec is a memory's vector as the emb column holds it.
type memVec struct {
	Model string `json:"m"`
	Hash  string `json:"h"`
	Q     string `json:"q"`
}

// The model card's own way to put a stored text and a question (EmbeddingGemma was trained with
// both). Part of what the vector is, so part of the name it is kept under.
const meaningForm = "/tt1"

func meaningOfMemory(title, body string) string {
	return clip("title: "+title+" | text: "+body, meaningText)
}

func meaningOfQuestion(q string) string {
	return "task: search result | query: " + clip(q, 600)
}

// meaningHash is what Postgres computes as md5(title || E'\n' || body): a fingerprint to tell a
// changed text by, nothing secret.
func meaningHash(title, body string) string {
	h := md5.Sum([]byte(title + "\n" + body))
	return hex.EncodeToString(h[:])
}

// packVec is a vector in one signed byte a number, the largest of them at full scale.
func packVec(v []float32) string {
	var top float64
	for _, x := range v {
		top = math.Max(top, math.Abs(float64(x)))
	}
	b := make([]byte, len(v))
	if top > 0 {
		for i, x := range v {
			b[i] = byte(int8(math.Round(float64(x) / top * 127)))
		}
	}
	return base64.StdEncoding.EncodeToString(b)
}

// closeness is the cosine between a question's vector and a packed one; ok is false when they are
// not of one size.
func closeness(q []float32, packed string) (sim float64, ok bool) {
	b, err := base64.StdEncoding.DecodeString(packed)
	if err != nil || len(b) != len(q) || len(b) == 0 {
		return 0, false
	}
	var d, nq, nb float64
	for i := range b {
		x, y := float64(q[i]), float64(int8(b[i]))
		d, nq, nb = d+x*y, nq+x*x, nb+y*y
	}
	if nq == 0 || nb == 0 {
		return 0, false
	}
	return d / math.Sqrt(nq*nb), true
}

// embedFunc makes vectors, and names the model that made them (searchd, or a stand-in in tests).
type embedFunc func(texts []string, wait time.Duration) ([][]float32, string)

func embedOn(runDir string) embedFunc {
	return func(texts []string, wait time.Duration) ([][]float32, string) {
		return embedWithin(runDir, texts, wait)
	}
}

// meaningPass gives a vector to every live memory that has none, or one of other words, or one
// from another model. It reports how many it made; an embedder that is not there makes none.
func meaningPass(db *poltergres.ReadWrite, embed embedFunc, lg *slog.Logger) (int, error) {
	_, model := embed([]string{"."}, 20*time.Second) // which model is up, before asking what it still owes
	if model == "" {
		return 0, nil
	}
	model += meaningForm
	rows, err := db.Query(`SELECT id, title, body FROM memories WHERE NOT tombstoned
		AND (emb IS NULL OR emb->>'m' IS DISTINCT FROM $1 OR emb->>'h' IS DISTINCT FROM md5(title || E'\n' || body))
		ORDER BY updated_at DESC LIMIT $2`, model, meaningPerPass)
	if err != nil {
		return 0, err
	}
	made, end := 0, time.Now().Add(meaningTime)
	for at := 0; at < len(rows.Vals) && time.Now().Before(end); at += meaningBatch {
		part := rows.Vals[at:min(at+meaningBatch, len(rows.Vals))]
		texts := make([]string, len(part))
		for i, v := range part {
			texts[i] = meaningOfMemory(str(v[1]), str(v[2]))
		}
		vecs, m := embed(texts, 25*time.Second)
		if vecs == nil || m+meaningForm != model {
			lg.Warn("memories not all given a vector, the rest next pass", "fn", "meaningPass", "made", made, "left", len(rows.Vals)-at)
			return made, nil
		}
		for i, v := range part {
			b, _ := json.Marshal(memVec{Model: model, Hash: meaningHash(str(v[1]), str(v[2])), Q: packVec(vecs[i])})
			// a memory deleted meanwhile keeps none; one edited meanwhile gets one its hash disowns
			if err := db.Exec("UPDATE memories SET emb = $2::jsonb WHERE id = $1 AND NOT tombstoned", str(v[0]), string(b)); err != nil {
				return made, err
			}
			made++
		}
	}
	return made, nil
}

// near is one memory and how close it is to the question.
type near struct {
	id  int64
	ref string
	sim float64
}

// lastQuestion keeps the last question's vector: the memories and the decisions ask for the same
// one a moment apart.
var lastQuestion struct {
	sync.Mutex
	text, model string
	vec         []float32
}

func questionVec(embed embedFunc, q string) ([]float32, string) {
	lastQuestion.Lock()
	defer lastQuestion.Unlock()
	if lastQuestion.text == q && lastQuestion.vec != nil {
		return lastQuestion.vec, lastQuestion.model
	}
	vecs, model := embed([]string{meaningOfQuestion(q)}, meaningWait)
	if len(vecs) != 1 || model == "" {
		return nil, ""
	}
	lastQuestion.text, lastQuestion.model, lastQuestion.vec = q, model+meaningForm, vecs[0]
	return lastQuestion.vec, lastQuestion.model
}

// allNear is every memory the box stands behind with its closeness to the question, the closest
// first, and the least closeness that counts as close. asked is false when no vector could be
// made for the question: then the words are all there is.
func allNear(db *poltergres.ReadWrite, embed embedFunc, q string) (all []near, floor float64, asked bool) {
	vec, model := questionVec(embed, q)
	if vec == nil {
		return nil, 0, false
	}
	rows, err := db.Query(`SELECT id, source_ref, emb->>'q' FROM memories WHERE NOT tombstoned
		AND (meta IS NULL OR NOT jsonb_exists(meta, 'doubt'))
		AND emb->>'m' = $1 AND emb->>'h' = md5(title || E'\n' || body)`, model)
	if err != nil {
		return nil, 0, false
	}
	for _, v := range rows.Vals {
		if len(v) < 3 || v[0] == nil {
			continue
		}
		if sim, ok := closeness(vec, str(v[2])); ok {
			id, _ := strconv.ParseInt(*v[0], 10, 64)
			all = append(all, near{id: id, ref: str(v[1]), sim: sim})
		}
	}
	sort.SliceStable(all, func(i, j int) bool { return all[i].sim > all[j].sim })
	return all, closeFloor(all), true
}

// closeFloor is the least closeness that counts, given how the question sits to every memory: a
// vague question is a little close to all of them, and then being a little close says nothing.
func closeFloor(all []near) float64 {
	if len(all) < meaningEnough {
		return meaningFloor
	}
	var sum, sq float64
	for _, n := range all {
		sum += n.sim
	}
	mean := sum / float64(len(all))
	for _, n := range all {
		sq += (n.sim - mean) * (n.sim - mean)
	}
	return math.Max(meaningFloor, mean+meaningSpread*math.Sqrt(sq/float64(len(all))))
}

// closest is the few that are close enough, the closest first.
func closest(all []near, floor float64, n int) []near {
	var out []near
	for _, x := range all {
		if x.sim < floor || len(out) == n {
			break
		}
		out = append(out, x)
	}
	return out
}

// fuseMemories puts the memories the words found and the ones the meaning found in one order. Each
// list gives a memory a share by its place in it, so one near the top of both leads, and the best
// of either list comes before the middle of the other. With nothing by meaning the order is the
// words' own.
func fuseMemories(byWords, byMeaning []memCand) []memCand {
	const k = 5.0
	share := map[int64]float64{}
	var out []memCand
	place := map[int64]int{}
	for i, c := range byWords {
		share[c.id] += 1 / (k + float64(i))
		place[c.id] = len(out)
		out = append(out, c)
	}
	for i, c := range byMeaning {
		share[c.id] += 1 / (k + float64(i))
		if at, ok := place[c.id]; ok {
			out[at].sim = c.sim
			continue
		}
		place[c.id] = len(out)
		out = append(out, c)
	}
	sort.SliceStable(out, func(a, b int) bool { return share[out[a].id] > share[out[b].id] })
	return out
}

// memoriesByID reads memories as candidates, in the order asked for.
func memoriesByID(db *poltergres.ReadWrite, want []near) []memCand {
	if len(want) == 0 {
		return nil
	}
	ids := make([]string, len(want))
	for i, n := range want {
		ids[i] = strconv.FormatInt(n.id, 10)
	}
	rows, err := db.Query("SELECT "+memCols+" FROM memories WHERE id = ANY($1::bigint[]) AND NOT tombstoned", "{"+strings.Join(ids, ",")+"}")
	if err != nil {
		return nil
	}
	by := map[int64]memCand{}
	for _, v := range rows.Vals {
		if c, ok := memCandOf(v); ok {
			by[c.id] = c
		}
	}
	var out []memCand
	for _, n := range want {
		if c, ok := by[n.id]; ok {
			c.sim = n.sim
			out = append(out, c)
		}
	}
	return out
}

// recallCtl is `ghost-cli ghost.synthd recall q="…"`: the memories closest to a question by
// meaning, with their scores and the line above which one counts, to judge meaningFloor by.
func recallCtl(mount, runDir string) func(json.RawMessage) (ctlsock.Response, error) {
	return func(args json.RawMessage) (ctlsock.Response, error) {
		var a struct {
			Q string `json:"q"`
		}
		_ = json.Unmarshal(args, &a)
		db := chatStore(mount)
		if db == nil {
			return ctlsock.Response{OK: false, Err: "no database (box locked?)"}, nil
		}
		if a.Q = strings.TrimSpace(a.Q); a.Q == "" {
			return ctlsock.Response{OK: false, Err: "recall wants q=\"a question\""}, nil
		}
		all, floor, asked := allNear(db, embedOn(runDir), a.Q)
		if !asked {
			return ctlsock.Response{OK: false, Err: "no vector for the question: ghost.searchd's embedder is not up"}, nil
		}
		type row struct {
			Closeness float64 `json:"closeness"`
			Counts    bool    `json:"counts"`
			Kind      string  `json:"kind"`
			Title     string  `json:"title"`
		}
		out := struct {
			Memories int     `json:"memories"` // that have a vector
			Floor    float64 `json:"floor"`
			Decision string  `json:"decision,omitempty"` // the one a chat would be reminded of
			Closest  []row   `json:"closest"`
		}{Memories: len(all), Floor: math.Round(floor*1000) / 1000}
		for _, c := range memoriesByID(db, closest(all, -1, 12)) {
			out.Closest = append(out.Closest, row{math.Round(c.sim*1000) / 1000, c.sim >= floor, c.kind, c.title})
		}
		if ds := decisionItems(db, embedOn(runDir), a.Q); len(ds) > 0 {
			out.Decision = ds[0].Snippet
		}
		data, _ := json.Marshal(out)
		return ctlsock.Response{OK: true, Data: data}, nil
	}
}

// --- what the person decided ---

const decisionMax = 900 // characters of a decision with its reason, in the prompt

// decisionRule stands under the context when one of its lines is a decision. The model judges
// whether the question goes against it; the box only knows that the two are about one thing.
const decisionRule = "The line marked [decision] is something I decided earlier, with my reason. If what I ask for now, or what you " +
	"are about to suggest, goes against it, say so first in one sentence with its date and my reason, then answer what I asked: " +
	"I may change my mind. If it does not go against it, do not mention it."

// decisionItems is the person's own decision that a question comes close to, if there is one
// (the decisions standing in their Anchor Terminal room, anchor.go). By meaning; by two of the
// question's words when no vector can be had.
func decisionItems(db *poltergres.ReadWrite, embed embedFunc, q string) []ctxItem {
	terms := memoryTerms(q)
	if db == nil || len(terms) == 0 || setting(db, anchorTokenKey) == "" {
		return nil
	}
	const prefix = anchor.RefPrefix + "decision:"
	var found []memCand
	if all, floor, asked := allNear(db, embed, q); asked {
		for _, n := range all {
			if n.sim >= floor && strings.HasPrefix(n.ref, prefix) {
				found = memoriesByID(db, []near{n})
				break
			}
		}
	} else {
		rows, err := db.Query("SELECT "+memCols+" FROM memories WHERE source_ref LIKE $1 AND NOT tombstoned ORDER BY created_at DESC LIMIT 400", prefix+"%")
		if err != nil {
			return nil
		}
		best := 1
		for _, v := range rows.Vals {
			if c, ok := memCandOf(v); ok {
				if c.count(terms); c.hits > best {
					best, found = c.hits, []memCand{c}
				}
			}
		}
	}
	if len(found) == 0 {
		return nil
	}
	c := found[0]
	when := memWhen(c.created)
	if !strings.Contains(c.body, "Decided ") {
		when = "" // the room gave it no date, and the day the box read it is not one
	}
	return []ctxItem{{When: when, Source: "decision", Snippet: anchor.Line(strings.ReplaceAll(c.body, "\n", " "), decisionMax),
		Why: "you decided this, and the question comes close to it", Score: c.sim, max: decisionMax * 4, mem: c.id}}
}

// withDecision adds the decision to the context, once: a memory line of the same one goes.
func withDecision(items, decided []ctxItem) []ctxItem {
	if len(decided) == 0 {
		return items
	}
	out := make([]ctxItem, 0, len(items)+1)
	for _, it := range items {
		if it.mem == 0 || it.mem != decided[0].mem {
			out = append(out, it)
		}
	}
	return append(out, sanitize(decided[0]))
}
